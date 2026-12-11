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
