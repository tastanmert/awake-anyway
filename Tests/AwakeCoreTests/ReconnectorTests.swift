import Foundation
@testable import AwakeCore
import Testing

struct ReconnectorTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    private func readings(_ seconds: TimeInterval, active: Bool = true, online: Bool = false,
                          wifiOn: Bool = true, lid: Lid = .closed, idle: TimeInterval? = nil) -> Reconnector.Readings {
        Reconnector.Readings(now: start + seconds, lidModeIsActive: active, isOnline: online,
                             wifiIsOn: wifiOn, lid: lid, secondsSinceInput: idle)
    }

    @Test func `attempts five times and gives up once`() {
        var reconnector = Reconnector()
        let attempts = [20, 80, 140, 200, 260]
        for second in 0..<300 {
            let action = reconnector.update(readings(Double(second)))
            if attempts.contains(second) {
                #expect(action == .attempt)
                #expect(reconnector.attemptStarted() == (second == 20))
            } else {
                #expect(action == .none)
            }
        }
        #expect(reconnector.update(readings(300)) == .gaveUp)
        #expect(reconnector.update(readings(900)) == .none)
    }

    @Test func `recovery starts a fresh window for the next drop`() {
        var reconnector = Reconnector()
        #expect(reconnector.update(readings(0)) == .none)
        #expect(reconnector.update(readings(10, online: true)) == .none)
        #expect(reconnector.update(readings(100)) == .none)
        #expect(reconnector.update(readings(120)) == .attempt)
        let firstAttempt = reconnector.attemptStarted()
        #expect(firstAttempt)
        #expect(reconnector.update(readings(130, online: true)) == .recovered)
        #expect(reconnector.update(readings(131, online: true)) == .none)
        #expect(reconnector.update(readings(400)) == .none)
        #expect(reconnector.update(readings(420)) == .attempt)
        let firstAfterRecovery = reconnector.attemptStarted()
        #expect(firstAfterRecovery)
        #expect(reconnector.update(readings(700)) == .gaveUp)
        #expect(reconnector.update(readings(710, online: true)) == .recovered)
    }

    @Test func `inactive lid mode resets the outage`() {
        var reconnector = Reconnector()
        #expect(reconnector.update(readings(0)) == .none)
        #expect(reconnector.update(readings(20)) == .attempt)
        let firstAttempt = reconnector.attemptStarted()
        #expect(firstAttempt)
        #expect(reconnector.update(readings(30, active: false)) == .none)
        #expect(reconnector.update(readings(300, active: false, online: true)) == .none)
        #expect(reconnector.update(readings(301)) == .none)
        #expect(reconnector.update(readings(321)) == .attempt)
        let firstAfterReset = reconnector.attemptStarted()
        #expect(firstAfterReset)
    }

    @Test func `Wi-Fi switched off skips the slot`() {
        var reconnector = Reconnector()
        #expect(reconnector.update(readings(0)) == .none)
        #expect(reconnector.update(readings(20, wifiOn: false)) == .none)
        #expect(reconnector.update(readings(21)) == .none)
        #expect(reconnector.update(readings(80)) == .attempt)
        let firstAttempt = reconnector.attemptStarted()
        #expect(firstAttempt)
    }

    @Test func `recent input with the lid open skips the slot`() {
        var reconnector = Reconnector()
        #expect(reconnector.update(readings(0)) == .none)
        #expect(reconnector.update(readings(20, lid: .open, idle: 59)) == .none)
        #expect(reconnector.update(readings(21, lid: .open, idle: 60)) == .none)
        #expect(reconnector.update(readings(80, lid: .open, idle: 60)) == .attempt)
        #expect(reconnector.update(readings(140, lid: .closed, idle: 0)) == .attempt)
    }

    @Test func `a late tick consumes missed slots without a burst`() {
        var reconnector = Reconnector()
        #expect(reconnector.update(readings(0)) == .none)
        #expect(reconnector.update(readings(241)) == .attempt)
        #expect(reconnector.update(readings(241)) == .none)
        #expect(reconnector.update(readings(242)) == .none)
        #expect(reconnector.update(readings(260)) == .none)
        #expect(reconnector.update(readings(310)) == .gaveUp)
    }
}
