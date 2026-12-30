import Foundation

public struct AgentSession: Equatable, Sendable {
    public enum Status: Equatable, Sendable { case busy, waiting, other }

    public let pid: Int32
    public let status: Status
    public let changedAt: Date?
    public let processStart: Date?
    public let name: String?
    public let project: String?

    public init(pid: Int32, status: Status, changedAt: Date?, processStart: Date?,
                name: String? = nil, project: String? = nil) {
        self.pid = pid
        self.status = status
        self.changedAt = changedAt
        self.processStart = processStart
        self.name = name
        self.project = project
    }

    public static func decode(_ data: Data) -> Self? {
        guard let fields = try? JSONDecoder().decode(Fields.self, from: data),
              let pid = fields.pid, pid > 0 else { return nil }
        let status: Status = switch fields.status {
        case "busy": .busy
        case "waiting": .waiting
        default: .other
        }
        return Self(pid: pid, status: status, changedAt: fields.statusUpdatedAt.map {
            Date(timeIntervalSince1970: Double($0) / 1_000)
        }, processStart: fields.procStart.flatMap { startFormatter.date(from: $0) },
        name: fields.name.flatMap(clean),
        project: fields.cwd.flatMap(projectName(from:)).flatMap(clean))
    }

    static func clean(_ raw: String) -> String? {
        let disallowed = CharacterSet.controlCharacters.union(.newlines)
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(raw.unicodeScalars.count)
        for scalar in raw.unicodeScalars {
            scalars.append(disallowed.contains(scalar) ? " " : scalar)
        }
        let trimmed = String(scalars).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let cut = String(trimmed.prefix(80)).trimmingCharacters(in: .whitespacesAndNewlines)
        return cut.isEmpty ? nil : cut
    }

    static func projectName(from path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        let base = path.range(of: "/.claude/worktrees/").map { String(path[..<$0.lowerBound]) } ?? path
        let parts = base.split(separator: "/")
        guard let last = parts.last else { return nil }
        if parts[0] == "tmp" || parts[0] == "private" || parts[0] == "var" { return nil }
        if parts[0] == "Users" {
            guard parts.count >= 3 else { return nil }
            if parts[2] == "Library" {
                guard parts.count >= 4, parts[3] == "Mobile Documents" else { return nil }
            }
        }
        return String(last)
    }

    private static let startFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        return formatter
    }()

    private struct Fields: Decodable {
        let pid: Int32?
        let status: String?
        let statusUpdatedAt: Int64?
        let procStart: String?
        let name: String?
        let cwd: String?

        private enum CodingKeys: CodingKey { case pid, status, statusUpdatedAt, procStart, name, cwd }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            pid = try? fields.decode(Int32.self, forKey: .pid)
            status = try? fields.decode(String.self, forKey: .status)
            statusUpdatedAt = try? fields.decode(Int64.self, forKey: .statusUpdatedAt)
            procStart = try? fields.decode(String.self, forKey: .procStart)
            name = try? fields.decode(String.self, forKey: .name)
            cwd = try? fields.decode(String.self, forKey: .cwd)
        }
    }
}
