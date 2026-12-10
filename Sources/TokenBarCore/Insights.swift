import Foundation

/// An agent's usage with the rate that prices its account-only tokens.
public typealias PricedUsage = (agent: AgentID, usage: AgentUsage, accountOnlyRate: Double?)

extension QuotaWindow {
    /// The window's length, from its label ("5 小时", "每周", "Gemini · 每周").
    public var durationMinutes: Int? {
        let l = label
        if l.contains("5 小时") { return 300 }
        if l.contains("每周") { return 10_080 }
        if l.contains("每天") { return 1440 }
        if l.contains("每月") { return 43_200 }
        if let range = l.range(of: #"(\d+) 小时"#, options: .regularExpression) {
            return Int(l[range].split(separator: " ")[0]).map { $0 * 60 }
        }
        if let range = l.range(of: #"(\d+) 天"#, options: .regularExpression) {
            return Int(l[range].split(separator: " ")[0]).map { $0 * 1440 }
        }
        return nil
    }

    /// When the current window started (reset time minus its length).
    public var startsAt: Date? {
        guard let resetsAt, let minutes = durationMinutes else { return nil }
        return resetsAt.addingTimeInterval(-Double(minutes) * 60)
    }
}

/// Whether a quota window will run out before it resets, at the pace so far.
public struct QuotaPace: Equatable, Sendable {
    /// Share of the window that has passed, 0...1.
    public var elapsed: Double
    /// Used share at reset if usage keeps its pace (percent, may exceed 100).
    public var projectedPercent: Double
    /// Seconds until 100% at the current pace, when that comes before the reset.
    public var exhaustsIn: TimeInterval?

    public static func of(_ window: QuotaWindow, now: Date = Date()) -> QuotaPace? {
        guard let resetsAt = window.resetsAt, let minutes = window.durationMinutes, resetsAt > now else { return nil }
        let length = Double(minutes) * 60
        let elapsedSeconds = max(0, length - resetsAt.timeIntervalSince(now))
        let elapsed = min(1, elapsedSeconds / length)
        guard elapsed > 0.02, window.usedPercent > 0 else {
            return QuotaPace(elapsed: elapsed, projectedPercent: window.usedPercent, exhaustsIn: nil)
        }
        let perSecond = window.usedPercent / elapsedSeconds
        let projected = window.usedPercent + perSecond * resetsAt.timeIntervalSince(now)
        var exhausts: TimeInterval?
        if projected > 100, window.usedPercent < 100 {
            exhausts = (100 - window.usedPercent) / perSecond
        }
        return QuotaPace(elapsed: elapsed, projectedPercent: projected, exhaustsIn: exhausts)
    }

    public var text: String {
        if let exhaustsIn {
            return "按当前速度，约 \(Self.duration(exhaustsIn))后用完"
        }
        return "按当前速度，重置前约用到 \(Int(min(100, projectedPercent).rounded()))%"
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds)
        if s >= 86_400 { return "\(s / 86_400) 天 \(s % 86_400 / 3600) 小时" }
        if s >= 3600 { return "\(s / 3600) 小时 \(s % 3600 / 60) 分" }
        return "\(max(1, s / 60)) 分钟"
    }
}

/// Cost by kind of token.
public struct TokenTypeSplit: Equatable, Sendable {
    public var input = 0.0, cacheWrite = 0.0, cacheRead = 0.0, output = 0.0, accountOnly = 0.0
    public var inputTokens = 0, cacheWriteTokens = 0, cacheReadTokens = 0, outputTokens = 0, accountOnlyTokens = 0

    public init() {}

    public var total: Double { input + cacheWrite + cacheRead + output + accountOnly }

    /// (label, tokens, usd) for display, largest cost first.
    public var rows: [(label: String, tokens: Int, usd: Double)] {
        [("输入", inputTokens, input), ("缓存写入", cacheWriteTokens, cacheWrite), ("缓存读取", cacheReadTokens, cacheRead),
         ("输出", outputTokens, output), ("账号估算", accountOnlyTokens, accountOnly)]
            .filter { $0.1 > 0 }
            .sorted { $0.2 > $1.2 }
    }
}

/// One model's usage over a period.
public struct ModelUsage: Identifiable, Sendable {
    public var id: String { model }
    public var model: String
    public var agent: AgentID
    public var tokens: TokenCounts
    public var usd: Double
    public var estimated: Bool
}

public enum Insights {
    static func days(_ usage: AgentUsage, _ range: ClosedRange<DayKey>?) -> [(DayKey, DayUsage)] {
        usage.days.filter { entry in range.map { $0.contains(entry.key) } ?? true }.map { ($0.key, $0.value) }
    }

    /// Tokens and USD per day for `range`, every day included (zeros too).
    public static func dailySeries(_ usages: [PricedUsage], range: ClosedRange<DayKey>, book: PriceBook,
                                   includeCacheRead: Bool = true, calendar: Calendar = .current) -> [(day: DayKey, tokens: Int, usd: Double)] {
        var out: [(DayKey, Int, Double)] = []
        var date = range.lowerBound.date(in: calendar)
        let end = range.upperBound
        var guardCount = 0
        while true {
            let day = DayKey(date, calendar: calendar)
            if day > end || guardCount > 400 { break }
            var tokens = 0
            var usd = 0.0
            for (agent, usage, rate) in usages {
                tokens += usage.tokens(on: day).total(includeCacheRead: includeCacheRead)
                usd += CostCalculator.cost(usage, days: day...day, book: book, accountOnlyRate: agent == .codex ? rate : nil).usd
            }
            out.append((day, tokens, usd))
            date = calendar.date(byAdding: .day, value: 1, to: date) ?? date.addingTimeInterval(86_400)
            guardCount += 1
        }
        return out
    }

