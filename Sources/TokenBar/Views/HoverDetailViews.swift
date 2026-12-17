import AppKit
import SwiftUI
import TokenBarCore

struct HoverDetailContent: View {
    let target: HoverTarget

    var body: some View {
        switch target {
        case .day(let day): DayDetail(range: day...day, single: true)
        case .range(let range): DayDetail(range: range, single: false)
        case .quota(let agent): QuotaDetail(agent: agent)
        case .period(let period): PeriodDetail(period: period)
        case .agent(let agent): AgentDetail(agent: agent)
        case .projects: ProjectsPanel(embedded: true)
        }
    }
}

// MARK: Shared pieces

enum DetailText {
    static func day(_ d: DayKey) -> String { "\(d.month)月\(d.day)日" }

    static func range(_ r: ClosedRange<DayKey>) -> String {
        r.lowerBound == r.upperBound ? day(r.lowerBound) : "\(day(r.lowerBound)) – \(day(r.upperBound))"
    }

    static func money(_ c: CostSummary) -> String { TokenFormat.usd(c.usd, estimated: c.isEstimated) }

    static func split(_ t: TokenCounts) -> String {
        var parts = ["输入 \(TokenFormat.short(t.input))"]
        if t.cacheWrite > 0 { parts.append("缓存写 \(TokenFormat.short(t.cacheWrite))") }
        if t.cacheRead > 0 { parts.append("缓存读 \(TokenFormat.short(t.cacheRead))") }
        parts.append("输出 \(TokenFormat.short(t.output))")
        if t.unattributed > 0 { parts.append("账号记录 \(TokenFormat.short(t.unattributed))") }
        return parts.joined(separator: " · ")
    }
}

struct DetailSection<Content: View>: View {
    let title: String
    var trailing: String? = nil
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                if let trailing { Text(trailing).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary) }
            }
            content
        }
    }
}

/// Model rows with an agent-coloured accent bar.
struct ModelRows: View {
    let models: [ModelUsage]
    var limit = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(models.prefix(limit)) { m in
                HStack(alignment: .top, spacing: 7) {
                    RoundedRectangle(cornerRadius: 1.5).fill(m.agent.tint).frame(width: 3, height: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        HStack {
                            Text(m.model).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.middle)
                            Spacer(minLength: 6)
                            Text("\(TokenFormat.usd(m.usd, estimated: m.estimated)) · \(TokenFormat.short(m.tokens.total))")
                                .font(.system(size: 11).monospacedDigit())
                        }
                        Text(DetailText.split(m.tokens)).font(.system(size: 10).monospacedDigit()).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            if models.isEmpty { Text("没有记录").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// Top projects, compact.
struct ProjectMiniList: View {
    let report: ProjectReport
    var limit = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(report.rows.prefix(limit)) { row in
                VStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(row.name).font(.system(size: 11, weight: .medium)).lineLimit(1)
                        Spacer(minLength: 6)
                        Text("\(DetailText.money(row.cost)) · \(TokenFormat.short(row.tokens))").font(.system(size: 10.5).monospacedDigit())
                    }
                    if let path = row.path {
                        Text(path).font(.system(size: 9.5)).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                    }
                }
            }
            if report.rows.isEmpty { Text("没有记录").font(.caption).foregroundStyle(.secondary) }
        }
    }
}

/// Simple bars with an optional highlighted range.
struct MiniBars: View {
    let values: [Double]
    var highlight: ClosedRange<Int>? = nil
    var tint: Color = .accentColor
    var height: CGFloat = 54

    var body: some View {
        let maxValue = max(values.max() ?? 0, 1e-9)
        GeometryReader { proxy in
            let count = max(values.count, 1)
            let gap: CGFloat = count > 20 ? 2 : 4
            let width = max(2, (proxy.size.width - gap * CGFloat(count - 1)) / CGFloat(count))
            HStack(alignment: .bottom, spacing: gap) {
                ForEach(values.indices, id: \.self) { i in
                    let on = highlight?.contains(i) ?? true
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(tint.opacity(on ? 0.95 : 0.3))
                        .frame(width: width, height: max(values[i] > 0 ? 2 : 1, proxy.size.height * values[i] / maxValue))
                }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
        }
        .frame(height: height)
    }
}

// MARK: Heatmap day / range

struct DayDetail: View {
    @Environment(AppModel.self) private var model
    let range: ClosedRange<DayKey>
    let single: Bool
    @StateWrapper private var showCost = false

