import AppKit
import SwiftUI
import TokenBarCore

/// The window that opens from the menu bar icon.
struct PopoverView: View {
    @Environment(AppModel.self) private var model
    @StateWrapper private var contentHeight: CGFloat = 400

    var body: some View {
        // The switcher stays at the top and the footer at the bottom; the
        // rest scrolls when the screen is too short to show it all.
        VStack(alignment: .leading, spacing: 10) {
            if !model.showingSettings, case .tabs = model.switcherLayout {
                AgentSwitcher()
            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 10) {
                    if model.showingSettings {
                        SettingsPanel()
                    } else {
                        switch model.switcherLayout {
                        case .empty:
                            NoAgentsView()
                        case .single, .tabs:
                            QuotaSection()
                            StatTiles()
                            HeatmapCard()
                        }
                    }
                }
                .padding(.vertical, 1)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .scrollIndicators(.automatic)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollPhaseChange { _, phase in
                if phase != .idle { model.hover.close() }
            }
            // As tall as the content, up to what the screen allows.
            .frame(height: min(contentHeight, model.scrollAreaMaxHeight))
            if !model.showingSettings {
                FooterBar()
            }
        }
        .padding(14)
        .frame(width: 372)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { model.popoverHeight = $0 }
        .background(HostWindowReader { window in
            if model.hover.hostWindow !== window { model.hover.hostWindow = window }
        })
        .onAppear { model.popoverOpened() }
        .onDisappear { model.hover.close() }
    }
}

extension View {
    /// A Liquid Glass card.
    func glassCard(cornerRadius: CGFloat = 16) -> some View {
        padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .tbGlass(in: .rect(cornerRadius: cornerRadius))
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
        .modifier(OptionalHoverDetail(target: { if case .agent(let a) = target { return .agent(a) } else { return nil } }()))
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
                        .hoverDetail(.quota(agent))
                }
            case .agent(let agent):
                AgentQuotaRows(agent: agent, compact: false)
                    .hoverDetail(.quota(agent))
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
                if compact {
                    ResetCardsChip(info: info, tint: agent.tint)
                } else {
                    ResetCardsSection(info: info, tint: agent.tint)
                }
                if let note = info.sourceNote {
                    Text(note).font(.caption2).foregroundStyle(.tertiary)
                }
            }
        }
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
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                tile("今天", model.todayTokens, model.cost(.today)).hoverDetail(.period(.today))
                tile("本周", model.weekTokens, model.cost(.week)).hoverDetail(.period(.week))
                tile("累计", model.allTimeTokens, model.cost(.allTime)).hoverDetail(.period(.allTime))
            }
            if model.selectedAgents.contains(where: \.hasLocalTokenLogs) {
                MonthlyCostRow(month: model.cost(.month),
                               fees: model.selectedMonthlyFees.map { ($0.agent.shortName, $0.fee) })
            }
        }
    }

    private func tile(_ title: String, _ counts: TokenCounts, _ cost: CostSummary) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(TokenFormat.short(model.displayTotal(counts)))
                .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                .contentTransition(.numericText())
            CostLine(cost: cost)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .tbGlass(in: .rect(cornerRadius: 14))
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

/// Liquid Glass whose see-through level follows the 玻璃透明度 setting:
/// clear glass at the high end, regular glass in the middle, and a
/// window-coloured backing that makes it more opaque at the low end.
struct AdjustableGlass<S: Shape>: ViewModifier {
    @Environment(AppModel.self) private var model
    let shape: S
    var tint: Color? = nil

    func body(content: Content) -> some View {
        let t = model.glassTransparency
        let base: Glass = GlassTransparency.usesClearGlass(t) ? .clear : .regular
        content
            .background {
                shape.fill(Color(nsColor: .windowBackgroundColor).opacity(GlassTransparency.backingOpacity(t)))
            }
            .glassEffect(tint.map { base.tint($0) } ?? base, in: shape)
    }
}

extension View {
    func tbGlass<S: Shape>(in shape: S, tint: Color? = nil) -> some View {
        modifier(AdjustableGlass(shape: shape, tint: tint))
    }
}

/// Shown when none of the supported agents is found on this Mac.
struct NoAgentsView: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("没有检测到支持的 agent").font(.headline)
            Text("Token bar 支持以下工具，装好并用过一次后会自动出现：")
                .font(.caption)
                .foregroundStyle(.secondary)
            ForEach(AgentID.allCases) { agent in
                HStack(spacing: 8) {
                    AgentIcon(agent, size: 16)
                    Text(agent.displayName).font(.system(size: 12, weight: .medium))
                }
            }
        }
        .glassCard()
    }
}
