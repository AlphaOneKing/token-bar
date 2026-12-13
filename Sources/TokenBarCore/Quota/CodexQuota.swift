import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct CodexCredentials: Sendable {
    public var accessToken: String
    public var accountID: String?

    public var isExpired: Bool {
        guard let exp = JWT.expiry(accessToken) else { return false }
        return exp.timeIntervalSinceNow < 30
    }

    /// Reads `~/.codex/auth.json` (or `$CODEX_HOME/auth.json`). Returns nil when
    /// Codex signs in with an API key or keeps its login in the keychain.
    public static func load(home: URL = HomeDirectory.url, environment: [String: String] = ProcessInfo.processInfo.environment) -> CodexCredentials? {
        let base = environment["CODEX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".codex", isDirectory: true)
        guard let data = try? Data(contentsOf: base.appendingPathComponent("auth.json")),
              let json = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any],
              let tokens = json["tokens"] as? [String: Any],
              let accessToken = tokens["access_token"] as? String,
              !accessToken.isEmpty else { return nil }
        let account = (tokens["account_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return CodexCredentials(accessToken: accessToken, accountID: account)
    }
}

/// Reads live Codex limits from the ChatGPT backend endpoint the Codex CLI
/// uses. Not a public API. When it fails, the app falls back to the snapshot
/// Codex wrote into its own logs.
public enum CodexQuotaClient {
    static let url = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    /// Read-only list of reset credits. Redeeming one is a different
    /// endpoint (`.../consume`) that Token bar never calls.
    static let resetCreditsURL = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits")!

    public static func fetch(credentials: CodexCredentials, session: URLSession = .shared) async throws -> QuotaInfo {
        if credentials.isExpired {
            throw QuotaError.expired("Codex 的登录令牌已过期，运行一次 codex 就会自动续期")
        }
        let json = try await get(url, credentials: credentials, session: session)
        var info = parse(json: json)
        if info.windows.isEmpty { throw QuotaError.badResponse }
        // Titles and expiry dates come from a second read, made only when
        // the summary says there is something to show.
        if info.resetCount() > 0,
           let details = try? await get(resetCreditsURL, credentials: credentials, session: session),
           let credits = parseResetCredits(details) {
            info.resetCredits = credits
        }
        return info
    }

    static func get(_ url: URL, credentials: CodexCredentials, session: URLSession) async throws -> [String: Any] {
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        if let account = credentials.accountID {
            request.setValue(account, forHTTPHeaderField: "ChatGPT-Account-ID")
        }
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")

        let (data, code) = try await HTTP.send(request, session: session)
        if code == 401 || code == 403 {
            throw QuotaError.expired("Codex 的登录令牌已失效，运行一次 codex 就会自动续期")
        }
        guard code == 200 else { throw QuotaError.http(code) }
        guard let json = HTTP.json(data) else { throw QuotaError.badResponse }
        return json
    }

    /// `/wham/rate-limit-reset-credits`: `{available_count, credits: [{status,
    /// reset_type, expires_at, title, ...}]}`. Only credits with status
    /// "available" count. nil when the answer has no credit list.
    public static func parseResetCredits(_ json: [String: Any], now: Date = Date()) -> [ResetCredit]? {
        guard let list = json["credits"] as? [Any] else { return nil }
        var credits: [ResetCredit] = []
        for case let credit as [String: Any] in list {
            guard ((credit["status"] as? String) ?? "available") == "available" else { continue }
            let expires = Timestamp.parse(credit["expires_at"])
            if let expires, expires < now { continue }
            credits.append(ResetCredit(kind: .full, count: 1, expiresAt: expires, title: credit["title"] as? String,
                                       detail: credit["description"] as? String, clears: ["five_hour", "seven_day"]))
        }
        return credits
    }

    public static func parse(json: [String: Any], now: Date = Date()) -> QuotaInfo {
        let limits = (json["rate_limit"] as? [String: Any]) ?? (json["rate_limits"] as? [String: Any]) ?? [:]
        var windows: [QuotaWindow] = []
        let specs: [(id: String, keys: [String])] = [
            ("primary", ["primary_window", "primary"]),
            ("secondary", ["secondary_window", "secondary"]),
        ]
        for spec in specs {
            guard let w = spec.keys.compactMap({ limits[$0] as? [String: Any] }).first,
                  let used = Num.double(w["used_percent"]) else { continue }
            let minutes = Num.int(w["limit_window_seconds"]).map { $0 / 60 }
                ?? Num.int(w["window_minutes"])
                ?? Num.int(w["window_duration_mins"])
            var resets = Timestamp.parse(w["reset_at"] ?? w["resets_at"])
            if resets == nil, let after = Num.double(w["reset_after_seconds"] ?? w["resets_in_seconds"]) {
                resets = now.addingTimeInterval(after)
            }
            windows.append(QuotaWindow(id: spec.id, label: QuotaWindow.label(minutes: minutes), usedPercent: used, resetsAt: resets))
        }
        let plan = CodexPlan.displayName(raw: json["plan_type"] as? String)
        // Summary only: a count without titles or dates.
        var resets: [ResetCredit]?
        if let summary = json["rate_limit_reset_credits"] as? [String: Any],
           let available = Num.int(summary["available_count"]) {
            resets = available > 0 ? [ResetCredit(kind: .full, count: available, expiresAt: nil, clears: ["five_hour", "seven_day"])] : []
        }
        var info = QuotaInfo(agent: .codex, plan: plan, windows: windows, fetchedAt: now, resetCredits: resets)
        info.credits = CreditBalance.parse(json["credits"])
        return info
    }
}
