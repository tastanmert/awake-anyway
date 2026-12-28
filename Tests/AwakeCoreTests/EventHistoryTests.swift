import Foundation
@testable import AwakeCore
import Testing

struct EventHistoryTests {
    private let now = Date(timeIntervalSinceReferenceDate: 0)

    @Test func `keeps the newest thirty events in order across encoding and decoding`() throws {
        var history = EventHistory()
        let events = (0..<35).map { EventHistory.Event(date: now + Double($0), text: "Event \($0)") }
        for event in events { history.append(event) }
        #expect(history.events == Array(events.suffix(30)))
        #expect(try EventHistory(data: JSONEncoder().encode(history)).events == history.events)
        #expect(try EventHistory(data: JSONEncoder().encode(events)).events == history.events)
    }

    @Test func `starts empty without data or after a decoding failure`() {
        #expect(EventHistory().events.isEmpty)
        #expect(EventHistory(data: Data("garbage".utf8)).events.isEmpty)
    }

    @Test func `deduplicates consecutive history entries inside a minute`() {
        var history = EventHistory()
        #expect(history.append(.init(date: now, text: "Lid opened")) == true)
        #expect(history.append(.init(date: now + 59, text: "Lid opened")) == false)
        #expect(history.append(.init(date: now + 60, text: "Lid opened")) == true)
        #expect(history.append(.init(date: now + 61, text: "Lid closed")) == true)
        #expect(history.append(.init(date: now + 62, text: "Lid opened")) == true)
    }
}
