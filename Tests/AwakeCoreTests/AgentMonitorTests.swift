import Foundation
@testable import AwakeCore
import Testing

struct AgentMonitorTests {
    private let start = Date(timeIntervalSinceReferenceDate: 0)
    private let claude = "/Users/me/.local/share/claude/versions/2.1.0"

    @Test func `counts the agent and everything it started`() {
        let usage = AgentMonitor.agentTreeUsage([
            ProcessUsage(id: 1, parent: 0, path: "/sbin/launchd", cpuSeconds: 100),
            ProcessUsage(id: 10, parent: 1, path: claude, cpuSeconds: 1),
            ProcessUsage(id: 11, parent: 10, path: "/bin/zsh", cpuSeconds: 2),
            ProcessUsage(id: 12, parent: 11, path: "/usr/bin/swift", cpuSeconds: 4),
            ProcessUsage(id: 20, parent: 1, path: "/opt/homebrew/bin/codex", cpuSeconds: 8),
            ProcessUsage(id: 30, parent: 1, path: "/Applications/Claude.app/Contents/MacOS/Claude", cpuSeconds: 16),
        ])
        #expect(usage == [10: 1, 11: 2, 12: 4, 20: 8])
    }

    @Test func `survives a parent loop`() {
        let usage = AgentMonitor.agentTreeUsage([
            ProcessUsage(id: 1, parent: 2, path: "/x/codex", cpuSeconds: 1),
            ProcessUsage(id: 2, parent: 1, path: "/x/codex", cpuSeconds: 1),
        ])
        #expect(usage.count == 2)
    }

    @Test func `stops after a full quiet period`() {
        var monitor = AgentMonitor(start: start)
        func sample(at second: TimeInterval, cpu: Double) {
            monitor.record([ProcessUsage(id: 1, parent: 0, path: claude, cpuSeconds: cpu)], at: start + second)
        }
        sample(at: 0, cpu: 50)
        sample(at: 60, cpu: 80)         // half a core: working
        sample(at: 120, cpu: 83)        // idle session
        #expect(monitor.isWorking(at: start + 60 + 599))
        #expect(!monitor.isWorking(at: start + 60 + 600))
    }

    @Test func `a finished child does not hide work`() {
        var monitor = AgentMonitor(start: start - 10_000)
        monitor.record([
            ProcessUsage(id: 1, parent: 0, path: claude, cpuSeconds: 10),
            ProcessUsage(id: 2, parent: 1, path: "/usr/bin/make", cpuSeconds: 500),
        ], at: start)
        monitor.record([ProcessUsage(id: 1, parent: 0, path: claude, cpuSeconds: 40)], at: start + 60)
        #expect(monitor.isWorking(at: start + 60))
    }

    @Test func `samples are spaced out`() {
        var monitor = AgentMonitor(start: start)
        #expect(monitor.needsSample(at: start))
        monitor.record([], at: start)
        #expect(!monitor.needsSample(at: start + 10))
        #expect(monitor.needsSample(at: start + 30))
    }

    @Test func `watching starts quiet and a busy session counts with zero CPU`() {
        var monitor = AgentMonitor()
        #expect(!monitor.isWorking(at: start))
        #expect(monitor.record([], at: start) == false)
        #expect(monitor.recordSessions([session(.busy)], at: start + 10) == true)
        #expect(monitor.record([], at: start + 30) == false)
        #expect(monitor.isWorking(at: start + 609))
        #expect(!monitor.isWorking(at: start + 610))
    }

    @Test func `manual start grants the quiet period`() {
        var monitor = AgentMonitor()
        monitor.giveQuietPeriod(from: start)
        #expect(monitor.isWorking(at: start + 599))
        #expect(!monitor.isWorking(at: start + 600))
    }

    @Test func `waiting only holds when enabled and expires an hour after the status changed`() {
        var monitor = AgentMonitor()
        #expect(monitor.recordSessions([session(.waiting, changedAt: start - 120)], at: start) == false)
        #expect(!monitor.isWorking(at: start))
        #expect(monitor.isWorking(at: start + 3_479, staysAwakeForAnswers: true))
        #expect(!monitor.isWorking(at: start + 3_480, staysAwakeForAnswers: true))
    }

    @Test("Missing and future timestamps use the original observation", arguments: [nil, 1_800.0] as [Double?])
    func waitingFallback(offset: Double?) {
        var monitor = AgentMonitor()
        let waiting = session(.waiting, changedAt: offset.map { start + $0 })
        monitor.recordSessions([waiting], at: start)
        monitor.recordSessions([waiting], at: start + 3_599)
        #expect(monitor.isWorking(at: start + 3_599, staysAwakeForAnswers: true))
        #expect(!monitor.isWorking(at: start + 3_600, staysAwakeForAnswers: true))
    }

    @Test("Answered and gone sessions stop holding", arguments: [true, false])
    func waitingEnds(answered: Bool) {
        var monitor = AgentMonitor()
        monitor.recordSessions([session(.waiting)], at: start)
        monitor.recordSessions(answered ? [session(.other)] : [], at: start + 10)
        #expect(!monitor.isWorking(at: start + 10, staysAwakeForAnswers: true))
    }

    @Test func `wake discards the CPU baseline and the next full sample can count`() {
        var monitor = AgentMonitor()
        func usage(_ seconds: Double) -> [ProcessUsage] {
            [.init(id: 1, parent: 0, path: claude, cpuSeconds: seconds)]
        }
        #expect(monitor.record(usage(10), at: start) == false)
        monitor.discardCPUSample()
        #expect(monitor.needsSample(at: start + 300))
        #expect(monitor.record(usage(500), at: start + 300) == false)
        #expect(!monitor.isWorking(at: start + 300))
        #expect(monitor.record(usage(505), at: start + 330) == false)
        #expect(monitor.record(usage(511), at: start + 360) == true)
    }

    private func session(_ status: AgentSession.Status, changedAt: Date? = nil) -> AgentSession {
        .init(pid: 42, status: status, changedAt: changedAt, processStart: start - 500)
    }
}
