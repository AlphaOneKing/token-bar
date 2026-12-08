import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct GeminiCredentials: Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiry: Date?

    public var isExpired: Bool {
        guard let expiry else { return false }
        return expiry.timeIntervalSinceNow < 60
    }

    /// Reads `~/.gemini/oauth_creds.json`, written when Gemini CLI signs in
    /// with a Google account.
    public static func load(home: URL = HomeDirectory.url) -> GeminiCredentials? {
        let file = home.appendingPathComponent(".gemini/oauth_creds.json")
        guard let data = try? Data(contentsOf: file),
              let json = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any],
              let token = json["access_token"] as? String, !token.isEmpty else { return nil }
        return GeminiCredentials(
            accessToken: token,
            refreshToken: json["refresh_token"] as? String,
            expiry: Timestamp.parse(json["expiry_date"])
        )
    }
}

/// Gemini CLI's OAuth client is an "installed app" client whose ID and secret
/// ship inside the Gemini CLI package. Token bar finds them there instead of
/// copying them into its own source.
public enum GeminiOAuthClientLocator {
    public struct Client: Sendable {
        public let id: String
        public let secret: String
    }

    public static func locate(home: URL = HomeDirectory.url) -> Client? {
        let fm = FileManager.default
        var candidates = ["/opt/homebrew/bin/gemini", "/usr/local/bin/gemini"]
        for relative in [".npm-global/bin/gemini", ".local/bin/gemini", ".bun/bin/gemini", ".volta/bin/gemini", "Library/pnpm/gemini", ".local/share/pnpm/gemini"] {
            candidates.append(home.appendingPathComponent(relative).path)
        }
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        if let versions = try? fm.contentsOfDirectory(atPath: nvm.path) {
            for version in versions {
                candidates.append(nvm.appendingPathComponent(version).appendingPathComponent("bin/gemini").path)
            }
        }

        let relatives = [
            "node_modules/@google/gemini-cli-core/dist/src/code_assist/oauth2.js",
            "dist/src/code_assist/oauth2.js",
            "../gemini-cli-core/dist/src/code_assist/oauth2.js",
        ]
        for path in candidates where fm.fileExists(atPath: path) {
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            if let client = extract(from: resolved) { return client }
            var directory = resolved.deletingLastPathComponent()
            for _ in 0..<8 {
                for relative in relatives {
                    let file = directory.appendingPathComponent(relative).standardizedFileURL
                    if fm.fileExists(atPath: file.path), let client = extract(from: file) { return client }
                }
                directory = directory.deletingLastPathComponent()
            }
        }
        return nil
    }

    static func extract(from url: URL) -> Client? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let text = String(data: data, encoding: .utf8) else { return nil }
        guard let id = firstMatch(#"OAUTH_CLIENT_ID\s*=\s*['"]([^'"]+)['"]"#, in: text),
              let secret = firstMatch(#"OAUTH_CLIENT_SECRET\s*=\s*['"]([^'"]+)['"]"#, in: text) else { return nil }
        return Client(id: id, secret: secret)
    }

    static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, options: [], range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges > 1 else { return nil }
        return ns.substring(with: match.range(at: 1))
    }
}

/// Reads Gemini Code Assist quota buckets, the same data Gemini CLI's `/stats`
/// shows. Not a public API.
public enum GeminiQuotaClient {
    static let base = "https://cloudcode-pa.googleapis.com/v1internal"