    var body: some View {
        let agents = model.selectedAgents
        let usages = model.pricedUsages(agents)
        let book = model.priceBook
        let last30 = model.last30Days
        // The chart: the last 30 days, or the selection when it is longer.
        let chartRange = (!single && HeatmapRangeSummary.dayCount(range, calendar: .current) > 30) ? range
            : (range.upperBound < last30.lowerBound ? (range.lowerBound...range.upperBound) : last30)
        let series = Insights.dailySeries(usages, range: chartRange, book: book, includeCacheRead: model.includeCacheReads)
        let lo = series.firstIndex { $0.day >= range.lowerBound }
        let hi = series.lastIndex { $0.day <= range.upperBound }
        let highlight = (lo != nil && hi != nil && lo! <= hi!) ? lo!...hi! : nil
        let cost = model.cost(days: range)
        let tokens = series.filter { range.contains($0.day) }.reduce(0) { $0 + $1.tokens }
        let rangeTokens = highlight == nil ? usages.reduce(0) { $0 + $1.usage.tokens(from: range.lowerBound, through: range.upperBound).total(includeCacheRead: model.includeCacheReads) } : tokens
        let cost30 = model.cost(days: last30)
        let report = model.projectReport(range: range)

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(DetailText.range(range) + (single ? " " + weekday(range.lowerBound) : ""))
                    .font(.headline)
                Spacer()
                Text("\(DetailText.money(cost)) · \(TokenFormat.short(rangeTokens))")
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(chartRange == last30 ? "近 30 天" : DetailText.range(chartRange)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    Picker("", selection: $showCost) {
                        Text("token").tag(false)
                        Text("费用").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .controlSize(.mini)
                    .frame(width: 96)
                }
                MiniBars(values: series.map { showCost ? $0.usd : Double($0.tokens) }, highlight: highlight,
                         tint: agents.count == 1 ? agents[0].tint : .accentColor)
                HStack {
                    Text(DetailText.day(chartRange.lowerBound))
                    Spacer()
                    Text(DetailText.day(chartRange.upperBound))
                }
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(.tertiary)
            }

            DetailSection(title: single ? "当天各模型" : "这段时间各模型") {
                ModelRows(models: Insights.byModel(usages, range: range, book: book))
            }

            DetailSection(title: "项目", trailing: "会话 \(report.sessions)") {
                ProjectMiniList(report: report)
            }

            Text("估算总计（近 30 天）\(DetailText.money(cost30)) · 按 API 价估算，不是订阅账单")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    func weekday(_ d: DayKey) -> String {
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        return names[(Calendar.current.component(.weekday, from: d.date(in: .current)) - 1) % 7]
    }
}

// MARK: Quota

struct QuotaDetail: View {
    @Environment(AppModel.self) private var model
    let agent: AgentID

