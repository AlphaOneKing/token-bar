import Foundation

/// A click or drag on the heatmap: the cell where it started (`anchor`) and
/// where it is now (`focus`). Cell ids are column × 7 + row.
public struct HeatmapSelection: Equatable, Sendable {
    public var anchor: Int
    public var focus: Int

    public init(anchor: Int, focus: Int) {
        self.anchor = anchor
        self.focus = focus
    }

    public init(cell: Int) { self.init(anchor: cell, focus: cell) }

    public var isSingle: Bool { anchor == focus }

    /// The days covered, in calendar order whichever way the pointer went.
    /// Daily: from one cell's day to the other's. Weekly and cumulative:
    /// whole weeks (columns). Days after today are left out; nil when the
    /// selection holds no past day.
    public func dayRange(in model: HeatmapModel, mode: HeatmapMode) -> ClosedRange<DayKey>? {
        let grid = model.days
        func day(_ cell: Int) -> DayKey? {
            let c = cell / 7, r = cell % 7
            guard c >= 0, c < grid.count, r < grid[c].count else { return nil }
            return grid[c][r]
        }
        let start: DayKey?
        let end: DayKey?
        switch mode {
        case .daily:
            guard let a = day(anchor), let b = day(focus) else { return nil }
            start = min(a, b)
            end = max(a, b)
        case .weekly, .cumulative:
            let c1 = min(anchor, focus) / 7, c2 = max(anchor, focus) / 7
            guard c1 >= 0, c2 < grid.count else { return nil }
            start = grid[c1].first
            end = grid[c2].last
        }
        guard let start, var end, start <= model.today else { return nil }
        end = min(end, model.today)
        return start...end
    }

    /// Whether `cell` is inside the selection (whole columns for weeks).
    public func contains(_ cell: Int, in model: HeatmapModel, mode: HeatmapMode) -> Bool {
        guard let range = dayRange(in: model, mode: mode) else { return false }
        let c = cell / 7, r = cell % 7
        guard c < model.days.count else { return false }
        switch mode {
        case .daily:
            return range.contains(model.days[c][r]) && model.days[c][r] <= model.today
        case .weekly, .cumulative:
            let first = model.days[c].first!, last = model.days[c].last!
            return first <= range.upperBound && last >= range.lowerBound
        }
    }
}

/// The one-line summary for a heatmap selection.
public enum HeatmapRangeSummary {
    public static func dayText(_ day: DayKey, calendar: Calendar = .current) -> String {
        "\(day.month)月\(day.day)日"
    }

    static func weekday(_ day: DayKey, calendar: Calendar) -> String {
        let names = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let w = calendar.component(.weekday, from: day.date(in: calendar))
        return names[(w - 1) % 7]
    }

    static func money(_ cost: CostSummary?) -> String? {
        guard let cost, cost.usd > 0 else { return nil }
        return cost.isEstimated ? TokenFormat.usd(cost.usd, estimated: true) : "≈ " + TokenFormat.usd(cost.usd)
    }

    public static func dayCount(_ range: ClosedRange<DayKey>, calendar: Calendar) -> Int {
        let a = range.lowerBound.date(in: calendar), b = range.upperBound.date(in: calendar)
        return (calendar.dateComponents([.day], from: a, to: b).day ?? 0) + 1
    }

    /// `values`: tokens per day (as the heatmap shows them); `cost`: the
    /// cost of the range.
    public static func text(mode: HeatmapMode, range: ClosedRange<DayKey>, single: Bool,
                            values: [DayKey: Int], cost: CostSummary?, calendar: Calendar = .current) -> String {
        let total = values.reduce(0) { range.contains($1.key) ? $0 + $1.value : $0 }
        let days = dayCount(range, calendar: calendar)
        var parts: [String] = []
        let from = dayText(range.lowerBound), to = dayText(range.upperBound)

        switch mode {
        case .daily:
            if single {
                parts.append("\(from) \(weekday(range.lowerBound, calendar: calendar))")
                if total == 0 { parts.append("无使用"); return parts.joined(separator: " · ") }
                parts.append("\(TokenFormat.short(total)) tokens")
                if let m = money(cost) { parts.append(m) }
            } else {
                parts.append("\(from) – \(to)")
                parts.append("\(days) 天")
                parts.append("\(TokenFormat.short(total)) tokens")
                if let m = money(cost) { parts.append(m) }
                parts.append("日均 \(TokenFormat.short(total / max(1, days)))")
            }
        case .weekly:
            let weeks = max(1, (days + 6) / 7)
            if single {
                parts.append("\(from)那周")
            } else {
                parts.append("\(from) – \(to)")
                parts.append("\(weeks) 周")
            }
            if total == 0 { parts.append("无使用"); return parts.joined(separator: " · ") }
            parts.append("\(TokenFormat.short(total)) tokens")
            if let m = money(cost) { parts.append(m) }
            if !single { parts.append("周均 \(TokenFormat.short(total / weeks))") }
        case .cumulative:
            let upTo = values.reduce(0) { $1.key <= range.upperBound ? $0 + $1.value : $0 }
            if single {
                parts.append("截至 \(to)累计 \(TokenFormat.short(upTo))")
                parts.append("当周新增 \(TokenFormat.short(total))")
            } else {
                parts.append("\(from) – \(to) 增加 \(TokenFormat.short(total))")
            }
            if let m = money(cost) { parts.append(m) }
        }
        return parts.joined(separator: " · ")
    }
}
