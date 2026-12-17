import AppKit
import SwiftUI
import TokenBarCore

/// The window that opens from the menu bar icon.
struct PopoverView: View {
    @Environment(AppModel.self) private var model
    @StateWrapper private var contentHeight: CGFloat = 400
    @StateWrapper private var scroll = ScrollMetrics()
    @StateWrapper private var indicatorVisible = false
    @StateWrapper private var hideTask: Task<Void, Never>?

    /// Shows the indicator, then fades it out a second after scrolling stops.
    private func showIndicator() {
        guard scroll.isScrollable else { return }
        withAnimation(.easeOut(duration: 0.15)) { indicatorVisible = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.4)) { indicatorVisible = false }
        }
    }

    var body: some View {
        // The switcher stays at the top and the footer at the bottom; the
        // rest scrolls when the screen is too short to show it all.
        VStack(alignment: .leading, spacing: 10) {
            if !model.showingSettings, case .tabs = model.switcherLayout {
                AgentSwitcher()
                // A hairline between the tabs and the cards, as in CodexBar.
                Rectangle()
                    .fill(Color.primary.opacity(0.12))
                    .frame(height: 0.5)
                    .padding(.horizontal, 2)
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
                // The cards keep their inset; the scroll area itself reaches
                // the window edge so the indicator has a gutter of its own.
                .padding(.horizontal, 14)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            // The system scroller would sit on top of the cards; ours lives
            // in the right-hand margin instead.
            .scrollIndicators(.never)
            .scrollBounceBehavior(.basedOnSize)
            .onScrollGeometryChange(for: ScrollMetrics.self) { geo in
                ScrollMetrics(offset: geo.contentOffset.y, content: geo.contentSize.height, visible: geo.containerSize.height)
            } action: { _, metrics in
                scroll = metrics
            }
            .onScrollPhaseChange { _, phase in
                if phase != .idle {
                    model.hover.close()
                    showIndicator()
                }
            }
            .mask { EdgeFadeMask(top: scroll.canScrollUp, bottom: scroll.canScrollDown) }
            .overlay(alignment: .topTrailing) {
                ScrollIndicator(metrics: scroll, visible: indicatorVisible)
                    .padding(.trailing, 5)
                    .onHover { inside in
                        if inside { showIndicator() }
                    }
            }
            // As tall as the content, up to what the screen allows.
            .frame(height: min(contentHeight, model.scrollAreaMaxHeight))
            .padding(.horizontal, -14)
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
            ForEach(model.visibleAgents) { agent in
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
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("订阅额度").font(.headline)
                    if case .agent(let agent) = model.selection {
                        Text(agent.displayName).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 12)
                if case .agent(let agent) = model.selection {
                    VStack(alignment: .trailing, spacing: 2) {
                        if let account = model.accountText(for: agent) {
                            Text(account)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        if let plan = model.detectedPlan(for: agent) {
                            Text(plan)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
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
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(agent.tint)
                    Spacer(minLength: 8)
                    if let account = model.accountText(for: agent) {
                        Text(account)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
            }
            let failure = model.quotaFailures[agent]
            if let failure {
                QuotaFailureLine(failure: failure)
            }
            switch model.quotas[agent] ?? .idle {
            case .idle, .loading:
                if failure == nil {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.small)
                        Text("正在读取额度…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            case .failed(let message):
                if failure == nil {
                    QuotaFailureLine(failure: QuotaFailure(reason: message, at: Date(), lastSuccess: nil, nextRetry: nil))
                }
            case .loaded(let info):
                Group {
                    loadedRows(info)
                }
                .opacity(failure == nil ? 1 : 0.45)
            }
        }
    }

    @ViewBuilder
    private func loadedRows(_ info: QuotaInfo) -> some View {
        VStack(alignment: .leading, spacing: 8) {
                if info.windows.isEmpty {
                    Text("接口没有返回额度数据").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(compact ? Array(info.windows.prefix(agent == .antigravity ? 4 : 2)) : info.windows) { window in
                        QuotaBar(window: window)
                    }
                }
                if let extra = info.extraUsage {
                    ExtraUsageRow(extra: extra)
                }
                if let credits = info.credits {
                    CreditsRow(credits: credits)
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

/// "额度读取失败" and the reason, inside the agent's card. Shown whenever
/// the latest read failed, so old numbers are never taken for current ones.
struct QuotaFailureLine: View {
    let failure: QuotaFailure

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 10, weight: .semibold))
                Text("额度读取失败").font(.caption.weight(.semibold))
                if let last = failure.lastSuccess {
                    Spacer(minLength: 6)
                    Text("上次更新于 \(last.formatted(date: .omitted, time: .shortened))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.secondary)
            Text(failure.reason)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One line for prepaid credits: "积分 … 余额 1,234.56". Only present when
/// the account has credits; details are in the quota hover panel.
struct CreditsRow: View {
    let credits: CreditBalance

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("积分").font(.caption.weight(.medium))
            Spacer()
            Text(credits.summary)
                .font(.caption.monospacedDigit())
                .foregroundStyle(credits.limitReached ? Color.orange : Color.primary)
        }
    }
}

/// One line for Claude extra usage: label, "$used / $limit", thin bar.
struct ExtraUsageRow: View {
    let extra: ExtraUsage

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
                Text("额外用量").font(.caption.weight(.medium))
                Spacer()
                Text(extra.summary).font(.caption.monospacedDigit())
            }
            if let fraction = extra.fraction {
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.primary.opacity(0.1))
                        Capsule().fill(fraction >= 0.9 ? Color.orange : Color.purple.opacity(0.8))
                            .frame(width: max(proxy.size.width * fraction, fraction > 0 ? 3 : 0))
                    }
                }
                .frame(height: 3)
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
                               fees: model.selectedMonthlyFees.map { ($0.agent.shortName, $0.fee) },
                               loading: !model.usageLoadState.hasNumbers)
            }
        }
    }

    private func tile(_ title: String, _ counts: TokenCounts, _ cost: CostSummary) -> some View {
        VStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            if model.usageLoadState.hasNumbers {
                Text(TokenFormat.short(model.displayTotal(counts)))
                    .font(.system(size: 17, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                CostLine(cost: cost)
            } else {
                // Not read yet: unknown, not zero.
                Text("—")
                    .font(.system(size: 17, weight: .semibold, design: .rounded))
                    .foregroundStyle(.tertiary)
                Text("正在读取…").font(.caption2).foregroundStyle(.tertiary)
            }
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
                    .overlay(alignment: .topTrailing) {
                        if model.updates.available != nil {
                            Circle().fill(Color.accentColor).frame(width: 6, height: 6).offset(x: 3, y: -2)
                        }
                    }
            }
            .buttonStyle(.glass)
            .help(model.updates.available == nil ? "设置" : "设置（有新版本）")

            UpdatePill()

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

/// Scroll position of the popover's middle section.
struct ScrollMetrics: Equatable {
    var offset: CGFloat = 0
    var content: CGFloat = 0
    var visible: CGFloat = 0

    var isScrollable: Bool { content > visible + 1 }
    var canScrollUp: Bool { isScrollable && offset > 1 }
    var canScrollDown: Bool { isScrollable && offset < content - visible - 1 }

    /// Thumb position and length, as fractions of the track.
    var thumb: (start: CGFloat, length: CGFloat) {
        guard isScrollable, content > 0 else { return (0, 1) }
        let length = max(0.08, visible / content)
        let progress = min(1, max(0, offset / (content - visible)))
        return (progress * (1 - length), length)
    }
}

/// A thin capsule in the right margin, outside the cards.
struct ScrollIndicator: View {
    let metrics: ScrollMetrics
    let visible: Bool
    /// For the --debug-scroll pictures.
    static let alwaysShow = CommandLine.arguments.contains("--debug-scroll")

    var body: some View {
        GeometryReader { proxy in
            let track = proxy.size.height - 8
            let thumb = metrics.thumb
            Capsule()
                .fill(Color.primary.opacity(0.35))
                .frame(width: 3, height: max(24, track * thumb.length))
                .offset(y: 4 + track * thumb.start)
        }
        .frame(width: 4)
        .opacity((visible || Self.alwaysShow) && metrics.isScrollable ? 1 : 0)
        .allowsHitTesting(metrics.isScrollable)
    }
}

/// Fades the top or bottom edge when there is more to scroll that way.
struct EdgeFadeMask: View {
    let top: Bool
    let bottom: Bool

    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(top ? 0 : 1), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: 18)
            Rectangle().fill(.black)
            LinearGradient(colors: [.black, .black.opacity(bottom ? 0 : 1)], startPoint: .top, endPoint: .bottom)
                .frame(height: 18)
        }
        .animation(.easeOut(duration: 0.2), value: top)
        .animation(.easeOut(duration: 0.2), value: bottom)
    }
}

/// A vertical scroll area without the system scroller: a thin indicator
/// sits in a gutter on the right that the content never enters, and the
/// edges fade when there is more to scroll.
struct GutterScrollView<Content: View>: View {
    var maxHeight: CGFloat
    var gutter: CGFloat = 10
    @ViewBuilder let content: Content

    @StateWrapper private var metrics = ScrollMetrics()
    @StateWrapper private var contentHeight: CGFloat = 100
    @StateWrapper private var visible = false
    @StateWrapper private var hideTask: Task<Void, Never>?

    var body: some View {
        ScrollView(.vertical) {
            content
                .padding(.trailing, gutter)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollIndicators(.never)
        .scrollBounceBehavior(.basedOnSize)
        .onScrollGeometryChange(for: ScrollMetrics.self) { geo in
            ScrollMetrics(offset: geo.contentOffset.y, content: geo.contentSize.height, visible: geo.containerSize.height)
        } action: { _, new in
            metrics = new
        }
        .onScrollPhaseChange { _, phase in
            if phase != .idle { flash() }
        }
        .mask { EdgeFadeMask(top: metrics.canScrollUp, bottom: metrics.canScrollDown) }
        .overlay(alignment: .topTrailing) {
            ScrollIndicator(metrics: metrics, visible: visible)
                .padding(.trailing, (gutter - 4) / 2)
                .onHover { if $0 { flash() } }
        }
        .frame(height: min(contentHeight, maxHeight))
    }

    private func flash() {
        guard metrics.isScrollable else { return }
        withAnimation(.easeOut(duration: 0.15)) { visible = true }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.4)) { visible = false }
        }
    }
}
