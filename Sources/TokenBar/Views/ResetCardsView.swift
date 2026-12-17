import AppKit
import SwiftUI
import TokenBarCore

extension ResetUrgency {
    /// Orange within 7 days, red within 48 hours; neutral otherwise (the
    /// agent's own tint can be orange, so it is not used for "calm").
    func color(tint: Color) -> Color {
        switch self {
        case .critical: return .red
        case .soon: return .orange
        case .calm, .none: return .secondary
        }
    }
}

/// Where each vendor lets you use a reset card. Token bar itself never
/// redeems one.
enum ResetCardLinks {
    static func manageURL(for agent: AgentID) -> URL? {
        switch agent {
        case .claude: return URL(string: "https://claude.ai/settings/usage")
        case .codex: return URL(string: "https://chatgpt.com/codex/settings/usage")
        default: return nil
        }
    }
}

/// The 重置卡 section of an agent's quota card: a header with the count and
/// a 管理 link, then the cards as tickets in a two-column grid.
struct ResetCardsSection: View {
    let info: QuotaInfo
    let tint: Color

    var body: some View {
        if let tickets = ResetTickets.build(info) {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                content(tickets, now: context.date)
            }
        }
    }

    private func content(_ tickets: [ResetTicket], now: Date) -> some View {
        let total = tickets.reduce(0) { $0 + $1.count }
        return VStack(alignment: .leading, spacing: 8) {
            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
            HStack(spacing: 6) {
                Image(systemName: "ticket")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(tint)
                Text("重置卡").font(.caption.weight(.semibold))
                Text("\(total)")
                    .font(.system(size: 10, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(total > 0 ? Color.white : Color.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(total > 0 ? tint : Color.primary.opacity(0.1)))
                Spacer(minLength: 0)
                if let url = ResetCardLinks.manageURL(for: info.agent) {
                    Button {
                        NSWorkspace.shared.open(url)
                    } label: {
                        HStack(spacing: 2) {
                            Text("管理")
                            Image(systemName: "arrow.up.right").font(.system(size: 8, weight: .bold))
                        }
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(tint)
                    }
                    .buttonStyle(.plain)
                    .help("在浏览器里打开用量页面，在那里使用重置卡")
                }
            }
            let columns = tickets.count == 1
                ? [GridItem(.flexible())]
                : [GridItem(.flexible(), spacing: 8), GridItem(.flexible())]
            LazyVGrid(columns: columns, alignment: .leading, spacing: 8) {
                ForEach(tickets) { ticket in
                    ResetTicketView(ticket: ticket, tint: tint, now: now)
                }
            }
        }
    }
}

/// One ticket: kind and what it clears on the left, a perforation, then a
/// stub with the count and the time left.
struct ResetTicketView: View {
    let ticket: ResetTicket
    let tint: Color
    let now: Date

    static let stubWidth: CGFloat = 46
    static let height: CGFloat = 44

    var urgency: ResetUrgency { ticket.isUsedUp ? .none : ResetUrgency.of(ticket.expiresAt, now: now) }

    var tooltip: String {
        var lines: [String] = []
        if ticket.isUsedUp {
            lines.append("\(ticket.title)：已用完")
        } else {
            lines.append("\(ticket.title) ×\(ticket.count)：\(ticket.caption)")
            if let date = ticket.expiresAt {
                lines.append(date.formatted(.dateTime.month(.defaultDigits).day().hour().minute()) + " 到期")
            }
        }
        lines += ticket.vendorText
        return lines.joined(separator: "\n")
    }

    var body: some View {
        let shape = TicketShape(stubWidth: Self.stubWidth)
        let accent = urgency.color(tint: tint)
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(ticket.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    if urgency == .critical {
                        Text("即将到期")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.red))
                            .fixedSize()
                    }
                }
                // ×0 on the right already says it is used up.
                Text(ticket.caption)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 1) {
                Text("×\(ticket.count)")
                    .font(.system(size: 15, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(ticket.isUsedUp ? Color.secondary : tint)
                if let left = ResetTickets.countdown(ticket.expiresAt, now: now), !ticket.isUsedUp {
                    HStack(spacing: 3) {
                        Circle().fill(accent).frame(width: 4, height: 4)
                        Text(left)
                            .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(urgency >= .soon ? accent : Color.secondary)
                    }
                    .lineLimit(1)
                    .fixedSize()
                }
            }
            .frame(width: Self.stubWidth)
        }
        .frame(height: Self.height)
        .background {
            shape.fill(
                LinearGradient(colors: [tint.opacity(0.20), tint.opacity(0.08)], startPoint: .topLeading, endPoint: .bottomTrailing)
            )
        }
        .overlay {
            shape.stroke(Color.white.opacity(0.35), lineWidth: 0.5)
            Perforation(stubWidth: Self.stubWidth)
                .stroke(tint.opacity(0.45), style: StrokeStyle(lineWidth: 0.8, dash: [2.5, 2.5]))
        }
        .contentShape(shape)
        .opacity(ticket.isUsedUp ? 0.5 : 1)
        .help(tooltip)
    }
}

/// A rounded rectangle with two half-circle notches, top and bottom, where
/// the stub begins. Drawn as one outline so both fill and stroke follow
/// the notches.
struct TicketShape: Shape {
    var stubWidth: CGFloat
    var cornerRadius: CGFloat = 10
    var notchRadius: CGFloat = 4

    func path(in rect: CGRect) -> Path {
        let r = min(cornerRadius, rect.height / 2)
        let n = notchRadius
        let x = rect.maxX - stubWidth
        var p = Path()
        p.move(to: CGPoint(x: rect.minX + r, y: rect.minY))
        p.addLine(to: CGPoint(x: x - n, y: rect.minY))
        p.addArc(center: CGPoint(x: x, y: rect.minY), radius: n, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
        p.addLine(to: CGPoint(x: rect.maxX - r, y: rect.minY))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.minY + r), radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addArc(center: CGPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        p.addLine(to: CGPoint(x: x + n, y: rect.maxY))
        p.addArc(center: CGPoint(x: x, y: rect.maxY), radius: n, startAngle: .degrees(0), endAngle: .degrees(180), clockwise: true)
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.maxY - r), radius: r, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        p.addLine(to: CGPoint(x: rect.minX, y: rect.minY + r))
        p.addArc(center: CGPoint(x: rect.minX + r, y: rect.minY + r), radius: r, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// The dashed line between the notches.
struct Perforation: Shape {
    var stubWidth: CGFloat
    var inset: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let x = rect.maxX - stubWidth
        path.move(to: CGPoint(x: x, y: rect.minY + inset))
        path.addLine(to: CGPoint(x: x, y: rect.maxY - inset))
        return path
    }
}

/// The compact line in the 全部 list: "🎫 3 张 · 最早 4 天后到期".
struct ResetCardsChip: View {
    let info: QuotaInfo
    let tint: Color

    var body: some View {
        if let tickets = ResetTickets.build(info) {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let live = tickets.filter { !$0.isUsedUp }
                let urgency = live.map { ResetUrgency.of($0.expiresAt, now: context.date) }.max() ?? .none
                let color = live.isEmpty ? Color.secondary : urgency.color(tint: tint)
                HStack(spacing: 4) {
                    Image(systemName: "ticket").font(.system(size: 9, weight: .semibold))
                    Text(ResetTickets.summary(tickets, now: context.date))
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                }
                .foregroundStyle(color)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(color.opacity(0.12)))
                .help(tickets.map { $0.isUsedUp ? "\($0.title)：已用完" : "\($0.title) ×\($0.count)" }.joined(separator: "\n"))
            }
        }
    }
}
