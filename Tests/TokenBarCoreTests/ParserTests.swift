import Foundation
import Testing
@testable import TokenBarCore

struct ParserTests {
    var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func data(_ lines: [String]) -> Data {
        Data(lines.joined(separator: "\n").utf8)
    }

    // MARK: Timestamps

    @Test func timestampParsing() {
        #expect(Timestamp.parse("1970-01-01T00:00:00Z")?.timeIntervalSince1970 == 0)
        #expect(Timestamp.parse("2026-12-01T18:00:00+08:00") == Timestamp.parse("2026-12-01T10:00:00Z"))
        #expect(abs((Timestamp.parse("2026-12-01T10:00:05.250Z")!.timeIntervalSince1970) - (Timestamp.parse("2026-12-01T10:00:05Z")!.timeIntervalSince1970 + 0.25)) < 0.001)
        #expect(Timestamp.parse(1_796_000_000)?.timeIntervalSince1970 == 1_796_000_000)
        #expect(Timestamp.parse(1_796_000_000_000)?.timeIntervalSince1970 == 1_796_000_000)
        #expect(Timestamp.parse("not a date") == nil)
    }

    // MARK: Claude Code

    @Test func claudeParsesAndDedupes() {
        let lines = [
            #"{"type":"user","message":{"role":"user","content":"hi"},"timestamp":"2026-12-01T10:00:00.000Z"}"#,
            #"{"type":"assistant","requestId":"req_1","timestamp":"2026-12-01T10:00:05.123Z","message":{"id":"msg_1","model":"claude-sonnet-4-5","usage":{"input_tokens":10,"output_tokens":5,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000}}}"#,
            #"{"type":"assistant","requestId":"req_1","timestamp":"2026-12-01T10:00:06.000Z","message":{"id":"msg_1","model":"claude-sonnet-4-5","usage":{"input_tokens":10,"output_tokens":50,"cache_creation_input_tokens":100,"cache_read_input_tokens":1000}}}"#,
            #"{"type":"assistant","requestId":"req_2","timestamp":"2026-12-02T23:30:00Z","message":{"id":"msg_2","model":"<synthetic>","usage":{"input_tokens":3,"output_tokens":3}}}"#,
            #"{"type":"assistant","requestId":"req_3","timestamp":"2026-12-02T08:00:00Z","message":{"id":"msg_3","model":"claude-opus-4-5","usage":{"input_tokens":1,"output_tokens":2}}}"#,
            "not json",
        ]
        let records = ClaudeLogParser.parse(data: data(lines), calendar: utc)
        #expect(records.count == 3)

        let usage = UsageAggregator.combine(records: records)
        let dec1 = usage.tokens(on: DayKey(year: 2026, month: 12, day: 1))
        #expect(dec1 == TokenCounts(input: 10, output: 50, cacheRead: 1000, cacheWrite: 100))
        #expect(dec1.total == 1160)
        #expect(usage.tokens(on: DayKey(year: 2026, month: 12, day: 2)).total == 3)
        #expect(usage.days[DayKey(year: 2026, month: 12, day: 2)]?.byModel.keys.sorted() == ["claude-opus-4-5"])
    }

    @Test func claudeDedupesAcrossFiles() {
        let line = #"{"type":"assistant","requestId":"r","timestamp":"2026-12-01T10:00:00Z","message":{"id":"m","model":"x","usage":{"input_tokens":7,"output_tokens":3}}}"#
        let a = ClaudeLogParser.parse(data: data([line]), calendar: utc)
        let b = ClaudeLogParser.parse(data: data([line]), calendar: utc)
        let usage = UsageAggregator.combine([(keyed: a, unkeyed: [:]), (keyed: b, unkeyed: [:])])
        #expect(usage.allTime.total == 10)
    }

    // MARK: Codex

