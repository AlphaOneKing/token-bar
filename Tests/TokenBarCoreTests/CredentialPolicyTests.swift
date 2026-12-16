import Foundation
import Testing
@testable import TokenBarCore

struct CredentialPolicyTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    func creds(expiresIn: TimeInterval) -> ClaudeCredentials {
        ClaudeCredentials(accessToken: "x", expiresAt: now.addingTimeInterval(expiresIn), subscriptionType: nil)
    }

    @Test func readsOnlyWhenNeeded() {
        // Nothing read yet.
        #expect(CredentialRefreshPolicy.needsRead(cached: nil, rejected: false, lastRead: nil, now: now))
        // A valid token in memory: never re-read, however long ago it was read.
        #expect(!CredentialRefreshPolicy.needsRead(cached: creds(expiresIn: 3600), rejected: false, lastRead: now.addingTimeInterval(-86_400), now: now))
        // Expired: re-read, but at most every 10 minutes.
        #expect(!CredentialRefreshPolicy.needsRead(cached: creds(expiresIn: -60), rejected: false, lastRead: now.addingTimeInterval(-300), now: now))
        #expect(CredentialRefreshPolicy.needsRead(cached: creds(expiresIn: -60), rejected: false, lastRead: now.addingTimeInterval(-601), now: now))
        // Rejected by the API: re-read after a minute.
        #expect(!CredentialRefreshPolicy.needsRead(cached: creds(expiresIn: 3600), rejected: true, lastRead: now.addingTimeInterval(-30), now: now))
        #expect(CredentialRefreshPolicy.needsRead(cached: creds(expiresIn: 3600), rejected: true, lastRead: now.addingTimeInterval(-61), now: now))
        // Nothing found last time: try again only every 10 minutes.
        #expect(!CredentialRefreshPolicy.needsRead(cached: nil, rejected: false, lastRead: now.addingTimeInterval(-120), now: now))
    }

    @Test func hexOutput() {
        #expect(hexDecode("7b7d") == Data("{}".utf8))
        #expect(hexDecode("zz") == nil)
        #expect(hexDecode("abc") == nil)
    }
}

struct ClaudeLoginProblemTests {
    @Test func messages() {
        #expect(ClaudeLoginProblem.check(nil)?.errorDescription == ClaudeLoginProblem.notLoggedIn)
        let expired = ClaudeCredentials(accessToken: "x", expiresAt: Date().addingTimeInterval(-3600), subscriptionType: nil)
        #expect(ClaudeLoginProblem.check(expired)?.errorDescription == ClaudeLoginProblem.expired)
        let valid = ClaudeCredentials(accessToken: "x", expiresAt: Date().addingTimeInterval(3600), subscriptionType: nil)
        #expect(ClaudeLoginProblem.check(valid) == nil)
        // A signed-out item (empty tokens, expiresAt 0) reads as no login.
        let signedOut = Data(#"{"claudeAiOauth":{"accessToken":"","refreshToken":"","expiresAt":0}}"#.utf8)
        #expect(ClaudeCredentials.parse(signedOut) == nil)
    }
}

struct QuotaFailureTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    @Test func reasons() {
        #expect(QuotaFailure.reason(for: QuotaError.http(429), retryAt: now.addingTimeInterval(9 * 60 + 10), now: now) == "请求太频繁，10 分钟后自动重试")
        #expect(QuotaFailure.reason(for: QuotaError.http(429), retryAt: nil, now: now) == "请求太频繁，1 分钟后自动重试")
        #expect(QuotaFailure.reason(for: QuotaError.http(500), retryAt: nil, now: now) == "额度接口返回错误（HTTP 500），稍后自动重试")
        #expect(QuotaFailure.reason(for: QuotaError.transport("offline"), retryAt: nil, now: now) == "网络不可用，恢复后自动重试")
        #expect(QuotaFailure.reason(for: QuotaError.expired(ClaudeLoginProblem.expired), retryAt: nil, now: now) == ClaudeLoginProblem.expired)
        #expect(QuotaFailure.reason(for: QuotaError.notLoggedIn("x"), retryAt: nil, now: now) == "x")
        #expect(QuotaFailure.reason(for: QuotaError.badResponse, retryAt: nil, now: now).contains("改版"))
    }
}

