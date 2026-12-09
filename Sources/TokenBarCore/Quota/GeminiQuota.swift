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
/// copying them into its own source (the same approach CodexBar takes).
///
/// Lookup order: the `GEMINI_OAUTH_CLIENT_ID` / `GEMINI_OAUTH_CLIENT_SECRET`
/// environment variables; then the `gemini` binary, found on well-known
/// paths and through the login shell (a GUI app does not get the shell's
/// PATH, so fnm, volta, nvm, Homebrew and npm-global installs are missed
/// otherwise). From the binary the locator walks up to the
/// `@google/gemini-cli` package and reads the client from its sources.
public enum GeminiOAuthClientLocator {
    public struct Client: Sendable {
        public let id: String
        public let secret: String
    }

    public static func locate(
        home: URL = HomeDirectory.url,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        binaryPaths: [String]? = nil
    ) -> Client? {
        if let id = environment["GEMINI_OAUTH_CLIENT_ID"], !id.isEmpty,
           let secret = environment["GEMINI_OAUTH_CLIENT_SECRET"], !secret.isEmpty {
            return Client(id: id, secret: secret)
        }
        return locateInstall(home: home, binaryPaths: binaryPaths)?.client
    }

    /// The package root and the client found in it.
    public static func locateInstall(home: URL = HomeDirectory.url, binaryPaths: [String]? = nil) -> (packageRoot: URL, client: Client)? {
        let fm = FileManager.default
        var seen: Set<String> = []
        for path in binaryPaths ?? binaryCandidates(home: home) where fm.fileExists(atPath: path) {
            let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            guard let root = packageRoot(near: resolved), seen.insert(root.path).inserted else { continue }
            if let client = client(inPackage: root) { return (root, client) }
        }
        return nil
    }

