import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import Security
#endif

public struct ClaudeCredentials: Sendable {
    public var accessToken: String
    public var expiresAt: Date?
    public var subscriptionType: String?
    /// e.g. "default_claude_max_5x".
    public var rateLimitTier: String?
    /// Whether Claude Code could renew this login itself (Token bar never does).
    public var hasRefreshToken: Bool = false
    /// Where the login came from.
    public var source: Source = .terminal

    public enum Source: String, Sendable {
        /// The terminal `claude`'s keychain item.
        case terminal
        /// A Claude Code session the Claude desktop app is running.
        case desktop

        public var title: String { self == .desktop ? "桌面版 Claude Code" : "终端版 claude" }
    }

    /// "Max 5x", "Max 20x", "Pro"…
    public var planName: String? {
        guard let type = subscriptionType else { return nil }
        let tier = (rateLimitTier ?? "").lowercased()
        let base = ClaudeQuotaClient.prettyPlan(type)
        if tier.contains("20x") { return "\(base) 20x" }
        if tier.contains("5x") { return "\(base) 5x" }
        return base
    }

    public var isExpired: Bool {
        guard let expiresAt else { return false }
        return expiresAt.timeIntervalSinceNow < 30
    }

    /// Parses the JSON Claude Code stores: `{"claudeAiOauth": {"accessToken": ..., "expiresAt": <ms>, "subscriptionType": ...}}`.
    public static func parse(_ data: Data) -> ClaudeCredentials? {
        guard let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] else { return nil }
        let oauth = (root["claudeAiOauth"] as? [String: Any]) ?? root
        guard let token = oauth["accessToken"] as? String, !token.isEmpty else { return nil }
        return ClaudeCredentials(
            accessToken: token,
            expiresAt: Timestamp.parse(oauth["expiresAt"]),
            subscriptionType: oauth["subscriptionType"] as? String,
            rateLimitTier: oauth["rateLimitTier"] as? String,
            hasRefreshToken: !((oauth["refreshToken"] as? String) ?? "").isEmpty
        )
    }
}

/// The login the Claude desktop app hands to the Claude Code sessions it
/// runs: CLAUDE_CODE_OAUTH_TOKEN in the environment of its bundled claude
/// processes (`.../Application Support/Claude/claude-code/<version>/...`).
/// Read with `ps eww` for the user's own processes, like Antigravity's
/// token; kept in memory only, never written anywhere, never refreshed.
public enum ClaudeDesktopLogin {
    public static let processMarker = "/Application Support/Claude/claude-code"
    public static let tokenVariable = "CLAUDE_CODE_OAUTH_TOKEN"

    public struct Process: Equatable, Sendable {
        public var pid: Int32
        /// Seconds since it started.
        public var age: TimeInterval
    }

    /// `ps -ax -o pid=,etime=,command=` lines for the desktop app's Claude
    /// Code processes, newest first.
    public static func processes(psList: String) -> [Process] {
        var found: [Process] = []
        for line in psList.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]), let age = elapsed(String(parts[1])),
                  parts[2].contains(processMarker) else { continue }
            found.append(Process(pid: pid, age: age))
        }
        return found.sorted { $0.age < $1.age }
    }

    /// `ps` etime: [[dd-]hh:]mm:ss.
    static func elapsed(_ text: String) -> TimeInterval? {
        var days = 0.0, rest = Substring(text)
        if let dash = rest.firstIndex(of: "-") {
            guard let d = Double(rest[..<dash]) else { return nil }
            days = d
            rest = rest[rest.index(after: dash)...]
        }
        let fields = rest.split(separator: ":").map { Double($0) }
        guard !fields.isEmpty, fields.count <= 3, !fields.contains(where: { $0 == nil }) else { return nil }
        return fields.compactMap { $0 }.reduce(0) { $0 * 60 + $1 } + days * 86_400
    }

    /// The login in one process's `ps eww` output, if it carries one.
    public static func credentials(psEnvironment: String) -> ClaudeCredentials? {
        var values: [String: String] = [:]
        for token in psEnvironment.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            for key in [tokenVariable, "CLAUDE_CODE_SUBSCRIPTION_TYPE", "CLAUDE_CODE_RATE_LIMIT_TIER"] where token.hasPrefix(key + "=") {
                values[key] = String(token.dropFirst(key.count + 1))
            }
        }
        guard let token = values[tokenVariable], !token.isEmpty else { return nil }
        return ClaudeCredentials(accessToken: token, expiresAt: nil,
                                 subscriptionType: values["CLAUDE_CODE_SUBSCRIPTION_TYPE"].flatMap { $0.isEmpty ? nil : $0 },
                                 rateLimitTier: values["CLAUDE_CODE_RATE_LIMIT_TIER"].flatMap { $0.isEmpty ? nil : $0 },
                                 source: .desktop)
    }

    /// The newest running desktop Claude Code's login, skipping tokens the
    /// usage API already rejected.
    public static func find(skipping rejected: (String) -> Bool = { _ in false }) -> ClaudeCredentials? {
        guard let list = AntigravityProcessLocator.run("/bin/ps", ["-ax", "-o", "pid=,etime=,command="]) else { return nil }
        for process in processes(psList: list).prefix(12) {
            guard let env = AntigravityProcessLocator.run("/bin/ps", ["eww", "-o", "command=", "-p", String(process.pid)]),
                  let credentials = credentials(psEnvironment: env) else { continue }
            if rejected(credentials.accessToken) { continue }
            return credentials
        }
        return nil
    }
}

