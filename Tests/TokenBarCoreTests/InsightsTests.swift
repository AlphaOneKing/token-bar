import Foundation
import Testing
@testable import TokenBarCore

struct InsightsTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func windowLengthsFromLabels() {
        #expect(QuotaWindow(id: "a", label: "5 小时", usedPercent: 0, resetsAt: nil).durationMinutes == 300)
        #expect(QuotaWindow(id: "b", label: "Gemini · 每周", usedPercent: 0, resetsAt: nil).durationMinutes == 10_080)
        #expect(QuotaWindow(id: "c", label: "2 小时", usedPercent: 0, resetsAt: nil).durationMinutes == 120)
        #expect(QuotaWindow(id: "d", label: "额度", usedPercent: 0, resetsAt: nil).durationMinutes == nil)
    }

    @Test func pace() {
        // Half of a 5-hour window gone, 30% used: about 60% at reset.
        let calm = QuotaWindow(id: "a", label: "5 小时", usedPercent: 30, resetsAt: now.addingTimeInterval(150 * 60))
        let p = QuotaPace.of(calm, now: now)!
        #expect(abs(p.elapsed - 0.5) < 1e-9)
        #expect(abs(p.projectedPercent - 60) < 1e-9)
        #expect(p.exhaustsIn == nil)
        #expect(p.text == "按当前速度，重置前约用到 60%")
        // 80% used after 2 of 5 hours: 40%/h, 20% left -> 30 minutes.
        let hot = QuotaWindow(id: "b", label: "5 小时", usedPercent: 80, resetsAt: now.addingTimeInterval(180 * 60))
        let q = QuotaPace.of(hot, now: now)!
        #expect(abs((q.exhaustsIn ?? 0) - 1800) < 1)
        #expect(q.text == "按当前速度，约 30 分钟后用完")
        #expect(QuotaPace.of(QuotaWindow(id: "c", label: "额度", usedPercent: 5, resetsAt: now.addingTimeInterval(60)), now: now) == nil)
    }

    func usage(_ days: [(DayKey, String, TokenCounts)]) -> AgentUsage {
        var u = AgentUsage()
        for (day, model, counts) in days {
            var d = u.days[day] ?? DayUsage()
            d.add(counts, model: model)
            u.days[day] = d
        }
        return u
    }

    @Test func splitsByModelAndType() {
        let d = DayKey(year: 2026, month: 12, day: 1)
        let claude = usage([
            (d, "claude-opus-5-5", TokenCounts(input: 1_000_000, output: 100_000, cacheRead: 10_000_000, cacheWrite: 200_000, cacheWrite1h: 100_000)),
            (d, "claude-opus-5-5 (fast)", TokenCounts(input: 1_000_000)),
        ])
        var codex = usage([(d, "gpt-6.2-sol", TokenCounts(input: 1_000_000))])
        codex = codex.raised(toAccountTotals: [DayKey(year: 2026, month: 11, day: 1): 1_000_000], through: d)
        let usages: [PricedUsage] = [(.claude, claude, nil), (.codex, codex, 3e-6)]

        let models = Insights.byModel(usages, range: nil, book: .defaults)
        let opus = models.first { $0.model == "claude-opus-5-5" }!
        // 1M × 4 + 0.1M × 20 + 10M × 0.2 + 0.1M × 5 + 0.1M × 8, plus the fast part 1M × 8.
        #expect(abs(opus.usd - (4 + 2 + 2 + 0.5 + 0.8 + 8)) < 1e-9)
        #expect(opus.tokens.input == 2_000_000) // variants merged
        #expect(models.first { $0.model == "账号记录（估算）" }?.estimated == true)

        let split = Insights.byType(usages, range: nil, book: .defaults)
        #expect(abs(split.cacheRead - 2) < 1e-9)
        #expect(abs(split.cacheWrite - 1.3) < 1e-9)
        #expect(abs(split.input - (4 + 8 + 2)) < 1e-9)
        #expect(abs(split.accountOnly - 3) < 1e-9)
        #expect(split.rows.first?.label == "输入")
    }

    @Test func windowSpendAndRecentWindows() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let today = DayKey(now, calendar: cal)
        let start = cal.date(byAdding: .day, value: -3, to: now)!
        let earlier = DayKey(cal.date(byAdding: .day, value: -10, to: now)!, calendar: cal)
        let u = usage([
            (today, "claude-opus-5-5", TokenCounts(input: 1_000_000)),
            (DayKey(start, calendar: cal), "claude-opus-5-5", TokenCounts(input: 1_000_000)),
            (earlier, "claude-opus-5-5", TokenCounts(input: 500_000)),
        ])
        // A weekly window that started 3 days ago.
        let week = QuotaWindow(id: "w", label: "每周", usedPercent: 40, resetsAt: start.addingTimeInterval(7 * 86_400))
        let spend = Insights.windowSpend([(.claude, u, nil)], window: week, book: .defaults, now: now, calendar: cal)!
        #expect(spend.tokens == 2_000_000 && abs(spend.cost.usd - 8) < 1e-9)
        let recent = Insights.recentWindows([(.claude, u, nil)], window: week, count: 3, book: .defaults, calendar: cal)
        #expect(recent.count == 3)
        #expect(abs(recent[2].usd - 8) < 1e-9)
        #expect(abs(recent[1].usd - 2) < 1e-9)
        #expect(Insights.recentWindows([(.claude, u, nil)], window: QuotaWindow(id: "f", label: "5 小时", usedPercent: 0, resetsAt: now), book: .defaults).isEmpty)

        let series = Insights.dailySeries([(.claude, u, nil)], range: earlier...today, book: .defaults, calendar: cal)
        #expect(series.count == 11)
        #expect(series.first?.tokens == 500_000 && series.last?.tokens == 1_000_000)
    }
}
