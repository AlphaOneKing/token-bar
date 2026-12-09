import Foundation
import Testing
@testable import TokenBarCore

struct ResetTicketTests {
    let now = Date(timeIntervalSince1970: 2_000_000_000)

    func info(_ agent: AgentID, _ credits: [ResetCredit]?) -> QuotaInfo {
        QuotaInfo(agent: agent, plan: nil, windows: [], fetchedAt: now, resetCredits: credits)
    }

    @Test func urgencyThresholds() {
        #expect(ResetUrgency.of(nil, now: now) == .none)
        #expect(ResetUrgency.of(now.addingTimeInterval(8 * 86_400), now: now) == .calm)
        #expect(ResetUrgency.of(now.addingTimeInterval(7 * 86_400), now: now) == .soon)
        #expect(ResetUrgency.of(now.addingTimeInterval(48 * 3600), now: now) == .critical)
        #expect(ResetUrgency.of(now.addingTimeInterval(-60), now: now) == .critical)
    }

    @Test func countdownText() {
        #expect(ResetTickets.countdown(nil, now: now) == nil)
        #expect(ResetTickets.countdown(now.addingTimeInterval(6 * 86_400 + 3600), now: now) == "6 天")
        #expect(ResetTickets.countdown(now.addingTimeInterval(2 * 86_400), now: now) == "2 天")
        #expect(ResetTickets.countdown(now.addingTimeInterval(47 * 3600 + 59 * 60), now: now) == "47 小时")
        #expect(ResetTickets.countdown(now.addingTimeInterval(18 * 3600), now: now) == "18 小时")
        #expect(ResetTickets.countdown(now.addingTimeInterval(45 * 60), now: now) == "45 分钟")
        #expect(ResetTickets.countdown(now.addingTimeInterval(20), now: now) == "1 分钟")
        #expect(ResetTickets.countdown(now.addingTimeInterval(-1), now: now) == "已过期")
    }

    @Test func claudeGroupsSameKindAndExpiryAndShowsUsedUpKinds() {
        let soon = now.addingTimeInterval(3 * 86_400)
        let later = now.addingTimeInterval(30 * 86_400)
        let tickets = ResetTickets.build(info(.claude, [
            ResetCredit(kind: .full, count: 1, expiresAt: later, title: "A", clears: ["five_hour", "seven_day"]),
            ResetCredit(kind: .full, count: 2, expiresAt: later, title: "B", clears: ["five_hour", "seven_day"]),
            ResetCredit(kind: .full, count: 1, expiresAt: soon, title: "C", clears: ["five_hour"]),
            ResetCredit(kind: .fable, count: 0, expiresAt: later, title: "F"),
        ]))!
        #expect(tickets.map(\.count) == [1, 3, 0])
        #expect(tickets[0].expiresAt == soon)
        #expect(tickets[0].caption == "5 小时额度")
        #expect(tickets[1].caption == "5 小时 + 每周额度")
        #expect(tickets[1].vendorText == ["A", "B"])
        #expect(tickets[2].title == "Fable 重置")
        #expect(tickets[2].isUsedUp)
        #expect(tickets[2].caption == "5 小时 + Fable 每周用量")
        #expect(ResetTickets.summary(tickets, now: now) == "4 张 · 最早 3 天后到期")
    }

    @Test func claudeWithNothingListsBothKindsUsedUp() {
        let tickets = ResetTickets.build(info(.claude, []))!
        #expect(tickets.map(\.title) == ["完整重置", "Fable 重置"])
        #expect(tickets.allSatisfy { $0.isUsedUp })
        #expect(ResetTickets.summary(tickets, now: now) == "重置卡已用完")
        #expect(ResetTickets.build(info(.claude, nil)) == nil)
    }

    @Test func codexOneTicketPerCard() {
        let a = now.addingTimeInterval(20 * 86_400)
        let b = now.addingTimeInterval(36 * 3600)
        let tickets = ResetTickets.build(info(.codex, [
            ResetCredit(kind: .full, count: 1, expiresAt: a, title: "Full reset (Weekly + 5 hr)", detail: "Thanks", clears: ["five_hour", "seven_day"]),
            ResetCredit(kind: .full, count: 1, expiresAt: b, title: "完全重置（每周 + 5 小时）", clears: ["five_hour", "seven_day"]),
        ]))!
        #expect(tickets.count == 2)
        #expect(tickets.map(\.expiresAt) == [b, a])
        #expect(tickets.allSatisfy { $0.title == "完整重置" })
        #expect(tickets[1].vendorText == ["Full reset (Weekly + 5 hr)", "Thanks"])
        #expect(ResetTickets.summary(tickets, now: now) == "2 张 · 最早 36 小时后到期")

        let summaryOnly = ResetTickets.build(info(.codex, [ResetCredit(kind: .full, count: 2, expiresAt: nil)]))!
        #expect(summaryOnly.count == 1 && summaryOnly[0].count == 2)
        #expect(ResetTickets.summary(summaryOnly, now: now) == "2 张")

        let none = ResetTickets.build(info(.codex, []))!
        #expect(none.count == 1 && none[0].isUsedUp)
    }
}
