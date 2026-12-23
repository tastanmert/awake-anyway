import Foundation

/// How long a mode stays on.
public enum Term: Equatable, Sendable {
    case untilTurnedOff
    case until(Date)
    case whileAgentsWork
}

public enum Lid: Equatable, Sendable { case open, closed, unknown }
public enum PowerSource: Equatable, Sendable { case charger, battery, unknown }
public enum PauseReason: Equatable, Sendable { case battery, heat }
public enum Mode: Equatable, Sendable, CaseIterable { case screen, lidClosed }

/// What the Mac looks like right now.
public struct Readings: Equatable, Sendable {
    public var now: Date
    public var batteryPercent: Int?
    public var power: PowerSource
    public var lid: Lid
    public var isHot: Bool
    public var agentsAreWorking: Bool

    public init(now: Date, batteryPercent: Int?, power: PowerSource, lid: Lid, isHot: Bool, agentsAreWorking: Bool) {
        self.now = now
        self.batteryPercent = batteryPercent
        self.power = power
        self.lid = lid
        self.isHot = isHot
        self.agentsAreWorking = agentsAreWorking
    }
}

/// What the app should be doing right now.
public struct Plan: Equatable, Sendable {
    /// Keep the display on (this also stops idle sleep).
    public var keepDisplayOn = false
    /// Stop idle sleep and ignore the lid.
    public var ignoreLid = false
    /// macOS only sleeps at the moment the lid closes. When the block is lifted with the lid already shut,
    /// nothing puts the Mac to sleep, so the app has to.
    public var sleepNow = false
    /// Modes that ran out in this update.
    public var ended: [Mode] = []
}

/// Every decision the app makes, as a value: feed it readings, get back a plan.
public struct Policy: Sendable {
    /// Charge regained above the floor before a battery pause ends, so the app does not flap around one percentage.
    public static let resumeMargin = 10
    /// How long the Mac must stay hot with the lid closed before the app gives up.
    public static let heatPatience: TimeInterval = 60

    public private(set) var screen: Term?
    public private(set) var lidClosed: Term?
    public private(set) var pause: PauseReason?
    public var batteryFloor: Int

    private var hotSince: Date?
    private var wasIgnoringLid = false
    public private(set) var owesSleep = false

    public init(batteryFloor: Int) {
        self.batteryFloor = batteryFloor
    }

    public var isIdle: Bool { screen == nil && lidClosed == nil && !owesSleep }

    public mutating func set(_ mode: Mode, to term: Term?) {
        switch mode {
        case .screen:
            screen = term
        case .lidClosed:
            lidClosed = term
            pause = nil
            hotSince = nil
            if term != nil { owesSleep = false }
        }
    }

    /// The Mac slept, or something else needs it awake. Either way there is nothing left to do about the closed lid.
    public mutating func forgetOwedSleep() {
        owesSleep = false
    }

    public mutating func update(_ readings: Readings) -> Plan {
        var plan = Plan()
        if let term = screen, hasEnded(term, readings) {
            screen = nil
            plan.ended.append(.screen)
        }
        if let term = lidClosed, hasEnded(term, readings) {
            set(.lidClosed, to: nil)
            plan.ended.append(.lidClosed)
        }
        if lidClosed != nil { updatePause(readings) }

        plan.keepDisplayOn = screen != nil
        plan.ignoreLid = lidClosed != nil && pause == nil

        if readings.lid == .open || plan.ignoreLid {
            owesSleep = false
        } else if wasIgnoringLid && readings.lid == .closed {
            owesSleep = true
        }
        wasIgnoringLid = plan.ignoreLid
        plan.sleepNow = owesSleep
        return plan
    }

    private func hasEnded(_ term: Term, _ readings: Readings) -> Bool {
        switch term {
        case .untilTurnedOff: false
        case .until(let end): readings.now >= end
        case .whileAgentsWork: !readings.agentsAreWorking
        }
    }

    private mutating func updatePause(_ readings: Readings) {
        if readings.lid == .closed && readings.isHot {
            let start = hotSince ?? readings.now
            hotSince = start
            if readings.now.timeIntervalSince(start) >= Self.heatPatience { pause = .heat }
        } else {
            hotSince = nil
        }

        switch pause {
        case .heat:
            // A bag that got hot once will get hot again. Wait until someone opens the lid.
            if readings.lid == .open { pause = nil }
        case .battery:
            if readings.power == .charger { pause = nil }
            if let percent = readings.batteryPercent, percent >= batteryFloor + Self.resumeMargin { pause = nil }
        case nil:
            break
        }
        // An unreadable battery never changes the decision.
        if pause == nil, readings.power == .battery, let percent = readings.batteryPercent, percent <= batteryFloor {
            pause = .battery
        }
    }
}
