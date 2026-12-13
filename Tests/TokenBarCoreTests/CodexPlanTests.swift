import Foundation
import Testing
@testable import TokenBarCore

struct CodexPlanTests {
    @Test func names() {
        #expect(CodexPlan.displayName(raw: "prolite") == "Pro 100")
        #expect(CodexPlan.displayName(raw: "pro") == "Pro")
        #expect(CodexPlan.displayName(raw: "pro", tier: .pro200) == "Pro 200")
        #expect(CodexPlan.displayName(raw: "pro", tier: .pro500) == "Pro 500")
        // An explicit tier from the server wins over the setting.
        #expect(CodexPlan.displayName(raw: "prolite", tier: .pro500) == "Pro 100")
        #expect(CodexPlan.displayName(raw: "plus") == "Plus")
        #expect(CodexPlan.displayName(raw: "go") == "Go")
        #expect(CodexPlan.displayName(raw: "team") == "Business")
        #expect(CodexPlan.displayName(raw: nil) == nil)
        #expect(CodexQuotaClient.parse(json: ["plan_type": "prolite"]).plan == "Pro 100")
    }

    @Test func fees() {
        #expect(SubscriptionFees.defaultFee(agent: .codex, plan: "Pro 100") == 100)
        #expect(SubscriptionFees.defaultFee(agent: .codex, plan: "Pro 200") == 200)
        #expect(SubscriptionFees.defaultFee(agent: .codex, plan: "Pro 500") == 500)
        #expect(SubscriptionFees.defaultFee(agent: .codex, plan: "Pro") == 200)
        #expect(SubscriptionFees.defaultFee(agent: .codex, plan: "Plus") == 20)
        #expect(SubscriptionFees.defaultFee(agent: .codex, plan: "Go") == 8)
    }

    @Test func multiples() {
        #expect(CodexPlan.ProTier.of(planName: "Pro 200")?.plusMultiple == 10)
        #expect(CodexPlan.ProTier.of(planName: "Pro 100")?.plusMultiple == 5)
        #expect(CodexPlan.ProTier.of(planName: "Pro 500")?.plusMultiple == 25)
        #expect(CodexPlan.ProTier.of(planName: "Pro") == nil)
    }
}