    public static func fetch(home: URL = HomeDirectory.url, session: URLSession = .shared) async throws -> QuotaInfo {
        guard var credentials = GeminiCredentials.load(home: home) else {
            throw QuotaError.notLoggedIn("没有找到 Gemini CLI 的 Google 账号登录（用 API Key 登录时没有订阅额度可查）")
        }
        if credentials.isExpired {
            guard let refreshToken = credentials.refreshToken,
                  let client = GeminiOAuthClientLocator.locate(home: home) else {
                throw QuotaError.expired("Gemini CLI 的登录令牌已过期，运行一次 gemini 就会自动续期")
            }
            credentials.accessToken = try await refresh(refreshToken: refreshToken, client: client, session: session)
        }

        let load = try await post(
            "loadCodeAssist",
            body: ["metadata": ["ideType": "IDE_UNSPECIFIED", "platform": "PLATFORM_UNSPECIFIED", "pluginType": "GEMINI"]],
            token: credentials.accessToken,
            session: session
        )
        var project = load["cloudaicompanionProject"] as? String
        if project == nil, let object = load["cloudaicompanionProject"] as? [String: Any] {
            project = object["id"] as? String
        }
        let tier = ((load["paidTier"] as? [String: Any])?["name"] as? String)
            ?? ((load["currentTier"] as? [String: Any])?["name"] as? String)

        var body: [String: Any] = [:]
        if let project { body["project"] = project }
        let quota = try await post("retrieveUserQuota", body: body, token: credentials.accessToken, session: session)
        let info = parse(json: quota, plan: tier)
        if info.windows.isEmpty { throw QuotaError.badResponse }
        return info
    }

    public static func parse(json: [String: Any], plan: String?, now: Date = Date()) -> QuotaInfo {
        var lowest: [String: (fraction: Double, resetsAt: Date?)] = [:]
        for case let bucket as [String: Any] in (json["buckets"] as? [Any]) ?? [] {
            guard let fraction = Num.double(bucket["remainingFraction"]) else { continue }
            let model = (bucket["modelId"] as? String) ?? "gemini"
            if let current = lowest[model], current.fraction <= fraction { continue }
            lowest[model] = (fraction, Timestamp.parse(bucket["resetTime"]))
        }
        let sorted = lowest.keys.sorted { a, b in
            let ra = rank(a), rb = rank(b)
            return ra != rb ? ra < rb : a < b
        }
        var windows: [QuotaWindow] = []
        for model in sorted.prefix(4) {
            guard let entry = lowest[model] else { continue }
            windows.append(QuotaWindow(id: model, label: prettyModel(model), usedPercent: (1 - entry.fraction) * 100, resetsAt: entry.resetsAt))
        }
        return QuotaInfo(agent: .gemini, plan: plan, windows: windows, fetchedAt: now)
    }

    static func rank(_ model: String) -> Int {
        let m = model.lowercased()
        if m.contains("pro") { return 0 }
        if m.contains("flash-lite") { return 2 }
        if m.contains("flash") { return 1 }
        return 3
    }

    static func prettyModel(_ model: String) -> String {
        var name = model
        if name.lowercased().hasPrefix("gemini-") { name = String(name.dropFirst("gemini-".count)) }
        return name.split(separator: "-").map { part -> String in
            let s = String(part)
            return s.first.map { String($0).uppercased() + s.dropFirst() } ?? s
        }.joined(separator: " ")
    }

    static func post(_ method: String, body: [String: Any], token: String, session: URLSession) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "\(base):\(method)")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(HTTP.userAgent, forHTTPHeaderField: "User-Agent")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])

        let (data, code) = try await HTTP.send(request, session: session)
        if code == 401 || code == 403 {
            throw QuotaError.expired("Gemini CLI 的登录令牌已失效，运行一次 gemini 就会自动续期")
        }
        guard code == 200 else { throw QuotaError.http(code) }
        guard let json = HTTP.json(data) else { throw QuotaError.badResponse }
        return json
    }

    /// Google does not rotate refresh tokens, so this does not affect Gemini
    /// CLI's own login. The new access token is kept in memory only.
    static func refresh(refreshToken: String, client: GeminiOAuthClientLocator.Client, session: URLSession) async throws -> String {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let fields = [
            ("client_id", client.id),
            ("client_secret", client.secret),
            ("refresh_token", refreshToken),
            ("grant_type", "refresh_token"),
        ]
        request.httpBody = Data(fields.map { "\($0.0)=\(formEncode($0.1))" }.joined(separator: "&").utf8)

        let (data, code) = try await HTTP.send(request, session: session)
        guard code == 200, let json = HTTP.json(data), let token = json["access_token"] as? String else {
            throw QuotaError.expired("Gemini CLI 的登录令牌无法续期，运行一次 gemini 重新登录")
        }
        return token
    }

    static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}