    @Test func codexParsesTurnsAndRateLimits() {
        let first = #"{"timestamp":"2026-12-01T10:00:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":100,"reasoning_output_tokens":40,"total_tokens":1100},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":800,"output_tokens":100,"reasoning_output_tokens":40,"total_tokens":1100},"model_context_window":258400},"rate_limits":{"primary":{"used_percent":12.5,"window_minutes":300,"resets_at":1796000000},"secondary":{"used_percent":40.0,"window_minutes":10080,"resets_at":1796500000},"plan_type":"plus"}}}"#
        let lines = [
            #"{"timestamp":"2026-12-01T10:00:00.000Z","type":"session_meta","payload":{"id":"s1"}}"#,
            #"{"timestamp":"2026-12-01T10:00:01.000Z","type":"turn_context","payload":{"model":"gpt-5.1-codex","effort":"high"}}"#,
            first,
            first.replacingOccurrences(of: "10:00:10", with: "10:00:11"),
            #"{"timestamp":"2026-12-01T10:05:00.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":3000,"cached_input_tokens":2000,"output_tokens":300,"reasoning_output_tokens":100,"total_tokens":3300},"last_token_usage":{"input_tokens":2000,"cached_input_tokens":1200,"output_tokens":200,"reasoning_output_tokens":60,"total_tokens":2200}},"rate_limits":{"primary":{"used_percent":20.0,"window_minutes":300,"resets_at":1796000000}}}}"#,
            #"{"timestamp":"2026-12-01T10:06:00.000Z","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"primary":{"used_percent":21.0,"window_minutes":300,"resets_at":1796000000}}}}"#,
        ]
        let result = CodexLogParser.parse(data: data(lines), calendar: utc)
        #expect(result.records.count == 2)
        #expect(result.records[0].tokens == TokenCounts(input: 200, output: 100, cacheRead: 800, reasoning: 40))
        #expect(result.records[1].tokens == TokenCounts(input: 800, output: 200, cacheRead: 1200, reasoning: 60))
        #expect(result.records.map(\.model) == ["gpt-5.1-codex", "gpt-5.1-codex"])
        #expect(result.records.reduce(0) { $0 + $1.tokens.total } == 3300)

        let limits = result.latestRateLimits
        #expect(limits?.primary?.usedPercent == 21.0)
        #expect(limits?.primary?.windowMinutes == 300)

        let info = limits!.quotaInfo(now: Date(timeIntervalSince1970: 1_795_000_000))
        #expect(info.windows.first?.label == "5 小时")
        #expect(info.windows.first?.usedPercent == 21.0)
        let afterReset = limits!.quotaInfo(now: Date(timeIntervalSince1970: 1_797_000_000))
        #expect(afterReset.windows.first?.usedPercent == 0)
    }

    @Test func codexCacheWriteIsPartOfInput() {
        let line = #"{"timestamp":"2026-12-01T10:00:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"cache_write_input_tokens":300,"output_tokens":50,"reasoning_output_tokens":10,"total_tokens":1050},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"cache_write_input_tokens":300,"output_tokens":50,"reasoning_output_tokens":10,"total_tokens":1050},"last_usage_includes_reasoning":true}}}"#
        let result = CodexLogParser.parse(data: data([line]), calendar: utc)
        #expect(result.records.count == 1)
        #expect(result.records[0].tokens == TokenCounts(input: 100, output: 50, cacheRead: 600, cacheWrite: 300, reasoning: 10))
        #expect(result.records[0].tokens.total == 1050)
    }

    // MARK: Gemini

    @Test func geminiSingleDocument() {
        let json = #"""
        {"sessionId":"abc","projectHash":"h","startTime":"2026-12-01T09:00:00.000Z","messages":[
         {"id":"u1","timestamp":"2026-12-01T09:00:00.000Z","type":"user","content":"hi"},
         {"id":"g1","timestamp":"2026-12-01T09:00:03.000Z","type":"gemini","content":"yo","model":"gemini-2.5-pro","tokens":{"input":1000,"output":50,"cached":600,"thoughts":20,"tool":0,"total":1070}}
        ]}
        """#
        let records = GeminiLogParser.parse(data: Data(json.utf8), sessionHint: "session-x", fallbackDate: Date(), calendar: utc)
        #expect(records.count == 1)
        #expect(records[0].tokens == TokenCounts(input: 400, output: 70, cacheRead: 600, reasoning: 20))
        #expect(records[0].tokens.total == 1070)
        #expect(records[0].model == "gemini-2.5-pro")
    }

    @Test func geminiJSONLSnapshotsCountEachMessageOnce() {
        let g1 = #"{"id":"g1","timestamp":"2026-12-01T09:00:03.000Z","type":"gemini","model":"gemini-2.5-flash","tokens":{"input":100,"output":10,"cached":0,"thoughts":0,"tool":0,"total":110}}"#
        let g2 = #"{"id":"g2","timestamp":"2026-12-01T09:01:03.000Z","type":"gemini","model":"gemini-2.5-flash","tokens":{"input":200,"output":20,"cached":50,"thoughts":5,"tool":0,"total":225}}"#
        let lines = [
            #"{"sessionId":"abc","projectHash":"h","startTime":"2026-12-01T09:00:00.000Z"}"#,
            #"{"$set":{"messages":[\#(g1)]}}"#,
            #"{"$set":{"messages":[\#(g1),\#(g2)]}}"#,
        ]
        let records = GeminiLogParser.parse(data: data(lines), sessionHint: "session-x", fallbackDate: Date(), calendar: utc)
        #expect(records.count == 2)
        #expect(records.reduce(0) { $0 + $1.tokens.total } == 335)
    }
}
