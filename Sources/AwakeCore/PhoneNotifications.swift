import Foundation

public enum PhoneNotificationMode: String, Sendable {
    case off, lidClosed, always

    public func allowsSending(lidClosed: Bool) -> Bool {
        self == .always || (self == .lidClosed && lidClosed)
    }
}

public enum PhoneMessage: Equatable, Sendable, Hashable {
    case finished, waiting, pausedBattery, pausedHeat, test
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
    }

    private struct Wait: Sendable {
        let changedAt: Date?
        let since: Date
        var reported: Bool
    }

    private struct Work: Sendable {
        let started: Date
        var lastActive: Date
        var sessionQuietSince: Date?
        var lastCodexBusy: Date?
        var quietSamples: Int?
    }

    private var firstUpdate: Date?
    private var lastUpdate: Date?
    private var hadBusySession = false
    private var busySessions: Set<SessionID> = []
    private var waits: [SessionID: Wait] = [:]
    private var work: Work?

    public init() {}

    public mutating func update(now: Date, sessions: [AgentSession], cpu: AgentMonitor.CPUActivity? = nil) -> [PhoneMessage] {
        let gap = lastUpdate.map { now.timeIntervalSince($0) > 120 } ?? false
        let messages = updateWaits(now: now, sessions: sessions)
        let previousUpdate = lastUpdate
        lastUpdate = now

        let sessionBusy = sessions.contains { $0.status == .busy }
        defer { hadBusySession = sessionBusy }
        let cpuBusy = cpu?.busy == true
        if work == nil, sessionBusy || cpuBusy { work = Work(started: now, lastActive: now) }
        guard var current = work else { return messages }

        if sessionBusy || cpuBusy { current.lastActive = now }
        if sessionBusy {
            current.sessionQuietSince = nil
        } else if gap || current.sessionQuietSince == nil {
            let transition = sessions.compactMap { session -> Date? in
                guard !gap, let previousUpdate, busySessions.contains(SessionID(session)),
                      let date = session.changedAt, date >= previousUpdate, date <= now else { return nil }
                return date
            }.max() ?? now
            current.sessionQuietSince = transition
            if hadBusySession, !gap { current.lastActive = max(current.lastActive, transition) }
        }
        if cpu?.codexRunning == false { current.lastCodexBusy = nil }
        if cpu?.codexBusy == true || (gap && current.lastCodexBusy != nil) { current.lastCodexBusy = now }
        if cpuBusy {
            current.quietSamples = 0
        } else if let count = current.quietSamples {
            current.quietSamples = min(2, (gap ? 0 : count) + (cpu != nil ? 1 : 0))
        }
        work = current

        guard !isWaiting(since: current.started), let quietSince = current.sessionQuietSince,
              now.timeIntervalSince(quietSince) >= 60,
              (current.quietSamples ?? 2) >= 2,
              current.lastCodexBusy.map({ now.timeIntervalSince($0) >= AgentMonitor.quietPeriod }) ?? true else {
            return messages
        }
        return messages + endWork()
    }

    /// Lid mode ended because the agents are quiet. The Mac sleeps next, so there is no later update to report it.
    public mutating func agentsWentQuiet() -> [PhoneMessage] {
        guard let work, !isWaiting(since: work.started) else { return [] }
        return endWork()
    }

    private mutating func endWork() -> [PhoneMessage] {
        defer { work = nil }
        guard let work, work.lastActive.timeIntervalSince(work.started) >= 60 else { return [] }
        return [.finished]
    }

    /// A question left open from before this work began says nothing about whether the work is done.
    private func isWaiting(since start: Date) -> Bool {
        waits.values.contains { $0.since >= start }
    }

    private mutating func updateWaits(now: Date, sessions: [AgentSession]) -> [PhoneMessage] {
        busySessions.formUnion(sessions.filter { $0.status == .busy }.map(SessionID.init))
        busySessions.formIntersection(sessions.map(SessionID.init))
        var current: [SessionID: Wait] = [:]
        var messages: [PhoneMessage] = []
        for session in sessions where session.status == .waiting {
            let id = SessionID(session)
            var wait: Wait
            if let previous = waits[id], previous.changedAt == session.changedAt {
                wait = previous
            } else {
                let changedAt = session.changedAt.flatMap { $0 <= now ? $0 : nil }
                let beganAfterStart = firstUpdate.map { start in changedAt.map { $0 > start } ?? true } ?? false
                wait = Wait(changedAt: session.changedAt, since: changedAt ?? now,
                            reported: !busySessions.contains(id) && !beganAfterStart)
            }
            if !wait.reported, now.timeIntervalSince(wait.since) >= 15 {
                messages.append(.waiting)
                wait.reported = true
            }
            current[id] = wait
        }
        waits = current
        if firstUpdate == nil { firstUpdate = now }
        return messages
    }
}
