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
        #expect(decode(#"{"pid":42,"status":"unknown","statusUpdatedAt":[],"procStart":"wrong","name":123,"cwd":{}}"#) == minimal)
    }

    @Test func `decodes and cleans name and project`() throws {
        let long = String(repeating: "a", count: 95)
        let session = try #require(decode("""
            {"pid":42,"status":"busy","name":"  fix\\n\\tlogin\\u0007  ","cwd":"/Users/a/Documents/Projects/Bakery"}
            """))
        #expect(session.name == "fix  login")
        #expect(session.project == "Bakery")

        let trimmed = try #require(decode("""
            {"pid":42,"name":"\(long)","cwd":"/Users/a/dev/app/.claude/worktrees/fix-1"}
            """))
        #expect(trimmed.name == String(repeating: "a", count: 80))
        #expect(trimmed.project == "app")

        let empty = try #require(decode("""
            {"pid":42,"name":"  \\n\\t  ","cwd":"/Users/a/Documents/   "}
            """))
        #expect(empty.name == nil)
        #expect(empty.project == nil)
    }

    @Test("Extracts project names without touching the file system", arguments: [
        ("/Users/a/Documents/Projects/Bakery", "Bakery"),
        ("/Users/a/dev/app/.claude/worktrees/fix-1", "app"),
        ("/Users/a/dev/app/.claude/worktrees/fix-1/nested", "app"),
        ("/Users/a/Library/Mobile Documents/iCloud~md~obsidian/Documents/mertsbrain", "mertsbrain"),
        ("/Users/a/Library/Mobile Documents", "Mobile Documents"),
        ("/opt/work/service/", "service"),
        ("/Users/a/Library/Application Support/Claude/scratch-workspace", nil),
        ("/Users/a/Library/Caches/tool", nil),
        ("/Users/a", nil),
        ("/Users/a/", nil),
        ("/Users", nil),
        ("/", nil),
        ("relative/path/app", nil),
        ("", nil),
        ("/tmp/scratch", nil),
        ("/private/tmp/scratch", nil),
        ("/var/folders/xx/work", nil),
        ("/Users/a/.claude/worktrees/fix-1", nil),
    ] as [(String, String?)])
    func projectPaths(cwd: String, expected: String?) throws {
        let data = try JSONEncoder().encode(["cwd": cwd])
        let json = String(decoding: data, as: UTF8.self).dropFirst().dropLast()
        let session = try #require(decode("{\"pid\":42,\(json)}"))
        #expect(session.project == expected)
    }

    private func decode(_ json: String) -> AgentSession? {
        AgentSession.decode(Data(json.utf8))
    }
}
