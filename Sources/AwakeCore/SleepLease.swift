import Foundation

/// The one power setting the helper is allowed to touch.
public protocol SleepSwitch {
    /// nil when macOS does not report the setting.
    func isSleepDisabled() -> Bool?
    func setSleepDisabled(_ disabled: Bool) -> Bool
}

/// Remembers, across crashes and restarts, that sleep was disabled by Awake Anyway and not by someone else.
public protocol OwnershipMark {
    var exists: Bool { get }
    func write() -> Bool
    func remove()
}

public enum Grant: Int, Sendable {
    case failed = 0
    case granted = 1
    /// Sleep was already disabled by another tool. It stays that tool's job to turn it back on.
    case heldByAnotherTool = 2
}

/// Disables sleep only while a live client keeps asking for it.
///
/// `pmset disablesleep` outlives the process that set it. An app that crashes, hangs or gets deleted would leave a Mac
/// that never sleeps again, so the setting is leased: it is undone when the client disconnects, stops renewing, or
/// when the helper starts and finds an old mark. Not thread-safe; the helper confines it to one queue.
public final class SleepLease<Client: Hashable> {
    private let sleep: any SleepSwitch
    private let mark: any OwnershipMark
    private let timeout: TimeInterval
    private var renewals: [Client: TimeInterval] = [:]

    public init(sleep: any SleepSwitch, mark: any OwnershipMark, timeout: TimeInterval) {
        self.sleep = sleep
        self.mark = mark
        self.timeout = timeout
    }

    public var isIdle: Bool { renewals.isEmpty && !mark.exists }

    /// Call once at launch: anything still marked is left over from a run that did not end well.
    public func recover() {
        undoIfUnused()
    }

    /// `now` is any clock that only moves forward.
    public func hold(_ client: Client, now: TimeInterval) -> Grant {
        let disabled = sleep.isSleepDisabled() ?? false
        if disabled && !mark.exists {
            renewals[client] = now
            return .heldByAnotherTool
        }
        if !disabled {
            // The mark goes first: a crash between the two steps must not leave an unmarked block behind.
            guard mark.write() else { return .failed }
            guard sleep.setSleepDisabled(true) else {
                mark.remove()
                return .failed
            }
        }
        renewals[client] = now
        return .granted
    }

    /// Returns false when sleep should be possible again but could not be restored.
    @discardableResult
    public func release(_ client: Client) -> Bool {
        renewals[client] = nil
        return undoIfUnused()
    }

    /// Drops clients that stopped renewing, and retries an undo that failed earlier.
    public func expire(now: TimeInterval) {
        renewals = renewals.filter { now - $0.value < timeout }
        undoIfUnused()
    }

    @discardableResult
    private func undoIfUnused() -> Bool {
        guard renewals.isEmpty, mark.exists else { return true }
        guard sleep.setSleepDisabled(false) else { return false }
        mark.remove()
        return true
    }
}
