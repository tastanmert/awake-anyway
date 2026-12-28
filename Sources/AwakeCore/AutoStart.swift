import Foundation

public struct AutoStart: Sendable {
    private var isHeldBack = false

    public init() {}

    public mutating func turnedOffByHand() { isHeldBack = true }
    public mutating func clearHoldBack() { isHeldBack = false }

    public mutating func shouldStart(
        enabled: Bool, term: Term?, now: Date, busy: Bool, working: Bool, lid: Lid, helperEnabled: Bool
    ) -> Bool {
        if case .until(let end) = term, now >= end { isHeldBack = true }
        if !working { isHeldBack = false }
        return enabled && term == nil && busy && lid != .closed && helperEnabled && !isHeldBack
    }
}
