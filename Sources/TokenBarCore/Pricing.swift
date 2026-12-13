import Foundation

/// API prices for one model family, in USD per million tokens.
public struct ModelPrice: Codable, Sendable, Hashable, Identifiable {
    /// Matched against the model id by longest prefix, e.g. "claude-sonnet-4-5"
    /// for "claude-sonnet-4-5-20250929". A variant such as
    /// "claude-opus-5-5 (fast)" has its own entry.
    public var prefix: String
    public var input: Double
    /// Cache writes with the default 5-minute lifetime (OpenAI: = input).
    public var cacheWrite5m: Double
    public var cacheWrite1h: Double
    public var cacheRead: Double
    public var output: Double

    public var id: String { prefix }

    public init(_ prefix: String, input: Double, write5m: Double, write1h: Double, read: Double, output: Double) {
        self.prefix = prefix
        self.input = input
        self.cacheWrite5m = write5m
        self.cacheWrite1h = write1h
        self.cacheRead = read
        self.output = output
    }

    /// OpenAI style: input, cached input, output; cache writes bill as input.
    public static func openAI(_ prefix: String, input: Double, cached: Double, output: Double) -> ModelPrice {
        ModelPrice(prefix, input: input, write5m: input, write1h: input, read: cached, output: output)
    }

    /// USD for these tokens. Account-only (unattributed) tokens are not priced here.
    public func cost(_ t: TokenCounts) -> Double {
        let write1h = min(t.cacheWrite1h, t.cacheWrite)
        let micro = Double(t.input) * input
            + Double(t.cacheWrite - write1h) * cacheWrite5m
            + Double(write1h) * cacheWrite1h
            + Double(t.cacheRead) * cacheRead
            + Double(t.output) * output
        return micro / 1_000_000
    }
}

/// Model-name variants for requests priced differently from the base rate.
public enum PriceVariant {
    public static let fast = " (fast)"
    public static let longPrompt = " (long)"
    public static let usOnly = " (us)"

    public static func key(model: String, fast isFast: Bool = false, usOnly isUS: Bool = false, longPrompt isLong: Bool = false) -> String {
        var key = model
        if isFast { key += fast }
        if isLong { key += longPrompt }
        if isUS { key += usOnly }
        return key
    }

    /// Models whose price steps up for long prompts.
    public static func hasLongPromptTier(_ model: String) -> Bool {
        let m = model.lowercased()
        return m.hasPrefix("claude-haiku-5-5") || m.hasPrefix("gpt-5.5")
    }

    /// The model name without variant suffixes, for display.
    public static func baseModel(_ key: String) -> String {
        var m = key
        for suffix in [usOnly, longPrompt, fast] where m.hasSuffix(suffix) { m = String(m.dropLast(suffix.count)) }
        return m
    }
}

public struct PriceBook: Codable, Sendable, Equatable {
    public var models: [ModelPrice]

    public init(models: [ModelPrice]) { self.models = models }

