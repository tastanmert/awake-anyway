import Foundation
@testable import AwakeCore
import Testing

struct AgentSessionTests {
    @Test func `reads the PID status and UTC timestamps`() throws {
        let session = try #require(decode("""
            {"pid":42,"status":"busy","statusUpdatedAt":1234567,"procStart":"Mon Dec 28 18:44:53 2026","private":{}}
            """))
        #expect(session.pid == 42)
        #expect(session.status == .busy)
        #expect(session.changedAt == Date(timeIntervalSince1970: 1234.567))
        #expect(session.processStart == Date(timeIntervalSince1970: 1798483493))
    }

    @Test func `accepts a space padded day`() {
        let session = decode("""
            {"pid":42,"status":"waiting","procStart":"Tue Dec  8 18:44:53 2026"}
            """)
        #expect(session?.status == .waiting)
        #expect(session?.processStart == Date(timeIntervalSince1970: 1796755493))
    }

    @Test func `handles missing malformed and unknown fields`() {
        #expect(decode("{}") == nil)
        #expect(decode("garbage") == nil)
        #expect(decode(#"{"pid":-1}"#) == nil)
        let minimal = AgentSession(pid: 42, status: .other, changedAt: nil, processStart: nil)
        #expect(decode(#"{"pid":42}"#) == minimal)
        #expect(decode(#"{"pid":42,"status":"idle"}"#) == minimal)
        #expect(decode(#"{"pid":42,"status":"unknown","statusUpdatedAt":[],"procStart":"wrong"}"#) == minimal)
    }

    private func decode(_ json: String) -> AgentSession? {
        AgentSession.decode(Data(json.utf8))
    }
}