    static func binaryCandidates(home: URL) -> [String] {
        var candidates: [String] = []
        if let fromShell = loginShellLookup() { candidates.append(fromShell) }
        candidates += ["/opt/homebrew/bin/gemini", "/usr/local/bin/gemini"]
        for relative in [".npm-global/bin/gemini", ".local/bin/gemini", ".bun/bin/gemini", ".volta/bin/gemini", "Library/pnpm/gemini", ".local/share/pnpm/gemini"] {
            candidates.append(home.appendingPathComponent(relative).path)
        }
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: nvm.path) {
            for version in versions.sorted().reversed() {
                candidates.append(nvm.appendingPathComponent(version).appendingPathComponent("bin/gemini").path)
            }
        }
        return candidates
    }

    /// `command -v gemini` in the user's login shell, with a short timeout.
    static func loginShellLookup() -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: shell) ? shell : "/bin/zsh")
        process.arguments = ["-lc", "command -v gemini"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(3)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning { process.terminate(); return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let path = String(decoding: data, as: UTF8.self)
            .split(whereSeparator: \.isNewline).last.map(String.init)?
            .trimmingCharacters(in: .whitespaces)
        guard let path, path.hasPrefix("/") else { return nil }
        return path
    }

    /// Walks up from the resolved binary (at most 8 levels) to the directory
    /// whose package.json is `@google/gemini-cli`.
    static func packageRoot(near file: URL) -> URL? {
        var directory = file.hasDirectoryPath ? file : file.deletingLastPathComponent()
        for _ in 0..<8 {
            for candidate in [
                directory,
                directory.appendingPathComponent("lib/node_modules/@google/gemini-cli"),
                directory.appendingPathComponent("libexec/lib/node_modules/@google/gemini-cli"),
            ] where isGeminiPackage(candidate) {
                return candidate.standardizedFileURL
            }
            let parent = directory.deletingLastPathComponent()
            if parent.path == directory.path { break }
            directory = parent
        }
        return nil
    }

    static func isGeminiPackage(_ directory: URL) -> Bool {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("package.json")),
              let json = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else { return false }
        return (json["name"] as? String) == "@google/gemini-cli"
    }

    static func client(inPackage root: URL) -> Client? {
        let fm = FileManager.default
        var files = [
            root.appendingPathComponent("dist/src/code_assist/oauth2.js"),
            root.appendingPathComponent("node_modules/@google/gemini-cli-core/dist/src/code_assist/oauth2.js"),
            root.appendingPathComponent("bundle/gemini.js"),
        ]
        let bundle = root.appendingPathComponent("bundle")
        if let names = try? fm.contentsOfDirectory(atPath: bundle.path) {
            for name in names.sorted() where name.hasSuffix(".js") && name != "gemini.js" {
                files.append(bundle.appendingPathComponent(name))
            }
        }
        for file in files where fm.fileExists(atPath: file.path) {
            if let client = extract(from: file) { return client }
        }
        return nil
    }

    static func extract(from url: URL) -> Client? {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        let text = String(decoding: data, as: UTF8.self)
        guard text.contains("OAUTH_CLIENT_ID"),
              let id = firstMatch(#"(?:const|let|var)?\s*OAUTH_CLIENT_ID\s*=\s*['"]([\w\-\.]+)['"]"#, in: text),
              let secret = firstMatch(#"(?:const|let|var)?\s*OAUTH_CLIENT_SECRET\s*=\s*['"]([\w\-]+)['"]"#, in: text) else { return nil }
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

/// Access tokens refreshed by Token bar, kept in memory only so that
/// ~/.gemini/oauth_creds.json stays Gemini CLI's own file. One refresh per
/// expiry at most.
actor GeminiTokenCache {
    static let shared = GeminiTokenCache()

    private var refreshToken: String?
    private var accessToken: String?
    private var expiry: Date?

    func token(for refreshToken: String) -> String? {
        guard refreshToken == self.refreshToken, let accessToken, let expiry,
              expiry.timeIntervalSinceNow > 60 else { return nil }
        return accessToken
    }

    func store(_ accessToken: String, expiry: Date, for refreshToken: String) {
        self.refreshToken = refreshToken
        self.accessToken = accessToken
        self.expiry = expiry
    }

    func clear() {
        refreshToken = nil
        accessToken = nil
        expiry = nil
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
            guard let refreshToken = credentials.refreshToken else {
                throw QuotaError.expired("Gemini 登录令牌已过期，运行一次 gemini 重新登录即可")
            }
            if let cached = await GeminiTokenCache.shared.token(for: refreshToken) {
                credentials.accessToken = cached
            } else {
                guard let client = GeminiOAuthClientLocator.locate(home: home) else {
                    throw QuotaError.expired("Gemini 登录令牌已过期，且没在本机找到 Gemini CLI 安装来自动续期；运行一次 gemini 也可以")
                }
                let refreshed = try await refresh(refreshToken: refreshToken, client: client, session: session)
                await GeminiTokenCache.shared.store(refreshed.token, expiry: refreshed.expiry, for: refreshToken)
                credentials.accessToken = refreshed.token
            }
        }

        let load: [String: Any]
        do {
            load = try await post(
                "loadCodeAssist",
                body: ["metadata": ["ideType": "GEMINI_CLI", "pluginType": "GEMINI"]],
                token: credentials.accessToken,
                session: session
            )
        } catch QuotaError.http(400) {
            load = try await post(
                "loadCodeAssist",
                body: ["metadata": ["ideType": "IDE_UNSPECIFIED", "platform": "PLATFORM_UNSPECIFIED", "pluginType": "GEMINI"]],
                token: credentials.accessToken,
                session: session
            )
        }
        var project = load["cloudaicompanionProject"] as? String
        if project == nil, let object = load["cloudaicompanionProject"] as? [String: Any] {
            project = object["id"] as? String
        }
        let tier = ((load["paidTier"] as? [String: Any])?["name"] as? String)
            ?? ((load["currentTier"] as? [String: Any])?["name"] as? String)
        if project == nil, load["currentTier"] == nil, load["paidTier"] == nil {
            // The account was never set up for Gemini Code Assist, so there is
            // no quota to read (retrieveUserQuota answers 403).
            throw QuotaError.notLoggedIn(notOnboardedMessage(load))
        }

        var body: [String: Any] = [:]
        if let project { body["project"] = project }
        let quota = try await post("retrieveUserQuota", body: body, token: credentials.accessToken, session: session)
        let info = parse(json: quota, plan: tier)
        if info.windows.isEmpty { throw QuotaError.badResponse }
        return info
    }

    static func notOnboardedMessage(_ load: [String: Any]) -> String {
        let reasons = ((load["ineligibleTiers"] as? [Any]) ?? []).compactMap { item -> String? in
            guard let tier = item as? [String: Any] else { return nil }
            let id = (tier["tierId"] as? String) ?? "?"
            let reason = (tier["reasonCode"] as? String) ?? "?"
            return "\(id): \(reason)"
        }
        var message = "这个 Google 账号还没开通 Gemini Code Assist，所以没有 Gemini CLI 额度可查"
        if !reasons.isEmpty { message += "（\(reasons.joined(separator: "，"))）" }
        return message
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
        if code == 401 {
            await GeminiTokenCache.shared.clear()
            throw QuotaError.expired("Gemini 登录令牌已失效，运行一次 gemini 重新登录即可")
        }
        if code == 403 {
            throw QuotaError.notLoggedIn("Google 拒绝了额度查询：这个 Google 账号没有 Gemini Code Assist 的使用资格")
        }
        guard code == 200 else { throw QuotaError.http(code) }
        guard let json = HTTP.json(data) else { throw QuotaError.badResponse }
        return json
    }

    /// Google does not rotate refresh tokens, so this does not affect Gemini
    /// CLI's own login. The new access token is kept in memory only.
    static func refresh(refreshToken: String, client: GeminiOAuthClientLocator.Client, session: URLSession) async throws -> (token: String, expiry: Date) {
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
            throw QuotaError.expired("Gemini 登录令牌无法续期，运行一次 gemini 重新登录")
        }
        let lifetime = Num.double(json["expires_in"]) ?? 3600
        return (token, Date().addingTimeInterval(lifetime))
    }

    static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}