    /// Official list prices as of December 2026 (USD per million tokens).
    /// Anthropic: platform.claude.com/docs/en/about-claude/pricing.
    /// OpenAI: developers.openai.com/api/docs/pricing.
    public static let defaults = PriceBook(models: [
        // Anthropic: input, 5-minute write, 1-hour write, cache read, output.
        ModelPrice("claude-fable-5-2", input: 8, write5m: 10, write1h: 16, read: 0.20, output: 40),
        ModelPrice("claude-mythos-5-2", input: 8, write5m: 10, write1h: 16, read: 0.20, output: 40),
        ModelPrice("claude-fable-5-1", input: 10, write5m: 12.5, write1h: 20, read: 0.25, output: 50),
        ModelPrice("claude-mythos-5-1", input: 10, write5m: 12.5, write1h: 20, read: 0.25, output: 50),
        ModelPrice("claude-fable-5", input: 10, write5m: 12.5, write1h: 20, read: 1, output: 50),
        ModelPrice("claude-mythos-5", input: 10, write5m: 12.5, write1h: 20, read: 1, output: 50),
        ModelPrice("claude-opus-5-5", input: 4, write5m: 5, write1h: 8, read: 0.20, output: 20),
        ModelPrice("claude-opus-5", input: 5, write5m: 6.25, write1h: 10, read: 0.50, output: 25),
        ModelPrice("claude-opus-4-8", input: 5, write5m: 6.25, write1h: 10, read: 0.50, output: 25),
        ModelPrice("claude-opus-4-7", input: 5, write5m: 6.25, write1h: 10, read: 0.50, output: 25),
        ModelPrice("claude-opus-4-6", input: 5, write5m: 6.25, write1h: 10, read: 0.50, output: 25),
        ModelPrice("claude-opus-4-5", input: 5, write5m: 6.25, write1h: 10, read: 0.50, output: 25),
        ModelPrice("claude-opus-4-1", input: 15, write5m: 18.75, write1h: 30, read: 1.50, output: 75),
        ModelPrice("claude-opus-4", input: 15, write5m: 18.75, write1h: 30, read: 1.50, output: 75),
        ModelPrice("claude-sonnet-5-5", input: 2, write5m: 2.5, write1h: 4, read: 0.10, output: 10),
        ModelPrice("claude-sonnet-5", input: 2, write5m: 2.5, write1h: 4, read: 0.20, output: 10),
        ModelPrice("claude-sonnet-4-6", input: 3, write5m: 3.75, write1h: 6, read: 0.30, output: 15),
        ModelPrice("claude-sonnet-4-5", input: 3, write5m: 3.75, write1h: 6, read: 0.30, output: 15),
        ModelPrice("claude-sonnet-4", input: 3, write5m: 3.75, write1h: 6, read: 0.30, output: 15),
        ModelPrice("claude-haiku-5-5", input: 0.10, write5m: 0.125, write1h: 0.20, read: 0.01, output: 0.50),
        ModelPrice("claude-haiku-5-5 (long)", input: 0.50, write5m: 0.625, write1h: 1, read: 0.05, output: 2.50),
        ModelPrice("claude-haiku-4-5", input: 1, write5m: 1.25, write1h: 2, read: 0.10, output: 5),
        // Fast mode: fast input/output rates, cache rates with the model's
        // usual multipliers on top.
        ModelPrice("claude-opus-5-5 (fast)", input: 8, write5m: 10, write1h: 16, read: 0.40, output: 40),
        ModelPrice("claude-fable-5-2 (fast)", input: 16, write5m: 20, write1h: 32, read: 0.40, output: 80),
        ModelPrice("claude-opus-5 (fast)", input: 10, write5m: 12.5, write1h: 20, read: 1, output: 50),
        // OpenAI: input, cached input, output.
        .openAI("gpt-6.2-astra", input: 8, cached: 0.40, output: 40),
        .openAI("gpt-6.2-sol", input: 2, cached: 0.10, output: 10),
        .openAI("gpt-6.1-sol", input: 2, cached: 0.10, output: 10),
        .openAI("gpt-6.1-terra", input: 0.50, cached: 0.025, output: 2.50),
        .openAI("gpt-6-astra", input: 10, cached: 1.00, output: 50),
        .openAI("gpt-6-luna", input: 0.05, cached: 0.005, output: 0.25),
        .openAI("gpt-5.5", input: 5, cached: 0.50, output: 30),
        // Google (ai.google.dev/gemini-api/docs/pricing, paid tier): input,
        // context caching, output (thinking included). Antigravity's routing
        // variants (e.g. gemini-4-hydrogen-tiered-high) match by prefix.
        .openAI("gemini-4-carbon", input: 4, cached: 0.20, output: 20),
        .openAI("gemini-4-argon", input: 4, cached: 0.20, output: 20),
        .openAI("gemini-4-neon", input: 3, cached: 0.15, output: 15),
        .openAI("gemini-4-hydrogen", input: 1.50, cached: 0.075, output: 7.50),
        .openAI("gemini-3.5-flash-lite", input: 0.30, cached: 0.03, output: 2.50),
        .openAI("gemini-3.1-flash-lite", input: 0.25, cached: 0.025, output: 1.50),
        .openAI("gpt-5.5 (long)", input: 10, cached: 1.00, output: 45),
    ])