struct ClaudeRenewalTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    func creds(expiresIn: TimeInterval, refresh: Bool = true) -> ClaudeCredentials {
        ClaudeCredentials(accessToken: "x", expiresAt: now.addingTimeInterval(expiresIn), subscriptionType: nil, hasRefreshToken: refresh)
    }

    @Test func runsOnlyWhenAllowedAndExpired() {
        #expect(!ClaudeRenewal.shouldRun(enabled: false, credentials: creds(expiresIn: -60), lastRun: nil, now: now))
        #expect(ClaudeRenewal.shouldRun(enabled: true, credentials: creds(expiresIn: -60), lastRun: nil, now: now))
        #expect(!ClaudeRenewal.shouldRun(enabled: true, credentials: creds(expiresIn: 3600), lastRun: nil, now: now))
        #expect(!ClaudeRenewal.shouldRun(enabled: true, credentials: creds(expiresIn: -60, refresh: false), lastRun: nil, now: now))
        #expect(!ClaudeRenewal.shouldRun(enabled: true, credentials: nil, lastRun: nil, now: now))
        #expect(!ClaudeRenewal.shouldRun(enabled: true, credentials: creds(expiresIn: -60), lastRun: now.addingTimeInterval(-5 * 3600), now: now))
        #expect(ClaudeRenewal.shouldRun(enabled: true, credentials: creds(expiresIn: -60), lastRun: now.addingTimeInterval(-6 * 3600 - 1), now: now))
    }

    @Test func stripsOtherLogins() {
        let env = ClaudeRenewal.environment(from: ["PATH": "/bin", "HOME": "/Users/me", "CLAUDE_CODE_OAUTH_TOKEN": "t",
                                                   "ANTHROPIC_API_KEY": "k", "CLAUDE_CONFIG_DIR": "/x", "CLAUDE_AGENT_SDK_VERSION": "1"])
        #expect(env == ["PATH": "/bin", "HOME": "/Users/me"])
        #expect(!ClaudeRenewal.arguments.contains("--bare"))
        #expect(!ClaudeRenewal.arguments.contains("auth"))
    }

    @Test func refreshTokenFlag() {
        let data = Data(#"{"claudeAiOauth":{"accessToken":"a","refreshToken":"r","expiresAt":1}}"#.utf8)
        #expect(ClaudeCredentials.parse(data)?.hasRefreshToken == true)
    }
}

struct ClaudeDesktopLoginTests {
    @Test func findsDesktopProcessesNewestFirst() {
        let list = """
          101 1-02:03:04 /Users/me/Library/Application Support/Claude/claude-code/2.1.0/claude.app/Contents/MacOS/claude --output-format stream-json
          102     05:10 /Users/me/Library/Application Support/Claude/claude-code/2.1.0/claude.app/Contents/MacOS/claude --output-format stream-json
          103     00:20 /opt/homebrew/bin/claude
          104  01:00:00 /Applications/Claude.app/Contents/MacOS/Claude
        """
        let found = ClaudeDesktopLogin.processes(psList: list)
        #expect(found.map(\.pid) == [102, 101])
        #expect(found.first?.age == 310)
        #expect(ClaudeDesktopLogin.elapsed("1-02:03:04") == 93_784)
        #expect(ClaudeDesktopLogin.elapsed("x") == nil)
    }

    @Test func readsTheLoginFromTheEnvironment() {
        let env = "/x/claude --flag PATH=/bin CLAUDE_CODE_OAUTH_TOKEN=fake-token CLAUDE_CODE_SUBSCRIPTION_TYPE=max CLAUDE_CODE_RATE_LIMIT_TIER=default_claude_max_20x"
        let c = ClaudeDesktopLogin.credentials(psEnvironment: env)
        #expect(c?.accessToken == "fake-token")
        #expect(c?.source == .desktop)
        #expect(c?.planName == "Max 20x")
        #expect(c?.isExpired == false)
        #expect(ClaudeDesktopLogin.credentials(psEnvironment: "/x/claude PATH=/bin CLAUDE_CODE_OAUTH_TOKEN=") == nil)
    }

    @Test func sourceOrder() {
        let desktop = ClaudeCredentials(accessToken: "d", expiresAt: nil, subscriptionType: nil, source: .desktop)
        let valid = ClaudeCredentials(accessToken: "t", expiresAt: Date().addingTimeInterval(3600), subscriptionType: nil)
        let expired = ClaudeCredentials(accessToken: "t", expiresAt: Date().addingTimeInterval(-3600), subscriptionType: nil)
        #expect((try? ClaudeLoginSource.choose(desktop: desktop, terminal: valid).get())?.source == .desktop)
        #expect((try? ClaudeLoginSource.choose(desktop: nil, terminal: valid).get())?.accessToken == "t")
        if case .failure(let e) = ClaudeLoginSource.choose(desktop: nil, terminal: expired) {
            #expect(e.errorDescription == ClaudeLoginSource.desktopNotRunning)
        } else { Issue.record("expected failure") }
        if case .failure = ClaudeLoginSource.choose(desktop: nil, terminal: nil) {} else { Issue.record("expected failure") }
    }
}
