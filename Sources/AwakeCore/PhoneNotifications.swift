import Foundation

public enum PhoneNotificationMode: String, Sendable {
    case off, lidClosed, always

    public func allowsSending(lidClosed: Bool) -> Bool {
        self == .always || (self == .lidClosed && lidClosed)
    }
}

public enum PhoneMessage: Equatable, Sendable {
    public struct Source: Equatable, Sendable {
        public enum ID: Hashable, Sendable {
            case session(pid: Int32, processStart: Date?)
            case claude
            case codex
        }

        public let id: ID
        public let name: String?
        public let project: String?

        public init(id: ID, name: String? = nil, project: String? = nil) {
            self.id = id
            self.name = name
            self.project = project
        }
    }

    public enum Key: Hashable, Sendable {
        case finished(Source.ID)
        case waiting(Source.ID)
        case pausedBattery
        case pausedHeat
        case test
    }

    case finished(Source)
    case waiting(Source)
    case pausedBattery
    case pausedHeat
    case test

    public var key: Key {
        switch self {
        case .finished(let source): .finished(source.id)
        case .waiting(let source): .waiting(source.id)
        case .pausedBattery: .pausedBattery
        case .pausedHeat: .pausedHeat
        case .test: .test
        }
    }
}

public struct PhoneNotificationLayout: Equatable, Sendable {
    public enum Title: Equatable, Sendable {
        case app
        case finished(label: String)
        case waiting(label: String)
    }

    public enum Body: Equatable, Sendable {
        case claudeFinished
        case codexFinished
        case waiting
        case pausedBattery
        case pausedHeat
        case test
        case sessionName(String)
    }

    public let title: Title
    public let body: Body

    public init(title: Title, body: Body) {
        self.title = title
        self.body = body
    }

    public init(message: PhoneMessage, showsSessionNames: Bool) {
        switch message {
        case .finished(let source):
            let fallback: Body = source.id == .codex ? .codexFinished : .claudeFinished
            if showsSessionNames, let label = source.project ?? source.name {
                title = .finished(label: label)
                body = source.project != nil ? (source.name.map(Body.sessionName) ?? fallback) : fallback
            } else {
                title = .app
                body = fallback
            }
        case .waiting(let source):
            if showsSessionNames, let label = source.project ?? source.name {
                title = .waiting(label: label)
                body = source.project != nil ? (source.name.map(Body.sessionName) ?? .waiting) : .waiting
            } else {
                title = .app
                body = .waiting
            }
        case .pausedBattery:
            title = .app
            body = .pausedBattery
        case .pausedHeat:
            title = .app
            body = .pausedHeat
        case .test:
            title = .app
            body = .test
        }
    }
}

public enum PhoneTopic {
    private static let prefix = "awake-"
    private static let alphabet = Array("abcdefghijkmnpqrstuvwxyz23456789".utf8)

    public static func generate() -> String {
        var random = SystemRandomNumberGenerator()
        let suffix = (0..<24).map { _ in alphabet.randomElement(using: &random)! }
        return prefix + String(decoding: suffix, as: UTF8.self)
    }

    public static func isValid(_ topic: String) -> Bool {
        let suffix = topic.utf8.dropFirst(prefix.utf8.count)
        return topic.hasPrefix(prefix) && suffix.count == 24 && suffix.allSatisfy(alphabet.contains)
    }

    public static func body(topic: String, title: String, message: String) throws -> Data {
        try JSONEncoder().encode(["topic": topic, "title": title, "message": message])
    }
}

public struct WorkTracker: Sendable {
    private struct SessionID: Hashable, Sendable {
        let pid: Int32
        let processStart: Date?

        init(_ session: AgentSession) {
            pid = session.pid
            processStart = session.processStart
        }

        var sourceID: PhoneMessage.Source.ID {
            .session(pid: pid, processStart: processStart)
        }
    }

    private struct Wait: Sendable {
        let changedAt: Date?
        let since: Date
        var reported: Bool
    }

    private struct SessionWork: Sendable {
        let started: Date
        var lastActive: Date
        var quietSince: Date?
        var quietSamples: Int?
        var otherAgentQuietSince: Date
        var hasOtherAgent: Bool
    }

