import Foundation

public struct Reconnector: Sendable {
    public struct Readings: Sendable {
        public var now: Date
        public var lidModeIsActive: Bool
        public var isOnline: Bool
        public var wifiIsOn: Bool
        public var lid: Lid
        public var secondsSinceInput: TimeInterval?

        public init(now: Date, lidModeIsActive: Bool, isOnline: Bool, wifiIsOn: Bool, lid: Lid,
                    secondsSinceInput: TimeInterval?) {
            self.now = now
            self.lidModeIsActive = lidModeIsActive
            self.isOnline = isOnline
            self.wifiIsOn = wifiIsOn
            self.lid = lid
            self.secondsSinceInput = secondsSinceInput
        }
    }

    public enum Action: Equatable, Sendable {
        case none, attempt, recovered, gaveUp
    }

    private var offlineSince: Date?
    private var nextAttempt: TimeInterval = 20
    private var hasAttempted = false
    private var hasGivenUp = false

    public init() {}

    public var nextCheck: Date? {
        guard let offlineSince, !hasGivenUp else { return nil }
        return offlineSince + min(nextAttempt, 300)
    }

    public mutating func update(_ readings: Readings) -> Action {
        guard readings.lidModeIsActive else {
            self = Self()
            return .none
        }
        if readings.isOnline { return connectionRestored() }

        let start = offlineSince ?? readings.now
        offlineSince = start
        let elapsed = readings.now.timeIntervalSince(start)
        guard !hasGivenUp else { return .none }
        if elapsed >= 300 {
            hasGivenUp = true
            return .gaveUp
        }
        guard elapsed >= nextAttempt else { return .none }
        // Leave a full interval after a late tick, without catching up on missed attempts.
        nextAttempt = elapsed + 60
        guard readings.wifiIsOn else { return .none }
        if readings.lid == .open, let idle = readings.secondsSinceInput, idle < 60 { return .none }
        return .attempt
    }

    /// Call once the interface is ready to be powered off.
    public mutating func attemptStarted() -> Bool {
        let first = !hasAttempted
        hasAttempted = true
        return first
    }

    public mutating func connectionRestored() -> Action {
        let action: Action = hasAttempted ? .recovered : .none
        self = Self()
        return action
    }
}