/// Which Claude login to use: a running desktop Claude Code's, else the
/// terminal claude's while it is valid; otherwise why there is none.
public enum ClaudeLoginSource {
    public static let desktopNotRunning = "桌面版 Claude Code 没在运行：打开它即可更新"
    public static let desktopRejected = "桌面版 Claude Code 的登录已失效：新开一个 Claude Code 会话即可更新"

    public static func choose(desktop: ClaudeCredentials?, terminal: ClaudeCredentials?) -> Result<ClaudeCredentials, QuotaError> {
        if let desktop { return .success(desktop) }
        if let terminal, !terminal.isExpired { return .success(terminal) }
        return .failure(.notLoggedIn(desktopNotRunning))
    }
}

/// Optional, off by default: when the command line login has expired, run
/// the terminal `claude` once in print mode with a one-word prompt, so that
/// Claude Code renews its own login (it costs a tiny bit of quota). Token
/// bar itself still never touches the token: it only re-reads the keychain
/// afterwards. Never an auth/login/logout command, never the desktop app's
/// login (its environment variables are removed), at most every 6 hours.
public enum ClaudeRenewal {
    public static let minimumGap: TimeInterval = 6 * 3600
    public static let arguments = ["-p", "ok", "--model", "haiku", "--tools", "", "--no-session-persistence",
                                   "--strict-mcp-config", "--output-format", "text"]

    public static func shouldRun(enabled: Bool, credentials: ClaudeCredentials?, lastRun: Date?, now: Date = Date()) -> Bool {
        guard enabled, let credentials, credentials.hasRefreshToken else { return false }
        guard let expiresAt = credentials.expiresAt, expiresAt.timeIntervalSince(now) < 30 else { return false }
        if let lastRun, now.timeIntervalSince(lastRun) < minimumGap { return false }
        return true
    }

    /// The environment for the run: the user's, minus anything that would
    /// point it at another login or config.
    public static func environment(from base: [String: String]) -> [String: String] {
        base.filter { key, _ in
            !(key.hasPrefix("CLAUDE_CODE_") || key.hasPrefix("ANTHROPIC_") || key == "CLAUDE_CONFIG_DIR" || key.hasPrefix("CLAUDE_AGENT_SDK"))
        }
    }

    /// Runs it (output discarded, 90 s at most). Returns whether it exited 0.
    @discardableResult
    public static func run(timeout: TimeInterval = 90) -> Bool {
        guard let path = LoginShell.run("command -v claude", timeout: 5)?.trimmingCharacters(in: .whitespacesAndNewlines),
              path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = environment(from: ProcessInfo.processInfo.environment)
        process.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(100_000) }
        if process.isRunning { process.terminate(); return false }
        return process.terminationStatus == 0
    }
}

/// What to show when the Claude Code login can't be used. Token bar reads
/// the login the `claude` command line tool keeps in the keychain; the
/// Claude desktop app keeps its own, which Token bar can't read, so using
/// only the desktop app lets the command line login expire.
public enum ClaudeLoginProblem {
    public static let notLoggedIn = "Claude Code 命令行没有登录：在终端运行 claude 并输入 /login（桌面版 Claude 的登录读不到）"
    public static let expired = "Claude 登录已过期：在终端运行一次 claude 即可恢复（桌面版 Claude 的登录读不到）"
    public static let rejected = "Claude 登录已失效：在终端运行一次 claude 即可恢复，必要时输入 /login"

