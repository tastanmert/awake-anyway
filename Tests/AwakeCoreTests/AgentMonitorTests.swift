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
}
