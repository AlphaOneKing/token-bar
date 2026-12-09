import SwiftUI
import TokenBarCore

enum HeatPalette {
    /// Blue shades like the Codex usage grid: brighter means more tokens.
    static func color(level: Int) -> Color {
        switch level {
        case 0: return Color.primary.opacity(0.08)
        case 1: return Color(red: 0.13, green: 0.29, blue: 0.62).opacity(0.75)
        case 2: return Color(red: 0.18, green: 0.40, blue: 0.82)
        case 3: return Color(red: 0.25, green: 0.55, blue: 1.00)
        default: return Color(red: 0.55, green: 0.75, blue: 1.00)
        }
    }
}

/// GitHub-style grid with 每天 / 每周 / 累计总量 tabs.
struct HeatmapCard: View {
    @Environment(AppModel.self) private var model
    @StateWrapper private var hoverText: String?

    private let cellSize: CGFloat = 11
    private let gap: CGFloat = 2.5

    var body: some View {
        let heat = model.heatmap
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("每日 token").font(.headline)
                Spacer()
                ForEach(HeatmapMode.allCases) { mode in
                    let isOn = model.heatmapMode == mode
                    Button(mode.title) {
                        withAnimation(.easeInOut(duration: 0.2)) { model.heatmapMode = mode }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 12, weight: isOn ? .semibold : .regular))
                    .foregroundStyle(isOn ? Color.primary : Color.secondary)
                }
            }

            HStack(alignment: .top, spacing: gap) {
                ForEach(heat.columns) { column in
                    VStack(spacing: gap) {
                        ForEach(column.cells) { cell in
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(cell.isPlaceholder ? Color.clear : HeatPalette.color(level: cell.level))
                                .frame(width: cellSize, height: cellSize)
                                .onHover { inside in
                                    if inside, !cell.isPlaceholder { hoverText = cell.tooltip }
                                }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .center)

            ZStack(alignment: .topLeading) {
                ForEach(heat.columns.filter { $0.monthLabel != nil }) { column in
                    Text(column.monthLabel ?? "")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .offset(x: CGFloat(column.id) * (cellSize + gap))
                }
            }
            .frame(width: CGFloat(heat.columns.count) * (cellSize + gap), height: 12, alignment: .topLeading)
            .frame(maxWidth: .infinity, alignment: .center)

            Text(hoverText ?? model.emptyUsageText ?? heat.summary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let note = model.heatmapSourceNote {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .onHover { inside in
            if !inside { hoverText = nil }
        }
        .glassCard()
    }
}