    public static func check(_ credentials: ClaudeCredentials?) -> QuotaError? {
        guard let credentials else { return .notLoggedIn(notLoggedIn) }
        if credentials.isExpired { return .expired(expired) }
        return nil
    }
}

/// Finds the Claude Code login. Token bar only reads it; it never refreshes
/// the token, because refreshing would rotate the refresh token and could sign
/// Claude Code out.
public enum ClaudeCredentialStore {
    public static let keychainService = "Claude Code-credentials"

    /// `allowKeychainAPI`: whether the direct keychain API may be tried when
    /// the `security` tool fails. That API asks the user for permission
    /// whenever this build is not on the item's access list, so callers
    /// allow it rarely.
    /// How many times the store was read, and by which route (for checks).
    nonisolated(unsafe) public static var reads = (securityTool: 0, keychainAPI: 0)

    public static func load(home: URL = HomeDirectory.url, allowKeychainAPI: Bool = false) -> ClaudeCredentials? {
        #if canImport(Security)
        reads.securityTool += 1
        // Claude Code stores and reads this item with /usr/bin/security,
        // which is therefore already allowed to read it: no dialog, whatever
        // Token bar's own signature is.
        if let data = securityTool(service: keychainService), let credentials = ClaudeCredentials.parse(data) {
            return credentials
        }
        if allowKeychainAPI { reads.keychainAPI += 1 }
        if allowKeychainAPI, let data = Keychain.genericPassword(service: keychainService),
           let credentials = ClaudeCredentials.parse(data) {
            return credentials
        }
        #endif
        let file = home.appendingPathComponent(".claude/.credentials.json")
        if let data = try? Data(contentsOf: file) {
            return ClaudeCredentials.parse(data)
        }
        return nil
    }
}

/// Runs `security find-generic-password -s <service> -w` and returns its
/// output, kept in memory only (stderr is discarded). nil on failure or
/// after 10 seconds.
public func securityTool(service: String, timeout: TimeInterval = 10) -> Data? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
    process.arguments = ["find-generic-password", "-s", service, "-w"]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    do { try process.run() } catch { return nil }
    let deadline = Date().addingTimeInterval(timeout)
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    while process.isRunning, Date() < deadline { usleep(10_000) }
    if process.isRunning { process.terminate(); return nil }
    guard process.terminationStatus == 0 else { return nil }
    var data = output
    while let last = data.last, last == 0x0A || last == 0x0D { data.removeLast() }
    // Some versions print the value hex-encoded when it is not plain text.
    if data.first != UInt8(ascii: "{"), let text = String(data: data, encoding: .utf8), let decoded = hexDecode(text) {
        return decoded
    }
    return data.isEmpty ? nil : data
}

func hexDecode(_ text: String) -> Data? {
    let chars = Array(text.utf8)
    guard chars.count % 2 == 0, !chars.isEmpty else { return nil }
    var out = Data(capacity: chars.count / 2)
    var i = 0
    while i < chars.count {
        guard let byte = UInt8(String(bytes: chars[i..<i + 2], encoding: .ascii) ?? "", radix: 16) else { return nil }
        out.append(byte)
        i += 2
    }
    return out
}

/// When to read Claude Code's login again. The token is kept in memory and
/// the store is read again only when there is none, after the usage API
/// rejected it, or when it has expired (Claude Code refreshes it when it
/// runs, so an expired token is re-read now and then, not on every refresh).
public enum CredentialRefreshPolicy {
    public static func needsRead(cached: ClaudeCredentials?, rejected: Bool, lastRead: Date?, now: Date = Date(),
                                 expiredRetry: TimeInterval = 10 * 60, rejectedRetry: TimeInterval = 60) -> Bool {
        guard let lastRead else { return true }
        let since = now.timeIntervalSince(lastRead)
        if rejected { return since >= rejectedRetry }
        guard let cached else { return since >= expiredRetry }
        let expired = cached.expiresAt.map { $0.timeIntervalSince(now) < 30 } ?? false
        return expired && since >= expiredRetry
    }
}

#if canImport(Security)
public enum Keychain {
    /// Reads a generic password item. macOS asks the user the first time
    /// another app's item is read; choosing "Always Allow" stops the prompt.
    public static func genericPassword(service: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }
}
#endif

/// The installed Claude Code version, for the User-Agent of the usage read.
public enum ClaudeCodeVersion {
    static let fallback = "2.1.311"

