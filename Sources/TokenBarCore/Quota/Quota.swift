import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// One rate-limit window, e.g. "5 小时" at 42% used.
public struct QuotaWindow: Sendable, Hashable, Identifiable {
    public var id: String
    public var label: String
    /// 0...100
    public var usedPercent: Double
    public var resetsAt: Date?

    public init(id: String, label: String, usedPercent: Double, resetsAt: Date?) {
        self.id = id
        self.label = label
        self.usedPercent = max(0, min(100, usedPercent))
        self.resetsAt = resetsAt
    }

    public var remainingPercent: Double { max(0, 100 - usedPercent) }

    public static func label(minutes: Int?) -> String {
        guard let m = minutes, m > 0 else { return "额度" }
        switch m {
        case 300: return "5 小时"
        case 1440: return "每天"
        case 10_080: return "每周"
        case 43_200, 44_640: return "每月"
        default:
            if m % 1440 == 0 { return "\(m / 1440) 天" }
            if m % 60 == 0 { return "\(m / 60) 小时" }
            return "\(m) 分钟"
        }
    }
}

/// A usage-limit reset the account holds ("重置卡"), e.g. a Codex full
/// reset or a Claude Code Fable reset. Token bar only reads these.
public struct ResetCredit: Sendable, Hashable {
    public enum Kind: String, Sendable {
        /// Clears the 5-hour and weekly limits.
        case full
        /// Claude Code: gives back only what Fable used this week.
        case fable
    }

    public var kind: Kind
    /// Resets left on this card; 0 for a card that has been used up.
    public var count: Int
    public var expiresAt: Date?
    public var title: String?
    /// The vendor's own description, shown in the tooltip.
    public var detail: String?
    /// Which limits it clears, e.g. ["five_hour", "seven_day"] (Claude).
    public var clears: [String]

    public init(kind: Kind, count: Int, expiresAt: Date?, title: String? = nil, detail: String? = nil, clears: [String] = []) {
        self.kind = kind
        self.count = count
        self.expiresAt = expiresAt
        self.title = title
        self.detail = detail
        self.clears = clears
    }
}

/// Prepaid credits on a Codex (ChatGPT) account, from `credits` in
/// `/wham/usage`: `{has_credits, unlimited, balance: "123.45",
/// approx_local_messages: [min, max], approx_cloud_messages: [min, max],
/// overage_limit_reached}`.
public struct CreditBalance: Sendable, Equatable {
    public var balance: Double?
    public var unlimited: Bool
    public var hasCredits: Bool
    public var localMessages: ClosedRange<Int>?
    public var cloudMessages: ClosedRange<Int>?
    public var limitReached: Bool

    public init(balance: Double?, unlimited: Bool = false, hasCredits: Bool = false,
                localMessages: ClosedRange<Int>? = nil, cloudMessages: ClosedRange<Int>? = nil, limitReached: Bool = false) {
        self.balance = balance
        self.unlimited = unlimited
        self.hasCredits = hasCredits
        self.localMessages = localMessages
        self.cloudMessages = cloudMessages
        self.limitReached = limitReached
    }

    /// Shown only when the account actually has credits.
    public var isShown: Bool { unlimited || hasCredits || (balance ?? 0) > 0 }

    /// "余额 1,234.56", or "无限".
    public var summary: String {
        unlimited ? "无限" : "余额 " + MoneyFormat.amount(balance ?? 0)
    }

    static func parse(_ value: Any?) -> CreditBalance? {
        guard let block = value as? [String: Any] else { return nil }
        func range(_ v: Any?) -> ClosedRange<Int>? {
            let numbers = ((v as? [Any]) ?? []).compactMap { Num.double($0) }.map { Int($0.rounded()) }
            guard let low = numbers.min(), let high = numbers.max() else { return Num.double(v).map { Int($0)...Int($0) } }
            return low...high
        }
        let credits = CreditBalance(
            balance: Num.double(block["balance"]),
            unlimited: (block["unlimited"] as? Bool) ?? false,
            hasCredits: (block["has_credits"] as? Bool) ?? false,
            localMessages: range(block["approx_local_messages"]),
            cloudMessages: range(block["approx_cloud_messages"]),
            limitReached: (block["overage_limit_reached"] as? Bool) ?? false)
        return credits.isShown ? credits : nil
    }
}

/// Claude "extra usage" (pay-as-you-go beyond the plan), from `extra_usage`
/// in `/api/oauth/usage`: `{is_enabled, monthly_limit, used_credits,
/// utilization, currency, decimal_places, spend_limit_reached, ...}`.
/// Amounts come in minor units (cents unless decimal_places says otherwise).
public struct ExtraUsage: Sendable, Equatable {
    public var used: Double
    public var limit: Double?
    public var utilization: Double?
    public var currency: String

    public init(used: Double, limit: Double?, utilization: Double? = nil, currency: String = "USD") {
        self.used = used
        self.limit = limit
        self.utilization = utilization
        self.currency = currency
    }

    /// 0...1 for the bar.
    public var fraction: Double? {
        if let utilization { return min(max(utilization / 100, 0), 1) }
        guard let limit, limit > 0 else { return nil }
        return min(max(used / limit, 0), 1)
    }