    /// The price for a model key: " (us)" is stripped and adds 10%; the
    /// rest is matched by longest prefix, case-insensitively.
    public func price(for key: String) -> ModelPrice? {
        var name = key.lowercased()
        var multiplier = 1.0
        if name.hasSuffix(PriceVariant.usOnly) {
            name = String(name.dropLast(PriceVariant.usOnly.count))
            multiplier = 1.1
        }
        // A variant without its own entry falls back to the base model.
        var candidates = [name]
        let base = PriceVariant.baseModel(name)
        if base != name { candidates.append(base) }
        for candidate in candidates {
            if let match = models.filter({ candidate.hasPrefix($0.prefix.lowercased()) }).max(by: { $0.prefix.count < $1.prefix.count }) {
                guard multiplier != 1 else { return match }
                var scaled = match
                scaled.input *= multiplier; scaled.cacheWrite5m *= multiplier; scaled.cacheWrite1h *= multiplier
                scaled.cacheRead *= multiplier; scaled.output *= multiplier
                return scaled
            }
        }
        return nil
    }
}

/// The API-price equivalent of some usage.
public struct CostSummary: Sendable, Equatable {
    public var usd: Double = 0
    /// The part of `usd` estimated from account-only totals.
    public var estimatedUSD: Double = 0
    /// Tokens of models without a price (not in `usd`).
    public var unpricedTokens: Int = 0
    /// Per model (variants merged): tokens and USD.
    public var byModel: [String: (tokens: Int, usd: Double)] = [:]

    public var isEstimated: Bool { estimatedUSD > 0 }

    public init() {}

    public static func == (a: CostSummary, b: CostSummary) -> Bool {
        a.usd == b.usd && a.estimatedUSD == b.estimatedUSD && a.unpricedTokens == b.unpricedTokens
            && a.byModel.mapValues(\.tokens) == b.byModel.mapValues(\.tokens)
    }

    public static func + (a: CostSummary, b: CostSummary) -> CostSummary {
        var out = a
        out.usd += b.usd
        out.estimatedUSD += b.estimatedUSD
        out.unpricedTokens += b.unpricedTokens
        for (model, value) in b.byModel {
            let old = out.byModel[model] ?? (0, 0)
            out.byModel[model] = (old.tokens + value.tokens, old.usd + value.usd)
        }
        return out
    }
}

public enum CostCalculator {
    /// Cost of `usage` on days in `range` (all days when nil).
    /// `accountOnlyRate` prices unattributed tokens (USD per token); without
    /// one they count as unpriced.
    public static func cost(_ usage: AgentUsage, days range: ClosedRange<DayKey>? = nil,
                            book: PriceBook, accountOnlyRate: Double? = nil) -> CostSummary {
        var out = CostSummary()
        for (day, dayUsage) in usage.days where range.map({ $0.contains(day) }) ?? true {
            for (key, counts) in dayUsage.byModel {
                let display = PriceVariant.baseModel(key)
                let priced = counts.total - counts.unattributed
                if counts.unattributed > 0 {
                    if let rate = accountOnlyRate {
                        let usd = Double(counts.unattributed) * rate
                        out.usd += usd
                        out.estimatedUSD += usd
                        add(&out, AgentUsage.accountOnlyModel, counts.unattributed, usd)
                    } else {
                        out.unpricedTokens += counts.unattributed
                    }
                }
                guard priced > 0 else { continue }
                if let price = book.price(for: key) {
                    let usd = price.cost(counts)
                    out.usd += usd
                    add(&out, display, priced, usd)
                } else {
                    out.unpricedTokens += priced
                    add(&out, display, priced, 0)
                }
            }
        }
        return out
    }

    static func add(_ out: inout CostSummary, _ model: String, _ tokens: Int, _ usd: Double) {
        let old = out.byModel[model] ?? (0, 0)
        out.byModel[model] = (old.tokens + tokens, old.usd + usd)
    }

    /// USD per token over the last `days` days that have local detail (no
    /// account-only tokens), or over all of them when fewer exist.
    public static func blendedRate(_ usage: AgentUsage, book: PriceBook, days: Int = 30) -> Double? {
        let detailed = usage.days.filter { $0.value.tokens.unattributed == 0 && $0.value.tokens.total > 0 }
            .keys.sorted().suffix(days)
        guard let first = detailed.first, let last = detailed.last else { return nil }
        var tokens = 0
        var usd = 0.0
        for day in detailed {
            for (key, counts) in usage.days[day]?.byModel ?? [:] {
                guard let price = book.price(for: key) else { continue }
                tokens += counts.total
                usd += price.cost(counts)
            }
        }
        _ = (first, last)
        return tokens > 0 ? usd / Double(tokens) : nil
    }
}

