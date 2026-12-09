import Foundation

/// Turns a working directory into a project: the enclosing git repository
/// when there is one, else the directory itself. Lookups are cached.
public final class ProjectResolver: @unchecked Sendable {
    public static let shared = ProjectResolver()

    private var cache: [String: String] = [:]
    private let lock = NSLock()
    private let fileExists: (String) -> Bool

    public init(fileExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) {
        self.fileExists = fileExists
    }

    /// The project root for a raw path (git root, else the path, trailing
    /// slash removed).
    public func root(for rawPath: String) -> String {
        var path = rawPath
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        lock.lock()
        if let hit = cache[path] { lock.unlock(); return hit }
        lock.unlock()

        var result = path
        var candidate = path
        let home = NSHomeDirectory()
        while candidate.count > 1 {
            if fileExists(candidate + "/.git") { result = candidate; break }
            // Stop at the home folder: a repository there is not a project.
            if candidate == home { break }
            candidate = (candidate as NSString).deletingLastPathComponent
        }
        lock.lock()
        cache[path] = result
        lock.unlock()
        return result
    }

    /// "~/Desktop/app" for paths in the home folder.
    public static func abbreviate(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

/// One line of the project list.
public struct ProjectRow: Identifiable, Sendable {
    public enum Kind: Sendable { case project, unknown, accountOnly }

    public var id: String
    public var kind: Kind
    public var name: String
    /// Full path ("~" abbreviated) for projects; nil for the special rows.
    public var path: String?
    public var rawPath: String?
    public var tokens: Int
    public var cost: CostSummary
    public var sessions: Int
    public var lastUsed: DayKey?
    public var agents: [AgentID]
}

public struct ProjectReport: Sendable {
    public var rows: [ProjectRow]
    public var totalCost: CostSummary
    public var totalTokens: Int
    public var sessions: Int

    public var projectCount: Int { rows.filter { $0.kind == .project }.count }

    /// Usage per project for `range` across `agents`, sorted by cost (then
    /// tokens). `rates` prices Codex's account-only tokens.
    public static func build(_ usages: [(agent: AgentID, usage: AgentUsage, accountOnlyRate: Double?)],
                             range: ClosedRange<DayKey>?, book: PriceBook,
                             resolver: ProjectResolver = .shared) -> ProjectReport {
        struct Acc {
            var usage: [AgentID: AgentUsage] = [:]
            var sessions: Set<String> = []
            var lastUsed: DayKey?
        }
        var groups: [String: Acc] = [:]
        var rates: [AgentID: Double] = [:]

        for (agent, usage, rate) in usages {
            if let rate { rates[agent] = rate }
            for (day, dayUsage) in usage.days where range.map({ $0.contains(day) }) ?? true {
                for (rawKey, slice) in dayUsage.projects {
                    let key: String
                    switch rawKey {
                    case ProjectSlice.unknownKey, ProjectSlice.accountKey: key = rawKey
                    default: key = resolver.root(for: rawKey)
                    }
                    var acc = groups[key] ?? Acc()
                    var agentUsage = acc.usage[agent] ?? AgentUsage()
                    var d = agentUsage.days[day] ?? DayUsage()
                    for (model, counts) in slice.byModel {
                        d.tokens += counts
                        d.byModel[model, default: .zero] += counts
                    }
                    agentUsage.days[day] = d
                    acc.usage[agent] = agentUsage
                    acc.sessions.formUnion(slice.sessions.map { "\(agent.rawValue)|\($0)" })
                    if acc.lastUsed.map({ day > $0 }) ?? true { acc.lastUsed = day }
                    groups[key] = acc
                }
            }
        }

        var rows: [ProjectRow] = []
        var allSessions: Set<String> = []
        for (key, acc) in groups {
            var cost = CostSummary()
            var tokens = 0
            for (agent, usage) in acc.usage {
                cost = cost + CostCalculator.cost(usage, book: book, accountOnlyRate: rates[agent])
                tokens += usage.allTime.total
            }
            guard tokens > 0 else { continue }
            allSessions.formUnion(acc.sessions)
            let agents = AgentID.allCases.filter { acc.usage[$0] != nil }
            switch key {
            case ProjectSlice.unknownKey:
                rows.append(ProjectRow(id: key, kind: .unknown, name: "未知目录", path: nil, rawPath: nil, tokens: tokens,
                                       cost: cost, sessions: acc.sessions.count, lastUsed: acc.lastUsed, agents: agents))
            case ProjectSlice.accountKey:
                rows.append(ProjectRow(id: key, kind: .accountOnly, name: "未归属（账号历史，无项目信息）", path: nil, rawPath: nil,
                                       tokens: tokens, cost: cost, sessions: 0, lastUsed: acc.lastUsed, agents: agents))
            default:
                let name = (key as NSString).lastPathComponent
                rows.append(ProjectRow(id: key, kind: .project, name: name.isEmpty ? key : name,
                                       path: ProjectResolver.abbreviate(key), rawPath: key, tokens: tokens, cost: cost,
                                       sessions: acc.sessions.count, lastUsed: acc.lastUsed, agents: agents))
            }
        }
        rows = disambiguate(rows)
        rows.sort { a, b in
            if (a.kind == .project) != (b.kind == .project) { return a.kind == .project }
            if a.cost.usd != b.cost.usd { return a.cost.usd > b.cost.usd }
            return a.tokens > b.tokens
        }
        let totalCost = rows.reduce(CostSummary()) { $0 + $1.cost }
        return ProjectReport(rows: rows, totalCost: totalCost, totalTokens: rows.reduce(0) { $0 + $1.tokens },
                             sessions: allSessions.count)
    }

    /// Projects with the same folder name get their parent folder added:
    /// "demo-app (Desktop)", "demo-app (Documents)".
    static func disambiguate(_ rows: [ProjectRow]) -> [ProjectRow] {
        var counts: [String: Int] = [:]
        for row in rows where row.kind == .project { counts[row.name, default: 0] += 1 }
        return rows.map { row in
            guard row.kind == .project, (counts[row.name] ?? 0) > 1, let raw = row.rawPath else { return row }
            var copy = row
            let parent = ((raw as NSString).deletingLastPathComponent as NSString).lastPathComponent
            copy.name = "\(row.name) (\(parent.isEmpty ? "/" : parent))"
            return copy
        }
    }
}
