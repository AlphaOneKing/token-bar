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

public struct QuotaInfo: Sendable {
    public var agent: AgentID
    public var plan: String?
    public var windows: [QuotaWindow]
    public var fetchedAt: Date
    /// Shown under the bars, e.g. when the numbers come from a local log.
    public var sourceNote: String?

    public init(agent: AgentID, plan: String?, windows: [QuotaWindow], fetchedAt: Date, sourceNote: String? = nil) {
        self.agent = agent
        self.plan = plan
        self.windows = windows
        self.fetchedAt = fetchedAt
        self.sourceNote = sourceNote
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
