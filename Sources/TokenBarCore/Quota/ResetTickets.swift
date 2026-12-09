import Foundation

/// How close a reset card is to expiring.
public enum ResetUrgency: Int, Sendable, Comparable {
    case none = 0
    /// More than 7 days left.
    case calm
    /// 7 days or less.
    case soon
    /// 48 hours or less.
    case critical

    public static func < (a: ResetUrgency, b: ResetUrgency) -> Bool { a.rawValue < b.rawValue }

    public static func of(_ expiresAt: Date?, now: Date = Date()) -> ResetUrgency {
        guard let expiresAt else { return .none }
        let left = expiresAt.timeIntervalSince(now)
        if left <= 48 * 3600 { return .critical }
        if left <= 7 * 86_400 { return .soon }
        return .calm
    }
}

/// One ticket as the popover shows it: a group of identical cards, or a
/// used-up kind shown dimmed.
public struct ResetTicket: Sendable, Hashable, Identifiable {
    public var id: String
    public var kind: ResetCredit.Kind
    public var count: Int
    public var expiresAt: Date?
    /// "完整重置" / "Fable 重置".
    public var title: String
    /// What it clears, e.g. "5 小时 + 每周额度".
    public var caption: String
    /// The vendor's titles and descriptions, for the tooltip.
    public var vendorText: [String]

    public var isUsedUp: Bool { count == 0 }
}

public enum ResetTickets {
    /// Groups an agent's cards into tickets. Claude: same kind and expiry
    /// become one ticket ×N, and a kind with nothing left appears once as
    /// used up. Codex: one ticket per card; with none left, one used-up
    /// ticket. nil when the server sent no reset data.
    public static func build(_ info: QuotaInfo) -> [ResetTicket]? {
        guard let credits = info.resetCredits else { return nil }
        var tickets: [ResetTicket] = []
        let live = credits.filter { $0.count > 0 }

        switch info.agent {
        case .claude:
            var groups: [String: ResetTicket] = [:]
            var order: [String] = []
            for credit in live {
                let key = "\(credit.kind.rawValue)|\(credit.expiresAt?.timeIntervalSince1970 ?? 0)"
                if groups[key] == nil {
                    order.append(key)
                    groups[key] = ResetTicket(id: key, kind: credit.kind, count: 0, expiresAt: credit.expiresAt,
                                              title: title(for: credit.kind), caption: caption(for: credit), vendorText: [])
                }
                groups[key]?.count += credit.count
                if let t = credit.title, !(groups[key]?.vendorText.contains(t) ?? true) { groups[key]?.vendorText.append(t) }
            }
            tickets = order.compactMap { groups[$0] }
            for kind in [ResetCredit.Kind.full, .fable] where !tickets.contains(where: { $0.kind == kind }) {
                let sample = credits.first { $0.kind == kind } ?? ResetCredit(kind: kind, count: 0, expiresAt: nil)
                tickets.append(ResetTicket(id: "\(kind.rawValue)|used", kind: kind, count: 0, expiresAt: nil,
                                           title: title(for: kind), caption: caption(for: sample), vendorText: []))
            }
        default:
            for (index, credit) in live.enumerated() {
                tickets.append(ResetTicket(
                    id: "\(index)|\(credit.expiresAt?.timeIntervalSince1970 ?? 0)",
                    kind: credit.kind, count: credit.count, expiresAt: credit.expiresAt,
                    title: vendorTitle(credit.title) ?? title(for: credit.kind),
                    caption: caption(for: credit),
                    vendorText: [credit.title, credit.detail].compactMap { $0 }
                ))
            }
            if tickets.isEmpty {
                tickets.append(ResetTicket(id: "used", kind: .full, count: 0, expiresAt: nil, title: title(for: .full),
                                           caption: caption(for: ResetCredit(kind: .full, count: 0, expiresAt: nil, clears: ["five_hour", "seven_day"])),
                                           vendorText: []))
            }
        }
        // Live cards first, soonest expiry first; used-up kinds last.
        return tickets.sorted { a, b in
            if a.isUsedUp != b.isUsedUp { return !a.isUsedUp }
            return (a.expiresAt ?? .distantFuture) < (b.expiresAt ?? .distantFuture)
        }
    }

    static func title(for kind: ResetCredit.Kind) -> String {
        kind == .fable ? "Fable 重置" : "完整重置"
    }

    /// Codex titles such as "Full reset (Weekly + 5 hr)" read as 完整重置.
    static func vendorTitle(_ title: String?) -> String? {
        guard let title, !title.isEmpty else { return nil }
        let lower = title.lowercased()
        if lower.contains("full reset") || title.contains("完全重置") || title.contains("完整重置") { return "完整重置" }
        return title
    }

    static func caption(for credit: ResetCredit) -> String {
        if credit.kind == .fable { return "5 小时 + Fable 每周用量" }
        var parts: [String] = []
        if credit.clears.contains("five_hour") { parts.append("5 小时") }
        if credit.clears.contains(where: { $0.hasPrefix("seven_day") }) { parts.append("每周") }
        if parts.isEmpty { return "清空用量限额" }
        return parts.joined(separator: " + ") + "额度"
    }

    /// "6 天", "18 小时", "45 分钟".
    public static func countdown(_ expiresAt: Date?, now: Date = Date()) -> String? {
        guard let expiresAt else { return nil }
        let seconds = Int(expiresAt.timeIntervalSince(now))
        if seconds <= 0 { return "已过期" }
        if seconds >= 2 * 86_400 { return "\(seconds / 86_400) 天" }
        if seconds >= 3600 { return "\(seconds / 3600) 小时" }
        return "\(max(1, seconds / 60)) 分钟"
    }

    /// "3 张 · 最早 4 天后到期" for the compact 全部 list.
    public static func summary(_ tickets: [ResetTicket], now: Date = Date()) -> String {
        let live = tickets.filter { !$0.isUsedUp }
        let total = live.reduce(0) { $0 + $1.count }
        guard total > 0 else { return "重置卡已用完" }
        guard let earliest = live.compactMap(\.expiresAt).min(), let left = countdown(earliest, now: now) else {
            return "\(total) 张"
        }
        return "\(total) 张 · \(live.count > 1 ? "最早 " : "")\(left)后到期"
    }
}