    public static let current: String = {
        if let output = LoginShell.run("claude --version", timeout: 5),
           let match = output.range(of: #"\d+\.\d+\.\d+"#, options: .regularExpression) {
            return String(output[match])
        }
        return fallback
    }()

    public static var userAgent: String { "claude-cli/\(current) (external, cli)" }
}

/// Reads Claude subscription limits from the endpoint Claude Code's `/usage`
/// screen uses. It is not a public API and can change without notice.
public enum ClaudeQuotaClient {
    /// `cedar_ember=1` adds the reset grants ("cedar_ember") to the answer.
    /// The server only lists them for Claude Code's own client, so the
    /// request carries Claude Code's User-Agent. This is a read; using a
    /// reset is a separate POST that Token bar never sends.
    static let url = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1")!

    public static func fetch(credentials: ClaudeCredentials, session: URLSession = .shared) async throws -> QuotaInfo {
        if credentials.isExpired {
            throw QuotaError.expired(ClaudeLoginProblem.expired)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        request.setValue("Bearer \(credentials.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(ClaudeCodeVersion.userAgent, forHTTPHeaderField: "User-Agent")

        let (data, code) = try await HTTP.send(request, session: session)
        if code == 401 || code == 403 {
            throw QuotaError.expired(ClaudeLoginProblem.rejected)
        }
        guard code == 200 else { throw QuotaError.http(code) }
        guard let json = HTTP.json(data) else { throw QuotaError.badResponse }
        return parse(json: json, plan: credentials.planName)
    }

    /// `utilization` is read as a percentage (0–100); every open-source client
    /// we checked displays it that way.
    public static func parse(json: [String: Any], plan: String?, now: Date = Date()) -> QuotaInfo {
        let specs: [(key: String, label: String)] = [
            ("five_hour", "5 小时"),
            ("seven_day", "每周"),
            ("seven_day_opus", "每周 · Opus"),
            ("seven_day_sonnet", "每周 · Sonnet"),
        ]
        var windows: [QuotaWindow] = []
        for spec in specs {
            guard let w = json[spec.key] as? [String: Any], let utilization = Num.double(w["utilization"]) else { continue }
            windows.append(QuotaWindow(id: spec.key, label: spec.label, usedPercent: utilization, resetsAt: Timestamp.parse(w["resets_at"])))
        }
        if !windows.contains(where: { $0.id == "seven_day" }),
           let w = json["seven_day_oauth_apps"] as? [String: Any],
           let utilization = Num.double(w["utilization"]) {
            windows.append(QuotaWindow(id: "seven_day", label: "每周", usedPercent: utilization, resetsAt: Timestamp.parse(w["resets_at"])))
        }
        var info = QuotaInfo(agent: .claude, plan: plan.map { $0.contains(" ") ? $0 : prettyPlan($0) }, windows: windows, fetchedAt: now,
                             resetCredits: parseResets(json["cedar_ember"]))
        info.extraUsage = ExtraUsage.parse(json["extra_usage"])
        return info
    }

    /// `cedar_ember`: `{eligible, ineligible_reason, grants: [{label,
    /// resets_total, resets_left, ends_at, type, gives_back_weekly, ...}]}`.
    /// A grant with `gives_back_weekly` is a Fable reset; the others clear
    /// the limits. Used-up grants are kept with a count of 0. nil when the
    /// block is missing or the account is not eligible.
    static func parseResets(_ value: Any?) -> [ResetCredit]? {
        guard let block = value as? [String: Any], (block["eligible"] as? Bool) == true else { return nil }
        var credits: [ResetCredit] = []
        for case let grant as [String: Any] in (block["grants"] as? [Any]) ?? [] {
            guard let left = Num.int(grant["resets_left"]), left >= 0 else { continue }
            if let ends = Timestamp.parse(grant["ends_at"]), ends < Date() { continue }
            credits.append(ResetCredit(
                kind: (grant["gives_back_weekly"] as? Bool) == true ? .fable : .full,
                count: left,
                expiresAt: Timestamp.parse(grant["ends_at"]),
                title: grant["label"] as? String,
                clears: (grant["clears"] as? [String]) ?? []
            ))
        }
        return credits
    }

    static func prettyPlan(_ raw: String) -> String {
        switch raw.lowercased() {
        case "max": return "Max"
        case "pro": return "Pro"
        case "team": return "Team"
        case "enterprise": return "Enterprise"
        default: return raw.capitalized
        }
    }
}
