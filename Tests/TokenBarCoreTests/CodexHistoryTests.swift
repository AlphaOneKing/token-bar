import Foundation
import Testing
@testable import TokenBarCore

struct CodexHistoryTests {
    func json(_ s: String) -> [String: Any] {
        (try! JSONSerialization.jsonObject(with: Data(s.utf8))) as! [String: Any]
    }

    @Test func parsesProfileStats() throws {
        let body = json(#"""
        {"profile":{"username":"u","display_name":"n"},
         "stats":{"lifetime_tokens":1234,"daily_usage_buckets":[
           {"start_date":"2026-08-19","tokens":905768},
           {"start_date":"2026-12-08","tokens":"36390000"},
           {"start_date":"bad","tokens":5},
           {"start_date":"2026-12-07"}]},
         "metadata":{"stats_as_of":"2026-12-08"}}
        """#)
        let history = try #require(CodexUsageHistory.parse(json: body))
        #expect(history.days == ["2026-08-19": 905_768, "2026-12-08": 36_390_000])
        #expect(history.completeThrough() == DayKey(year: 2026, month: 12, day: 8))
        #expect(history.dayTotals[DayKey(year: 2026, month: 8, day: 19)] == 905_768)
        #expect(CodexUsageHistory.parse(json: ["stats": [:]]) == nil)
    }

    @Test func mergeTakesTheLargerTotalPerDayAndKeepsLocalDetail() {
        let d1 = DayKey(year: 2026, month: 11, day: 25)
        let d2 = DayKey(year: 2026, month: 12, day: 8)
        let today = DayKey(year: 2026, month: 12, day: 9)
        let old = DayKey(year: 2026, month: 9, day: 1)
        var local = AgentUsage()
        var a = DayUsage(); a.add(TokenCounts(input: 100, output: 50, cacheRead: 150), model: "gpt"); local.days[d1] = a
        var b = DayUsage(); b.add(TokenCounts(input: 1000), model: "gpt"); local.days[d2] = b
        var c = DayUsage(); c.add(TokenCounts(input: 7), model: "gpt"); local.days[today] = c

        let merged = local.raised(toAccountTotals: [old: 500, d1: 1000, d2: 900, today: 99], through: d2)
        #expect(merged.tokens(on: old) == TokenCounts(unattributed: 500))
        #expect(merged.tokens(on: d1).total == 1000)
        #expect(merged.tokens(on: d1).cacheRead == 150) // local detail kept
        #expect(merged.tokens(on: d1).unattributed == 700)
        #expect(merged.tokens(on: d2).total == 1000) // local is larger: unchanged
        #expect(merged.tokens(on: today).total == 7) // after stats_as_of: local only
        #expect(merged.days[old]?.byModel.keys.first == AgentUsage.accountOnlyModel)
        #expect(merged.tokens(on: d1).total(includeCacheRead: false) == 850)
    }

    @Test func snapshotAppliesOnlyToCodexAndSumsOnceInAll() {
        let day = DayKey(year: 2026, month: 10, day: 1)
        var claude = AgentUsage(); var cd = DayUsage(); cd.add(TokenCounts(input: 10), model: "c"); claude.days[day] = cd
        let snapshot = UsageSnapshot(agents: [.claude: claude, .codex: AgentUsage()])
        let history = CodexUsageHistory(days: ["2026-10-01": 40], statsAsOf: "2026-12-08", fetchedAt: Date())
        let applied = snapshot.applying(history)
        #expect(applied.usage(for: .codex).tokens(on: day).total == 40)
        #expect(applied.usage(for: .claude).tokens(on: day).total == 10)
        #expect(applied.combined([.claude, .codex]).tokens(on: day).total == 50)
        // Codex switched off: nothing is added.
        #expect(UsageSnapshot(agents: [.claude: claude]).applying(history).agents[.codex] == nil)
    }

    @Test func storeRoundTrips() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tb-codex-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = CodexHistoryStore(url: url)
        let history = CodexUsageHistory(days: ["2026-09-01": 3], statsAsOf: "2026-12-08", fetchedAt: Date(timeIntervalSince1970: 2_000_000_000))
        store.save(history)
        #expect(store.load() == history)
        #expect(history.isStale(now: Date(timeIntervalSince1970: 2_000_000_000 + 31 * 60)))
        #expect(!history.isStale(now: Date(timeIntervalSince1970: 2_000_000_000 + 29 * 60)))
    }
}