    private struct SessionState: Sendable {
        var name: String?
        var project: String?
        var isPresent = true
        var wasBusy = false
        var hadBeenBusy = false
        var wait: Wait?
        var work: SessionWork?

        func source(for id: SessionID) -> PhoneMessage.Source {
            PhoneMessage.Source(id: id.sourceID, name: name, project: project)
        }
    }

    private struct SharedWork: Sendable {
        let started: Date
        var lastActive: Date
        var lastBusy: Date
        var quietSamples: Int
        var running: Bool
    }

    private var firstUpdate: Date?
    private var lastUpdate: Date?
    private var sessions: [SessionID: SessionState] = [:]
    private var claudeWork: SharedWork?
    private var codexWork: SharedWork?

    public init() {}

    public mutating func update(now: Date, sessions currentSessions: [AgentSession],
                                cpu: AgentMonitor.CPUActivity? = nil) -> [PhoneMessage] {
        let gap = lastUpdate.map { now.timeIntervalSince($0) > 120 } ?? false
        let previousUpdate = lastUpdate
        lastUpdate = now

        var messages: [PhoneMessage] = []
        let presentIDs = Set(currentSessions.map(SessionID.init))
        let presentPIDs = Set(currentSessions.map(\.pid))
        let byID = Dictionary(currentSessions.map { (SessionID($0), $0) }, uniquingKeysWith: { first, _ in first })
        let treesByPID = cpu.map { Dictionary($0.trees.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first }) }

        // 1. Update waiting state per session in input order.
        for session in currentSessions {
            let id = SessionID(session)
            var state = sessions[id] ?? SessionState(name: session.name, project: session.project)
            state.name = session.name
            state.project = session.project
            state.isPresent = true
            if session.status == .busy { state.hadBeenBusy = true }
            if session.status == .waiting {
                var wait: Wait
                if let previous = state.wait, previous.changedAt == session.changedAt {
                    wait = previous
                } else {
                    let changedAt = session.changedAt.flatMap { $0 <= now ? $0 : nil }
                    let beganAfterStart = firstUpdate.map { start in changedAt.map { $0 > start } ?? true } ?? false
                    wait = Wait(changedAt: session.changedAt, since: changedAt ?? now,
                                reported: !state.hadBeenBusy && !beganAfterStart)
                }
                if !wait.reported, now.timeIntervalSince(wait.since) >= 15 {
                    messages.append(.waiting(state.source(for: id)))
                    wait.reported = true
                }
                state.wait = wait
            } else {
                state.wait = nil
            }
            sessions[id] = state
        }
        if firstUpdate == nil { firstUpdate = now }

        // 2. Update work per session (present and vanished with open work).
        for id in sortedSessionIDs() {
            guard var state = sessions[id] else { continue }
            let current = byID[id]
            state.isPresent = current != nil
            if current == nil { state.wait = nil }

            let sessionBusy = current?.status == .busy
            let tree = presentIDs.contains(id) ? treesByPID?[id.pid] : nil
            let treeBusy = tree?.busy == true

            if state.work == nil, sessionBusy {
                state.work = SessionWork(
                    started: now, lastActive: now, quietSince: nil, quietSamples: nil,
                    otherAgentQuietSince: now, hasOtherAgent: tree?.hasOtherAgent ?? false)
            }

            if var work = state.work {
                if cpu != nil {
                    work.hasOtherAgent = tree?.hasOtherAgent ?? false
                }
                if sessionBusy || treeBusy {
                    work.lastActive = now
                    work.otherAgentQuietSince = now
                }
                if sessionBusy {
                    work.quietSince = nil
                } else if gap || work.quietSince == nil {
                    let changedAt: Date? = if !gap, state.wasBusy, let previousUpdate, let date = current?.changedAt,
                                              date >= previousUpdate, date <= now {
                        date
                    } else {
                        nil
                    }
                    let transition = changedAt ?? now
                    work.quietSince = transition
                    if state.wasBusy, !gap {
                        work.lastActive = max(work.lastActive, transition)
                        if let changedAt {
                            work.otherAgentQuietSince = max(work.otherAgentQuietSince, changedAt)
                        }
                    }
                }
                if gap { work.otherAgentQuietSince = now }
                if treeBusy {
                    work.quietSamples = 0
                } else if let count = work.quietSamples {
                    work.quietSamples = min(2, (gap ? 0 : count) + (cpu != nil ? 1 : 0))
                }

                let otherAgentReady = !work.hasOtherAgent ||
                    now.timeIntervalSince(work.otherAgentQuietSince) >= AgentMonitor.quietPeriod
                if state.wait == nil, let quietSince = work.quietSince,
                   now.timeIntervalSince(quietSince) >= 60,
                   (work.quietSamples ?? 2) >= 2, otherAgentReady {
                    state.work = nil
                    if work.lastActive.timeIntervalSince(work.started) >= 60 {
                        messages.append(.finished(state.source(for: id)))
                    }
                } else {
                    state.work = work
                }
            }

            state.wasBusy = sessionBusy
            if !state.isPresent && state.work == nil {
                sessions.removeValue(forKey: id)
            } else {
                sessions[id] = state
            }
        }