/// ChatGPT plans as the Codex API names them, shown with OpenAI's names.
/// `plan_type` (and the id_token's chatgpt_plan_type) says "prolite" for
/// Pro 100 but only "pro" for both Pro 200 and Pro 500, so the user can
/// pick the Pro tier in settings.
public enum CodexPlan {
    public enum ProTier: String, CaseIterable, Sendable, Identifiable {
        case auto, pro100, pro200, pro500
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .auto: return "自动"
            case .pro100: return "Pro 100"
            case .pro200: return "Pro 200"
            case .pro500: return "Pro 500"
            }
        }
        /// Usage relative to Plus as reported by the press (OpenAI publishes
        /// no figures); Pro 200 dropped from 20x to 10x on 2026-10-30.
        public var plusMultiple: Int? {
            switch self {
            case .auto: return nil
            case .pro100: return 5
            case .pro200: return 10
            case .pro500: return 25
            }
        }
        public static func of(planName: String?) -> ProTier? {
            switch planName {
            case "Pro 100": return .pro100
            case "Pro 200": return .pro200
            case "Pro 500": return .pro500
            default: return nil
            }
        }
    }

    /// "prolite" → "Pro 100", "plus" → "Plus", "team" → "Business"…; a bare
    /// "pro" becomes the chosen tier, or "Pro" when left on 自动.
    public static func displayName(raw: String?, tier: ProTier = .auto) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        let id = raw.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: " ", with: "")
        switch id {
        case "prolite", "pro100": return "Pro 100"
        case "pro200": return "Pro 200"
        case "pro500": return "Pro 500"
        case "pro": return tier == .auto ? "Pro" : tier.title
        case "plus": return "Plus"
        case "go": return "Go"
        case "free": return "Free"
        case "team", "business": return "Business"
        case "enterprise": return "Enterprise"
        case "edu": return "Edu"
        default: return raw.capitalized
        }
    }
}

/// Monthly subscription fees (USD) for detected plans.
public enum SubscriptionFees {
    /// claude.com/pricing and chatgpt.com/pricing, December 2026.
    public static func defaultFee(agent: AgentID, plan: String?) -> Double? {
        if agent == .antigravity {
            // Google AI plans (gemini.google subscriptions page, December 2026).
            // Antigravity reports "Pro" for Google AI Pro; with no plan read
            // yet, AI Pro is assumed.
            let p = (plan ?? "pro").lowercased()
            if p.contains("ultra") { return p.contains("20x") ? 199.99 : 99.99 }
            if p.contains("plus") { return 4.99 }
            return 19.99
        }
        guard let plan = plan?.lowercased() else { return nil }
        switch agent {
        case .claude:
            if plan.contains("20x") || plan.contains("ultra") { return 200 }
            if plan.contains("max") { return 100 }
            if plan.contains("pro") { return 20 }
            return nil
        case .codex:
            if plan.contains("plus") { return 20 }
            if plan.contains("go") { return 8 }
            if plan.contains("pro 100") || plan.contains("prolite") { return 100 }
            if plan.contains("pro 500") { return 500 }
            // Pro 200, and a bare "pro" (200 or 500; 200 is the usual one).
            if plan.contains("pro") { return 200 }
            return nil
        case .antigravity:
            return nil
        }
    }
}

/// The user's edited price table, if any (Application Support JSON).
public struct PriceStore: Sendable {
    public var url: URL

    public static var standard: PriceStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? HomeDirectory.url.appendingPathComponent("Library/Application Support")
        return PriceStore(url: base.appendingPathComponent("TokenBar/prices.json"))
    }

    public func load() -> PriceBook {
        guard let data = try? Data(contentsOf: url),
              let book = try? JSONDecoder().decode(PriceBook.self, from: data),
              !book.models.isEmpty else { return .defaults }
        return book
    }

    public func save(_ book: PriceBook) {
        if book == .defaults { reset(); return }
        guard let data = try? JSONEncoder().encode(book) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    public func reset() {
        try? FileManager.default.removeItem(at: url)
    }
}
