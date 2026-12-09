import AppKit
import SwiftUI
import TokenBarCore

/// The window that opens from the menu bar icon.
struct PopoverView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if model.showingSettings {
                SettingsPanel()
            } else {
                AgentSwitcher()
                QuotaSection()
                StatTiles()
                HeatmapCard()
                FooterBar()
            }
        }
        .padding(14)
        .frame(width: 372)
        .onAppear { model.popoverOpened() }
    }
}

extension View {
    /// A Liquid Glass card.
    func glassCard(cornerRadius: CGFloat = 16) -> some View {
        padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    }
}

/// One-click switching between agents: a row of tabs, each with a
/// monochrome glyph, the name and a thin bar of the agent's current usage.
struct AgentSwitcher: View {
    @Environment(AppModel.self) private var model
    @Namespace private var selectionNamespace

    var body: some View {
        HStack(spacing: 4) {
            ForEach(model.switcherAgents) { agent in
                tab(title: agent.shortName, kind: AgentIconKind(agent), tint: agent.tint,
                    usage: model.primaryUsedPercent(for: agent), target: .agent(agent))
            }
            if model.visibleAgents.count > 1 {
                tab(title: "全部", kind: .all, tint: .accentColor, usage: nil, target: .all)
            }
        }
    }

    private func tab(title: String, kind: AgentIconKind, tint: Color, usage: Double?, target: Selection) -> some View {
        let isOn = model.selection == target
        return Button {
            withAnimation(.smooth(duration: 0.25)) { model.selection = target }
        } label: {
            VStack(spacing: 3) {
                MonoAgentGlyph(kind: kind, size: 16)
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                UsageHairline(fraction: usage.map { $0 / 100 }, tint: tint, onAccent: isOn)
            }
            .foregroundStyle(isOn ? Color.white : Color.secondary)
            .padding(.top, 6)
            .padding(.bottom, 5)
            .frame(maxWidth: .infinity)
            .background {
                if isOn {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.accentColor.gradient)
                        .matchedGeometryEffect(id: "selection", in: selectionNamespace)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .help("切换到 \(title)")
    }
}

/// The 3 pt usage bar under a tab's name. Keeps its height when there is
/// no quota so all tabs line up.
struct UsageHairline: View {
    let fraction: Double?
    let tint: Color
    let onAccent: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            if let fraction {
                Capsule().fill(onAccent ? Color.white.opacity(0.3) : Color.secondary.opacity(0.2))
                Capsule()
                    .fill(onAccent ? Color.white.opacity(0.95) : tint)
                    .frame(width: max(3, 32 * min(1, max(0, fraction))))
            }
        }
        .frame(width: 32, height: 3)
    }
}

/// Subscription windows for the selected agent, or a compact list for "全部".
struct QuotaSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("订阅额度").font(.headline)
                Spacer()
                if case .agent(let agent) = model.selection, case .loaded(let info)? = model.quotas[agent], let plan = info.plan {
                    Text(plan)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
            switch model.selection {
            case .all:
                ForEach(model.visibleAgents) { agent in
                    AgentQuotaRows(agent: agent, compact: true)
                }
            case .agent(let agent):
                AgentQuotaRows(agent: agent, compact: false)
            }
        }
        .glassCard()
    }
}

struct AgentQuotaRows: View {
    @Environment(AppModel.self) private var model
    let agent: AgentID
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if compact {
                HStack(spacing: 5) {
                    AgentIcon(agent, size: 12)
                    Text(agent.shortName)
                    if case .loaded(let info)? = model.quotas[agent], info.resetCount() > 0 {
                        Text("↺\(info.resetCount())")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .help("还有 \(info.resetCount()) 张重置卡")
                    }
                }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(agent.tint)
            }
            switch model.quotas[agent] ?? .idle {
            case .idle, .loading:
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("正在获取额度…").font(.caption).foregroundStyle(.secondary)
                }
            case .failed(let message):
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            case .loaded(let info):
                if info.windows.isEmpty {
                    Text("接口没有返回额度数据").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(compact ? Array(info.windows.prefix(agent == .antigravity ? 4 : 2)) : info.windows) { window in
                        QuotaBar(window: window)
                    }
                }
                if !compact, info.resetCredits != nil {
                    ResetCreditsRow(info: info, tint: agent.tint)
                }
                if let note = info.sourceNote {
                    Text(note).font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

/// "重置卡  完整 1 · Fable 0 · 最早 12月16日 到期". Read-only.
struct ResetCreditsRow: View {
    let info: QuotaInfo
    let tint: Color

    var text: String {
        var parts: [String] = []
        if info.agent == .claude {
            parts.append("完整 \(info.resetCount(.full))")
            parts.append("Fable \(info.resetCount(.fable))")
        } else {
            parts.append("\(info.resetCount()) 张")
        }
        if let expiry = info.earliestResetExpiry {
            let many = info.resetCredits.map { $0.filter { $0.count > 0 }.count > 1 } ?? false
            parts.append("\(many ? "最早 " : "")\(expiry.formatted(.dateTime.month(.defaultDigits).day()))到期")
        }
        return parts.joined(separator: " · ")
    }

    var tooltip: String {
        (info.resetCredits ?? []).filter { $0.count > 0 }.map { credit in
            let date = credit.expiresAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "未知"
            return "\(credit.title ?? (credit.kind == .fable ? "Fable 重置" : "完整重置")) ×\(credit.count)，\(date) 到期"
        }.joined(separator: "\n")
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.counterclockwise")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
            Text("重置卡").font(.caption.weight(.medium))
            Text(text)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .help(tooltip)
    }
}

struct QuotaBar: View {
    let window: QuotaWindow

    private var barColor: Color {
        if window.usedPercent >= 95 { return .red }
        if window.usedPercent >= 80 { return .orange }
        return Color(red: 0.25, green: 0.55, blue: 1.0)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).font(.caption.weight(.medium))
                Spacer()
                Text("已用 \(Int(window.usedPercent.rounded()))%")
                    .font(.caption.monospacedDigit())
            }
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.1))
                    Capsule()
                        .fill(barColor)
                        .frame(width: max(4, proxy.size.width * min(1, window.usedPercent / 100)))
                }
            }
            .frame(height: 6)
            let reset = TokenFormat.resetText(window.resetsAt)
            if !reset.isEmpty {
                Text(reset).font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
}

/// Today / this week / all time.
struct StatTiles: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            tile("今天", model.todayTokens)
            tile("本周", model.weekTokens)
            tile("累计", model.allTimeTokens)
        }
    }

    private func tile(_ title: String, _ counts: TokenCounts) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(TokenFormat.short(model.displayTotal(counts)))
                .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .help(TokenFormat.breakdown(counts))
    }
}

struct FooterBar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Button {
                model.refreshNow()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.glass)
            .help("刷新")

            Button {
                withAnimation(.smooth(duration: 0.2)) { model.showingSettings = true }
            } label: {
                Image(systemName: "gearshape")
            }
            .buttonStyle(.glass)
            .help("设置")

            Spacer()

            Text(model.statusText)
                .font(.caption2)
                .foregroundStyle(.secondary)

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
            }
            .buttonStyle(.glass)
            .help("退出 Token bar")
        }
    }
}