    /// "$12.34 / $50.00", or "$12.34" without a limit.
    public var summary: String {
        let used = MoneyFormat.currency(self.used, code: currency)
        guard let limit else { return used }
        return used + " / " + MoneyFormat.currency(limit, code: currency)
    }

    static func parse(_ value: Any?) -> ExtraUsage? {
        guard let block = value as? [String: Any], (block["is_enabled"] as? Bool) == true else { return nil }
        let currency = (block["currency"] as? String).map { $0.uppercased() } ?? "USD"
        // Amounts are in minor units; decimal_places says how many (2 when absent).
        let scale = pow(10, Num.double(block["decimal_places"]) ?? 2)
        return ExtraUsage(
            used: (Num.double(block["used_credits"]) ?? 0) / scale,
            limit: Num.double(block["monthly_limit"]).map { $0 / scale },
            utilization: Num.double(block["utilization"]),
            currency: currency)
    }
}

public enum MoneyFormat {
    /// 1234.56 → "1,234.56".
    public static func amount(_ value: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return f.string(from: NSNumber(value: value)) ?? String(format: "%.2f", value)
    }

    public static func currency(_ value: Double, code: String) -> String {
        let symbols = ["USD": "$", "EUR": "€", "GBP": "£", "JPY": "¥", "CNY": "¥"]
        if let symbol = symbols[code] { return symbol + amount(value) }
        return amount(value) + " " + code
    }
}

public struct QuotaInfo: Sendable {
    public var agent: AgentID
    public var plan: String?
    public var windows: [QuotaWindow]
    public var fetchedAt: Date
    /// Shown under the bars, e.g. when the numbers come from a local log.
    public var sourceNote: String?
    /// Resets the account holds. nil: the server said nothing about resets;
    /// empty: it says the account has none.
    public var resetCredits: [ResetCredit]?
    /// The signed-in account, when the service reports it (kept in memory).
    public var account: String?
    /// Prepaid credits (Codex), only when the account has some.
    public var credits: CreditBalance?
    /// Pay-as-you-go usage beyond the plan (Claude), only when enabled.
    public var extraUsage: ExtraUsage?

    public init(agent: AgentID, plan: String?, windows: [QuotaWindow], fetchedAt: Date, sourceNote: String? = nil, resetCredits: [ResetCredit]? = nil) {
        self.agent = agent
        self.plan = plan
        self.windows = windows
        self.fetchedAt = fetchedAt
        self.sourceNote = sourceNote
        self.resetCredits = resetCredits
    }

    public func resetCount(_ kind: ResetCredit.Kind? = nil) -> Int {
        (resetCredits ?? []).filter { kind == nil || $0.kind == kind }.reduce(0) { $0 + $1.count }
    }

    /// The earliest expiry among resets that are left.
    public var earliestResetExpiry: Date? {
        (resetCredits ?? []).filter { $0.count > 0 }.compactMap(\.expiresAt).min()
    }
}

/// A quota read that failed, shown inside the agent's card: why, when the
/// last good read was, and when Token bar tries again.
public struct QuotaFailure: Sendable, Equatable {
    public var reason: String
    public var at: Date
    public var lastSuccess: Date?
    public var nextRetry: Date?

    public init(reason: String, at: Date, lastSuccess: Date?, nextRetry: Date?) {
        self.reason = reason
        self.at = at
        self.lastSuccess = lastSuccess
        self.nextRetry = nextRetry
    }

    /// One short line: what went wrong and what helps.
    public static func reason(for error: Error, retryAt: Date?, now: Date = Date()) -> String {
        guard let quotaError = error as? QuotaError else { return error.localizedDescription }
        switch quotaError {
        case .notLoggedIn(let message), .expired(let message):
            return message
        case .http(429):
            let minutes = max(1, Int(((retryAt ?? now).timeIntervalSince(now) / 60).rounded(.up)))
            return "请求太频繁，\(minutes) 分钟后自动重试"
        case .http(let code):
            return "额度接口返回错误（HTTP \(code)），稍后自动重试"
        case .transport:
            return "网络不可用，恢复后自动重试"
        case .badResponse:
            return "额度接口返回了看不懂的数据，可能是接口改版了"
        }
    }
}

public enum QuotaError: Error, LocalizedError, Sendable {
    case notLoggedIn(String)
    case expired(String)
    case http(Int)
    case badResponse
    case transport(String)

    public var errorDescription: String? {
        switch self {
        case .notLoggedIn(let message): return message
        case .expired(let message): return message
        case .http(let code):
            if code == 429 { return "请求太频繁，稍后再试（HTTP 429）" }
            return "额度接口返回 HTTP \(code)"
        case .badResponse: return "额度接口返回了看不懂的数据，可能是接口改版了"
        case .transport(let message): return "网络错误：\(message)"
        }
    }
}

enum HTTP {
    static func send(_ request: URLRequest, session: URLSession) async throws -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch {
            throw QuotaError.transport(error.localizedDescription)
        }
    }

    static func json(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
    }

    static let userAgent = "TokenBar/0.1 (macOS menu bar usage viewer)"
}

public enum HomeDirectory {
    public static var url: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }
}
