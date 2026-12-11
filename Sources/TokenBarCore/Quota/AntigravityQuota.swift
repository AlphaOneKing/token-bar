import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The language server that the Antigravity desktop app runs on this Mac.
/// Its local API answers quota questions; Token bar only reads from it.
public struct AntigravityProcess: Sendable, Equatable {
    public var pid: Int32
    public var csrfToken: String
    public var extensionServerPort: Int?
    public var extensionServerCSRFToken: String?
}

/// Finds the Antigravity language server (approach as in CodexBar's
/// Antigravity provider): `ps` for the process, its CSRF token from the
/// command line (older builds) or its environment (current builds keep it in
/// ANTIGRAVITY_SERVER_CSRF_TOKEN), `lsof` for its listening ports.
public enum AntigravityProcessLocator {
    /// One `ps -ax -o pid=,command=` line, if it is Antigravity's language
    /// server. The CSRF token may still be missing here (see `csrfFromEnvironment`).
    public static func parse(psLine: String) -> (pid: Int32, arguments: [String])? {
        let trimmed = psLine.trimmingCharacters(in: .whitespaces)
        guard let space = trimmed.firstIndex(of: " "), let pid = Int32(trimmed[..<space]) else { return nil }
        let command = String(trimmed[space...]).trimmingCharacters(in: .whitespaces)
        let arguments = command.split(separator: " ").map(String.init)
        guard let executable = arguments.first,
              (executable as NSString).lastPathComponent.hasPrefix("language_server") else { return nil }
        let lower = command.lowercased()
        let isAntigravity = lower.contains("--app_data_dir antigravity")
            || lower.contains("/antigravity/")
            || lower.contains("antigravity.app/")
            || lower.contains("--override_ide_name antigravity")
            || executable.lowercased().contains("antigravity")
        return isAntigravity ? (pid, arguments) : nil
    }

    /// The value of `--name value` or `--name=value`.
    public static func flag(_ name: String, in arguments: [String]) -> String? {
        for (index, argument) in arguments.enumerated() {
            if argument == name, index + 1 < arguments.count { return arguments[index + 1] }
            if argument.hasPrefix(name + "=") { return String(argument.dropFirst(name.count + 1)) }
        }
        return nil
    }

    /// Reads ANTIGRAVITY_SERVER_CSRF_TOKEN from `ps eww` output (the
    /// process's own environment; same user only).
    public static func csrfFromEnvironment(psOutput: String) -> String? {
        for token in psOutput.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            for key in ["ANTIGRAVITY_SERVER_CSRF_TOKEN=", "ANTIGRAVITY_CSRF_TOKEN="] where token.hasPrefix(key) {
                let value = String(token.dropFirst(key.count))
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    public static func find() -> AntigravityProcess? {
        guard let list = run("/bin/ps", ["-ax", "-o", "pid=,command="]) else { return nil }
        for line in list.split(separator: "\n") {
            guard let match = parse(psLine: String(line)) else { continue }
            var csrf = flag("--csrf_token", in: match.arguments)
            if csrf == nil, let env = run("/bin/ps", ["eww", "-o", "command=", "-p", String(match.pid)]) {
                csrf = csrfFromEnvironment(psOutput: env)
            }
            guard let csrf, !csrf.isEmpty else { continue }
            return AntigravityProcess(
                pid: match.pid,
                csrfToken: csrf,
                extensionServerPort: flag("--extension_server_port", in: match.arguments).flatMap(Int.init),
                extensionServerCSRFToken: flag("--extension_server_csrf_token", in: match.arguments)
            )
        }
        return nil
    }

    /// TCP ports the process listens on, from `lsof -F n` output lines such
    /// as `n127.0.0.1:57667`.
    public static func parseLsof(_ output: String) -> [Int] {
        var ports: [Int] = []
        for line in output.split(separator: "\n") where line.hasPrefix("n") {
            guard let colon = line.lastIndex(of: ":"), let port = Int(line[line.index(after: colon)...]) else { continue }
            if !ports.contains(port) { ports.append(port) }
        }
        return ports
    }

    public static func listeningPorts(pid: Int32) -> [Int] {
        guard let output = run("/usr/sbin/lsof", ["-nP", "-a", "-iTCP", "-sTCP:LISTEN", "-p", String(pid), "-F", "n"]) else { return [] }
        return parseLsof(output)
    }

    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 5) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        // Read while it runs so a large `ps` listing cannot fill the pipe.
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(10_000) }
        if process.isRunning { process.terminate() }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Reads Antigravity's quota from its local language server.
public enum AntigravityQuotaClient {
    static let service = "exa.language_server_pb.LanguageServerService"
    static let body: [String: Any] = [
        "metadata": ["ideName": "antigravity", "extensionName": "antigravity", "locale": "en", "ideVersion": "unknown"],
    ]

