import Foundation

public struct ProcessUsage: Equatable, Sendable {
    public var id: Int32
    public var parent: Int32
    public var path: String
    public var cpuSeconds: Double

    public init(id: Int32, parent: Int32, path: String, cpuSeconds: Double) {
        self.id = id
        self.parent = parent
        self.path = path
        self.cpuSeconds = cpuSeconds
    }

    var isAgent: Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        // The native Claude Code install names its binary after the version: ~/.local/share/claude/versions/2.1.0
        return name == "claude" || name == "codex" || path.contains("/claude/versions/")
    }
}

/// Tells whether Claude Code or Codex is working, from the processor time that they and their child processes use.
///
/// An agent that waits for a model reply uses almost no processor time, so one quiet sample means nothing. The agents
/// count as working until a full `quietPeriod` has passed without a busy sample.
public struct AgentMonitor: Sendable {
    /// Average share of one core, across the whole agent process tree, that counts as working. Open but idle sessions
    /// stay around 0.1.
    public static let busyShare = 0.2
    public static let minimumInterval: TimeInterval = 30
    public static let quietPeriod: TimeInterval = 10 * 60

    private var last: (date: Date, usage: [Int32: Double])?
    private var lastBusy: Date

    /// Starts with the benefit of the doubt: a full quiet period from `start`.
    public init(start: Date) {
        lastBusy = start
    }

    public func isWorking(at now: Date) -> Bool {
        now.timeIntervalSince(lastBusy) < Self.quietPeriod
    }

    public func needsSample(at now: Date) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last.date) >= Self.minimumInterval
    }

    public mutating func record(_ processes: [ProcessUsage], at now: Date) {
        let usage = Self.agentTreeUsage(processes)
        defer { last = (now, usage) }
        guard let last else { return }
        let elapsed = now.timeIntervalSince(last.date)
        guard elapsed > 0 else { return }
        // Per process, so that a child that exits does not cancel out the work of the others.
        let used = usage.reduce(0) { $0 + max(0, $1.value - (last.usage[$1.key] ?? 0)) }
        if used / elapsed >= Self.busyShare { lastBusy = now }
    }

    static func agentTreeUsage(_ processes: [ProcessUsage]) -> [Int32: Double] {
        let children = Dictionary(grouping: processes, by: \.parent)
        var queue = processes.filter(\.isAgent)
        var usage: [Int32: Double] = [:]
        while let process = queue.popLast() {
            guard usage[process.id] == nil else { continue }
            usage[process.id] = process.cpuSeconds
            queue += children[process.id] ?? []
        }
        return usage
    }
}
