import Foundation
import AwakeCore
import os
import Testing

/// Stands in for the power setting and the mark on disk.
private final class FakeMac: SleepSwitch, OwnershipMark, Sendable {
    struct State {
        var disabled: Bool? = false
        var marked = false
        var refuses = false
        var writes: [Bool] = []
    }
    let state = OSAllocatedUnfairLock(initialState: State())

    subscript<Value: Sendable>(key: WritableKeyPath<State, Value> & Sendable) -> Value {
        get { state.withLock { $0[keyPath: key] } }
        set { state.withLock { $0[keyPath: key] = newValue } }
    }

    func isSleepDisabled() -> Bool? { self[\.disabled] }
    func setSleepDisabled(_ disabled: Bool) -> Bool {
        state.withLock {
            guard !$0.refuses else { return false }
            $0.disabled = disabled
            $0.writes.append(disabled)
            return true
        }
    }
    var exists: Bool { self[\.marked] }
    func write() -> Bool { self[\.marked] = true; return true }
    func remove() { self[\.marked] = false }
}

struct SleepLeaseTests {
    private let mac = FakeMac()
    private func lease() -> SleepLease<Int> { SleepLease(sleep: mac, mark: mac, timeout: 90) }

    @Test func `holds while one client is left`() {
        let lease = lease()
        #expect(lease.hold(1, now: 0) == .granted)
        #expect(lease.hold(2, now: 0) == .granted)
        lease.release(1)
        #expect(mac[\.disabled] == true)
        lease.release(2)
        #expect(mac[\.disabled] == false)
        #expect(mac[\.writes] == [true, false])
        #expect(lease.isIdle)
    }

    @Test func `leaves another tool's block alone`() {
        mac[\.disabled] = true
        let lease = lease()
        lease.recover()
        #expect(lease.hold(1, now: 0) == .heldByAnotherTool)
        lease.release(1)
        #expect(mac[\.disabled] == true)
        #expect(mac[\.writes].isEmpty)
    }

    @Test func `takes over when the other tool lets go`() {
        mac[\.disabled] = true
        let lease = lease()
        _ = lease.hold(1, now: 0)
        mac[\.disabled] = false
        #expect(lease.hold(1, now: 10) == .granted)
        #expect(mac[\.disabled] == true)
    }

    @Test func `sets it again when something resets it`() {
        let lease = lease()
        _ = lease.hold(1, now: 0)
        mac[\.disabled] = false
        #expect(lease.hold(1, now: 10) == .granted)
        #expect(mac[\.disabled] == true)
    }

    @Test func `a client that hangs loses the lease`() {
        let lease = lease()
        _ = lease.hold(1, now: 0)
        lease.expire(now: 89)
        #expect(mac[\.disabled] == true)
        lease.expire(now: 90)
        #expect(mac[\.disabled] == false)
    }

    @Test func `cleans up after a crash`() {
        mac[\.disabled] = true
        mac[\.marked] = true
        lease().recover()
        #expect(mac[\.disabled] == false)
        #expect(!mac[\.marked])
    }

    @Test func `a refused change is reported and leaves no mark`() {
        mac[\.refuses] = true
        #expect(lease().hold(1, now: 0) == .failed)
        #expect(!mac[\.marked])
    }

    @Test func `retries an undo that failed`() {
        let lease = lease()
        _ = lease.hold(1, now: 0)
        mac[\.refuses] = true
        #expect(!lease.release(1))
        #expect(!lease.isIdle)
        mac[\.refuses] = false
        lease.expire(now: 1)
        #expect(mac[\.disabled] == false)
        #expect(lease.isIdle)
    }

    @Test func `works when macOS does not report the setting`() {
        mac[\.disabled] = nil
        #expect(lease().hold(1, now: 0) == .granted)
    }
}

/// The app's end and the helper's end over a real XPC connection.
@MainActor
struct HelperConnectionTests {
    private let mac = FakeMac()
    private let listener = NSXPCListener.anonymous()
    private let service: HelperService

    init() {
        service = HelperService(lease: SleepLease(sleep: mac, mark: mac, timeout: 90))
        listener.delegate = service
        listener.resume()
    }

    private func connection() -> HelperConnection {
        let endpoint = listener.endpoint
        return HelperConnection { NSXPCConnection(listenerEndpoint: endpoint) }
    }

    private func waitUntilRestored() async throws {
        for _ in 0..<100 where mac[\.disabled] == true { try await Task.sleep(for: .milliseconds(50)) }
        #expect(mac[\.disabled] == false)
    }

    @Test func `hold and release`() async {
        let app = connection()
        #expect(await app.hold() == .granted)
        #expect(await app.hold() == .granted)
        #expect(mac[\.disabled] == true)
        await app.release()
        #expect(mac[\.disabled] == false)
        #expect(await app.hold() == .granted, "reconnects by itself")
        await app.release()
        listener.invalidate()
    }

    @Test func `losing the connection restores sleep`() async throws {
        let app = connection()
        #expect(await app.hold() == .granted)
        app.disconnect()
        try await waitUntilRestored()
        listener.invalidate()
    }

    @Test func `an unreachable helper is an answer, not a hang`() async {
        let app = HelperConnection { NSXPCConnection(machServiceName: "io.github.tastanmert.AwakeAnyway.missing") }
        #expect(await app.hold() == nil)
        listener.invalidate()
    }

    @Test func `a caller with the wrong signature is turned away`() async {
        let guarded = NSXPCListener.anonymous()
        guarded.setConnectionCodeSigningRequirement("identifier \"\(MugIdentity.app)\" and anchor apple generic")
        guarded.delegate = service
        guarded.resume()
        let endpoint = guarded.endpoint
        let stranger = HelperConnection { NSXPCConnection(listenerEndpoint: endpoint) }
        #expect(await stranger.hold() == nil)
        #expect(mac[\.writes].isEmpty)
        guarded.invalidate()
        listener.invalidate()
    }
}
