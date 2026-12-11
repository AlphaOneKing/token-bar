import Foundation
import Testing
@testable import TokenBarCore

struct QuotaAndHeatmapTests {
    func json(_ s: String) -> [String: Any] {
        (try! JSONSerialization.jsonObject(with: Data(s.utf8))) as! [String: Any]
    }

    @Test func claudeQuotaParsing() {
        let body = json(#"{"five_hour":{"utilization":37.0,"resets_at":"2026-12-08T15:00:00Z"},"seven_day":{"utilization":12,"resets_at":"2026-12-12T00:00:00Z"},"seven_day_opus":null,"extra_usage":{"is_enabled":false}}"#)
        let info = ClaudeQuotaClient.parse(json: body, plan: "max")
        #expect(info.windows.map(\.label) == ["5 小时", "每周"])
        #expect(info.windows.first?.usedPercent == 37)
        #expect(info.plan == "Max")
        #expect(info.windows.first?.resetsAt != nil)
    }

    @Test func claudeCredentialsParsing() {
        let data = Data(#"{"claudeAiOauth":{"accessToken":"sk-ant-oat01-x","refreshToken":"r","expiresAt":1796000000000,"subscriptionType":"pro"}}"#.utf8)
        let credentials = ClaudeCredentials.parse(data)
        #expect(credentials?.accessToken == "sk-ant-oat01-x")
        #expect(credentials?.expiresAt?.timeIntervalSince1970 == 1_796_000_000)
        #expect(credentials?.subscriptionType == "pro")
    }

    @Test func codexQuotaParsing() {
        let now = Date(timeIntervalSince1970: 1_790_000_000)
        let body = json(#"{"plan_type":"plus","rate_limit":{"allowed":true,"primary_window":{"used_percent":5,"limit_window_seconds":18000,"reset_at":1790003600},"secondary_window":{"used_percent":30,"limit_window_seconds":604800,"reset_after_seconds":7200}}}"#)
        let info = CodexQuotaClient.parse(json: body, now: now)
        #expect(info.windows.map(\.label) == ["5 小时", "每周"])
        #expect(info.windows.map(\.usedPercent) == [5, 30])
        #expect(info.windows[1].resetsAt == now.addingTimeInterval(7200))
        #expect(info.plan == "Plus")
    }

    @Test func geminiQuotaParsing() {
        let body = json(#"{"buckets":[{"remainingFraction":0.9,"resetTime":"2026-12-09T00:00:00Z","modelId":"gemini-2.5-flash","tokenType":"REQUESTS"},{"remainingFraction":0.4,"resetTime":"2026-12-09T00:00:00Z","modelId":"gemini-2.5-pro","tokenType":"REQUESTS"},{"remainingFraction":0.6,"modelId":"gemini-2.5-pro","tokenType":"TOKENS"}]}"#)
        let info = GeminiQuotaClient.parse(json: body, plan: nil)
        #expect(info.windows.map(\.label) == ["2.5 Pro", "2.5 Flash"])
        #expect(abs((info.windows[0].usedPercent) - (60)) < 0.001)
        #expect(abs((info.windows[1].usedPercent) - (10)) < 0.001)
    }

    @Test func windowLabels() {
        #expect(QuotaWindow.label(minutes: 300) == "5 小时")
        #expect(QuotaWindow.label(minutes: 10_080) == "每周")
        #expect(QuotaWindow.label(minutes: 120) == "2 小时")
        #expect(QuotaWindow.label(minutes: nil) == "额度")
    }

    @Test func tokenFormat() {
        #expect(TokenFormat.short(950) == "950")
        #expect(TokenFormat.short(12_300) == "12.3K")
        #expect(TokenFormat.short(1_200_000) == "1.2M")
        #expect(TokenFormat.short(4_560_000) == "4.56M")
        #expect(TokenFormat.short(2_000_000_000) == "2B")
    }

    @Test func dailyHeatmapLayout() {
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
        #expect(model.columns.count == 4)
        #expect(model.columns.allSatisfy { $0.cells.count == 7 })

        let last = model.columns[3].cells
        // Monday 12-07 is row 0, so Wednesday is row 2 and Thursday onwards is in the future.
        #expect(!(last[2].isPlaceholder))
        #expect(last[3].isPlaceholder)
        #expect(last[2].value == 100)
        #expect(last[1].value == 400)
        #expect(last[1].level == 4)
        #expect(last[0].level == 0)
        #expect(model.columns[2].cells[0].value == 50) // Monday 11-30
        #expect(model.columns[3].monthLabel == "12月")
    }

    @Test func cumulativeHeatmapGrows() {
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
        #expect(heights == [4, 4, 7])
    }
}

struct GeminiOAuthClientLocatorTests {
    @Test func findsClientInBundleChunk() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("tokenbar-gemini-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let package = root.appendingPathComponent("lib/node_modules/@google/gemini-cli")
        try fm.createDirectory(at: package.appendingPathComponent("bundle"), withIntermediateDirectories: true)
        try Data(#"{"name":"@google/gemini-cli","version":"0.0.0"}"#.utf8).write(to: package.appendingPathComponent("package.json"))
        try Data("#!/usr/bin/env node\nimport './chunk.js';\n".utf8).write(to: package.appendingPathComponent("bundle/gemini.js"))
        try Data(#"var a=1;var OAUTH_CLIENT_ID = "123-abc.apps.example.com";var OAUTH_CLIENT_SECRET = 'SECRET-x_1';"#.utf8)
            .write(to: package.appendingPathComponent("bundle/chunk.js"))
        // bin/gemini -> ../lib/node_modules/@google/gemini-cli/bundle/gemini.js, like npm and Homebrew.
        try fm.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("bin/gemini").path,
                                  withDestinationPath: "../lib/node_modules/@google/gemini-cli/bundle/gemini.js")

        let found = GeminiOAuthClientLocator.locateInstall(binaryPaths: [root.appendingPathComponent("bin/gemini").path])
        #expect(found?.client.id == "123-abc.apps.example.com")
        #expect(found?.client.secret == "SECRET-x_1")
        #expect(found?.packageRoot.resolvingSymlinksInPath().path == package.resolvingSymlinksInPath().path)

        // Walking up from a binary outside the package finds it through lib/node_modules.
        let viaPrefix = GeminiOAuthClientLocator.packageRoot(near: root.appendingPathComponent("bin/other"))
        #expect(viaPrefix?.resolvingSymlinksInPath().path == package.resolvingSymlinksInPath().path)

        #expect(GeminiOAuthClientLocator.locate(environment: ["GEMINI_OAUTH_CLIENT_ID": "env-id", "GEMINI_OAUTH_CLIENT_SECRET": "env-secret"])?.id == "env-id")
        #expect(GeminiOAuthClientLocator.locateInstall(binaryPaths: [root.appendingPathComponent("missing").path]) == nil)
    }
}

extension GeminiOAuthClientLocatorTests {
    @Test func notOnboardedMessageNamesTheReason() {
        let load: [String: Any] = ["ineligibleTiers": [["tierId": "free-tier", "reasonCode": "UNSUPPORTED_CLIENT"]], "allowedTiers": []]
        let message = GeminiQuotaClient.notOnboardedMessage(load)
        #expect(message.contains("没开通 Gemini Code Assist"))
        #expect(message.contains("free-tier: UNSUPPORTED_CLIENT"))
    }
}

struct ResetCreditTests {
    func json(_ s: String) -> [String: Any] {
        (try! JSONSerialization.jsonObject(with: Data(s.utf8))) as! [String: Any]
    }

    @Test func claudeGrantsSplitIntoFullAndFable() {
        let body = json(#"""
        {"five_hour":{"utilization":7,"resets_at":"2026-12-09T05:00:00Z"},
         "cedar_ember":{"eligible":true,"ineligible_reason":null,"grants":[
          {"id":"a","label":"Used up","resets_total":1,"resets_left":0,"ends_at":"2099-12-10T22:00:00+00:00","type":"full","gives_back_weekly":false},
          {"id":"b","label":"Free limit reset","resets_total":1,"resets_left":1,"ends_at":"2099-12-16T04:59:00+00:00","type":"full","gives_back_weekly":false},
          {"id":"c","label":"Fable","resets_total":2,"resets_left":2,"ends_at":"2099-03-09T07:59:00+00:00","type":"full","gives_back_weekly":true},
          {"id":"d","label":"Expired","resets_total":1,"resets_left":1,"ends_at":"2001-01-01T00:00:00Z","gives_back_weekly":false},
          {"id":"e","label":"No count"}
         ]}}
        """#)
        let info = ClaudeQuotaClient.parse(json: body, plan: "max")
        #expect(info.resetCount(.full) == 1)
        #expect(info.resetCount(.fable) == 2)
        #expect(info.resetCredits?.first(where: { $0.kind == .full && $0.count > 0 })?.title == "Free limit reset")
        // Used-up grants are kept (count 0) so the popover can show the kind as 已用完; expired ones are not.
        #expect(info.resetCredits?.map(\.title) == ["Used up", "Free limit reset", "Fable"])
        #expect(info.earliestResetExpiry == Timestamp.parse("2099-03-09T07:59:00+00:00"))
    }

    @Test func claudeIneligibleOrMissingShowsNothing() {
        let ineligible = json(#"{"cedar_ember":{"eligible":false,"ineligible_reason":"surface"}}"#)
        #expect(ClaudeQuotaClient.parse(json: ineligible, plan: nil).resetCredits == nil)
        #expect(ClaudeQuotaClient.parse(json: [:], plan: nil).resetCredits == nil)
        let none = json(#"{"cedar_ember":{"eligible":true,"grants":[]}}"#)
        #expect(ClaudeQuotaClient.parse(json: none, plan: nil).resetCredits == [])
    }

    @Test func codexSummaryAndDetails() {
        let usage = json(#"{"rate_limit":{"primary_window":{"used_percent":5,"limit_window_seconds":18000}},"rate_limit_reset_credits":{"available_count":2,"applicable_available_count":0}}"#)
        let info = CodexQuotaClient.parse(json: usage)
        #expect(info.resetCount() == 2)
        #expect(info.earliestResetExpiry == nil)

        let noneSummary = json(#"{"rate_limit":{},"rate_limit_reset_credits":{"available_count":0}}"#)
        #expect(CodexQuotaClient.parse(json: noneSummary).resetCredits == [])
        #expect(CodexQuotaClient.parse(json: [:]).resetCredits == nil)

        let details = json(#"""
        {"available_count":2,"credits":[
          {"id":"x","reset_type":"codex_rate_limits","status":"available","granted_at":"2026-01-02T08:30:00.000000Z","expires_at":"2099-12-12T08:30:00.000000Z","title":"Full reset (Weekly + 5 hr)"},
          {"id":"y","status":"redeemed","expires_at":"2099-12-20T00:00:00Z","title":"Used"},
          {"id":"z","status":"available","expires_at":"2099-12-26T09:00:00.000000Z","title":"Full reset (Weekly + 5 hr)"}
        ]}
        """#)
        let credits = CodexQuotaClient.parseResetCredits(details)
        #expect(credits?.count == 2)
        #expect(credits?.first?.title == "Full reset (Weekly + 5 hr)")
        #expect(credits?.compactMap(\.expiresAt).min() == Timestamp.parse("2099-12-12T08:30:00.000000Z"))
        #expect(CodexQuotaClient.parseResetCredits(["available_count": 0]) == nil)
    }
}
