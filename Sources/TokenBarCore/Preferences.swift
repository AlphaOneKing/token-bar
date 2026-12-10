import Foundation

/// The quota refresh interval: presets or a custom number of minutes.
public enum QuotaInterval {
    public static let presets = [2, 5, 15]
    public static let range = 1...120
    public static let defaultMinutes = 5

    /// A stored value made valid: 0 or missing → the default, else clamped.
    public static func clamp(_ minutes: Int) -> Int {
        guard minutes != 0 else { return defaultMinutes }
        return min(max(minutes, range.lowerBound), range.upperBound)
    }

    public static func isCustom(_ minutes: Int) -> Bool { !presets.contains(minutes) }

    /// After HTTP 429 the next try waits at least this long.
    public static func backoff(intervalMinutes: Int, previous: TimeInterval?) -> TimeInterval {
        let base = max(Double(intervalMinutes) * 60 * 2, 5 * 60)
        guard let previous else { return base }
        return min(max(base, previous * 2), 60 * 60)
    }
}

/// How see-through the Liquid Glass surfaces are, 0 (solid) … 1 (clear).
public enum GlassTransparency {
    public static let defaultValue = 0.5

    /// Use the clear glass variant.
    public static func usesClearGlass(_ t: Double) -> Bool { t >= 0.75 }

    /// Opacity of the window-background fill laid behind the glass.
    public static func backingOpacity(_ t: Double) -> Double {
        let t = min(max(t, 0), 1)
        return t >= 0.5 ? 0 : (0.5 - t) * 1.8
    }
}
