import Foundation

/// Where each agent keeps its logs.
public struct LogLocations: Sendable {
    public var claudeRoots: [URL]
    public var codexRoots: [URL]
    public var antigravityRoots: [URL]

    public init(claudeRoots: [URL], codexRoots: [URL], antigravityRoots: [URL] = []) {
        self.antigravityRoots = antigravityRoots
        self.claudeRoots = claudeRoots
        self.codexRoots = codexRoots
    }

    public static func standard(home: URL = HomeDirectory.url, environment: [String: String] = ProcessInfo.processInfo.environment) -> LogLocations {
        var claude: [URL] = []
        if let custom = environment["CLAUDE_CONFIG_DIR"] {
            for part in custom.split(separator: ",") where !part.trimmingCharacters(in: .whitespaces).isEmpty {
                claude.append(URL(fileURLWithPath: part.trimmingCharacters(in: .whitespaces), isDirectory: true).appendingPathComponent("projects"))
            }
        }
        claude.append(home.appendingPathComponent(".config/claude/projects", isDirectory: true))
        claude.append(home.appendingPathComponent(".claude/projects", isDirectory: true))

        let codexHome = environment["CODEX_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".codex", isDirectory: true)
        let codex = [
            codexHome.appendingPathComponent("sessions", isDirectory: true),
            codexHome.appendingPathComponent("archived_sessions", isDirectory: true),
        ]

        return LogLocations(claudeRoots: claude, codexRoots: codex,
                            antigravityRoots: AntigravityHistoryReader.roots(home: home, environment: environment))
    }

    func roots(for agent: AgentID) -> [URL] {
        switch agent {
        case .claude: return claudeRoots
        case .codex: return codexRoots
        case .antigravity: return antigravityRoots
        }
    }

    static func accepts(_ url: URL, for agent: AgentID) -> Bool {
        let name = url.lastPathComponent
        switch agent {
        case .claude:
            return url.pathExtension == "jsonl"
        case .codex:
            return url.pathExtension == "jsonl" && name.hasPrefix("rollout-")
        case .antigravity:
            return url.pathExtension == "db"
        }
    }
}

/// Scans the logs of every agent and keeps a per-file cache in memory, so a
/// rescan only re-reads files whose size or modification time changed.
public actor UsageScanner {
    struct FoundFile {
        let url: URL
        let size: Int64
        let mtime: Double
    }

    struct FileEntry {
        var size: Int64
        var mtime: Double
        /// Records that may be duplicated in other files.
        var keyed: [UsageRecord] = []
        /// Everything else, summed per day and model.
        var unkeyed: [DayKey: [String: TokenCounts]] = [:]
        var rateLimits: CodexRateLimitSnapshot?

        mutating func add(_ record: UsageRecord) {
            if record.dedupeKey != nil {
                keyed.append(record)
            } else {
                unkeyed[record.day, default: [:]][record.groupKey, default: .zero] += record.tokens
            }
        }
    }

    private let locations: LogLocations
    private var entries: [AgentID: [String: FileEntry]] = [:]
    private var timeZoneID = TimeZone.current.identifier

    public init(locations: LogLocations = .standard()) {
        self.locations = locations
    }

    public func scan(agents: Set<AgentID> = Set(AgentID.allCases)) -> UsageSnapshot {
        let calendar = Calendar.current
        if calendar.timeZone.identifier != timeZoneID {
            // Days were bucketed in another time zone; start over.
            entries.removeAll()
            timeZoneID = calendar.timeZone.identifier
        }

        var fileCount = 0
        // Antigravity: which workspace each conversation belongs to.
        var antigravityProjects: [String: String] = [:]
        if agents.contains(.antigravity) {
            for root in locations.antigravityRoots {
                antigravityProjects.merge(AntigravityHistoryReader.workspaces(conversationsFolder: root)) { a, _ in a }
            }
        }
        for agent in agents {
            var current = entries[agent] ?? [:]
            var seen = Set<String>()
            var toParse: [FoundFile] = []
            for file in listFiles(for: agent) {
                let path = file.url.path
                seen.insert(path)
                fileCount += 1
                if let entry = current[path], entry.size == file.size, entry.mtime == file.mtime { continue }
                if agent != .antigravity { toParse.append(file); continue }
                if agent == .antigravity {
                    // SQLite: read from a copy, never from Antigravity's own file.
                    var entry = FileEntry(size: file.size, mtime: file.mtime)
                    let session = file.url.deletingPathExtension().lastPathComponent
                    guard let records = try? AntigravityHistoryReader.records(
                        database: file.url, calendar: calendar, project: antigravityProjects[session]) else { continue }
                    for record in records { entry.add(record) }
                    current[path] = entry
                    continue
                }
            }
            // Log files are parsed in parallel (most of the first scan's time).
            for (path, entry) in Self.parseAll(toParse, agent: agent, calendar: calendar) { current[path] = entry }
            let stale = current.keys.filter { !seen.contains($0) }
            for path in stale {
                current.removeValue(forKey: path)
            }
            entries[agent] = current
        }
        for agent in AgentID.allCases where !agents.contains(agent) {
            entries.removeValue(forKey: agent)
        }

        var usage: [AgentID: AgentUsage] = [:]
        var latestLimits: CodexRateLimitSnapshot?
        for agent in agents {
            let files = Array((entries[agent] ?? [:]).values)
            usage[agent] = UsageAggregator.combine(files.map { (keyed: $0.keyed, unkeyed: $0.unkeyed) })
            if agent == .codex {
                for file in files {
                    guard let limits = file.rateLimits else { continue }
                    if latestLimits == nil || limits.observedAt > latestLimits!.observedAt { latestLimits = limits }
                }
            }
        }
        return UsageSnapshot(agents: usage, codexLogRateLimits: latestLimits, scannedAt: Date(), fileCount: fileCount)
    }

    nonisolated static func parseAll(_ files: [FoundFile], agent: AgentID, calendar: Calendar) -> [(String, FileEntry)] {
        guard !files.isEmpty else { return [] }
        final class Results: @unchecked Sendable {
            var items: [FileEntry?]
            let lock = NSLock()
            init(_ n: Int) { items = Array(repeating: nil, count: n) }
        }
        let results = Results(files.count)
        // Biggest files first, so one large log doesn't finish last alone.
        let order = files.indices.sorted { files[$0].size > files[$1].size }
        DispatchQueue.concurrentPerform(iterations: order.count) { i in
            let index = order[i]
            let file = files[index]
            guard let data = try? Data(contentsOf: file.url, options: .mappedIfSafe) else { return }
            let entry = parse(agent: agent, data: data, file: file, calendar: calendar)
            results.lock.lock()
            results.items[index] = entry
            results.lock.unlock()
        }
        return files.indices.compactMap { i in results.items[i].map { (files[i].url.path, $0) } }
    }

    nonisolated static func parse(agent: AgentID, data: Data, file: FoundFile, calendar: Calendar) -> FileEntry {
        var entry = FileEntry(size: file.size, mtime: file.mtime)
        let fileDate = Date(timeIntervalSince1970: file.mtime)
        switch agent {
        case .claude:
            for record in ClaudeLogParser.parse(data: data, calendar: calendar) { entry.add(record) }
        case .codex:
            let result = CodexLogParser.parse(data: data, calendar: calendar, fallbackDate: fileDate)
            for record in result.records { entry.add(record) }
            entry.rateLimits = result.latestRateLimits
        case .antigravity:
            break
        }
        return entry
    }

    private func listFiles(for agent: AgentID) -> [FoundFile] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        var found: [FoundFile] = []
        var seenPaths = Set<String>()
        for root in locations.roots(for: agent) {
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            guard let enumerator = fm.enumerator(
                at: root,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles],
                errorHandler: { _, _ in true }
            ) else { continue }
            for case let url as URL in enumerator {
                guard LogLocations.accepts(url, for: agent) else { continue }
                guard let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
                let path = url.resolvingSymlinksInPath().path
                guard seenPaths.insert(path).inserted else { continue }
                var size = Int64(values.fileSize ?? 0)
                var mtime = values.contentModificationDate?.timeIntervalSince1970 ?? 0
                if agent == .antigravity {
                    // New rows land in the write-ahead log first.
                    let wal = URL(fileURLWithPath: url.path + "-wal")
                    if let w = try? wal.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]) {
                        size += Int64(w.fileSize ?? 0)
                        mtime = max(mtime, w.contentModificationDate?.timeIntervalSince1970 ?? 0)
                    }
                }
                found.append(FoundFile(url: url, size: size, mtime: mtime))
            }
        }
        return found
    }
}

