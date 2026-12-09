import AppKit
import SwiftUI
import TokenBarCore

/// One line under the heatmap: the top project and how many there are.
/// Clicking it opens the full list beside the popover.
struct ProjectsRow: View {
    @Environment(AppModel.self) private var model
    @StateWrapper private var showing = false

    var body: some View {
        let report = model.projectReport
        let top = report.rows.first { $0.kind == .project }
        Button {
            showing.toggle()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "folder")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                Text("项目").font(.caption.weight(.medium))
                if let top {
                    Text("\(top.name) \(TokenFormat.usd(top.cost.usd, estimated: top.cost.isEstimated)) · 共 \(report.projectCount) 个")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } else {
                    Text("\(model.projectRange.label)没有记录").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("按项目查看用量（\(model.projectRange.label)）")
        .popover(isPresented: $showing, arrowEdge: .leading) {
            ProjectsPanel()
                .environment(model)
        }
    }
}

/// The project list: header with the total, a search field, rows sorted by
/// cost, and the session count.
struct ProjectsPanel: View {
    @Environment(AppModel.self) private var model
    @StateWrapper private var query = ""

    var body: some View {
        let report = model.projectReport
        let label = model.projectRange.label
        let rows = filtered(report.rows)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("估算总计（\(label)）").font(.subheadline.weight(.semibold))
                Spacer()
                Text(TokenFormat.usd(report.totalCost.usd, estimated: report.totalCost.isEstimated))
                    .font(.subheadline.weight(.semibold).monospacedDigit())
            }
            TextField("搜索项目或路径", text: $query)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(rows) { row in
                        ProjectLine(row: row)
                    }
                    if rows.isEmpty {
                        Text(query.isEmpty ? "这段时间没有记录" : "没有匹配的项目")
                            .font(.caption).foregroundStyle(.secondary).padding(.vertical, 6)
                    }
                }
            }
            .frame(height: min(CGFloat(max(rows.count, 1)) * 46, 8 * 46))
            Divider()
            HStack {
                Text("会话（\(label)）").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Text("\(report.sessions)").font(.caption.monospacedDigit())
            }
            Text("按官方 API 价折算；Codex 早期历史只有账号总量，归入“未归属”。")
                .font(.caption2).foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(width: 320)
    }

    private func filtered(_ rows: [ProjectRow]) -> [ProjectRow] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return rows }
        return rows.filter { $0.name.lowercased().contains(q) || ($0.path?.lowercased().contains(q) ?? false) }
    }
}

struct ProjectLine: View {
    let row: ProjectRow
    @StateWrapper private var hovering = false

    var body: some View {
        Button {
            if let raw = row.rawPath { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: raw)]) }
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(row.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .foregroundStyle(row.kind == .project ? Color.primary : Color.secondary)
                    HStack(spacing: 2) {
                        ForEach(row.agents) { agent in
                            MonoAgentGlyph(kind: AgentIconKind(agent), size: 10)
                        }
                    }
                    .foregroundStyle(.secondary)
                    .help(row.agents.map(\.displayName).joined(separator: "、"))
                    Spacer(minLength: 4)
                    Text("\(TokenFormat.usd(row.cost.usd, estimated: row.cost.isEstimated)) · \(TokenFormat.short(row.tokens))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 6) {
                    Text(row.path ?? (row.kind == .accountOnly ? "Codex 账号用量，无法对应到项目" : "日志里没有工作目录"))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if row.sessions > 0 { Text("\(row.sessions) 个会话") }
                }
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering && row.rawPath != nil ? Color.primary.opacity(0.07) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(row.rawPath.map { "\($0)\n点击在访达中显示" } ?? row.name)
    }
}
