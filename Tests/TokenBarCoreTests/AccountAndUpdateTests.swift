import Foundation
import Testing
@testable import TokenBarCore

struct AccountAndUpdateTests {
    @Test func readsAccountsFromLocalFiles() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("tb-home-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: home) }
        try fm.createDirectory(at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent(".gemini"), withIntermediateDirectories: true)
        try Data(#"{"oauthAccount":{"emailAddress":"user@example.com"}}"#.utf8).write(to: home.appendingPathComponent(".claude.json"))
        // A JWT whose payload is {"email":"codex@example.com"}.
        let payload = Data(#"{"email":"codex@example.com"}"#.utf8).base64EncodedString()
            .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        try Data("{\"tokens\":{\"id_token\":\"aGVhZA.\(payload).c2ln\"}}".utf8).write(to: home.appendingPathComponent(".codex/auth.json"))
        try Data(#"{"active":"gem@example.com","old":[]}"#.utf8).write(to: home.appendingPathComponent(".gemini/google_accounts.json"))

        #expect(AccountReader.email(for: .claude, home: home) == "user@example.com")
        #expect(AccountReader.email(for: .codex, home: home) == "codex@example.com")
        #expect(AccountReader.email(for: .gemini, home: home) == "gem@example.com")
        #expect(AccountReader.email(for: .antigravity, home: home) == nil)
        #expect(AccountReader.email(for: .claude, home: home.appendingPathComponent("missing")) == nil)
    }

    @Test func masking() {
        #expect(AccountDisplay.mask("kate@example.com") == "k•••@example.com")
        #expect(AccountDisplay.show.text("a@b.co") == "a@b.co")
        #expect(AccountDisplay.hide.text("a@b.co") == nil)
        #expect(AccountDisplay.mask.text(nil) == nil)
    }

    @Test func versionOrder() {
        #expect(SemanticVersion("v0.1.0")! < SemanticVersion("0.1.1")!)
        #expect(SemanticVersion("0.2")! > SemanticVersion("0.1.9")!)
        #expect(SemanticVersion("1.0.0")! == SemanticVersion("v1.0")!)
        #expect(SemanticVersion("0.10.0")! > SemanticVersion("0.9.9")!)
        #expect(SemanticVersion("1.2.0-beta.1")! == SemanticVersion("1.2.0")!)
        #expect(SemanticVersion("latest") == nil)
    }

    @Test func releaseDecision() {
        let json: [String: Any] = ["tag_name": "v0.1.0", "draft": false, "prerelease": false,
                                   "html_url": "https://github.com/AlphaOneKing/token-bar/releases/tag/v0.1.0"]
        let release = ReleaseInfo.parse(json)!
        #expect(release.version == "0.1.0")
        #expect(!release.isNewer(than: "0.1.0"))
        #expect(release.isNewer(than: "0.0.9"))
        #expect(!release.isNewer(than: "0.2.0"))
        var draft = json; draft["draft"] = true
        #expect(ReleaseInfo.parse(draft) == nil)
        var pre = json; pre["prerelease"] = true
        #expect(ReleaseInfo.parse(pre) == nil)
    }
}
