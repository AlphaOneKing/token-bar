import Foundation

/// The AI coding agents Token bar knows how to read.
public enum AgentID: String, CaseIterable, Codable, Sendable, Identifiable, Hashable {
    case claude
    case codex
    case antigravity

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    public var shortName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .antigravity: return "Antigravity"
        }
    }

    /// Whether Token bar can read this agent's token history from disk.
    /// Antigravity keeps none in a readable form.
    public var hasLocalTokenLogs: Bool {
        self != .antigravity
    }
}

/// Token counts for one request, one day, or any sum of them.
///
/// `input` never includes cached tokens: cache reads and cache writes are kept
/// apart so the UI can show or hide them. `reasoning` is informational only and
/// is already part of `output`.
public struct TokenCounts: Codable, Sendable, Hashable {
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheWrite: Int
    public var reasoning: Int
    /// Tokens known only as a total, with no input/output/cache split: the
    /// part of an account-level daily figure (Codex) that local logs do not
    /// cover. Counted in every total.
    public var unattributed: Int
    /// The part of `cacheWrite` written with a 1-hour lifetime (Claude),
    /// which is priced higher than the default 5 minutes.
    public var cacheWrite1h: Int

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheWrite: Int = 0, reasoning: Int = 0, unattributed: Int = 0, cacheWrite1h: Int = 0) {
        self.cacheWrite1h = cacheWrite1h
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheWrite = cacheWrite
        self.reasoning = reasoning
        self.unattributed = unattributed
    }

    public static let zero = TokenCounts()

    /// Everything the provider counted, cache reads included.
    public var total: Int { input + output + cacheRead + cacheWrite + unattributed }

    public func total(includeCacheRead: Bool) -> Int {
        includeCacheRead ? total : input + output + cacheWrite + unattributed
    }

    public static func + (lhs: TokenCounts, rhs: TokenCounts) -> TokenCounts {
        TokenCounts(
            input: lhs.input + rhs.input,
            output: lhs.output + rhs.output,
            cacheRead: lhs.cacheRead + rhs.cacheRead,
            cacheWrite: lhs.cacheWrite + rhs.cacheWrite,
            reasoning: lhs.reasoning + rhs.reasoning,
            unattributed: lhs.unattributed + rhs.unattributed,
            cacheWrite1h: lhs.cacheWrite1h + rhs.cacheWrite1h
        )
    }

    public static func += (lhs: inout TokenCounts, rhs: TokenCounts) {
        lhs = lhs + rhs
    }
}

/// A calendar day in the user's local time zone, packed as yyyymmdd.
public struct DayKey: Hashable, Comparable, Sendable, CustomStringConvertible {
    public let packed: Int32

    public init(year: Int, month: Int, day: Int) {
        packed = Int32(year * 10_000 + month * 100 + day)
    }

    public init(_ date: Date, calendar: Calendar) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    public var year: Int { Int(packed) / 10_000 }
    public var month: Int { Int(packed) / 100 % 100 }
    public var day: Int { Int(packed) % 100 }

    public func date(in calendar: Calendar) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day)) ?? Date(timeIntervalSince1970: 0)
    }

    public var description: String {
        String(format: "%04d-%02d-%02d", year, month, day)
    }

    public static func < (lhs: DayKey, rhs: DayKey) -> Bool {
        lhs.packed < rhs.packed
    }
}

/// One usage event read from a log, already bucketed into a local day.
public struct UsageRecord: Sendable, Hashable {
    public var day: DayKey
    public var model: String
    public var tokens: TokenCounts
    /// Records sharing a key are the same request seen twice (for example a
    /// resumed Claude Code session copies earlier messages). Only the largest
    /// copy is counted. `nil` means the record is never deduplicated.
    public var dedupeKey: UInt64?

    public init(day: DayKey, model: String, tokens: TokenCounts, dedupeKey: UInt64? = nil) {
        self.day = day
        self.model = model
        self.tokens = tokens
        self.dedupeKey = dedupeKey
    }
}

public struct DayUsage: Sendable, Hashable {
    public var tokens: TokenCounts
    public var byModel: [String: TokenCounts]

    public init(tokens: TokenCounts = .zero, byModel: [String: TokenCounts] = [:]) {
        self.tokens = tokens
        self.byModel = byModel
    }

    public mutating func add(_ counts: TokenCounts, model: String) {
        tokens += counts
        byModel[model, default: .zero] += counts
    }
}

/// Daily usage for one agent (or several agents merged together).
public struct AgentUsage: Sendable {
    public var days: [DayKey: DayUsage]

    public init(days: [DayKey: DayUsage] = [:]) {
        self.days = days
    }

    public var isEmpty: Bool { days.isEmpty }

    public var allTime: TokenCounts {
        days.values.reduce(TokenCounts.zero) { $0 + $1.tokens }
    }

    public func tokens(on day: DayKey) -> TokenCounts {
        days[day]?.tokens ?? .zero
    }

    public func tokens(from start: DayKey, through end: DayKey) -> TokenCounts {
        var sum = TokenCounts.zero
        for (day, usage) in days where day >= start && day <= end {
            sum += usage.tokens
        }
        return sum
    }

    public func dailyTotals(includeCacheRead: Bool) -> [DayKey: Int] {
        days.mapValues { $0.tokens.total(includeCacheRead: includeCacheRead) }
    }

    /// Raises each day to an account-level daily total (`history`, days up to
    /// and including `asOf`), adding the missing part as `unattributed`. A
    /// day where local logs already show as much or more is left alone, so
    /// the rule per day is max(account, local) and local detail is kept.
    public func raised(toAccountTotals history: [DayKey: Int], through asOf: DayKey?) -> AgentUsage {
        var result = self
        for (day, total) in history where asOf.map({ day <= $0 }) ?? true {
            let local = result.days[day]?.tokens.total ?? 0
            guard total > local else { continue }
            var d = result.days[day] ?? DayUsage()
            d.add(TokenCounts(unattributed: total - local), model: AgentUsage.accountOnlyModel)
            result.days[day] = d
        }
        return result
    }

    /// The model name under which account-only tokens are filed.
    public static let accountOnlyModel = "账号记录（本机日志之外）"

    public func merged(with other: AgentUsage) -> AgentUsage {
        var result = self
        for (day, usage) in other.days {
            var d = result.days[day] ?? DayUsage()
            for (model, counts) in usage.byModel {
                d.add(counts, model: model)
            }
            result.days[day] = d
        }
        return result
    }
}

/// The result of one scan of all local logs.
public struct UsageSnapshot: Sendable {
    public var agents: [AgentID: AgentUsage]
    /// The newest rate-limit snapshot Codex wrote into its session logs.
    public var codexLogRateLimits: CodexRateLimitSnapshot?
    public var scannedAt: Date
    public var fileCount: Int

    public init(agents: [AgentID: AgentUsage] = [:], codexLogRateLimits: CodexRateLimitSnapshot? = nil, scannedAt: Date = .distantPast, fileCount: Int = 0) {
        self.agents = agents
        self.codexLogRateLimits = codexLogRateLimits
        self.scannedAt = scannedAt
        self.fileCount = fileCount
    }

    public static let empty = UsageSnapshot()

    public func usage(for agent: AgentID) -> AgentUsage {
        agents[agent] ?? AgentUsage()
    }

    public func combined(_ ids: [AgentID]) -> AgentUsage {
        if ids.count == 1, let only = ids.first { return usage(for: only) }
        return ids.reduce(AgentUsage()) { $0.merged(with: usage(for: $1)) }
    }
}