    var body: some View {
        let usages = model.pricedUsages([agent])
        let book = model.priceBook
        let today = DayKey(Date(), calendar: .current)
        let todayCost = CostCalculator.cost(usages[0].usage, days: today...today, book: book, accountOnlyRate: usages[0].accountOnlyRate)
        let cost30 = CostCalculator.cost(usages[0].usage, days: model.last30Days, book: book, accountOnlyRate: usages[0].accountOnlyRate)
        let topModel = Insights.byModel(usages, range: model.last30Days, book: book).first { $0.model != "账号记录（估算）" }

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                AgentIcon(agent, size: 16)
                Text(agent.displayName).font(.headline)
                if let plan = model.detectedPlan(for: agent) {
                    Text(plan).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                }
                Spacer()
                if let account = model.accountText(for: agent) {
                    Text(account).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            if agent == .claude, let source = model.claudeLoginSource, model.quotaFailures[.claude] == nil {
                Text("登录来源：\(source.title)").font(.caption2).foregroundStyle(.tertiary)
            }
            if agent == .codex, let multiple = CodexPlan.ProTier.of(planName: model.detectedPlan(for: agent))?.plusMultiple {
                Text("约为 Plus 的 \(multiple) 倍用量（媒体报道，非官方）").font(.caption2).foregroundStyle(.tertiary)
            }

            if let failure = model.quotaFailures[agent] {
                DetailSection(title: "额度读取失败") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(failure.reason).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true)
                        detailLine("上次成功读取", failure.lastSuccess.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "本次启动后还没有")
                        if let next = failure.nextRetry {
                            detailLine("下次自动重试", next.formatted(date: .omitted, time: .shortened))
                        }
                        if model.quotas[agent].map({ if case .loaded = $0 { return true } else { return false } }) ?? false {
                            Text("下面是上次读到的数字，不是当前值").font(.caption2).foregroundStyle(.tertiary)
                        }
                    }
                }
            }
            switch model.quotas[agent] ?? .idle {
            case .loaded(let info):
                ForEach(info.windows) { window in
                    WindowDetail(window: window, agent: agent, usages: usages)
                }
                if let extra = info.extraUsage {
                    DetailSection(title: "额外用量") {
                        VStack(alignment: .leading, spacing: 4) {
                            detailLine("本月已用", extra.summary)
                            if let fraction = extra.fraction { detailLine("占上限", "\(Int((fraction * 100).rounded()))%") }
                            manageLink(agent)
                        }
                    }
                }
                if let credits = info.credits {
                    DetailSection(title: "积分") {
                        VStack(alignment: .leading, spacing: 4) {
                            detailLine("余额", credits.unlimited ? "无限" : MoneyFormat.amount(credits.balance ?? 0))
                            if let r = credits.localMessages { detailLine("约可用本地消息", rangeText(r)) }
                            if let r = credits.cloudMessages { detailLine("约可用云端任务", rangeText(r)) }
                            if credits.limitReached {
                                Text("已达到额外用量上限").font(.system(size: 10.5)).foregroundStyle(.orange)
                            }
                            manageLink(agent, title: "购买 / 管理 ↗")
                        }
                    }
                }
                if let tickets = ResetTickets.build(info), !tickets.isEmpty {
                    DetailSection(title: "重置卡") {
                        TimelineView(.periodic(from: .now, by: 60)) { context in
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(tickets) { t in
                                    HStack {
                                        Text("\(t.title) ×\(t.count)").font(.system(size: 11, weight: .medium))
                                        Spacer()
                                        let urgency = t.isUsedUp ? ResetUrgency.none : ResetUrgency.of(t.expiresAt, now: context.date)
                                        Text(t.isUsedUp ? t.caption : (ResetTickets.countdown(t.expiresAt, now: context.date).map { "\($0)后到期" } ?? "无到期时间"))
                                            .font(.system(size: 10.5).monospacedDigit())
                                            .foregroundStyle(urgency >= .soon ? urgency.color(tint: agent.tint) : .secondary)
                                    }
                                    .opacity(t.isUsedUp ? 0.55 : 1)
                                }
                            }
                        }
                    }
                }
            case .failed:
                EmptyView()
            case .idle, .loading:
                Text("正在读取额度…").font(.caption).foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                statBox("今天", DetailText.money(todayCost))
                statBox("近 30 天", DetailText.money(cost30))
                statBox("最常用模型", topModel?.model ?? "—")
            }
            Text("金额按 API 价估算，不是订阅账单").font(.caption2).foregroundStyle(.tertiary)
        }
    }

    func detailLine(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.system(size: 11, weight: .medium).monospacedDigit())
        }
    }

    func rangeText(_ r: ClosedRange<Int>) -> String {
        r.lowerBound == r.upperBound ? "\(r.lowerBound.formatted())" : "\(r.lowerBound.formatted()) – \(r.upperBound.formatted())"
    }

    @ViewBuilder
    func manageLink(_ agent: AgentID, title: String = "管理 ↗") -> some View {
        if let url = ResetCardLinks.manageURL(for: agent) {
            Link(title, destination: url).font(.system(size: 11, weight: .medium))
        }
    }

    func statBox(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 9.5)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 12, weight: .semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(7)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.06)))
    }
}

struct WindowDetail: View {
    @Environment(AppModel.self) private var model
    let window: QuotaWindow
    let agent: AgentID
    let usages: [PricedUsage]

    var body: some View {
        let spend = Insights.windowSpend(usages, window: window, book: model.priceBook)
        let recent = Insights.recentWindows(usages, window: window, book: model.priceBook)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(window.label).font(.system(size: 12, weight: .semibold))
                Spacer()
                Text("剩余 \(Int(window.remainingPercent.rounded()))%").font(.system(size: 12, weight: .semibold).monospacedDigit())
            }
            if let resets = window.resetsAt {
                Text("\(resets.formatted(.dateTime.month(.defaultDigits).day().hour().minute())) 重置 · \(TokenFormat.resetText(resets))")
                    .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.secondary)
            }
            if let pace = QuotaPace.of(window) {
                Text(pace.text)
                    .font(.system(size: 10.5))
                    .foregroundStyle(pace.exhaustsIn != nil ? Color.orange : Color.secondary)
            }
            if let spend, agent.hasLocalTokenLogs {
                Text("本窗口已用 \(TokenFormat.short(spend.tokens)) tokens · \(DetailText.money(spend.cost))（按天估算）")
                    .font(.system(size: 10.5).monospacedDigit()).foregroundStyle(.secondary)
            }
            if recent.count > 1 {
                MiniBars(values: recent.map(\.usd), highlight: (recent.count - 1)...(recent.count - 1), tint: agent.tint, height: 30)
                Text("最近 \(recent.count) 个\(window.label)窗口的 API 价").font(.system(size: 9)).foregroundStyle(.tertiary)
            }
        }
    }
}

