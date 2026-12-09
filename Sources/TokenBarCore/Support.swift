import Foundation

/// Lenient number reading for values that came out of JSONSerialization.
public enum Num {
    public static func double(_ any: Any?) -> Double? {
        guard let any else { return nil }
        if any is NSNull { return nil }
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s) }
        return nil
    }

    public static func int(_ any: Any?) -> Int? {
        guard let any else { return nil }
        if any is NSNull { return nil }
        if let i = any as? Int { return i }
        if let d = any as? Double { return d.isFinite ? Int(d) : nil }
        if let n = any as? NSNumber { return n.intValue }
        if let s = any as? String { return Int(s) }
        return nil
    }
}

/// A hash that stays the same between launches (Swift's `Hasher` does not).
public enum StableHash {
    public static func fnv1a64(_ string: String) -> UInt64 {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x0000_0100_0000_01b3
        }
        return hash
    }
}

/// Timestamp parsing. Logs write ISO 8601 strings; credential files and some
/// APIs write Unix seconds or milliseconds.
public enum Timestamp {
    public static func parse(_ any: Any?) -> Date? {
        guard let any else { return nil }
        if let s = any as? String { return parse(string: s) }
        if let v = Num.double(any) {
            guard v > 0 else { return nil }
            return Date(timeIntervalSince1970: v > 100_000_000_000 ? v / 1000 : v)
        }
        return nil
    }

    public static func parse(string: String) -> Date? {
        if let d = fastISO(string) { return d }
        if let d = isoFractional.date(from: string) { return d }
        if let d = isoPlain.date(from: string) { return d }
        if let v = Double(string) { return parse(v) }
        return nil
    }

    private static let isoFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoPlain: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    /// Fast path for `YYYY-MM-DDTHH:MM:SS[.fff][Z|±HH:MM]`. A missing zone is read as UTC.
    static func fastISO(_ s: String) -> Date? {
        let u = Array(s.utf8)
        guard u.count >= 19,
              u[4] == 0x2D, u[7] == 0x2D,
              u[10] == 0x54 || u[10] == 0x20,
              u[13] == 0x3A, u[16] == 0x3A else { return nil }

        func number(_ from: Int, _ to: Int) -> Int? {
            guard to <= u.count else { return nil }
            var value = 0
            for i in from..<to {
                let c = u[i]
                guard c >= 0x30, c <= 0x39 else { return nil }
                value = value * 10 + Int(c - 0x30)
            }
            return value
        }

        guard let year = number(0, 4), let month = number(5, 7), let day = number(8, 10),
              let hour = number(11, 13), let minute = number(14, 16), let second = number(17, 19),
              (1...12).contains(month), (1...31).contains(day) else { return nil }

        var index = 19
        var fraction = 0.0
        if index < u.count, u[index] == 0x2E {
            index += 1
            var scale = 0.1
            while index < u.count, u[index] >= 0x30, u[index] <= 0x39 {
                fraction += Double(u[index] - 0x30) * scale
                scale /= 10
                index += 1
            }
        }

        var offsetSeconds = 0
        if index < u.count {
            let c = u[index]
            if c == 0x5A || c == 0x7A {
                // Z
            } else if c == 0x2B || c == 0x2D {
                let sign = c == 0x2B ? 1 : -1
                guard let oh = number(index + 1, index + 3) else { return nil }
                var next = index + 3
                if next < u.count, u[next] == 0x3A { next += 1 }
                let om = number(next, next + 2) ?? 0
                offsetSeconds = sign * (oh * 3600 + om * 60)
            } else {
                return nil
            }
        }

        let days = daysFromCivil(year: year, month: month, day: day)
        let seconds = days * 86_400 + hour * 3600 + minute * 60 + second - offsetSeconds
        return Date(timeIntervalSince1970: Double(seconds) + fraction)
    }

    /// Days since 1970-01-01 for a proleptic Gregorian date (Howard Hinnant's algorithm).
    static func daysFromCivil(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }
}

/// Maps timestamps to local days, remembering the last day so that mostly
/// chronological logs need very few calendar calls.
struct DayBucketer {
    let calendar: Calendar
    private var start = Date.distantFuture
    private var end = Date.distantPast
    private var key = DayKey(year: 1970, month: 1, day: 1)

    init(calendar: Calendar) {
        self.calendar = calendar
    }

    mutating func key(for date: Date) -> DayKey {
        if date >= start && date < end { return key }
        let dayStart = calendar.startOfDay(for: date)
        start = dayStart
        end = calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400)
        key = DayKey(date, calendar: calendar)
        return key
    }
}

