import XCTest
@testable import TokenBarCore

final class QuotaAndHeatmapTests: XCTestCase {
    func json(_ s: String) -> [String: Any] {
        (try! JSONSerialization.jsonObject(with: Data(s.utf8))) as! [String: Any]
    }

    func testClaudeQuotaParsing() {
        let body = json(#"{"five_hour":{"utilization":37.0,"resets_at":"2026-12-08T15:00:00Z"},"seven_day":{"utilization":12,"resets_at":"2026-12-12T00:00:00Z"},"seven_day_opus":null,"extra_usage":{"is_enabled":false}}"#)
        let info = ClaudeQuotaClient.parse(json: body, plan: "max")
        XCTAssertEqual(info.windows.map(\.label), ["5 小时", "每周"])
        XCTAssertEqual(info.windows.first?.usedPercent, 37)
        XCTAssertEqual(info.plan, "Max")
        XCTAssertNotNil(info.windows.first?.resetsAt)
    }

    func testClaudeCredentialsParsing() {
        let data = Data(#"{"claudeAiOauth":{"accessToken":"sk-ant-oat01-x","refreshToken":"r","expiresAt":1796000000000,"subscriptionType":"pro"}}"#.utf8)
        let credentials = ClaudeCredentials.parse(data)
        XCTAssertEqual(credentials?.accessToken, "sk-ant-oat01-x")
        XCTAssertEqual(credentials?.expiresAt?.timeIntervalSince1970, 1_796_000_000)
        XCTAssertEqual(credentials?.subscriptionType, "pro")
    }

    func testCodexQuotaParsing() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let body = json(#"{"plan_type":"plus","rate_limit":{"allowed":true,"primary_window":{"used_percent":5,"limit_window_seconds":18000,"reset_at":1790003600},"secondary_window":{"used_percent":30,"limit_window_seconds":604800,"reset_after_seconds":7200}}}"#)
        let info = CodexQuotaClient.parse(json: body, now: now)
        XCTAssertEqual(info.windows.map(\.label), ["5 小时", "每周"])
        XCTAssertEqual(info.windows.map(\.usedPercent), [5, 30])
        XCTAssertEqual(info.windows[1].resetsAt, now.addingTimeInterval(7200))
        XCTAssertEqual(info.plan, "Plus")
    }

    func testGeminiQuotaParsing() {
        let body = json(#"{"buckets":[{"remainingFraction":0.9,"resetTime":"2026-12-09T00:00:00Z","modelId":"gemini-2.5-flash","tokenType":"REQUESTS"},{"remainingFraction":0.4,"resetTime":"2026-12-09T00:00:00Z","modelId":"gemini-2.5-pro","tokenType":"REQUESTS"},{"remainingFraction":0.6,"modelId":"gemini-2.5-pro","tokenType":"TOKENS"}]}"#)
        let info = GeminiQuotaClient.parse(json: body, plan: nil)
        XCTAssertEqual(info.windows.map(\.label), ["2.5 Pro", "2.5 Flash"])
        XCTAssertEqual(info.windows[0].usedPercent, 60, accuracy: 0.001)
        XCTAssertEqual(info.windows[1].usedPercent, 10, accuracy: 0.001)
    }

    func testWindowLabels() {
        XCTAssertEqual(QuotaWindow.label(minutes: 300), "5 小时")
        XCTAssertEqual(QuotaWindow.label(minutes: 10_080), "每周")
        XCTAssertEqual(QuotaWindow.label(minutes: 120), "2 小时")
        XCTAssertEqual(QuotaWindow.label(minutes: nil), "额度")
    }

    func testTokenFormat() {
        XCTAssertEqual(TokenFormat.short(950), "950")
        XCTAssertEqual(TokenFormat.short(12_300), "12.3K")
        XCTAssertEqual(TokenFormat.short(1_200_000), "1.2M")
        XCTAssertEqual(TokenFormat.short(4_560_000), "4.56M")
        XCTAssertEqual(TokenFormat.short(2_000_000_000), "2B")
    }

    func testDailyHeatmapLayout() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2 // Monday
        // Wednesday 2026-12-09
        let today = Timestamp.parse("2026-12-09T12:00:00Z")!
        let values: [DayKey: Int] = [
            DayKey(year: 2026, month: 12, day: 9): 100,
            DayKey(year: 2026, month: 12, day: 8): 400,
            DayKey(year: 2026, month: 11, day: 30): 50,
        ]
        let model = HeatmapBuilder.build(values: values, mode: .daily, weeks: 4, today: today, calendar: calendar)
        XCTAssertEqual(model.columns.count, 4)
        XCTAssertTrue(model.columns.allSatisfy { $0.cells.count == 7 })

        let last = model.columns[3].cells
        // Monday 12-07 is row 0, so Wednesday is row 2 and Thursday onwards is in the future.
        XCTAssertFalse(last[2].isPlaceholder)
        XCTAssertTrue(last[3].isPlaceholder)
        XCTAssertEqual(last[2].value, 100)
        XCTAssertEqual(last[1].value, 400)
        XCTAssertEqual(last[1].level, 4)
        XCTAssertEqual(last[0].level, 0)
        XCTAssertEqual(model.columns[2].cells[0].value, 50) // Monday 11-30
        XCTAssertEqual(model.columns[3].monthLabel, "12月")
    }

    func testCumulativeHeatmapGrows() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.firstWeekday = 2
        let today = Timestamp.parse("2026-12-09T12:00:00Z")!
        let values: [DayKey: Int] = [
            DayKey(year: 2026, month: 1, day: 1): 1000, // before the grid
            DayKey(year: 2026, month: 12, day: 8): 1000,
        ]
        let model = HeatmapBuilder.build(values: values, mode: .cumulative, weeks: 3, today: today, calendar: calendar)
        let heights = model.columns.map { $0.cells.filter { $0.level > 0 }.count }
        XCTAssertEqual(heights, [4, 4, 7])
    }
}
