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