    /// Usage per model (variants merged) over `range`, most expensive first.
    public static func byModel(_ usages: [PricedUsage], range: ClosedRange<DayKey>?, book: PriceBook) -> [ModelUsage] {
        var acc: [String: ModelUsage] = [:]
        for (agent, usage, rate) in usages {
            for (_, day) in days(usage, range) {
                for (key, counts) in day.byModel {
                    let name = key == AgentUsage.accountOnlyModel ? "账号记录（估算）" : PriceVariant.baseModel(key)
                    var usd = 0.0
                    var estimated = false
                    if counts.unattributed > 0, let rate {
                        usd += Double(counts.unattributed) * rate
                        estimated = true
                    }
                    if let price = book.price(for: key) { usd += price.cost(counts) }
                    let id = "\(agent.rawValue)|\(name)"
                    var m = acc[id] ?? ModelUsage(model: name, agent: agent, tokens: .zero, usd: 0, estimated: false)
                    m.tokens += counts
                    m.usd += usd
                    m.estimated = m.estimated || estimated
                    acc[id] = m
                }
            }
        }
        return acc.values.sorted { $0.usd != $1.usd ? $0.usd > $1.usd : $0.tokens.total > $1.tokens.total }
    }

    /// Cost split into input, cache writes, cache reads and output.
    public static func byType(_ usages: [PricedUsage], range: ClosedRange<DayKey>?, book: PriceBook) -> TokenTypeSplit {
        var split = TokenTypeSplit()
        for (_, usage, rate) in usages {
            for (_, day) in days(usage, range) {
                for (key, t) in day.byModel {
                    if t.unattributed > 0 {
                        split.accountOnlyTokens += t.unattributed
                        split.accountOnly += Double(t.unattributed) * (rate ?? 0)
                    }
                    split.inputTokens += t.input
                    split.cacheWriteTokens += t.cacheWrite
                    split.cacheReadTokens += t.cacheRead
                    split.outputTokens += t.output
                    guard let p = book.price(for: key) else { continue }
                    let w1h = min(t.cacheWrite1h, t.cacheWrite)
                    split.input += Double(t.input) * p.input / 1e6
                    split.cacheWrite += (Double(t.cacheWrite - w1h) * p.cacheWrite5m + Double(w1h) * p.cacheWrite1h) / 1e6
                    split.cacheRead += Double(t.cacheRead) * p.cacheRead / 1e6
                    split.output += Double(t.output) * p.output / 1e6
                }
            }
        }
        return split
    }

    /// Tokens and cost from the day a quota window started through today.
    /// Daily totals, so a 5-hour window counts the whole day: an estimate.
    public static func windowSpend(_ usages: [PricedUsage], window: QuotaWindow, book: PriceBook,
                                   now: Date = Date(), calendar: Calendar = .current) -> (tokens: Int, cost: CostSummary)? {
        guard let start = window.startsAt else { return nil }
        let range = DayKey(start, calendar: calendar)...DayKey(now, calendar: calendar)
        guard range.lowerBound <= range.upperBound else { return nil }
        var tokens = 0
        var cost = CostSummary()
        for (agent, usage, rate) in usages {
            tokens += usage.tokens(from: range.lowerBound, through: range.upperBound).total
            cost = cost + CostCalculator.cost(usage, days: range, book: book, accountOnlyRate: agent == .codex ? rate : nil)
        }
        return (tokens, cost)
    }

    /// USD of the last `count` windows of this length (oldest first, the
    /// current one last), by day. Only for windows of a day or longer.
    public static func recentWindows(_ usages: [PricedUsage], window: QuotaWindow, count: Int = 8, book: PriceBook,
                                     calendar: Calendar = .current) -> [(start: DayKey, usd: Double)] {
        guard let start = window.startsAt, let minutes = window.durationMinutes, minutes >= 1440 else { return [] }
        var out: [(DayKey, Double)] = []
        for k in stride(from: count - 1, through: 0, by: -1) {
            // By whole days: a window owns the days from its start day up to
            // the day before the next window starts.
            let s = start.addingTimeInterval(-Double(k * minutes) * 60)
            let next = s.addingTimeInterval(Double(minutes) * 60)
            let last = k == 0 ? next : (calendar.date(byAdding: .day, value: -1, to: next) ?? next)
            let lower = DayKey(s, calendar: calendar)
            let upper = max(lower, DayKey(last, calendar: calendar))
            let range = lower...upper
            var usd = 0.0
            for (agent, usage, rate) in usages {
                usd += CostCalculator.cost(usage, days: range, book: book, accountOnlyRate: agent == .codex ? rate : nil).usd
            }
            out.append((range.lowerBound, usd))
        }
        return out
    }
}
