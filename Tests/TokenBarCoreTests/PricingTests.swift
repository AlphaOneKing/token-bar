import Foundation
import Testing
@testable import TokenBarCore

struct PricingTests {
    let book = PriceBook.defaults
    let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()

    func close(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }

    @Test func prefixMatching() {
        #expect(book.price(for: "claude-sonnet-4-5-20250929")?.prefix == "claude-sonnet-4-5")
        #expect(book.price(for: "claude-opus-4-20250514")?.prefix == "claude-opus-4")
        #expect(book.price(for: "claude-opus-4-1-20250805")?.prefix == "claude-opus-4-1")
        #expect(book.price(for: "claude-opus-5-5")?.prefix == "claude-opus-5-5")
        #expect(book.price(for: "claude-opus-5-5 (fast)")?.prefix == "claude-opus-5-5 (fast)")
        #expect(book.price(for: "claude-sonnet-5-5 (fast)")?.prefix == "claude-sonnet-5-5") // no fast tier: base price
        #expect(book.price(for: "gpt-6.2-sol")?.output == 10)
        #expect(book.price(for: "mystery-model") == nil)
    }

    @Test func claudeCacheTiers() {
        // Opus 5.5: 4 / 5 / 8 / 0.20 / 20 per MTok.
        let t = TokenCounts(input: 1_000_000, output: 1_000_000, cacheRead: 1_000_000, cacheWrite: 3_000_000, cacheWrite1h: 1_000_000)
        #expect(close(book.price(for: "claude-opus-5-5")!.cost(t), 4 + 20 + 0.20 + 2 * 5 + 8))
    }

    @Test func claudeParserSplitsWritesAndTagsVariants() {
        let lines = [
            #"{"type":"assistant","requestId":"r1","timestamp":"2026-12-01T10:00:00Z","message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":10,"output_tokens":5,"cache_read_input_tokens":100,"cache_creation_input_tokens":300,"cache_creation":{"ephemeral_5m_input_tokens":100,"ephemeral_1h_input_tokens":200},"speed":"fast","inference_geo":"us"}}}"#,
            #"{"type":"assistant","requestId":"r2","timestamp":"2026-12-01T10:00:00Z","message":{"id":"m2","model":"claude-haiku-5-5","usage":{"input_tokens":50000,"output_tokens":10,"cache_read_input_tokens":60000,"cache_creation_input_tokens":0}}}"#,
            #"{"type":"assistant","requestId":"r3","timestamp":"2026-12-01T10:00:00Z","message":{"id":"m3","model":"claude-haiku-5-5","usage":{"input_tokens":5000,"output_tokens":10}}}"#,
        ]
        let records = ClaudeLogParser.parse(data: Data(lines.joined(separator: "\n").utf8), calendar: utc)
        #expect(records.map(\.model) == ["claude-opus-5-5 (fast) (us)", "claude-haiku-5-5 (long)", "claude-haiku-5-5"])
        #expect(records[0].tokens.cacheWrite == 300 && records[0].tokens.cacheWrite1h == 200)

        // Fast mode + US-only inference: fast prices ×1.1.
        let fastUS = book.price(for: records[0].model)!
        #expect(close(fastUS.input, 8 * 1.1) && close(fastUS.output, 40 * 1.1))
        // Haiku 5.5 above 100K prompt tokens uses the long-prompt tier.
        #expect(close(book.price(for: records[1].model)!.cost(records[1].tokens), (50_000 * 0.50 + 60_000 * 0.05 + 10 * 2.50) / 1e6))
        #expect(close(book.price(for: records[2].model)!.cost(records[2].tokens), (5000 * 0.10 + 10 * 0.50) / 1e6))
    }

    @Test func codexCachedInputIsASubset() {
        let line = #"{"timestamp":"2026-12-01T10:00:10.000Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000000,"cached_input_tokens":800000,"output_tokens":100000,"reasoning_output_tokens":40000,"total_tokens":1100000},"last_token_usage":{"input_tokens":1000000,"cached_input_tokens":800000,"output_tokens":100000,"reasoning_output_tokens":40000,"total_tokens":1100000}}}}"#
        let context = #"{"timestamp":"2026-12-01T10:00:00.000Z","type":"turn_context","payload":{"model":"gpt-6.2-sol"}}"#
        let result = CodexLogParser.parse(data: Data([context, line].joined(separator: "\n").utf8), calendar: utc)
        let usage = UsageAggregator.combine(records: result.records)
        let cost = CostCalculator.cost(usage, book: book)
        // 200K uncached × $2 + 800K cached × $0.10 + 100K output (reasoning included) × $10.
        #expect(close(cost.usd, 0.4 + 0.08 + 1.0))
        #expect(!cost.isEstimated)
    }

    @Test func accountOnlyTokensAreEstimatedFromRecentDetail() {
        let detailed = DayKey(year: 2026, month: 12, day: 1)
        let old = DayKey(year: 2026, month: 9, day: 1)
        var local = AgentUsage()
        var d = DayUsage(); d.add(TokenCounts(input: 1_000_000), model: "gpt-6.2-sol"); local.days[detailed] = d // $2 for 1M
        let rate = CostCalculator.blendedRate(local, book: book)!
        #expect(close(rate, 2.0 / 1_000_000))

        let merged = local.raised(toAccountTotals: [old: 3_000_000], through: detailed)
        let all = CostCalculator.cost(merged, book: book, accountOnlyRate: rate)
        #expect(close(all.usd, 2 + 6))
        #expect(close(all.estimatedUSD, 6) && all.isEstimated)
        #expect(!CostCalculator.cost(merged, days: detailed...detailed, book: book, accountOnlyRate: rate).isEstimated)
        // Without a rate the account-only part is reported as unpriced.
        #expect(CostCalculator.cost(merged, book: book).unpricedTokens == 3_000_000)
    }

    @Test func feesAndFormatting() {
        #expect(SubscriptionFees.defaultFee(agent: .claude, plan: "Max 5x") == 100)
        #expect(SubscriptionFees.defaultFee(agent: .claude, plan: "Max 20x") == 200)
        #expect(SubscriptionFees.defaultFee(agent: .codex, plan: "Plus") == 20)
        #expect(SubscriptionFees.defaultFee(agent: .codex, plan: nil) == nil)
        #expect(SubscriptionFees.defaultFee(agent: .antigravity, plan: "Pro") == 19.99)
        #expect(SubscriptionFees.defaultFee(agent: .antigravity, plan: nil) == 19.99)
        #expect(SubscriptionFees.defaultFee(agent: .antigravity, plan: "Plus") == 4.99)
        #expect(SubscriptionFees.defaultFee(agent: .antigravity, plan: "Ultra") == 99.99)
        #expect(ClaudeCredentials(accessToken: "x", subscriptionType: "max", rateLimitTier: "default_claude_max_5x").planName == "Max 5x")
        #expect(TokenFormat.usd(2510.14) == "$2,510")
        #expect(TokenFormat.usd(48.57, estimated: true) == "~$48.6")
        #expect(TokenFormat.usd(0.4) == "$0.40")
    }

    @Test func storeKeepsOnlyEdits() {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tb-prices-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = PriceStore(url: url)
        var edited = PriceBook.defaults
        edited.models[0].input = 99
        store.save(edited)
        #expect(store.load().models[0].input == 99)
        store.save(.defaults)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(store.load() == .defaults)
    }
}