// MARK: Tiles

struct PeriodDetail: View {
    @Environment(AppModel.self) private var model
    let period: AppModel.CostPeriod

    var title: String {
        switch period {
        case .today: return "今天"
        case .week: return "本周"
        case .month: return "本月"
        case .allTime: return "累计"
        }
    }

    var body: some View {
        let range = model.dayRange(period)
        let usages = model.pricedUsages(model.selectedAgents)
        let book = model.priceBook
        let cost = model.cost(period)
        let split = Insights.byType(usages, range: range, book: book)
        let report = model.projectReport(range: range ?? (DayKey(year: 2000, month: 1, day: 1)...DayKey(Date(), calendar: .current)))

        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(title + (range.map { "（\(DetailText.range($0))）" } ?? "")).font(.headline)
                Spacer()
                Text(DetailText.money(cost)).font(.subheadline.weight(.semibold).monospacedDigit())
            }

            if model.selectedAgents.count > 1 {
                DetailSection(title: "按工具") {
                    VStack(spacing: 4) {
                        ForEach(model.selectedAgents) { agent in
                            let u = model.pricedUsages([agent])[0]
                            let c = CostCalculator.cost(u.usage, days: range, book: book, accountOnlyRate: u.accountOnlyRate)
                            let t = range.map { u.usage.tokens(from: $0.lowerBound, through: $0.upperBound) } ?? u.usage.allTime
                            HStack {
                                AgentIcon(agent, size: 12)
                                Text(agent.shortName).font(.system(size: 11, weight: .medium))
                                Spacer()
                                Text("\(DetailText.money(c)) · \(TokenFormat.short(t.total))").font(.system(size: 11).monospacedDigit())
                            }
                        }
                    }
                }
            }

            DetailSection(title: "按 token 类型的费用") {
                VStack(spacing: 4) {
                    ForEach(split.rows, id: \.label) { row in
                        HStack(spacing: 6) {
                            Text(row.label).font(.system(size: 11)).frame(width: 74, alignment: .leading)
                            GeometryReader { p in
                                Capsule().fill(Color.accentColor.opacity(0.75))
                                    .frame(width: max(2, p.size.width * (split.total > 0 ? row.usd / split.total : 0)))
                            }
                            .frame(height: 6)
                            Text("\(TokenFormat.usd(row.usd)) · \(TokenFormat.short(row.tokens))")
                                .font(.system(size: 10.5).monospacedDigit())
                                .frame(width: 104, alignment: .trailing)
                        }
                    }
                }
            }

            DetailSection(title: "按模型") {
                ModelRows(models: Insights.byModel(usages, range: range, book: book), limit: 4)
            }

            DetailSection(title: "项目", trailing: "会话 \(report.sessions)") {
                ProjectMiniList(report: report, limit: 4)
            }
        }
    }
}

// MARK: Agent tab

struct AgentDetail: View {
    @Environment(AppModel.self) private var model
    let agent: AgentID

    var body: some View {
        let u = model.pricedUsages([agent])
        let book = model.priceBook
        let today = DayKey(Date(), calendar: .current)
        let todayCost = CostCalculator.cost(u[0].usage, days: today...today, book: book, accountOnlyRate: u[0].accountOnlyRate)
        let cost30 = CostCalculator.cost(u[0].usage, days: model.last30Days, book: book, accountOnlyRate: u[0].accountOnlyRate)
        let top = Insights.byModel(u, range: model.last30Days, book: book).first { $0.model != "账号记录（估算）" }
        let project = model.projectReport(range: model.last30Days, agents: [agent]).rows.first { $0.kind == .project }
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                AgentIcon(agent, size: 16)
                Text(agent.displayName).font(.headline)
                Spacer()
                if let plan = model.detectedPlan(for: agent) { Text(plan).font(.caption.weight(.medium)).foregroundStyle(.secondary) }
            }
            if let account = model.accountText(for: agent) {
                line("账户", account)
            }
            line("剩余额度", model.remainingPercent(for: agent).map { "\(Int($0.rounded()))%" } ?? "—")
            line("今天", DetailText.money(todayCost))
            line("近 30 天", DetailText.money(cost30))
            line("最常用模型", top.map { "\($0.model) · \(TokenFormat.usd($0.usd, estimated: $0.estimated))" } ?? "—")
            line("最常用项目", project.map { "\($0.name) · \(DetailText.money($0.cost))" } ?? "—")
        }
    }

    func line(_ title: String, _ value: String) -> some View {
        HStack {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            Text(value).font(.system(size: 11.5, weight: .medium).monospacedDigit()).lineLimit(1).truncationMode(.middle)
        }
    }
}
