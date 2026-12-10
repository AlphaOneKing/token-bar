import Foundation
import Testing
@testable import TokenBarCore

struct PreferencesTests {
    @Test func intervalClamping() {
        #expect(QuotaInterval.clamp(0) == 5) // never saved
        #expect(QuotaInterval.clamp(-3) == 1)
        #expect(QuotaInterval.clamp(1) == 1)
        #expect(QuotaInterval.clamp(45) == 45)
        #expect(QuotaInterval.clamp(500) == 120)
        #expect(!QuotaInterval.isCustom(5) && QuotaInterval.isCustom(7))
    }

    @Test func backoffAfterRateLimit() {
        #expect(QuotaInterval.backoff(intervalMinutes: 1, previous: nil) == 300)
        #expect(QuotaInterval.backoff(intervalMinutes: 5, previous: nil) == 600)
        #expect(QuotaInterval.backoff(intervalMinutes: 5, previous: 600) == 1200)
        #expect(QuotaInterval.backoff(intervalMinutes: 5, previous: 3000) == 3600)
    }

    @Test func glassLevels() {
        #expect(GlassTransparency.backingOpacity(0.5) == 0)
        #expect(GlassTransparency.backingOpacity(1) == 0)
        #expect(abs(GlassTransparency.backingOpacity(0) - 0.9) < 1e-9)
        #expect(GlassTransparency.usesClearGlass(0.8) && !GlassTransparency.usesClearGlass(0.5))
    }
}
