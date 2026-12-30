import Foundation
@testable import AwakeCore
import Testing

struct PhoneNotificationsTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)
    private let quiet = AgentMonitor.CPUActivity(trees: [])

    @Test func `two sessions finishing at different times send two messages`() {
        var tracker = WorkTracker()
        let first = session(.busy, pid: 1, name: "Auth", project: "AppA")
        let second = session(.busy, pid: 2, name: "UI", project: "AppB")
        #expect(tracker.update(now: start, sessions: [first, second]).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [first, second]).isEmpty)
        #expect(tracker.update(now: start + 70, sessions: [second]).isEmpty)
        #expect(tracker.update(now: start + 129, sessions: [second]).isEmpty)
        #expect(tracker.update(now: start + 130, sessions: [second]) == [.finished(source(for: first))])
        #expect(tracker.update(now: start + 140, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 199, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 200, sessions: []) == [.finished(source(for: second))])
    }

    @Test func `two sessions finishing at once send two messages`() {
        var tracker = WorkTracker()
        let first = session(.busy, pid: 1, name: "One", project: "P1")
        let second = session(.busy, pid: 2, name: "Two", project: "P2")
        #expect(tracker.update(now: start, sessions: [first, second]).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [first, second]).isEmpty)
        #expect(tracker.update(now: start + 70, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 130, sessions: []) == [
            .finished(source(for: first)),
            .finished(source(for: second)),
        ])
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
        #expect(tracker.update(now: start + 36, sessions: [newWait]) == [.waiting(source(for: newWait))])
        #expect(tracker.update(now: start + 45, sessions: [newWait]).isEmpty)
        let replacement = session(.waiting, changed: 21, processStarted: 20)
        #expect(tracker.update(now: start + 46, sessions: [replacement]) == [.waiting(source(for: replacement))])
    }

    @Test func `waiting blocks finish and resuming continues the original period`() {
        var tracker = WorkTracker()
        let busy = session(.busy)
        let waiting = session(.waiting, changed: 35)
        #expect(tracker.update(now: start, sessions: [busy]).isEmpty)
        #expect(tracker.update(now: start + 35, sessions: [waiting]).isEmpty)
        #expect(tracker.update(now: start + 50, sessions: [waiting]) == [.waiting(source(for: waiting))])
        #expect(tracker.update(now: start + 100, sessions: [waiting]).isEmpty)
        #expect(tracker.update(now: start + 105, sessions: [busy]).isEmpty)
        #expect(tracker.update(now: start + 115, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 175, sessions: []) == [.finished(source(for: busy))])
    }

    @Test("Finishing is allowed when the waiting session goes away or goes idle", arguments: [true, false])
    func waitingEnds(vanished: Bool) {
        var tracker = WorkTracker()
        let busy = session(.busy)
        #expect(tracker.update(now: start, sessions: [busy]).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [busy]).isEmpty)
        let waiting = session(.waiting, changed: 70)
        #expect(tracker.update(now: start + 85, sessions: [waiting]) == [.waiting(source(for: waiting))])
        #expect(tracker.update(now: start + 150, sessions: [waiting]).isEmpty)
        #expect(tracker.update(now: start + 151, sessions: vanished ? [] : [session(.other)])
                == [.finished(source(for: busy))])
    }

    @Test func `one waiting session does not block another session from finishing`() {
        var tracker = WorkTracker()
        let waiting = session(.waiting, pid: 2, changed: 10, name: "Q", project: "Other")
        let working = session(.busy, pid: 1, name: "Build", project: "Main")
        #expect(tracker.update(now: start, sessions: [working, session(.busy, pid: 2, name: "Q", project: "Other")]).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [working, waiting]) == [.waiting(source(for: waiting))])
        #expect(tracker.update(now: start + 70, sessions: [session(.other, pid: 1, name: "Build", project: "Main"), waiting]).isEmpty)
        #expect(tracker.update(now: start + 130, sessions: [session(.other, pid: 1, name: "Build", project: "Main"), waiting])
                == [.finished(source(for: working))])
    }

    @Test func `CPU alone does not start work for a listed session but delays its end`() {
        var tracker = WorkTracker()
        let idle = session(.other, pid: 1)
        let busy = session(.busy, pid: 1)
        let treeBusy = AgentMonitor.CPUActivity(trees: [.init(pid: 1, kind: .claude, busy: true)])
        let treeQuiet = AgentMonitor.CPUActivity(trees: [.init(pid: 1, kind: .claude, busy: false)])

        // CPU alone while session is idle does not start work.
        #expect(tracker.update(now: start, sessions: [idle], cpu: treeBusy).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [idle], cpu: treeBusy).isEmpty)
        #expect(tracker.update(now: start + 90, sessions: [idle], cpu: treeQuiet).isEmpty)
        #expect(tracker.update(now: start + 120, sessions: [idle], cpu: treeQuiet).isEmpty)

        // Once session is busy, CPU delays finish and resets quiet samples.
        #expect(tracker.update(now: start + 200, sessions: [busy]).isEmpty)
        #expect(tracker.update(now: start + 230, sessions: [idle], cpu: treeBusy).isEmpty)
        #expect(tracker.update(now: start + 260, sessions: [idle], cpu: treeQuiet).isEmpty)
        #expect(tracker.update(now: start + 290, sessions: [idle], cpu: treeBusy).isEmpty)
        #expect(tracker.update(now: start + 320, sessions: [idle], cpu: treeQuiet).isEmpty)
        #expect(tracker.update(now: start + 340, sessions: [idle]).isEmpty)
        #expect(tracker.update(now: start + 350, sessions: [idle], cpu: treeQuiet) == [.finished(source(for: busy))])
    }

    @Test func `idle Claude with a background Codex child waits ten minutes`() {
        var tracker = WorkTracker()
        let busy = session(.busy, pid: 1, name: "Refactor", project: "Repo")
        let idle = session(.other, pid: 1, name: "Refactor", project: "Repo")
        let withChildBusy = AgentMonitor.CPUActivity(trees: [
            .init(pid: 1, kind: .claude, busy: true, hasOtherAgent: true),
        ])
        let withChildQuiet = AgentMonitor.CPUActivity(trees: [
            .init(pid: 1, kind: .claude, busy: false, hasOtherAgent: true),
        ])

        #expect(tracker.update(now: start, sessions: [busy]).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [busy], cpu: withChildBusy).isEmpty)
        for time in stride(from: 90.0, through: 630, by: 30) {
            #expect(tracker.update(now: start + time, sessions: [idle], cpu: withChildQuiet).isEmpty)
        }
        #expect(tracker.update(now: start + 659, sessions: [idle]).isEmpty)
        #expect(tracker.update(now: start + 660, sessions: [idle], cpu: withChildQuiet)
                == [.finished(source(for: busy))])
    }

    @Test func `idle Claude finishes normally once its background Codex child exits`() {
        var tracker = WorkTracker()
        let busy = session(.busy, pid: 1, name: "Refactor", project: "Repo")
        let idle = session(.other, pid: 1, name: "Refactor", project: "Repo")
        let withChildQuiet = AgentMonitor.CPUActivity(trees: [
            .init(pid: 1, kind: .claude, busy: false, hasOtherAgent: true),
        ])
        let childGone = AgentMonitor.CPUActivity(trees: [
            .init(pid: 1, kind: .claude, busy: false, hasOtherAgent: false),
        ])

        #expect(tracker.update(now: start, sessions: [busy]).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [busy]).isEmpty)
        #expect(tracker.update(now: start + 90, sessions: [idle], cpu: withChildQuiet).isEmpty)
        #expect(tracker.update(now: start + 150, sessions: [idle], cpu: withChildQuiet).isEmpty)
        #expect(tracker.update(now: start + 180, sessions: [idle], cpu: childGone)
                == [.finished(source(for: busy))])
    }

    @Test func `standalone Codex waits ten minutes while open and two samples when gone`() {
        let codexBusy = AgentMonitor.CPUActivity(trees: [.init(pid: 10, kind: .codex, busy: true)])
        let codexQuiet = AgentMonitor.CPUActivity(trees: [.init(pid: 10, kind: .codex, busy: false)])

        var openTracker = WorkTracker()
        for time in [0.0, 30, 60] {
            #expect(openTracker.update(now: start + time, sessions: [], cpu: codexBusy).isEmpty)
        }
        for time in stride(from: 90.0, through: 630, by: 30) {
            #expect(openTracker.update(now: start + time, sessions: [], cpu: codexQuiet).isEmpty)
        }
        #expect(openTracker.update(now: start + 659, sessions: []).isEmpty)
        #expect(openTracker.update(now: start + 660, sessions: [], cpu: codexQuiet)
                == [.finished(.init(id: .codex))])

        var goneTracker = WorkTracker()
        #expect(goneTracker.update(now: start, sessions: [], cpu: codexBusy).isEmpty)
        #expect(goneTracker.update(now: start + 60, sessions: [], cpu: codexBusy).isEmpty)
        #expect(goneTracker.update(now: start + 90, sessions: [], cpu: quiet).isEmpty)
        #expect(goneTracker.update(now: start + 120, sessions: [], cpu: quiet)
                == [.finished(.init(id: .codex))])
    }

    @Test func `unlisted Claude waits ten minutes while open and two samples when gone`() {
        let claudeBusy = AgentMonitor.CPUActivity(trees: [.init(pid: 20, kind: .claude, busy: true)])
        let claudeQuiet = AgentMonitor.CPUActivity(trees: [.init(pid: 20, kind: .claude, busy: false)])

        var openTracker = WorkTracker()
        #expect(openTracker.update(now: start, sessions: [], cpu: claudeBusy).isEmpty)
        #expect(openTracker.update(now: start + 60, sessions: [], cpu: claudeBusy).isEmpty)
        for time in stride(from: 90.0, through: 630, by: 30) {
            #expect(openTracker.update(now: start + time, sessions: [], cpu: claudeQuiet).isEmpty)
        }
        #expect(openTracker.update(now: start + 660, sessions: [], cpu: claudeQuiet)
                == [.finished(.init(id: .claude))])

        var goneTracker = WorkTracker()
        #expect(goneTracker.update(now: start, sessions: [], cpu: claudeBusy).isEmpty)
        #expect(goneTracker.update(now: start + 60, sessions: [], cpu: claudeBusy).isEmpty)
        #expect(goneTracker.update(now: start + 90, sessions: [], cpu: quiet).isEmpty)
        #expect(goneTracker.update(now: start + 120, sessions: [], cpu: quiet)
                == [.finished(.init(id: .claude))])
    }

    @Test func `a vanished session finishes with its last known name and project`() {
        var tracker = WorkTracker()
        let first = session(.busy, pid: 1, name: "Draft", project: "Bakery")
        let renamed = session(.busy, pid: 1, name: "Final", project: "Bakery")
        #expect(tracker.update(now: start, sessions: [first]).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [renamed]).isEmpty)
        #expect(tracker.update(now: start + 70, sessions: []).isEmpty)
        #expect(tracker.update(now: start + 130, sessions: []) == [.finished(source(for: renamed))])
    }

    @Test func `the end of lid mode reports finished work for non-waiting sources once`() {
        var tracker = WorkTracker()
        let doneSession = session(.busy, pid: 1, name: "Build", project: "App")
        let waitingSession = session(.busy, pid: 2, name: "Ask", project: "Other")
        let codexBusy = AgentMonitor.CPUActivity(trees: [.init(pid: 10, kind: .codex, busy: true)])

        #expect(tracker.agentsWentQuiet().isEmpty)
        #expect(tracker.update(now: start, sessions: [doneSession, waitingSession], cpu: codexBusy).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [doneSession, waitingSession], cpu: codexBusy).isEmpty)
        #expect(tracker.update(now: start + 90, sessions: [
            doneSession,
            session(.waiting, pid: 2, changed: 70, name: "Ask", project: "Other"),
        ]) == [.waiting(.init(id: .session(pid: 2, processStart: start - 100), name: "Ask", project: "Other"))])

        #expect(tracker.agentsWentQuiet() == [
            .finished(source(for: doneSession)),
            .finished(.init(id: .codex)),
        ])
        #expect(tracker.agentsWentQuiet().isEmpty)
    }

    @Test func `sleep restarts session quiet time and CPU quiet sample count`() {
        var tracker = WorkTracker()
        let busy = session(.busy, pid: 1)
        let idle = session(.other, pid: 1)
        let treeBusy = AgentMonitor.CPUActivity(trees: [.init(pid: 1, kind: .claude, busy: true)])
        let treeQuiet = AgentMonitor.CPUActivity(trees: [.init(pid: 1, kind: .claude, busy: false)])

        #expect(tracker.update(now: start, sessions: [busy], cpu: treeBusy).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [busy], cpu: treeBusy).isEmpty)
        #expect(tracker.update(now: start + 90, sessions: [idle], cpu: treeQuiet).isEmpty)
        #expect(tracker.update(now: start + 211, sessions: [idle]).isEmpty)
        #expect(tracker.update(now: start + 271, sessions: [idle], cpu: treeQuiet).isEmpty)
        #expect(tracker.update(now: start + 301, sessions: [idle], cpu: treeQuiet) == [.finished(source(for: busy))])
    }

    @Test func `sleep also restarts the Codex quiet timer`() {
        var tracker = WorkTracker()
        let codexBusy = AgentMonitor.CPUActivity(trees: [.init(pid: 10, kind: .codex, busy: true)])
        let codexQuiet = AgentMonitor.CPUActivity(trees: [.init(pid: 10, kind: .codex, busy: false)])

        #expect(tracker.update(now: start, sessions: [], cpu: codexBusy).isEmpty)
        #expect(tracker.update(now: start + 60, sessions: [], cpu: codexBusy).isEmpty)
        for time in stride(from: 210.0, through: 800, by: 30) {
            #expect(tracker.update(now: start + time, sessions: [], cpu: codexQuiet).isEmpty)
        }
        #expect(tracker.update(now: start + 810, sessions: [], cpu: codexQuiet) == [.finished(.init(id: .codex))])
    }

    @Test func `CPU activity tracks root trees, child agents and listed sessions separately`() {
        var monitor = AgentMonitor()
        func processes(claudeCPU: Double, codexChildCPU: Double, nestedSessionCPU: Double,
                       standaloneCodexCPU: Double) -> [ProcessUsage] {
            [
                .init(id: 1, parent: 0, path: "/bin/claude", cpuSeconds: claudeCPU),
                .init(id: 2, parent: 1, path: "/bin/codex", cpuSeconds: codexChildCPU),
                .init(id: 3, parent: 2, path: "/bin/claude", cpuSeconds: nestedSessionCPU),
                .init(id: 10, parent: 0, path: "/bin/codex", cpuSeconds: standaloneCodexCPU),
            ]
        }
        let listed: Set<Int32> = [1, 3]
        #expect(monitor.recordActivity(
            processes(claudeCPU: 0, codexChildCPU: 0, nestedSessionCPU: 0, standaloneCodexCPU: 0),
            sessionPIDs: listed, at: start) == nil)

        // Child codex (pid 2) is counted in session 1's tree and sets hasOtherAgent;
        // nested listed session (pid 3) is its own root and not counted in session 1's tree.
        let sample = monitor.recordActivity(
            processes(claudeCPU: 0, codexChildCPU: 6, nestedSessionCPU: 1, standaloneCodexCPU: 9),
            sessionPIDs: listed, at: start + 30)
        #expect(sample == .init(busy: true, trees: [
            .init(pid: 1, kind: .claude, busy: true, hasOtherAgent: true),
            .init(pid: 3, kind: .claude, busy: false, hasOtherAgent: false),
            .init(pid: 10, kind: .codex, busy: true, hasOtherAgent: false),
        ]))
    }

    @Test func `message key ignores name and project changes`() {
        let id = PhoneMessage.Source.ID.session(pid: 1, processStart: start)
        let a = PhoneMessage.finished(.init(id: id, name: "Old", project: "App"))
        let b = PhoneMessage.finished(.init(id: id, name: "New", project: "Other"))
        let waiting = PhoneMessage.waiting(.init(id: id, name: "Old", project: "App"))
        let other = PhoneMessage.finished(.init(id: .session(pid: 2, processStart: start), name: "Old", project: "App"))

        #expect(a.key == b.key)
        #expect(a.key != waiting.key)
        #expect(a.key != other.key)
    }

    @Test func `notification layout chooses title and body for every case`() {
        let full = PhoneMessage.Source(id: .session(pid: 1, processStart: start), name: "Fix login", project: "Bakery")
        let projectOnly = PhoneMessage.Source(id: .session(pid: 1, processStart: start), name: nil, project: "Bakery")
        let nameOnly = PhoneMessage.Source(id: .session(pid: 1, processStart: start), name: "Fix login", project: nil)
        let bareSession = PhoneMessage.Source(id: .session(pid: 1, processStart: start), name: nil, project: nil)
        let claude = PhoneMessage.Source(id: .claude)
        let codex = PhoneMessage.Source(id: .codex)

        // Names OFF never exposes project or session name.
        #expect(PhoneNotificationLayout(message: .finished(full), showsSessionNames: false)
                == .init(title: .app, body: .claudeFinished))
        #expect(PhoneNotificationLayout(message: .finished(claude), showsSessionNames: false)
                == .init(title: .app, body: .claudeFinished))
        #expect(PhoneNotificationLayout(message: .finished(codex), showsSessionNames: false)
                == .init(title: .app, body: .codexFinished))
        #expect(PhoneNotificationLayout(message: .waiting(full), showsSessionNames: false)
                == .init(title: .app, body: .waiting))

        // Names ON: finished
        #expect(PhoneNotificationLayout(message: .finished(full), showsSessionNames: true)
                == .init(title: .finished(label: "Bakery"), body: .sessionName("Fix login")))
        #expect(PhoneNotificationLayout(message: .finished(projectOnly), showsSessionNames: true)
                == .init(title: .finished(label: "Bakery"), body: .claudeFinished))
        #expect(PhoneNotificationLayout(message: .finished(nameOnly), showsSessionNames: true)
                == .init(title: .finished(label: "Fix login"), body: .claudeFinished))
        #expect(PhoneNotificationLayout(message: .finished(bareSession), showsSessionNames: true)
                == .init(title: .app, body: .claudeFinished))
        #expect(PhoneNotificationLayout(message: .finished(claude), showsSessionNames: true)
                == .init(title: .app, body: .claudeFinished))
        #expect(PhoneNotificationLayout(message: .finished(codex), showsSessionNames: true)
                == .init(title: .app, body: .codexFinished))

        // Names ON: waiting
        #expect(PhoneNotificationLayout(message: .waiting(full), showsSessionNames: true)
                == .init(title: .waiting(label: "Bakery"), body: .sessionName("Fix login")))
        #expect(PhoneNotificationLayout(message: .waiting(projectOnly), showsSessionNames: true)
                == .init(title: .waiting(label: "Bakery"), body: .waiting))
        #expect(PhoneNotificationLayout(message: .waiting(nameOnly), showsSessionNames: true)
                == .init(title: .waiting(label: "Fix login"), body: .waiting))
        #expect(PhoneNotificationLayout(message: .waiting(bareSession), showsSessionNames: true)
                == .init(title: .app, body: .waiting))

        // Pause and test never change.
        for showNames in [false, true] {
            #expect(PhoneNotificationLayout(message: .pausedBattery, showsSessionNames: showNames)
                    == .init(title: .app, body: .pausedBattery))
            #expect(PhoneNotificationLayout(message: .pausedHeat, showsSessionNames: showNames)
                    == .init(title: .app, body: .pausedHeat))
            #expect(PhoneNotificationLayout(message: .test, showsSessionNames: showNames)
                    == .init(title: .app, body: .test))
        }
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
                         processStarted: TimeInterval = -100, name: String? = nil, project: String? = nil) -> AgentSession {
        .init(pid: pid, status: status, changedAt: changed.map { start + $0 },
              processStart: start + processStarted, name: name, project: project)
    }

    private func source(for session: AgentSession) -> PhoneMessage.Source {
        .init(id: .session(pid: session.pid, processStart: session.processStart),
              name: session.name, project: session.project)
    }
}
