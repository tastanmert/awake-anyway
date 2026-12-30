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

    var isAgent: Bool { Self.isAgent(path: path) }

    public static func isAgent(path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        // The native Claude Code install names its binary after the version: ~/.local/share/claude/versions/2.1.0
        return name == "claude" || name == "codex" || path.contains("/claude/versions/")
    }
}

/// Tracks session status and processor time across agent process trees.
public struct AgentMonitor: Sendable {
    /// Average share of one core, across the whole agent process tree, that counts as working. Open but idle sessions
    /// stay around 0.1.
    public static let busyShare = 0.2
    public static let minimumInterval: TimeInterval = 30
    public static let quietPeriod: TimeInterval = 10 * 60

    public struct CPUActivity: Equatable, Sendable {
        public let busy: Bool
        public let codexBusy: Bool
        public let otherBusy: Bool
        public let codexRunning: Bool

        public init(busy: Bool, codexBusy: Bool, otherBusy: Bool, codexRunning: Bool = true) {
            self.busy = busy
            self.codexBusy = codexBusy
            self.otherBusy = otherBusy
            self.codexRunning = codexRunning
        }
    }

    private var last: (date: Date, usage: [Int32: Double])?
    private var lastBusy: Date?
    private var waiting: [Int32: Waiting] = [:]

    private struct Waiting: Sendable {
        let processStart: Date?
        let changedAt: Date?
        let firstSeen: Date
        let since: Date
    }

    /// A manual start gives agents a full quiet period to begin work.
    public init(start: Date? = nil) {
        lastBusy = start
    }

    public mutating func giveQuietPeriod(from now: Date) {
        lastBusy = now
    }

    public func isWorking(at now: Date, staysAwakeForAnswers: Bool = false) -> Bool {
        if let lastBusy, now.timeIntervalSince(lastBusy) < Self.quietPeriod { return true }
        return staysAwakeForAnswers && waiting.values.contains { now.timeIntervalSince($0.since) < 3_600 }
    }

    @discardableResult
    public mutating func recordSessions(_ sessions: [AgentSession], at now: Date) -> Bool {
        let busy = sessions.contains { $0.status == .busy }
        if busy { lastBusy = now }
        var current: [Int32: Waiting] = [:]
        for session in sessions where session.status == .waiting {
            let previous = waiting[session.pid].flatMap { $0.processStart == session.processStart ? $0 : nil }
            if let previous, previous.changedAt == session.changedAt {
                current[session.pid] = previous
            } else {
                let firstSeen = previous?.firstSeen ?? now
                let since = session.changedAt.flatMap { $0 <= now ? $0 : nil } ?? firstSeen
                current[session.pid] = Waiting(processStart: session.processStart, changedAt: session.changedAt,
                                               firstSeen: firstSeen, since: since)
            }
        }
        waiting = current
        return busy
    }

    public mutating func discardCPUSample() {
        last = nil
    }

    public func needsSample(at now: Date) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last.date) >= Self.minimumInterval
    }

    @discardableResult
    public mutating func record(_ processes: [ProcessUsage], at now: Date) -> Bool {
        recordActivity(processes, at: now)?.busy ?? false
    }

    public mutating func recordActivity(_ processes: [ProcessUsage], at now: Date) -> CPUActivity? {
        let codex = Self.treeUsage(processes, roots: processes.filter {
            $0.path.split(separator: "/").last == "codex"
        })
        let usage = Self.agentTreeUsage(processes)
        defer { last = (now, usage) }
        guard let last else { return nil }
        let elapsed = now.timeIntervalSince(last.date)
        guard elapsed > 0 else { return nil }
        // Per process, so that a child that exits does not cancel out the work of the others.
        var codexUsed = 0.0
        var otherUsed = 0.0
        for (pid, seconds) in usage {
            let delta = max(0, seconds - (last.usage[pid] ?? 0))
            if codex[pid] != nil { codexUsed += delta } else { otherUsed += delta }
        }
        let busy = (codexUsed + otherUsed) / elapsed >= Self.busyShare
        if busy { lastBusy = now }
        return CPUActivity(busy: busy, codexBusy: codexUsed / elapsed >= Self.busyShare,
                           otherBusy: otherUsed / elapsed >= Self.busyShare, codexRunning: !codex.isEmpty)
    }

    static func agentTreeUsage(_ processes: [ProcessUsage]) -> [Int32: Double] {
        treeUsage(processes, roots: processes.filter(\.isAgent))
    }

    private static func treeUsage(_ processes: [ProcessUsage], roots: [ProcessUsage]) -> [Int32: Double] {
        let children = Dictionary(grouping: processes, by: \.parent)
        var queue = roots
        var usage: [Int32: Double] = [:]
        while let process = queue.popLast() {
            guard usage[process.id] == nil else { continue }
            usage[process.id] = process.cpuSeconds
            queue += children[process.id] ?? []
        }
        return usage
    }
}
