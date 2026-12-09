import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Codex's account-level daily token totals: every device and surface (CLI,
/// desktop app, IDE extension, cloud tasks), the same data as Codex's own
/// usage heatmap. Local rollout logs only cover this Mac and are pruned, so
/// these fill in the rest.
///
/// Source: `GET /backend-api/wham/profiles/me` → `stats.daily_usage_buckets
/// [{start_date, tokens}]` (about a year), `metadata.stats_as_of` (the last
/// complete day). The profile's name and picture in the same answer are
/// not kept.
public struct CodexUsageHistory: Codable, Sendable, Equatable {
    /// "yyyy-MM-dd" → tokens.
    public var days: [String: Int]
    public var statsAsOf: String?
    public var fetchedAt: Date

    public init(days: [String: Int], statsAsOf: String?, fetchedAt: Date) {
        self.days = days
        self.statsAsOf = statsAsOf
        self.fetchedAt = fetchedAt
    }

    static let url = URL(string: "https://chatgpt.com/backend-api/wham/profiles/me")!

    public static func parse(json: [String: Any], now: Date = Date()) -> CodexUsageHistory? {
        guard let stats = json["stats"] as? [String: Any],
              let buckets = stats["daily_usage_buckets"] as? [Any] else { return nil }
        var days: [String: Int] = [:]
        for case let bucket as [String: Any] in buckets {
            guard let date = bucket["start_date"] as? String, dayKey(date) != nil,
                  let tokens = Num.int(bucket["tokens"]), tokens >= 0 else { continue }
            days[date, default: 0] += tokens
        }
        let asOf = (json["metadata"] as? [String: Any])?["stats_as_of"] as? String
        return CodexUsageHistory(days: days, statsAsOf: asOf.flatMap { dayKey($0) != nil ? $0 : nil }, fetchedAt: now)
    }

    public var dayTotals: [DayKey: Int] {
        var out: [DayKey: Int] = [:]
        for (date, tokens) in days {
            if let key = Self.dayKey(date) { out[key, default: 0] += tokens }
        }
        return out
    }

    /// The last day the account figures are complete for. Without one,
    /// days before the fetch day count as complete.
    public func completeThrough(calendar: Calendar = .current) -> DayKey? {
        if let asOf = statsAsOf { return Self.dayKey(asOf) }
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: fetchedAt) else { return nil }
        return DayKey(yesterday, calendar: calendar)
    }

    static func dayKey(_ text: String) -> DayKey? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        return DayKey(year: parts[0], month: parts[1], day: parts[2])
    }

    public func isStale(now: Date = Date(), maxAge: TimeInterval = 30 * 60) -> Bool {
        now.timeIntervalSince(fetchedAt) > maxAge
    }

    /// One read-only GET with the Codex login, as for the quota.
    public static func fetch(credentials: CodexCredentials, session: URLSession = .shared) async throws -> CodexUsageHistory {
        if credentials.isExpired {
            throw QuotaError.expired("Codex 的登录令牌已过期，运行一次 codex 就会自动续期")
        }
        let json = try await CodexQuotaClient.get(url, credentials: credentials, session: session)
        guard let history = parse(json: json) else { throw QuotaError.badResponse }
        return history
    }
}

/// Keeps the last account history on disk so the heatmap works offline.
public struct CodexHistoryStore: Sendable {
    public var url: URL

    public static var standard: CodexHistoryStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? HomeDirectory.url.appendingPathComponent("Library/Application Support")
        return CodexHistoryStore(url: base.appendingPathComponent("TokenBar/codex-usage-history.json"))
    }

    public func load() -> CodexUsageHistory? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(CodexUsageHistory.self, from: data)
    }

    public func save(_ history: CodexUsageHistory) {
        guard let data = try? JSONEncoder().encode(history) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

extension UsageSnapshot {
    /// Codex's local days raised to the account totals (see
    /// `AgentUsage.raised`). Other agents are untouched, so 全部 sums each
    /// day once.
    public func applying(_ history: CodexUsageHistory?, calendar: Calendar = .current) -> UsageSnapshot {
        guard let history, agents[.codex] != nil else { return self }
        var copy = self
        copy.agents[.codex] = usage(for: .codex).raised(toAccountTotals: history.dayTotals, through: history.completeThrough(calendar: calendar))
        return copy
    }
}
