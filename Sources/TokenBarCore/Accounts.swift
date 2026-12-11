import Foundation

/// The signed-in account of each agent, read from local files only. Kept in
/// memory; never written to disk or logs.
public enum AccountReader {
    public static func email(for agent: AgentID, home: URL = HomeDirectory.url) -> String? {
        switch agent {
        case .claude:
            // ~/.claude.json → oauthAccount.emailAddress
            guard let json = readJSON(home.appendingPathComponent(".claude.json")) else { return nil }
            return clean((json["oauthAccount"] as? [String: Any])?["emailAddress"])
        case .codex:
            // The email claim of the id_token in ~/.codex/auth.json, decoded here.
            guard let json = readJSON(home.appendingPathComponent(".codex/auth.json")),
                  let token = (json["tokens"] as? [String: Any])?["id_token"] as? String else { return nil }
            return clean(jwtClaims(token)?["email"])
        case .gemini:
            // ~/.gemini/google_accounts.json → active
            guard let json = readJSON(home.appendingPathComponent(".gemini/google_accounts.json")) else { return nil }
            return clean(json["active"])
        case .antigravity:
            return nil // from Antigravity's own status answer, see AntigravityQuotaClient
        }
    }

    static func readJSON(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
    }

    /// The payload of a JWT, without checking its signature.
    public static func jwtClaims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var payload = String(parts[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while payload.count % 4 != 0 { payload += "=" }
        guard let data = Data(base64Encoded: payload) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
    }

    static func clean(_ value: Any?) -> String? {
        guard let s = (value as? String)?.trimmingCharacters(in: .whitespaces), s.contains("@"), s.count > 3 else { return nil }
        return s
    }
}

/// How account emails are shown.
public enum AccountDisplay: String, CaseIterable, Sendable {
    case show, mask, hide

    /// "k•••@example.com": the first letter of the name, then dots.
    public static func mask(_ email: String) -> String {
        guard let at = email.firstIndex(of: "@"), at > email.startIndex else { return "•••" }
        return String(email[email.startIndex]) + "•••" + email[at...]
    }

    public func text(_ email: String?) -> String? {
        guard let email else { return nil }
        switch self {
        case .show: return email
        case .mask: return Self.mask(email)
        case .hide: return nil
        }
    }
}
