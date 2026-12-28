import Foundation

public struct EventHistory: Codable, Sendable {
    public struct Event: Codable, Equatable, Sendable {
        public let date: Date
        public let text: String

        public init(date: Date, text: String) {
            self.date = date
            self.text = text
        }
    }

    public private(set) var events: [Event] = []

    public init(data: Data? = nil) {
        if let data, let history = try? JSONDecoder().decode(Self.self, from: data) {
            self = history
        }
    }

    public init(from decoder: Decoder) throws {
        let list = try decoder.singleValueContainer().decode([Event].self)
        events = Array(list.suffix(30))
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(events)
    }

    @discardableResult
    public mutating func append(_ event: Event) -> Bool {
        if let last = events.last, last.text == event.text, abs(event.date.timeIntervalSince(last.date)) < 60 {
            return false
        }
        events.append(event)
        if events.count > 30 { events.removeFirst() }
        return true
    }
}
