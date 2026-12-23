import Foundation
import Security

public enum MugIdentity {
    public static let app = "io.github.tastanmert.AwakeAnyway"
    public static let helper = "io.github.tastanmert.AwakeAnyway.helper"
    public static let helperPlist = helper + ".plist"
}

/// Everything the root helper can be asked to do.
@objc public protocol HelperProtocol {
    /// Replies with a `Grant`. Has to be repeated within the lease timeout.
    func hold(reply: @escaping @Sendable (Int) -> Void)
    func release(reply: @escaping @Sendable (Bool) -> Void)
}

/// Accepts connections and ties each one to the lease.
public final class HelperService: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    // @unchecked: `lease` and `nextClient` are only touched on `queue`.
    private let queue = DispatchQueue(label: MugIdentity.helper)
    private let lease: SleepLease<Int>
    private var nextClient = 0
    private var timer: (any DispatchSourceTimer)?

    public init(lease: sending SleepLease<Int>) {
        self.lease = lease
        super.init()
        queue.sync { self.lease.recover() }
    }

    /// Checks the lease every `interval` seconds. `whenIdle` runs once there has been nothing to do for two checks.
    public func startExpiry(every interval: TimeInterval, whenIdle: @escaping @Sendable () -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        nonisolated(unsafe) var idleChecks = 0     // only touched on `queue`
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [unowned self] in
            lease.expire(now: Self.uptime)
            idleChecks = lease.isIdle ? idleChecks + 1 : 0
            if idleChecks == 2 { whenIdle() }
        }
        timer.resume()
        self.timer = timer
    }

    public func releaseEverything() {
        queue.sync { lease.expire(now: .infinity) }
    }

    public func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let client = queue.sync {
            nextClient += 1
            return nextClient
        }
        connection.exportedInterface = NSXPCInterface(with: (any HelperProtocol).self)
        connection.exportedObject = Session(service: self, client: client)
        // Fires when the app quits, crashes or is killed.
        connection.invalidationHandler = { [self] in end(client) }
        connection.interruptionHandler = { [self] in end(client) }
        connection.resume()
        return true
    }

    private func end(_ client: Int) {
        queue.async { [self] in _ = lease.release(client) }
    }

    fileprivate func hold(_ client: Int, reply: @escaping @Sendable (Int) -> Void) {
        queue.async { [self] in reply(lease.hold(client, now: Self.uptime).rawValue) }
    }

    fileprivate func release(_ client: Int, reply: @escaping @Sendable (Bool) -> Void) {
        queue.async { [self] in reply(lease.release(client)) }
    }

    private static var uptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private final class Session: NSObject, HelperProtocol {
        private let service: HelperService
        private let client: Int

        init(service: HelperService, client: Int) {
            self.service = service
            self.client = client
        }

        func hold(reply: @escaping @Sendable (Int) -> Void) { service.hold(client, reply: reply) }
        func release(reply: @escaping @Sendable (Bool) -> Void) { service.release(client, reply: reply) }
    }
}

/// The app's end of the connection.
@MainActor
public final class HelperConnection {
    private let connect: () -> NSXPCConnection
    private var connection: NSXPCConnection?

    public init(connect: @escaping () -> NSXPCConnection) {
        self.connect = connect
    }

    /// nil when the helper cannot be reached.
    public func hold() async -> Grant? {
        let raw: Int? = await call { helper, reply in helper.hold { reply($0) } }
        return raw.flatMap(Grant.init)
    }

    /// Asks the helper to undo the setting, then disconnects, which undoes it as well if the request got lost.
    public func release() async {
        guard connection != nil else { return }
        let _: Bool? = await call { helper, reply in helper.release { reply($0) } }
        disconnect()
    }

    public func disconnect() {
        connection?.invalidate()
        connection = nil
    }

    private func call<Value: Sendable>(
        _ body: @Sendable (any HelperProtocol, @escaping @Sendable (Value?) -> Void) -> Void
    ) async -> Value? {
        // NSXPCConnection is documented as thread-safe but not annotated.
        nonisolated(unsafe) let connection = self.connection ?? open()
        let value = await Self.send(over: connection, body)
        if value == nil, self.connection === connection { disconnect() }
        return value
    }

    /// Outside the main actor on purpose: XPC runs these closures on its own queue.
    private nonisolated static func send<Value: Sendable>(
        over connection: NSXPCConnection,
        _ body: @Sendable (any HelperProtocol, @escaping @Sendable (Value?) -> Void) -> Void
    ) async -> Value? {
        await withCheckedContinuation { continuation in
            // NSXPCConnection calls exactly one of the error handler and the reply block.
            let proxy = connection.remoteObjectProxyWithErrorHandler { @Sendable _ in continuation.resume(returning: nil) }
            guard let helper = proxy as? any HelperProtocol else {
                continuation.resume(returning: nil)
                return
            }
            body(helper) { continuation.resume(returning: $0) }
        }
    }

    private func open() -> NSXPCConnection {
        let new = connect()
        new.remoteObjectInterface = NSXPCInterface(with: (any HelperProtocol).self)
        new.resume()
        connection = new
        return new
    }
}

/// Code signing requirement for the app, built from the caller's own signature: same team, the app's identifier.
/// nil when the running code has no Team ID (an ad-hoc or unsigned build).
public func appRequirement() -> String? {
    var code: SecCode?
    var staticCode: SecStaticCode?
    var info: CFDictionary?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
          SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
          SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
          !team.isEmpty, team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
    else { return nil }
    return "anchor apple generic and identifier \"\(MugIdentity.app)\" and certificate leaf[subject.OU] = \"\(team)\""
}