    /// Accepts the language server's self-signed certificate, and only for
    /// the loopback address.
    final class LoopbackTrust: NSObject, URLSessionDelegate {
        func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
            let host = challenge.protectionSpace.host
            if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
               host == "127.0.0.1" || host == "localhost",
               let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
            } else {
                completionHandler(.performDefaultHandling, nil)
            }
        }
    }

    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.connectionProxyDictionary = [:]
        return URLSession(configuration: configuration, delegate: LoopbackTrust(), delegateQueue: nil)
    }()

    public static func fetch(store: AntigravitySnapshotStore = .standard) async throws -> QuotaInfo {
        guard let process = AntigravityProcessLocator.find() else {
            if let saved = store.load() { return saved }
            throw QuotaError.notLoggedIn("Antigravity 没有在运行，打开 Antigravity 后自动更新额度")
        }
        guard let endpoint = await locateEndpoint(process) else {
            if let saved = store.load() { return saved }
            throw QuotaError.badResponse
        }

        var windows: [QuotaWindow] = []
        if let summary = try? await call("RetrieveUserQuotaSummary", endpoint) {
            windows = parseSummary(summary)
        }
        let status = try? await call("GetUserStatus", endpoint)
        if windows.isEmpty, let status { windows = parseModelConfigs(status) }
        guard !windows.isEmpty else { throw QuotaError.badResponse }

        var info = QuotaInfo(agent: .antigravity, plan: status.flatMap(planName), windows: windows, fetchedAt: Date())
        info.account = status.flatMap { (($0["userStatus"] as? [String: Any])?["email"] as? String) }
        store.save(info)
        return info
    }

    struct Endpoint {
        var base: String
        var csrf: String
    }

    /// The port that answers; the last good one is tried first.
    nonisolated(unsafe) static var lastEndpoint: (pid: Int32, base: String)?

    static func locateEndpoint(_ process: AntigravityProcess) async -> Endpoint? {
        if let last = lastEndpoint, last.pid == process.pid {
            let endpoint = Endpoint(base: last.base, csrf: process.csrfToken)
            if (try? await call("RetrieveUserQuotaSummary", endpoint)) != nil { return endpoint }
        }
        let ports = AntigravityProcessLocator.listeningPorts(pid: process.pid)
        var candidates = ports.map { Endpoint(base: "https://127.0.0.1:\($0)", csrf: process.csrfToken) }
        if let port = process.extensionServerPort {
            candidates.append(Endpoint(base: "http://127.0.0.1:\(port)", csrf: process.extensionServerCSRFToken ?? process.csrfToken))
        }
        candidates += ports.map { Endpoint(base: "http://127.0.0.1:\($0)", csrf: process.csrfToken) }
        for endpoint in candidates {
            var answers = (try? await call("RetrieveUserQuotaSummary", endpoint)) != nil
            if !answers { answers = (try? await call("GetUserStatus", endpoint)) != nil }
            if answers {
                lastEndpoint = (process.pid, endpoint.base)
                return endpoint
            }
        }
        return nil
    }

    static func call(_ method: String, _ endpoint: Endpoint) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "\(endpoint.base)/\(service)/\(method)")!)
        request.httpMethod = "POST"
        request.timeoutInterval = 8
        request.setValue(endpoint.csrf, forHTTPHeaderField: "X-Codeium-Csrf-Token")
        request.setValue("1", forHTTPHeaderField: "Connect-Protocol-Version")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [])
        let (data, code) = try await HTTP.send(request, session: session)
        guard code == 200 else { throw QuotaError.http(code) }
        guard let json = HTTP.json(data) else { throw QuotaError.badResponse }
        return json
    }

    // MARK: Parsing

    /// `RetrieveUserQuotaSummary`: `{response: {groups: [{displayName,
    /// buckets: [{bucketId, window: "5h"|"weekly", remainingFraction,
    /// resetTime}]}]}}`. `remaining.remainingFraction` is accepted too.
    public static func parseSummary(_ json: [String: Any], now: Date = Date()) -> [QuotaWindow] {
        let root = (json["response"] as? [String: Any]) ?? json
        var windows: [QuotaWindow] = []
        for case let group as [String: Any] in (root["groups"] as? [Any]) ?? [] {
            let groupName = shortGroupName((group["displayName"] as? String) ?? "")
            var rows: [(order: Int, window: QuotaWindow)] = []
            for case let bucket as [String: Any] in (group["buckets"] as? [Any]) ?? [] {
                let fraction = Num.double(bucket["remainingFraction"])
                    ?? Num.double((bucket["remaining"] as? [String: Any])?["remainingFraction"])
                guard let fraction else { continue }
                let window = ((bucket["window"] as? String) ?? (bucket["bucketId"] as? String) ?? "").lowercased()
                let (windowLabel, order) = windowName(window, fallback: (bucket["displayName"] as? String) ?? "额度")
                var resets = Timestamp.parse(bucket["resetTime"])
                if let r = resets, r <= now { resets = nil }
                let id = (bucket["bucketId"] as? String) ?? "\(groupName)-\(window)"
                let label = groupName.isEmpty ? windowLabel : "\(groupName) · \(windowLabel)"
                rows.append((order, QuotaWindow(id: id, label: label, usedPercent: (1 - fraction) * 100, resetsAt: resets)))
            }
            windows += rows.sorted { $0.order < $1.order }.map(\.window)
        }
        return windows
    }

    static func windowName(_ window: String, fallback: String) -> (String, Int) {
        if window.contains("5h") || window.contains("five") { return ("5 小时", 0) }
        if window.contains("week") { return ("每周", 1) }
        if window.contains("day") || window.contains("daily") { return ("每天", 1) }
        return (fallback, 2)
    }

    static func shortGroupName(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("claude") || lower.contains("gpt") { return "Claude/GPT" }
        if lower.contains("gemini") { return "Gemini" }
        return name.replacingOccurrences(of: " models", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " Models", with: "")
    }

    /// Older builds: `userStatus.cascadeModelConfigData.clientModelConfigs[]
    /// .quotaInfo.{remainingFraction, resetTime}`, one row per model; the four
    /// lowest are kept.
    public static func parseModelConfigs(_ json: [String: Any], now: Date = Date()) -> [QuotaWindow] {
        let status = (json["userStatus"] as? [String: Any]) ?? json
        let configs = ((status["cascadeModelConfigData"] as? [String: Any])?["clientModelConfigs"] as? [Any]) ?? []
        var windows: [QuotaWindow] = []
        for case let config as [String: Any] in configs {
            guard let quota = config["quotaInfo"] as? [String: Any],
                  let fraction = Num.double(quota["remainingFraction"]) else { continue }
            let label = (config["label"] as? String) ?? (config["modelId"] as? String) ?? "模型"
            var resets = Timestamp.parse(quota["resetTime"])
            if let r = resets, r <= now { resets = nil }
            windows.append(QuotaWindow(id: label, label: label, usedPercent: (1 - fraction) * 100, resetsAt: resets))
        }
        return Array(windows.sorted { $0.usedPercent > $1.usedPercent }.prefix(4))
    }

    /// `userStatus.planStatus.planInfo.planName`. The account's name and
    /// email in the same answer are ignored.
    public static func planName(_ json: [String: Any]) -> String? {
        let status = (json["userStatus"] as? [String: Any]) ?? json
        let info = (status["planStatus"] as? [String: Any])?["planInfo"] as? [String: Any]
        return (info?["planName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// The last quota read, kept so the card still shows something while
/// Antigravity is closed. Holds no tokens or account details.
public struct AntigravitySnapshotStore: Sendable {
    public var url: URL

    public static var standard: AntigravitySnapshotStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? HomeDirectory.url.appendingPathComponent("Library/Application Support")
        return AntigravitySnapshotStore(url: base.appendingPathComponent("TokenBar/antigravity-quota.json"))
    }

    struct Saved: Codable {
        struct Window: Codable {
            var id: String
            var label: String
            var usedPercent: Double
            var resetsAt: Date?
        }
        var plan: String?
        var fetchedAt: Date
        var windows: [Window]
    }

    public func save(_ info: QuotaInfo) {
        let saved = Saved(plan: info.plan, fetchedAt: info.fetchedAt, windows: info.windows.map {
            Saved.Window(id: $0.id, label: $0.label, usedPercent: $0.usedPercent, resetsAt: $0.resetsAt)
        })
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    public func load(now: Date = Date()) -> QuotaInfo? {
        guard let data = try? Data(contentsOf: url),
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              !saved.windows.isEmpty else { return nil }
        let windows = saved.windows.map { w -> QuotaWindow in
            // A window whose reset time has passed is shown as reset.
            let expired = w.resetsAt.map { $0 <= now } ?? false
            return QuotaWindow(id: w.id, label: w.label, usedPercent: expired ? 0 : w.usedPercent, resetsAt: expired ? nil : w.resetsAt)
        }
        let minutes = max(1, Int(now.timeIntervalSince(saved.fetchedAt) / 60))
        let age = minutes < 60 ? "\(minutes) 分钟前" : (minutes < 1440 ? "\(minutes / 60) 小时前" : "\(minutes / 1440) 天前")
        return QuotaInfo(agent: .antigravity, plan: saved.plan, windows: windows, fetchedAt: saved.fetchedAt,
                         sourceNote: "\(age)的数据 · 打开 Antigravity 后自动更新额度")
    }
}
