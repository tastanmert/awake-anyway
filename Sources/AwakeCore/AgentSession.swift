import Foundation

public struct AgentSession: Equatable, Sendable {
    public enum Status: Equatable, Sendable { case busy, waiting, other }

    public let pid: Int32
    public let status: Status
    public let changedAt: Date?
    public let processStart: Date?

    public init(pid: Int32, status: Status, changedAt: Date?, processStart: Date?) {
        self.pid = pid
        self.status = status
        self.changedAt = changedAt
        self.processStart = processStart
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
        }, processStart: fields.procStart.flatMap { startFormatter.date(from: $0) })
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

        private enum CodingKeys: CodingKey { case pid, status, statusUpdatedAt, procStart }

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            pid = try? fields.decode(Int32.self, forKey: .pid)
            status = try? fields.decode(String.self, forKey: .status)
            statusUpdatedAt = try? fields.decode(Int64.self, forKey: .statusUpdatedAt)
            procStart = try? fields.decode(String.self, forKey: .procStart)
        }
    }
}
