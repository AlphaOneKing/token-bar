import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// A dotted version such as 0.1.0, compared number by number.
public struct SemanticVersion: Comparable, CustomStringConvertible, Sendable {
    public let parts: [Int]

    public init?(_ text: String) {
        var t = text.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("v") || t.hasPrefix("V") { t.removeFirst() }
        if let dash = t.firstIndex(where: { $0 == "-" || $0 == "+" }) { t = String(t[..<dash]) }
        let numbers = t.split(separator: ".").map { Int($0) }
        guard !numbers.isEmpty, numbers.allSatisfy({ $0 != nil }) else { return nil }
        parts = numbers.map { $0! }
    }

    public static func < (a: SemanticVersion, b: SemanticVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public static func == (a: SemanticVersion, b: SemanticVersion) -> Bool { !(a < b) && !(b < a) }

    public var description: String { parts.map(String.init).joined(separator: ".") }
}

/// The newest published release on GitHub.
public struct ReleaseInfo: Equatable, Sendable {
    public var version: String
    public var url: URL

    public init(version: String, url: URL) {
        self.version = version
        self.url = url
    }

    /// From the `releases/latest` answer; drafts and prereleases are ignored.
    public static func parse(_ json: [String: Any]) -> ReleaseInfo? {
        guard (json["draft"] as? Bool) != true, (json["prerelease"] as? Bool) != true,
              let tag = json["tag_name"] as? String, let version = SemanticVersion(tag),
              let link = (json["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        return ReleaseInfo(version: version.description, url: link)
    }

    /// Whether this release is newer than `current`.
    public func isNewer(than current: String) -> Bool {
        guard let mine = SemanticVersion(current), let theirs = SemanticVersion(version) else { return false }
        return theirs > mine
    }
}

public enum UpdateChecker {
    public static let latestURL = URL(string: "https://api.github.com/repos/AlphaOneKing/token-bar/releases/latest")!

    public enum Outcome: Sendable {
        case release(ReleaseInfo, etag: String?)
        /// Unchanged since the given ETag.
        case notModified
        case failed
    }

    /// One unauthenticated GET. Offline, rate limits and other errors come
    /// back as `.failed`, quietly.
    public static func fetch(currentVersion: String, etag: String?, session: URLSession = .shared) async -> Outcome {
        var request = URLRequest(url: latestURL)
        request.timeoutInterval = 15
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("TokenBar/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return .failed }
        if http.statusCode == 304 { return .notModified }
        guard http.statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any],
              let release = ReleaseInfo.parse(json) else { return .failed }
        return .release(release, etag: http.value(forHTTPHeaderField: "ETag"))
    }
}