/// Reads a JSON Lines buffer, handing each object line to `body`. Lines that
/// are not JSON objects are skipped. When `needles` is not empty, a line is
/// only parsed if it contains at least one needle, which skips most of a
/// large log without JSON work.
enum JSONLines {
    static func forEachObject(in data: Data, containingAny needles: [Data] = [], _ body: ([String: Any]) -> Void) {
        var start = data.startIndex
        let end = data.endIndex
        while start < end {
            let newline = data[start..<end].firstIndex(of: 0x0A) ?? end
            if newline > start {
                let line = data[start..<newline]
                if needles.isEmpty || needles.contains(where: { line.range(of: $0) != nil }) {
                    if let object = (try? JSONSerialization.jsonObject(with: Data(line), options: [])) as? [String: Any] {
                        body(object)
                    }
                }
            }
            start = newline + 1
        }
    }
}

/// Reads the `exp` claim of a JWT without verifying it.
public enum JWT {
    public static func claims(_ token: String) -> [String: Any]? {
        let parts = token.split(separator: ".")
        guard parts.count >= 2 else { return nil }
        var base64 = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64.append("=") }
        guard let data = Data(base64Encoded: base64) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    public static func expiry(_ token: String) -> Date? {
        guard let exp = Num.double(claims(token)?["exp"]) else { return nil }
        return Date(timeIntervalSince1970: exp)
    }
}

public enum TokenFormat {
    /// 950, 12.3K, 4.56M, 1.2B
    public static func short(_ value: Int) -> String {
        let d = Double(value)
        let a = abs(d)
        if a < 1_000 { return "\(value)" }
        if a < 1_000_000 { return trim(d / 1_000) + "K" }
        if a < 1_000_000_000 { return trim(d / 1_000_000) + "M" }
        return trim(d / 1_000_000_000) + "B"
    }

    /// 1,234,567
    public static func full(_ value: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        return f.string(from: NSNumber(value: value)) ?? "\(value)"
    }

    static func trim(_ x: Double) -> String {
        let s: String
        if abs(x) >= 100 {
            s = String(format: "%.0f", x)
        } else if abs(x) >= 10 {
            s = String(format: "%.1f", x)
        } else {
            s = String(format: "%.2f", x)
        }
        guard s.contains(".") else { return s }
        var t = s
        while t.hasSuffix("0") { t.removeLast() }
        if t.hasSuffix(".") { t.removeLast() }
        return t
    }

    public static func resetText(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "" }
        let secs = Int(date.timeIntervalSince(now))
        if secs <= 0 { return "已重置" }
        let d = secs / 86_400
        let h = secs % 86_400 / 3600
        let m = secs % 3600 / 60
        if d > 0 { return "\(d) 天 \(h) 小时后重置" }
        if h > 0 { return "\(h) 小时 \(m) 分后重置" }
        return "\(max(1, m)) 分钟后重置"
    }

    /// "$1,234", "$56.7", "$0.42"; "~" in front when estimated.
    public static func usd(_ value: Double, estimated: Bool = false) -> String {
        let prefix = estimated ? "~$" : "$"
        let v = max(0, value)
        if v >= 1000 {
            let f = NumberFormatter()
            f.numberStyle = .decimal
            f.maximumFractionDigits = 0
            f.locale = Locale(identifier: "en_US")
            return prefix + (f.string(from: NSNumber(value: v.rounded())) ?? String(Int(v)))
        }
        if v >= 100 { return prefix + String(format: "%.0f", v) }
        if v >= 10 { return prefix + String(format: "%.1f", v) }
        return prefix + String(format: "%.2f", v)
    }

    public static func breakdown(_ t: TokenCounts) -> String {
        var text = "输入 \(short(t.input)) · 输出 \(short(t.output)) · 缓存读 \(short(t.cacheRead)) · 缓存写 \(short(t.cacheWrite))"
        if t.unattributed > 0 { text += " · 账号记录 \(short(t.unattributed))" }
        return text
    }
}

/// Runs a command in the user's login shell, so that tools installed with
/// Homebrew, npm, fnm, volta or nvm are found (a GUI app does not get the
/// shell's PATH). Returns standard output, or nil on failure or timeout.
public enum LoginShell {
    public static func run(_ command: String, timeout: TimeInterval = 3) -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: FileManager.default.isExecutableFile(atPath: shell) ? shell : "/bin/zsh")
        process.arguments = ["-lc", command]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning { process.terminate(); return nil }
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    }
}
