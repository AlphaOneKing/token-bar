import AppKit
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

/// GitHub-style grid with 每天 / 每周 / 累计总量 tabs. Click a cell for that
/// day (or week); drag across cells, or shift-click, for a range; click it
/// again, click elsewhere or press Esc to go back to the overview.
struct HeatmapCard: View {
    @Environment(AppModel.self) private var model
    @StateWrapper private var hoverText: String?
    @StateWrapper private var escapeMonitor: Any?
    @StateWrapper private var cardFrame: CGRect = .zero

    private let cellSize: CGFloat = 11
    private let gap: CGFloat = 2.5

    var body: some View {
        let heat = model.heatmap
        let mode = model.heatmapMode
        let selection = model.heatmapSelection
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("每日 token").font(.headline)
                Spacer()
                ForEach(HeatmapMode.allCases) { m in
                    let isOn = mode == m
                    Button(m.title) {
                        withAnimation(.easeInOut(duration: 0.2)) { model.heatmapMode = m }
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
                            let picked = selection?.contains(cell.id, in: heat, mode: mode) ?? false
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(cell.isPlaceholder ? Color.clear : HeatPalette.color(level: cell.level))
                                .overlay {
                                    if picked && !cell.isPlaceholder {
                                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                                            .strokeBorder(Color.accentColor, lineWidth: 1)
                                    }
                                }
                                .opacity(selection == nil || picked || cell.isPlaceholder ? 1 : 0.45)
                                .frame(width: cellSize, height: cellSize)
                                .onHover { inside in
                                    if inside, !cell.isPlaceholder { hoverText = cell.tooltip }
                                    hoverCell(cell, inside: inside, heat: heat)
                                }
                        }
                    }
                }
            }
            .contentShape(Rectangle())
            .gesture(gridGesture(heat))
            .animation(.easeOut(duration: 0.15), value: selection)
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

            let selected = model.heatmapSelectionText(heat)
            Text(selected ?? hoverText ?? model.emptyUsageText ?? (model.usageLoadState.hasNumbers ? heat.summary : "正在读取日志…"))
                .font(.caption.monospacedDigit())
                .foregroundStyle(selected == nil ? Color.secondary : Color.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let note = model.heatmapSourceNote {
                Text(note)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
            ProjectsRow()
                .padding(.top, -2) // keeps the card at most 22 pt taller
        }
        .contentShape(Rectangle())
        .onTapGesture { model.heatmapSelection = nil }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { cardFrame = $0 }
        .onHover { inside in
            if !inside { hoverText = nil }
        }
        .onAppear { installEscape() }
        .onDisappear { removeEscape() }
        .glassCard()
    }

    /// Detail panel for the hovered day, or for the selection while there is one.
    private func hoverCell(_ cell: HeatmapCell, inside: Bool, heat: HeatmapModel) {
        let c = cell.id / 7, r = cell.id % 7
        guard c < heat.days.count, !cell.isPlaceholder else { return }
        let target: HoverTarget
        if let range = model.heatmapSelection?.dayRange(in: heat, mode: model.heatmapMode) {
            target = .range(range)
        } else if model.heatmapMode == .daily {
            target = .day(heat.days[c][r])
        } else {
            target = .range(heat.days[c][0]...min(heat.days[c][6], heat.today))
        }
        if inside { model.hover.enter(target, anchor: cardFrame) } else { model.hover.leave(target) }
    }

    /// The cell under a point in the grid, if it is a past (or today's) cell.
    private func cell(at point: CGPoint, in heat: HeatmapModel) -> Int? {
        let pitch = cellSize + gap
        guard point.x >= 0, point.y >= 0 else { return nil }
        let c = Int(point.x / pitch), r = Int(point.y / pitch)
        guard c < heat.columns.count, r < 7 else { return nil }
        guard !heat.columns[c].cells[r].isPlaceholder || model.heatmapMode != .daily else { return nil }
        return c * 7 + r
    }

    /// Nearest selectable cell while dragging (clamped to the grid).
    private func clampedCell(at point: CGPoint, in heat: HeatmapModel) -> Int? {
        let pitch = cellSize + gap
        let c = min(max(0, Int(point.x / pitch)), heat.columns.count - 1)
        let r = min(max(0, Int(point.y / pitch)), 6)
        guard c >= 0 else { return nil }
        if model.heatmapMode == .daily, heat.columns[c].cells[r].isPlaceholder {
            // Past the last day: snap to today.
            return heat.columns.flatMap(\.cells).last(where: { !$0.isPlaceholder })?.id
        }
        return c * 7 + r
    }

    private func gridGesture(_ heat: HeatmapModel) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                let moved = hypot(value.translation.width, value.translation.height) >= 3
                guard moved else { return }
                guard let start = cell(at: value.startLocation, in: heat) ?? clampedCell(at: value.startLocation, in: heat),
                      let focus = clampedCell(at: value.location, in: heat) else { return }
                model.heatmapSelection = HeatmapSelection(anchor: start, focus: focus)
            }
            .onEnded { value in
                let moved = hypot(value.translation.width, value.translation.height) >= 3
                guard !moved else { return }
                guard let hit = cell(at: value.location, in: heat) else {
                    model.heatmapSelection = nil
                    return
                }
                if NSEvent.modifierFlags.contains(.shift), let current = model.heatmapSelection {
                    model.heatmapSelection = HeatmapSelection(anchor: current.anchor, focus: hit)
                } else if let current = model.heatmapSelection, current.isSingle, current.anchor == hit {
                    model.heatmapSelection = nil
                } else {
                    model.heatmapSelection = HeatmapSelection(cell: hit)
                }
            }
    }

    private func installEscape() {
        guard escapeMonitor == nil else { return }
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53, model.heatmapSelection != nil {
                model.heatmapSelection = nil
                return nil
            }
            return event
        }
    }

    private func removeEscape() {
        if let monitor = escapeMonitor { NSEvent.removeMonitor(monitor) }
        escapeMonitor = nil
        model.heatmapSelection = nil
    }
}
