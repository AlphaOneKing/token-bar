import Foundation
import Testing
@testable import TokenBarCore

struct CreditsTests {
    let limits: [String: Any] = ["rate_limit": ["primary_window": ["used_percent": 10, "limit_window_seconds": 18000]]]

    func codex(_ credits: Any?) -> QuotaInfo {
        var json = limits
        if let credits { json["credits"] = credits }
        return CodexQuotaClient.parse(json: json)
    }

    @Test func codexCredits() {
        let info = codex(["has_credits": true, "unlimited": false, "balance": "1234.5",
                          "approx_local_messages": [10, 40], "approx_cloud_messages": [3, 7], "overage_limit_reached": false])
        #expect(info.credits?.balance == 1234.5)
        #expect(info.credits?.summary == "余额 1,234.50")
        #expect(info.credits?.localMessages == 10...40)
        #expect(info.credits?.cloudMessages == 3...7)
        #expect(codex(["has_credits": false, "unlimited": true, "balance": "0"]).credits?.summary == "无限")
        // A balance without the flag still shows.
        #expect(codex(["has_credits": false, "unlimited": false, "balance": "5"]).credits != nil)
    }

    @Test func codexNoCreditsHidden() {
        #expect(codex(nil).credits == nil)
        #expect(codex(NSNull()).credits == nil)
        #expect(codex(["has_credits": false, "unlimited": false, "balance": "0"]).credits == nil)
        #expect(codex(["has_credits": false, "unlimited": false, "balance": NSNull()]).credits == nil)
    }

    @Test func claudeExtraUsage() {
        let base: [String: Any] = ["five_hour": ["utilization": 5]]
        var json = base
        json["extra_usage"] = ["is_enabled": true, "monthly_limit": 5000, "used_credits": 1234, "utilization": 24.68]
        let extra = ClaudeQuotaClient.parse(json: json, plan: nil).extraUsage
        #expect(extra?.summary == "$12.34 / $50.00")
        #expect(abs((extra?.fraction ?? 0) - 0.2468) < 0.0001)

        json["extra_usage"] = ["is_enabled": true, "monthly_limit": 5000, "used_credits": 250, "currency": "eur", "decimal_places": 0]
        #expect(ClaudeQuotaClient.parse(json: json, plan: nil).extraUsage?.summary == "€250.00 / €5,000.00")
        json["extra_usage"] = ["is_enabled": false, "monthly_limit": 5000, "used_credits": 0]
        #expect(ClaudeQuotaClient.parse(json: json, plan: nil).extraUsage == nil)
        json["extra_usage"] = NSNull()
        #expect(ClaudeQuotaClient.parse(json: json, plan: nil).extraUsage == nil)
        #expect(ClaudeQuotaClient.parse(json: base, plan: nil).extraUsage == nil)
    }

    @Test func amounts() {
        #expect(MoneyFormat.amount(9876.543) == "9,876.54")
        #expect(MoneyFormat.amount(0) == "0.00")
        #expect(MoneyFormat.currency(3, code: "EUR") == "€3.00")
    }
}