        // 3. Update shared sources (unlisted Claude, standalone Codex).
        if let message = updateShared(
            work: &claudeWork, kind: .claude, sourceID: .claude,
            now: now, gap: gap, cpu: cpu, excludingPIDs: presentPIDs) {
            messages.append(message)
        }
        if let message = updateShared(
            work: &codexWork, kind: .codex, sourceID: .codex,
            now: now, gap: gap, cpu: cpu, excludingPIDs: presentPIDs) {
            messages.append(message)
        }

        return messages
    }

    /// Lid mode ended because the agents are quiet. The Mac sleeps next, so there is no later update to report it.
    public mutating func agentsWentQuiet() -> [PhoneMessage] {
        var messages: [PhoneMessage] = []
        for id in sortedSessionIDs() {
            guard var state = sessions[id], let work = state.work, state.wait == nil else { continue }
            state.work = nil
            if work.lastActive.timeIntervalSince(work.started) >= 60 {
                messages.append(.finished(state.source(for: id)))
            }
            if !state.isPresent {
                sessions.removeValue(forKey: id)
            } else {
                sessions[id] = state
            }
        }
        if let work = claudeWork {
            claudeWork = nil
            if work.lastActive.timeIntervalSince(work.started) >= 60 {
                messages.append(.finished(.init(id: .claude)))
            }
        }
        if let work = codexWork {
            codexWork = nil
            if work.lastActive.timeIntervalSince(work.started) >= 60 {
                messages.append(.finished(.init(id: .codex)))
            }
        }
        return messages
    }

    private func sortedSessionIDs() -> [SessionID] {
        sessions.keys.sorted { lhs, rhs in
            if lhs.pid != rhs.pid { return lhs.pid < rhs.pid }
            return (lhs.processStart?.timeIntervalSinceReferenceDate ?? -.infinity) <
                (rhs.processStart?.timeIntervalSinceReferenceDate ?? -.infinity)
        }
    }

    private func updateShared(
        work: inout SharedWork?, kind: AgentMonitor.AgentKind, sourceID: PhoneMessage.Source.ID,
        now: Date, gap: Bool, cpu: AgentMonitor.CPUActivity?, excludingPIDs: Set<Int32>
    ) -> PhoneMessage? {
        let matching = cpu?.trees.filter { $0.kind == kind && !excludingPIDs.contains($0.pid) }
        let busy = matching?.contains(where: \.busy) == true
        if work == nil, busy {
            work = SharedWork(started: now, lastActive: now, lastBusy: now, quietSamples: 0, running: true)
        }
        guard var current = work else { return nil }
        if let matching { current.running = !matching.isEmpty }
        if busy {
            current.lastActive = now
            current.lastBusy = now
            current.quietSamples = 0
        } else {
            if gap && current.running { current.lastBusy = now }
            current.quietSamples = min(2, (gap ? 0 : current.quietSamples) + (cpu != nil ? 1 : 0))
        }
        let quietEnough = !current.running || now.timeIntervalSince(current.lastBusy) >= AgentMonitor.quietPeriod
        if current.quietSamples >= 2, quietEnough {
            work = nil
            guard current.lastActive.timeIntervalSince(current.started) >= 60 else { return nil }
            return .finished(.init(id: sourceID))
        }
        work = current
        return nil
    }
}
