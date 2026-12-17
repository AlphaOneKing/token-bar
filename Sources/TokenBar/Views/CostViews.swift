import SwiftUI
import TokenBarCore

/// "≈ $123" under a tile's token count.
struct CostLine: View {
    let cost: CostSummary

    var body: some View {
        // "≈ $28" when exact; "~$318" when part of it is estimated.
        Text(cost.isEstimated ? TokenFormat.usd(cost.usd, estimated: true) : "≈ " + TokenFormat.usd(cost.usd))
            .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(.secondary)
            .help(cost.isEstimated ? CostText.estimateNote : "按官方 API 价折算")
    }
}

enum CostText {
    static let estimateNote = "早期历史只有每日总量，按近期模型和缓存比例估算"

    /// Per-model lines for a tooltip.
    static func breakdown(_ cost: CostSummary) -> [String] {
        var lines = cost.byModel.sorted { $0.value.usd > $1.value.usd }.map { model, value -> String in
            let name = model == AgentUsage.accountOnlyModel ? "账号记录（估算）" : model
            return "\(name)：\(TokenFormat.short(value.tokens)) tokens · \(TokenFormat.usd(value.usd))"
        }
        if cost.unpricedTokens > 0 {
            lines.append("未定价：\(TokenFormat.short(cost.unpricedTokens)) tokens（不计入金额）")
        }
        return lines
    }
}

/// "本月按 API 价折算 $X · 相当于订阅费 N 倍".
struct MonthlyCostRow: View {
    let month: CostSummary
    /// Agent name and monthly fee, for the subscriptions compared against.
    let fees: [(String, Double)]
    var loading = false

    var totalFee: Double { fees.reduce(0) { $0 + $1.1 } }

    var multiple: String? {
        guard totalFee > 0 else { return nil }
        let m = month.usd / totalFee
        return m >= 10 ? String(format: "%.0f", m) : String(format: "%.1f", m)
    }

    var tooltip: String {
        var lines = ["本月各模型："] + CostText.breakdown(month)
        if month.isEstimated { lines.append(CostText.estimateNote) }
        if !fees.isEmpty {
            lines.append("订阅：" + fees.map { "\($0.0) $\($0.1.rounded() == $0.1 ? String(Int($0.1)) : String(format: "%.2f", $0.1))/月" }.joined(separator: "，"))
        } else {
            lines.append("没有识别到订阅方案，可在设置里填写月费")
        }
        return lines.joined(separator: "\n")
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "dollarsign.circle")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            (Text("本月按 API 价折算 ")
                + Text(loading ? "—" : TokenFormat.usd(month.usd, estimated: month.isEstimated)).fontWeight(.semibold))
                .font(.caption.monospacedDigit())
            if !loading, let multiple {
                Text("·").foregroundStyle(.tertiary)
                (Text("相当于订阅费 ") + Text("\(multiple) 倍").fontWeight(.semibold).foregroundColor(.accentColor))
                    .font(.caption.monospacedDigit())
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.85)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .tbGlass(in: .rect(cornerRadius: 10))
        .help(tooltip)
    }
}

/// Settings: subscription fees and the editable price table.
struct PriceSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("价格").font(.subheadline.weight(.semibold))
            Text("用于把 token 折算成 API 价（美元 / 百万 tokens）。模型按名称前缀匹配。")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            ForEach(AgentID.allCases.filter(\.hasLocalTokenLogs)) { agent in
                HStack {
                    Text("\(agent.shortName) 月费").font(.caption)
                    if let plan = model.detectedPlan(for: agent) {
                        Text(plan).font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("$").font(.caption).foregroundStyle(.secondary)
                    TextField("月费", value: Binding(
                        get: { model.monthlyFee(for: agent) ?? 0 },
                        set: { model.feeOverrides[agent] = $0 }
                    ), format: .number)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption.monospacedDigit())
                    .frame(width: 64)
                    .multilineTextAlignment(.trailing)
                }
                if agent == .codex, model.codexTierIsAmbiguous || model.codexProTier != .auto {
                    @Bindable var model = model
                    HStack {
                        Text("Codex 套餐").font(.caption)
                        Text("接口只返回 Pro，分不出 200 / 500").font(.caption2).foregroundStyle(.secondary)
                        Spacer()
                        Picker("", selection: $model.codexProTier) {
                            ForEach(CodexPlan.ProTier.allCases) { Text($0.title).tag($0) }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .fixedSize()
                    }
                }
            }

            HStack(spacing: 4) {
                Text("模型").frame(maxWidth: .infinity, alignment: .leading)
                ForEach(["输入", "写5m", "写1h", "读缓存", "输出"], id: \.self) { title in
                    Text(title).frame(width: 40)
                }
            }
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(.secondary)

            GutterScrollView(maxHeight: 180) {
                VStack(spacing: 3) {
                    ForEach(model.priceBook.models.indices, id: \.self) { index in
                        PriceRow(index: index)
                    }
                }
            }
            .padding(.trailing, -10) // the gutter uses the card's own margin

            HStack {
                Spacer()
                Button("恢复默认价格") {
                    model.priceBook = .defaults
                    model.feeOverrides = [:]
                }
                .buttonStyle(.glass)
                .font(.caption)
            }
        }
        .glassCard()
    }
}

struct PriceRow: View {
    @Environment(AppModel.self) private var model
    let index: Int

    var body: some View {
        if index < model.priceBook.models.count {
            let price = model.priceBook.models[index]
            HStack(spacing: 4) {
                Text(price.prefix.replacingOccurrences(of: "claude-", with: ""))
                    .font(.system(size: 10))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .help(price.prefix)
                field(\.input)
                field(\.cacheWrite5m)
                field(\.cacheWrite1h)
                field(\.cacheRead)
                field(\.output)
            }
        }
    }

    private func field(_ keyPath: WritableKeyPath<ModelPrice, Double>) -> some View {
        TextField("", value: Binding(
            get: { index < model.priceBook.models.count ? model.priceBook.models[index][keyPath: keyPath] : 0 },
            set: { if index < model.priceBook.models.count { model.priceBook.models[index][keyPath: keyPath] = max(0, $0) } }
        ), format: .number)
        .textFieldStyle(.plain)
        .font(.system(size: 10).monospacedDigit())
        .multilineTextAlignment(.trailing)
        .padding(.horizontal, 3)
        .padding(.vertical, 1)
        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.06)))
        .frame(width: 40)
    }
}
