import Foundation
import Testing
@testable import TokenBarCore

struct HeatmapSelectionTests {
    var calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.firstWeekday = 2
        return c
    }()
    // Wednesday 2026-12-09; 3 columns: Nov 23–29, Nov 30–Dec 6, Dec 7–13.
    var today: Date { Timestamp.parse("2026-12-09T12:00:00Z")! }
    let values: [DayKey: Int] = [
        DayKey(year: 2026, month: 11, day: 1): 1000, // before the grid
        DayKey(year: 2026, month: 11, day: 25): 100,
        DayKey(year: 2026, month: 12, day: 3): 300,
        DayKey(year: 2026, month: 12, day: 8): 50,
    ]
    func model(_ mode: HeatmapMode) -> HeatmapModel {
        HeatmapBuilder.build(values: values, mode: mode, weeks: 3, today: today, calendar: calendar)
    }
    func day(_ m: Int, _ d: Int) -> DayKey { DayKey(year: 2026, month: m, day: d) }

    @Test func dailyRangeIsChronologicalWhicheverWayTheDragGoes() {
        let heat = model(.daily)
        // Column 2 row 1 = Dec 8; column 0 row 2 = Nov 25.
        let backwards = HeatmapSelection(anchor: 2 * 7 + 1, focus: 0 * 7 + 2)
        #expect(backwards.dayRange(in: heat, mode: .daily) == day(11, 25)...day(12, 8))
        #expect(backwards.contains(1 * 7 + 3, in: heat, mode: .daily)) // Dec 3
        #expect(!backwards.contains(2 * 7 + 2, in: heat, mode: .daily)) // Dec 9 is after the range
        let text = HeatmapRangeSummary.text(mode: .daily, range: day(11, 25)...day(12, 8), single: false, values: values, cost: nil, calendar: calendar)
        #expect(text == "11月25日 – 12月8日 · 14 天 · 450 tokens · 日均 32")
    }

    @Test func singleDayAndEmptyDay() {
        var cost = CostSummary(); cost.usd = 12.3
        #expect(HeatmapRangeSummary.text(mode: .daily, range: day(12, 3)...day(12, 3), single: true, values: values, cost: cost, calendar: calendar)
                == "12月3日 周四 · 300 tokens · ≈ $12.3")
        #expect(HeatmapRangeSummary.text(mode: .daily, range: day(12, 4)...day(12, 4), single: true, values: values, cost: nil, calendar: calendar)
                == "12月4日 周五 · 无使用")
        var estimated = CostSummary(); estimated.usd = 8; estimated.estimatedUSD = 2
        #expect(HeatmapRangeSummary.text(mode: .daily, range: day(12, 3)...day(12, 3), single: true, values: values, cost: estimated, calendar: calendar)
                .hasSuffix("~$8.00"))
    }

    @Test func futureCellsAreClampedToToday() {
        let heat = model(.daily)
        // Dec 7 (col 2 row 0) to Dec 13 (col 2 row 6, future).
        let sel = HeatmapSelection(anchor: 14, focus: 20)
        #expect(sel.dayRange(in: heat, mode: .daily) == day(12, 7)...day(12, 9))
    }

    @Test func weeksAndCumulative() {
        let heat = model(.weekly)
        let one = HeatmapSelection(cell: 1 * 7 + 4) // any row of column 1
        #expect(one.dayRange(in: heat, mode: .weekly) == day(11, 30)...day(12, 6))
        #expect(one.contains(1 * 7 + 0, in: heat, mode: .weekly))
        #expect(HeatmapRangeSummary.text(mode: .weekly, range: day(11, 30)...day(12, 6), single: true, values: values, cost: nil, calendar: calendar)
                == "11月30日那周 · 300 tokens")
        let span = HeatmapSelection(anchor: 2 * 7, focus: 0)
        #expect(span.dayRange(in: heat, mode: .weekly) == day(11, 23)...day(12, 9))
        #expect(HeatmapRangeSummary.text(mode: .weekly, range: day(11, 23)...day(12, 9), single: false, values: values, cost: nil, calendar: calendar)
                == "11月23日 – 12月9日 · 3 周 · 450 tokens · 周均 150")

        #expect(HeatmapRangeSummary.text(mode: .cumulative, range: day(11, 30)...day(12, 6), single: true, values: values, cost: nil, calendar: calendar)
                == "截至 12月6日累计 1.4K · 当周新增 300")
        #expect(HeatmapRangeSummary.text(mode: .cumulative, range: day(11, 23)...day(12, 9), single: false, values: values, cost: nil, calendar: calendar)
                == "11月23日 – 12月9日 增加 450")
    }
}
