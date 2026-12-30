import Foundation
@testable import AwakeCore
import Testing

struct PhoneNotificationsTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)
    private let quiet = AgentMonitor.CPUActivity(busy: false, codexBusy: false, otherBusy: false)
    private let claude = AgentMonitor.CPUActivity(busy: true, codexBusy: false, otherBusy: true)
    private let codex = AgentMonitor.CPUActivity(busy: true, codexBusy: true, otherBusy: false)

    @Test func `several sessions finish as one work period without CPU samples`() {
        var tracker = WorkTracker()
        let first = session(.busy)
        let second = session(.busy, pid: 2)
        #expect(tracker.update(now: start, sessions: [first, second]).isEmpty)
        #expect(tracker.update(now: start + 45, sessions: [second]).isEmpty)
        #expect(tracker.update(now: start + 90, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 149, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 150, sessions: []) == [.finished])
        #expect(tracker.update(now: start + 180, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 190, sessions: [first]).isEmpty)
        #expect(tracker.update(now: start + 250, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 310, sessions: []) == [.finished])
    }

    @Test func `short work is measured before the quiet interval`() {
        var tracker = WorkTracker()
        #expect(tracker.update(now: start, sessions: [session(.busy)]).isEmpty)
        #expect(tracker.update(now: start + 65, sessions: [session(.other, changed: 59)]).isEmpty)
        #expect(tracker.update(now: start + 125, sessions: []).isEmpty)
    }

    @Test func `a quick answer does not send a waiting message`() {
        var tracker = WorkTracker()
        #expect(tracker.update(now: start, sessions: [session(.busy)]).isEmpty)
        #expect(tracker.update(now: start + 10, sessions: [session(.waiting, changed: 1)]).isEmpty)
        #expect(tracker.update(now: start + 15, sessions: [session(.busy)]).isEmpty)
    }

    @Test func `sessions waiting at startup stay quiet until a new episode`() {
        var tracker = WorkTracker()
        let existing = session(.waiting, changed: -50)
        #expect(tracker.update(now: start, sessions: [existing]).isEmpty)
        #expect(tracker.update(now: start + 20, sessions: [existing]).isEmpty)
        let newWait = session(.waiting, changed: 21)
        #expect(tracker.update(now: start + 35, sessions: [newWait]).isEmpty)
        #expect(tracker.update(now: start + 36, sessions: [newWait]) == [.waiting])
        #expect(tracker.update(now: start + 45, sessions: [newWait]).isEmpty)
        let replacement = session(.waiting, changed: 21, processStarted: 20)
        #expect(tracker.update(now: start + 46, sessions: [replacement]) == [.waiting])
    }

    @Test func `waiting blocks finish and resuming continues the original period`() {
        var tracker = WorkTracker()
        let busy = session(.busy)
        let waiting = session(.waiting, changed: 35)
        #expect(tracker.update(now: start, sessions: [busy]).isEmpty)
        #expect(tracker.update(now: start + 35, sessions: [waiting]).isEmpty)
        #expect(tracker.update(now: start + 50, sessions: [waiting]) == [.waiting])
        #expect(tracker.update(now: start + 100, sessions: [waiting]).isEmpty)
        #expect(tracker.update(now: start + 105, sessions: [busy]).isEmpty)
        #expect(tracker.update(now: start + 115, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 175, sessions: []) == [.finished])
    }

    @Test("Finishing is allowed when the waiting session goes away or goes idle", arguments: [true, false])
    func waitingEnds(vanished: Bool) {
        var tracker = WorkTracker()
        #expect(tracker.update(now: start, sessions: [session(.busy)]).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [session(.busy)]).isEmpty)
        let waiting = session(.waiting, changed: 70)
        #expect(tracker.update(now: start + 85, sessions: [waiting]) == [.waiting])
        #expect(tracker.update(now: start + 150, sessions: [waiting]).isEmpty)
        #expect(tracker.update(now: start + 151, sessions: vanished ? [] : [session(.other)]) == [.finished])
    }

    @Test func `background CPU delays finish and resets the quiet sample count`() {
        var tracker = WorkTracker()
        #expect(tracker.update(now: start, sessions: [session(.busy)]).isEmpty)
        #expect(tracker.update(now: start + 30, sessions: [], cpu: claude).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [], cpu: quiet).isEmpty)
        #expect(tracker.update(now: start + 90, sessions: [], cpu: claude).isEmpty)
        #expect(tracker.update(now: start + 120, sessions: [], cpu: quiet).isEmpty)
        #expect(tracker.update(now: start + 140, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 150, sessions: [], cpu: quiet) == [.finished])
    }

    @Test func `Codex waits ten minutes after the last busy sample`() {
        var tracker = WorkTracker()
        for time in [0.0, 30, 60] {
            #expect(tracker.update(now: start + time, sessions: [], cpu: codex).isEmpty)
        }
        for time in stride(from: 90.0, through: 630, by: 30) {
            #expect(tracker.update(now: start + time, sessions: [], cpu: quiet).isEmpty)
        }
        #expect(tracker.update(now: start + 659, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 660, sessions: [], cpu: quiet) == [.finished])
    }

    @Test func `Codex that has quit needs no ten minutes`() {
        var tracker = WorkTracker()
        let gone = AgentMonitor.CPUActivity(busy: false, codexBusy: false, otherBusy: false, codexRunning: false)
        #expect(tracker.update(now: start, sessions: [], cpu: codex).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [], cpu: codex).isEmpty)
        #expect(tracker.update(now: start + 90, sessions: [], cpu: gone).isEmpty)
        #expect(tracker.update(now: start + 120, sessions: [], cpu: gone) == [.finished])
    }

    @Test func `the end of lid mode reports finished work once, before the Mac sleeps`() {
        var tracker = WorkTracker()
        #expect(tracker.agentsWentQuiet().isEmpty)
        #expect(tracker.update(now: start, sessions: [], cpu: codex).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [], cpu: codex).isEmpty)
        #expect(tracker.agentsWentQuiet() == [.finished])
        #expect(tracker.agentsWentQuiet().isEmpty)
    }

    @Test func `the end of lid mode is not a finish while an answer is missing`() {
        var tracker = WorkTracker()
        #expect(tracker.update(now: start, sessions: [session(.busy)]).isEmpty)
        #expect(tracker.update(now: start + 90, sessions: [session(.waiting, changed: 70)]) == [.waiting])
        #expect(tracker.agentsWentQuiet().isEmpty)
    }

    @Test func `an old open question does not hold back other work`() {
        var tracker = WorkTracker()
        let forgotten = session(.waiting, pid: 9, changed: -500)
        #expect(tracker.update(now: start, sessions: [forgotten, session(.busy)]).isEmpty)
        #expect(tracker.update(now: start + 90, sessions: [forgotten, session(.busy)]).isEmpty)
        #expect(tracker.update(now: start + 100, sessions: [forgotten]).isEmpty)
        #expect(tracker.update(now: start + 160, sessions: [forgotten]) == [.finished])
    }

    @Test func `finishing Codex still waits for the other agent tree`() {
        var tracker = WorkTracker()
        #expect(tracker.update(now: start, sessions: [], cpu: codex).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [], cpu: codex).isEmpty)
        for time in stride(from: 90.0, through: 660, by: 30) {
            #expect(tracker.update(now: start + time, sessions: [], cpu: claude).isEmpty)
        }
        #expect(tracker.update(now: start + 690, sessions: [], cpu: quiet).isEmpty)
        #expect(tracker.update(now: start + 720, sessions: [], cpu: quiet) == [.finished])
    }

    @Test func `sleep restarts session quiet time and the CPU quiet sample count`() {
        var tracker = WorkTracker()
        #expect(tracker.update(now: start, sessions: [session(.busy)], cpu: claude).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [session(.busy)], cpu: claude).isEmpty)
        #expect(tracker.update(now: start + 90, sessions: [], cpu: quiet).isEmpty)
        #expect(tracker.update(now: start + 211, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 271, sessions: [], cpu: quiet).isEmpty)
        #expect(tracker.update(now: start + 301, sessions: [], cpu: quiet) == [.finished])
    }

    @Test func `sleep also restarts the Codex quiet timer`() {
        var tracker = WorkTracker()
        #expect(tracker.update(now: start, sessions: [], cpu: codex).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [], cpu: codex).isEmpty)
        for time in stride(from: 210.0, through: 800, by: 30) {
            #expect(tracker.update(now: start + time, sessions: [], cpu: quiet).isEmpty)
        }
        #expect(tracker.update(now: start + 810, sessions: [], cpu: quiet) == [.finished])
    }

    @Test func `CPU reports Codex children and other agent trees separately`() {
        var monitor = AgentMonitor()
        func processes(codex: Double, other: Double) -> [ProcessUsage] {
            [
                .init(id: 1, parent: 0, path: "/bin/claude", cpuSeconds: other),
                .init(id: 2, parent: 1, path: "/bin/codex", cpuSeconds: 0),
                .init(id: 3, parent: 2, path: "/bin/claude", cpuSeconds: 0),
                .init(id: 4, parent: 3, path: "/bin/build", cpuSeconds: codex),
            ]
        }
        #expect(monitor.recordActivity(processes(codex: 0, other: 0), at: start) == nil)
        #expect(monitor.recordActivity(processes(codex: 6, other: 0), at: start + 30) == codex)
        #expect(monitor.recordActivity(processes(codex: 6, other: 6), at: start + 60) == claude)
        #expect(monitor.recordActivity(processes(codex: 9, other: 9), at: start + 90)
                == .init(busy: true, codexBusy: false, otherBusy: false))
    }

    @Test func `topics use only the exact channel alphabet and shape`() {
        let generated = PhoneTopic.generate()
        #expect(generated.utf8.count == 30)
        #expect(PhoneTopic.isValid(generated))
        let suffix = String(repeating: "a", count: 23)
        for character in "abcdefghijkmnpqrstuvwxyz23456789" {
            #expect(PhoneTopic.isValid("awake-" + suffix + String(character)))
        }
        for character in "lo01AX-ı🙂" {
            #expect(!PhoneTopic.isValid("awake-" + suffix + String(character)))
        }
        for invalid in ["Awake-" + suffix + "a", "awake-" + suffix, "awake-" + suffix + "aa", "awake-"] {
            #expect(!PhoneTopic.isValid(invalid))
        }
    }

    @Test func `JSON preserves Turkish text`() throws {
        let topic = PhoneTopic.generate()
        let message = "Kapak modu durdu, Mac çok ısındı."
        let data = try PhoneTopic.body(topic: topic, title: "Awake Anyway", message: message)
        let decoded = try JSONDecoder().decode([String: String].self, from: data)
        #expect(decoded == ["topic": topic, "title": "Awake Anyway", "message": message])
    }

    @Test func `the current lid state controls which modes send`() {
        #expect(!PhoneNotificationMode.off.allowsSending(lidClosed: false))
        #expect(!PhoneNotificationMode.off.allowsSending(lidClosed: true))
        #expect(!PhoneNotificationMode.lidClosed.allowsSending(lidClosed: false))
        #expect(PhoneNotificationMode.lidClosed.allowsSending(lidClosed: true))
        #expect(PhoneNotificationMode.always.allowsSending(lidClosed: false))
        #expect(PhoneNotificationMode.always.allowsSending(lidClosed: true))
    }

    private func session(_ status: AgentSession.Status, pid: Int32 = 1, changed: TimeInterval? = nil,
                         processStarted: TimeInterval = -100) -> AgentSession {
        .init(pid: pid, status: status, changedAt: changed.map { start + $0 }, processStart: start + processStarted)
    }
}
