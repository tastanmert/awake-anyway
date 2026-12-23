import Foundation
@testable import AwakeCore
import Testing

private let start = Date(timeIntervalSinceReferenceDate: 0)

private func readings(
    after seconds: TimeInterval = 0, battery: Int? = 80, power: PowerSource = .battery, lid: Lid = .open,
    hot: Bool = false, agents: Bool = false
) -> Readings {
    Readings(now: start + seconds, batteryPercent: battery, power: power, lid: lid, isHot: hot, agentsAreWorking: agents)
}

struct PolicyTests {
    @Test func `nothing is held until a mode is on`() {
        var policy = Policy(batteryFloor: 30)
        #expect(policy.update(readings(lid: .closed)) == Plan())
        #expect(policy.isIdle)
    }

    @Test func `screen mode never touches the lid`() {
        var policy = Policy(batteryFloor: 30)
        policy.set(.screen, to: .untilTurnedOff)
        #expect(policy.update(readings(lid: .closed)) == Plan(keepDisplayOn: true))
    }

    @Test func `modes are independent`() {
        var policy = Policy(batteryFloor: 30)
        policy.set(.screen, to: .untilTurnedOff)
        policy.set(.lidClosed, to: .until(start + 60))
        #expect(policy.update(readings()) == Plan(keepDisplayOn: true, ignoreLid: true))
        #expect(policy.update(readings(after: 60)) == Plan(keepDisplayOn: true, ended: [.lidClosed]))
        #expect(policy.screen == .untilTurnedOff)
    }

    @Test func `turning lid mode off with the lid shut puts the Mac to sleep`() {
        var policy = Policy(batteryFloor: 30)
        policy.set(.lidClosed, to: .untilTurnedOff)
        #expect(!policy.update(readings(lid: .closed)).sleepNow)
        policy.set(.lidClosed, to: nil)
        #expect(policy.update(readings(lid: .closed)).sleepNow)
        #expect(!policy.isIdle, "keeps trying until the Mac sleeps")
        #expect(policy.update(readings(lid: .closed)).sleepNow)
        policy.forgetOwedSleep()
        #expect(!policy.update(readings(lid: .closed)).sleepNow, "a later wake-up is macOS's own business")
        #expect(policy.isIdle)
    }

    @Test func `opening the lid cancels the owed sleep`() {
        var policy = Policy(batteryFloor: 30)
        policy.set(.lidClosed, to: .untilTurnedOff)
        _ = policy.update(readings(lid: .closed))
        policy.set(.lidClosed, to: nil)
        _ = policy.update(readings(lid: .closed))
        #expect(!policy.update(readings(lid: .open)).sleepNow)
        #expect(!policy.update(readings(lid: .closed)).sleepNow)
    }

    @Test func `turning lid mode off with the lid open does not sleep`() {
        var policy = Policy(batteryFloor: 30)
        policy.set(.lidClosed, to: .untilTurnedOff)
        _ = policy.update(readings())
        policy.set(.lidClosed, to: nil)
        #expect(policy.update(readings()) == Plan())
    }

    @Test func `battery pause has a margin before it ends`() {
        var policy = Policy(batteryFloor: 30)
        policy.set(.lidClosed, to: .untilTurnedOff)
        #expect(policy.update(readings(battery: 31)).ignoreLid)
        let paused = policy.update(readings(battery: 30, lid: .closed))
        #expect(!paused.ignoreLid && paused.sleepNow)
        #expect(policy.pause == .battery)
        #expect(!policy.update(readings(battery: 39)).ignoreLid)
        #expect(policy.update(readings(battery: 40)).ignoreLid)
        #expect(policy.pause == nil)
    }

    @Test func `a charger ends the battery pause at any charge`() {
        var policy = Policy(batteryFloor: 30)
        policy.set(.lidClosed, to: .untilTurnedOff)
        _ = policy.update(readings(battery: 5))
        #expect(policy.pause == .battery)
        #expect(policy.update(readings(battery: 5, power: .charger)).ignoreLid)
    }

    @Test func `an unreadable battery changes nothing`() {
        var policy = Policy(batteryFloor: 30)
        policy.set(.lidClosed, to: .untilTurnedOff)
        #expect(policy.update(readings(battery: nil, power: .unknown)).ignoreLid)
        _ = policy.update(readings(battery: 20))
        #expect(!policy.update(readings(battery: nil, power: .unknown)).ignoreLid)
    }

    @Test func `one hot reading is not enough`() {
        var policy = Policy(batteryFloor: 30)
        policy.set(.lidClosed, to: .untilTurnedOff)
        #expect(policy.update(readings(after: 0, lid: .closed, hot: true)).ignoreLid)
        #expect(policy.update(readings(after: 50, lid: .closed, hot: false)).ignoreLid)
        #expect(policy.update(readings(after: 60, lid: .closed, hot: true)).ignoreLid)
        #expect(policy.update(readings(after: 110, lid: .closed, hot: true)).ignoreLid)
        let tooHot = policy.update(readings(after: 120, lid: .closed, hot: true))
        #expect(!tooHot.ignoreLid && tooHot.sleepNow)
    }

    @Test func `a heat pause lasts until the lid opens, even on a charger`() {
        var policy = Policy(batteryFloor: 30)
        policy.set(.lidClosed, to: .untilTurnedOff)
        _ = policy.update(readings(after: 0, power: .charger, lid: .closed, hot: true))
        _ = policy.update(readings(after: 60, power: .charger, lid: .closed, hot: true))
        #expect(!policy.update(readings(after: 600, power: .charger, lid: .closed)).ignoreLid)
        #expect(policy.update(readings(after: 610, power: .charger, lid: .open)).ignoreLid)
    }

    @Test func `heat with the lid open is left to the fans`() {
        var policy = Policy(batteryFloor: 30)
        policy.set(.lidClosed, to: .untilTurnedOff)
        for second in stride(from: 0.0, to: 300, by: 10) {
            #expect(policy.update(readings(after: second, hot: true)).ignoreLid)
        }
    }

    @Test func `agent mode ends with the work`() {
        var policy = Policy(batteryFloor: 30)
        policy.set(.lidClosed, to: .whileAgentsWork)
        #expect(policy.update(readings(lid: .closed, agents: true)).ignoreLid)
        let done = policy.update(readings(lid: .closed, agents: false))
        #expect(done == Plan(sleepNow: true, ended: [.lidClosed]))
    }
}
