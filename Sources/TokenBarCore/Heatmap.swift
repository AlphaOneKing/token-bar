import Foundation

public enum HeatmapMode: String, CaseIterable, Identifiable, Sendable {
    case daily
    case weekly
    case cumulative

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .daily: return "每天"
        case .weekly: return "每周"
        case .cumulative: return "累计总量"
        }
    }
}

public struct HeatmapCell: Identifiable, Hashable, Sendable {
    public let id: Int
    /// 0 = nothing, 1...4 = more and more tokens.
    public let level: Int
    /// A day after today: the cell is left blank.
    public let isPlaceholder: Bool
    public let value: Int
    public let tooltip: String
}

public struct HeatmapColumn: Identifiable, Hashable, Sendable {
    public let id: Int
    public let cells: [HeatmapCell]
    public let monthLabel: String?
}

public struct HeatmapModel: Sendable {
    public let columns: [HeatmapColumn]
    public let summary: String
    /// The day of every cell, column by column (7 per column).
    public var days: [[DayKey]] = []
    public var today: DayKey = DayKey(year: 1970, month: 1, day: 1)

    public init(columns: [HeatmapColumn], summary: String, days: [[DayKey]] = [], today: DayKey = DayKey(year: 1970, month: 1, day: 1)) {
        self.columns = columns
        self.summary = summary
        self.days = days
        self.today = today
    }
}

/// Lays out a GitHub-style grid: one column per week, seven rows, the current
/// week on the right.
///
/// - `daily`: each cell is one day, shaded by that day's tokens.
/// - `weekly`: each column is one week, drawn as a stack of cells whose height
///   follows the week's total.
/// - `cumulative`: each column's stack follows the running total up to the end
///   of that week, so the grid fills up over time.
public enum HeatmapBuilder {
    public static func build(values: [DayKey: Int], mode: HeatmapMode, weeks: Int, today: Date = Date(), calendar: Calendar = .current) -> HeatmapModel {
        let weekCount = max(1, weeks)
        let todayStart = calendar.startOfDay(for: today)
        let todayRow = (calendar.component(.weekday, from: todayStart) - calendar.firstWeekday + 7) % 7
        guard let thisWeekStart = calendar.date(byAdding: .day, value: -todayRow, to: todayStart),
              let firstStart = calendar.date(byAdding: .day, value: -7 * (weekCount - 1), to: thisWeekStart) else {
            return HeatmapModel(columns: [], summary: "")
        }
        let todayKey = DayKey(todayStart, calendar: calendar)

        // Every day of the grid, column by column.
        var grid: [[DayKey]] = []
        for column in 0..<weekCount {
            var days: [DayKey] = []
            for row in 0..<7 {
                let date = calendar.date(byAdding: .day, value: column * 7 + row, to: firstStart) ?? firstStart
                days.append(DayKey(date, calendar: calendar))
            }
            grid.append(days)
        }

        var labels: [String?] = []
        var previousMonth = -1
        for (index, days) in grid.enumerated() {
            let month = days[0].month
            labels.append(index > 0 && month != previousMonth ? "\(month)月" : nil)
            previousMonth = month
        }

        var model: HeatmapModel
        switch mode {
        case .daily:
            model = daily(values: values, grid: grid, labels: labels, todayKey: todayKey, weeks: weekCount)
        case .weekly:
            model = weekly(values: values, grid: grid, labels: labels, todayKey: todayKey, weeks: weekCount)
        case .cumulative:
            model = cumulative(values: values, grid: grid, labels: labels, todayKey: todayKey)
        }
        model.days = grid
        model.today = todayKey
        return model
    }

    static func daily(values: [DayKey: Int], grid: [[DayKey]], labels: [String?], todayKey: DayKey, weeks: Int) -> HeatmapModel {
        var nonZero: [Int] = []
        for days in grid {
            for day in days where day <= todayKey {
                let v = values[day] ?? 0
                if v > 0 { nonZero.append(v) }
            }
        }
        let cuts = thresholds(nonZero)

        var columns: [HeatmapColumn] = []
        for (c, days) in grid.enumerated() {
            var cells: [HeatmapCell] = []
            for (r, day) in days.enumerated() {
                let future = day > todayKey
                let v = future ? 0 : (values[day] ?? 0)
                cells.append(HeatmapCell(
                    id: c * 7 + r,
                    level: level(v, cuts),
                    isPlaceholder: future,
                    value: v,
                    tooltip: "\(day.month)月\(day.day)日 · \(TokenFormat.short(v)) tokens"
                ))
            }
            columns.append(HeatmapColumn(id: c, cells: cells, monthLabel: labels[c]))
        }
        let total = nonZero.reduce(0, +)
        let peak = nonZero.max() ?? 0
        let summary = total == 0
            ? "近 \(weeks) 周没有记录"
            : "近 \(weeks) 周共 \(TokenFormat.short(total)) tokens，单日最高 \(TokenFormat.short(peak))"
        return HeatmapModel(columns: columns, summary: summary)
    }

