import Foundation
import Testing
@testable import TokenBarCore

struct ProjectReportTests {
    let gitRoots: Set<String> = ["/Users/me/Desktop/repo/.git"]
    var resolver: ProjectResolver { ProjectResolver(fileExists: { gitRoots.contains($0) }) }
    let d1 = DayKey(year: 2026, month: 12, day: 1)
    let d2 = DayKey(year: 2026, month: 12, day: 2)

    @Test func projectKeys() {
        let r = resolver
        #expect(r.root(for: "/Users/me/Desktop/repo/src/app") == "/Users/me/Desktop/repo")
        #expect(r.root(for: "/Users/me/Desktop/repo/") == "/Users/me/Desktop/repo")
        #expect(r.root(for: "/Users/me/Documents/notes") == "/Users/me/Documents/notes")
        #expect(ProjectResolver.abbreviate("/Users/me/Desktop/repo", home: "/Users/me") == "~/Desktop/repo")
        #expect(ProjectResolver.abbreviate("/tmp/x", home: "/Users/me") == "/tmp/x")
    }

    func usage(_ entries: [(DayKey, String?, String?, TokenCounts)]) -> AgentUsage {
        var u = AgentUsage()
        for (day, project, session, counts) in entries {
            var d = u.days[day] ?? DayUsage()
            d.add(counts, model: "claude-opus-5-5", project: project, session: session)
            u.days[day] = d
        }
        return u
    }

    @Test func aggregatesByRangeAndAgentAndDisambiguates() {
        let claude = usage([
            (d1, "/Users/me/Desktop/repo/src", "s1", TokenCounts(input: 1_000_000)),       // $4
            (d2, "/Users/me/Desktop/repo", "s2", TokenCounts(input: 500_000)),            // $2
            (d2, "/Users/me/Desktop/demo-app", "s3", TokenCounts(input: 250_000)),            // $1
            (d2, "/Users/me/Documents/demo-app", "s4", TokenCounts(output: 100_000)),         // $2
            (d2, nil, "s5", TokenCounts(input: 10)),
        ])
        var codex = AgentUsage()
        var cd = DayUsage(); cd.add(TokenCounts(input: 1_000_000), model: "gpt-6.2-sol", project: "/Users/me/Desktop/repo", session: "c1"); codex.days[d2] = cd
        codex = codex.raised(toAccountTotals: [d1: 3_000_000], through: d2)

        let report = ProjectReport.build([(.claude, claude, nil), (.codex, codex, 2e-6)], range: d1...d2, book: .defaults, resolver: resolver)
        let names = report.rows.map(\.name)
        #expect(names.first == "repo")
        #expect(names.contains("demo-app (Desktop)") && names.contains("demo-app (Documents)"))
        let repo = report.rows[0]
        #expect(repo.tokens == 2_500_000 && repo.sessions == 3 && repo.agents == [.claude, .codex])
        #expect(abs(repo.cost.usd - (4 + 2 + 2)) < 1e-9)
        #expect(repo.path == ProjectResolver.abbreviate("/Users/me/Desktop/repo"))
        // Special rows come last: no folder, and Codex account history.
        #expect(report.rows.suffix(2).map(\.kind).contains(.unknown))
        let account = report.rows.first { $0.kind == .accountOnly }!
        #expect(account.tokens == 3_000_000 && account.cost.isEstimated && abs(account.cost.usd - 6) < 1e-9)
        #expect(report.projectCount == 3)
        #expect(report.sessions == 6)

        // One day only, Claude only.
        let day1 = ProjectReport.build([(.claude, claude, nil)], range: d1...d1, book: .defaults, resolver: resolver)
        #expect(day1.rows.map(\.name) == ["repo"] && day1.rows[0].tokens == 1_000_000)
    }

    @Test func claudeSessionsStayInTheirStartFolder() {
        let lines = [
            #"{"type":"assistant","sessionId":"S","cwd":"/p/app","requestId":"a","timestamp":"2026-12-01T10:00:00Z","message":{"id":"1","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":1}}}"#,
            #"{"type":"assistant","sessionId":"S","cwd":"/p/app/sub","requestId":"b","timestamp":"2026-12-01T10:01:00Z","message":{"id":"2","model":"claude-opus-5-5","usage":{"input_tokens":1,"output_tokens":1}}}"#,
        ]
        let records = ClaudeLogParser.parse(data: Data(lines.joined(separator: "\n").utf8), calendar: .current)
        #expect(records.map(\.project) == ["/p/app", "/p/app"])
        #expect(records.map(\.session) == ["S", "S"])
    }

    @Test func codexAndAntigravityProjects() {
        let lines = [
            #"{"timestamp":"2026-12-01T10:00:00.000Z","type":"session_meta","payload":{"id":"sess-1","cwd":"/p/codex"}}"#,
            #"{"timestamp":"2026-12-01T10:00:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10,"output_tokens":1,"total_tokens":11},"last_token_usage":{"input_tokens":10,"output_tokens":1,"total_tokens":11}}}}"#,
        ]
        let result = CodexLogParser.parse(data: Data(lines.joined(separator: "\n").utf8), calendar: .current)
        #expect(result.records.first?.project == "/p/codex" && result.records.first?.session == "sess-1")
        #expect(AntigravityHistoryReader.workspacePath(fromURIs: #"["file:///Users/me/a%20b","file:///x"]"#) == "/Users/me/a b")
        #expect(AntigravityHistoryReader.workspacePath(fromURIs: "[]") == nil)
    }
}
