import Foundation
@testable import AwakeCore
import Testing

struct AutoStartTests {
    private let now = Date(timeIntervalSinceReferenceDate: 0)

    @Test func `requires the setting an inactive mode current work a lid that is not closed and an enabled helper`() {
        var auto = AutoStart()
        #expect(check(&auto))
        #expect(!check(&auto, enabled: false))
        #expect(!check(&auto, term: .untilTurnedOff))
        #expect(!check(&auto, busy: false))
        #expect(!check(&auto, lid: .closed))
        #expect(!check(&auto, helperEnabled: false))
    }

    @Test func `manual stop holds back through continuous work and quiet time`() {
        var auto = AutoStart()
        auto.turnedOffByHand()
        #expect(!check(&auto, busy: false))
        #expect(!check(&auto, at: now + 36_000))
        #expect(!check(&auto, busy: false, working: false))
        #expect(check(&auto))
    }

    @Test func `manual start and enabling the setting clear the hold back`() {
        var auto = AutoStart()
        auto.turnedOffByHand()
        #expect(!check(&auto))
        auto.clearHoldBack()
        #expect(check(&auto))
    }

    @Test func `a timed ending holds back until work stops`() {
        var auto = AutoStart()
        #expect(!check(&auto, term: .until(now + 1)))
        #expect(!check(&auto, term: .until(now)))
        #expect(!check(&auto))
        #expect(!check(&auto, busy: false, working: false))
        #expect(check(&auto))
    }

    @Test func `an agent ending allows the next work and the same monitor keeps its quiet window`() {
        var monitor = AgentMonitor()
        var auto = AutoStart()
        var policy = Policy(batteryFloor: 30)
        let busy = monitor.recordSessions([.init(pid: 42, status: .busy, changedAt: nil, processStart: now)], at: now)
        #expect(check(&auto, busy: busy))
        policy.set(.lidClosed, to: .whileAgentsWork)
        for seconds in [599.0, 600.0] {
            let date = now + seconds
            let working = monitor.isWorking(at: date)
            #expect(!check(&auto, term: policy.lidClosed, busy: false, working: working, at: date))
            let plan = policy.update(.init(now: date, batteryPercent: 80, power: .charger, lid: .open,
                                           isHot: false, agentsAreWorking: working))
            #expect(plan.ignoreLid == (seconds == 599))
        }
        #expect(policy.lidClosed == nil)
        #expect(check(&auto, at: now + 610))
    }

    private func check(_ auto: inout AutoStart, term: Term? = nil, busy: Bool = true,
                       working: Bool = true, at date: Date? = nil, enabled: Bool = true,
                       lid: Lid = .open, helperEnabled: Bool = true) -> Bool {
        auto.shouldStart(enabled: enabled, term: term, now: date ?? now, busy: busy,
                         working: working, lid: lid, helperEnabled: helperEnabled)
    }
}