    static func weekTotals(values: [DayKey: Int], grid: [[DayKey]], todayKey: DayKey) -> [Int] {
        grid.map { days in
            days.reduce(0) { sum, day in day > todayKey ? sum : sum + (values[day] ?? 0) }
        }
    }

    static func weekly(values: [DayKey: Int], grid: [[DayKey]], labels: [String?], todayKey: DayKey, weeks: Int) -> HeatmapModel {
        let totals = weekTotals(values: values, grid: grid, todayKey: todayKey)
        let maxTotal = totals.max() ?? 0
        let cuts = thresholds(totals.filter { $0 > 0 })

        var columns: [HeatmapColumn] = []
        for (c, days) in grid.enumerated() {
            let v = totals[c]
            let h = height(v, of: maxTotal)
            let lvl = level(v, cuts)
            let start = days[0]
            var cells: [HeatmapCell] = []
            for r in 0..<7 {
                let filled = r >= 7 - h
                cells.append(HeatmapCell(
                    id: c * 7 + r,
                    level: filled ? lvl : 0,
                    isPlaceholder: false,
                    value: v,
                    tooltip: "\(start.month)月\(start.day)日这一周 · \(TokenFormat.short(v)) tokens"
                ))
            }
            columns.append(HeatmapColumn(id: c, cells: cells, monthLabel: labels[c]))
        }
        let used = totals.filter { $0 > 0 }
        let average = used.isEmpty ? 0 : used.reduce(0, +) / used.count
        let summary = used.isEmpty ? "近 \(weeks) 周没有记录" : "有记录的周平均 \(TokenFormat.short(average)) tokens"
        return HeatmapModel(columns: columns, summary: summary)
    }

    static func cumulative(values: [DayKey: Int], grid: [[DayKey]], labels: [String?], todayKey: DayKey) -> HeatmapModel {
        let firstDay = grid.first?.first ?? todayKey
        var running = 0
        for (day, v) in values where day < firstDay { running += v }
        let totals = weekTotals(values: values, grid: grid, todayKey: todayKey)
        var cumulative: [Int] = []
        for t in totals {
            running += t
            cumulative.append(running)
        }
        let maxValue = cumulative.last ?? 0

        var columns: [HeatmapColumn] = []
        for (c, days) in grid.enumerated() {
            let v = cumulative[c]
            let h = height(v, of: maxValue)
            let end = min(days[6], todayKey)
            var cells: [HeatmapCell] = []
            for r in 0..<7 {
                let filled = r >= 7 - h
                let isTop = r == 7 - h
                cells.append(HeatmapCell(
                    id: c * 7 + r,
                    level: filled ? (isTop ? 4 : 2) : 0,
                    isPlaceholder: false,
                    value: v,
                    tooltip: "截至 \(end.month)月\(end.day)日 · 累计 \(TokenFormat.short(v)) tokens"
                ))
            }
            columns.append(HeatmapColumn(id: c, cells: cells, monthLabel: labels[c]))
        }
        let allTime = values.values.reduce(0, +)
        return HeatmapModel(columns: columns, summary: "有记录以来累计 \(TokenFormat.short(allTime)) tokens")
    }

    /// 25th, 50th and 75th percentile of the non-zero values.
    static func thresholds(_ nonZero: [Int]) -> (Int, Int, Int)? {
        guard !nonZero.isEmpty else { return nil }
        let sorted = nonZero.sorted()
        func q(_ p: Double) -> Int { sorted[Int(Double(sorted.count - 1) * p)] }
        return (q(0.25), q(0.5), q(0.75))
    }

    static func level(_ value: Int, _ cuts: (Int, Int, Int)?) -> Int {
        guard value > 0 else { return 0 }
        guard let cuts else { return 1 }
        if value <= cuts.0 { return 1 }
        if value <= cuts.1 { return 2 }
        if value <= cuts.2 { return 3 }
        return 4
    }

    static func height(_ value: Int, of maxValue: Int) -> Int {
        guard value > 0, maxValue > 0 else { return 0 }
        return min(7, max(1, Int((Double(value) / Double(maxValue) * 7).rounded())))
    }
}