/// Merges per-file results into daily usage, counting each dedupe key once
/// (the copy with the most tokens wins).
public enum UsageAggregator {
    public static func combine(_ files: [(keyed: [UsageRecord], unkeyed: [DayKey: [String: TokenCounts]])]) -> AgentUsage {
        var days: [DayKey: DayUsage] = [:]
        var best: [UInt64: UsageRecord] = [:]
        for file in files {
            for (day, models) in file.unkeyed {
                var d = days[day] ?? DayUsage()
                for (key, counts) in models {
                    let k = UsageRecord.splitGroupKey(key)
                    d.add(counts, model: k.model, project: k.project, session: k.session)
                }
                days[day] = d
            }
            for record in file.keyed {
                guard let key = record.dedupeKey else { continue }
                if let existing = best[key], existing.tokens.total >= record.tokens.total { continue }
                best[key] = record
            }
        }
        for record in best.values {
            var d = days[record.day] ?? DayUsage()
            d.add(record.tokens, model: record.model, project: record.project, session: record.session)
            days[record.day] = d
        }
        return AgentUsage(days: days)
    }

    /// Convenience for tests and the CLI: aggregate plain records.
    public static func combine(records: [UsageRecord]) -> AgentUsage {
        var file: (keyed: [UsageRecord], unkeyed: [DayKey: [String: TokenCounts]]) = ([], [:])
        for record in records {
            if record.dedupeKey != nil {
                file.keyed.append(record)
            } else {
                file.unkeyed[record.day, default: [:]][record.groupKey, default: .zero] += record.tokens
            }
        }
        return combine([file])
    }
}
