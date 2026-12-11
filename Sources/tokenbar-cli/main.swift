import Foundation
import TokenBarCore

// Diagnostics: prints what Token bar reads from this Mac, so the numbers can
// be checked against other tools (for example `npx ccusage`).
//
//   swift run tokenbar-cli            # last 14 days + quotas
//   swift run tokenbar-cli 30         # last 30 days
//   swift run tokenbar-cli --no-quota # skip the network calls
//   swift run tokenbar-cli --only codex    # one agent (claude, codex, gemini, antigravity)
//   swift run tokenbar-cli --local-only    # Codex from this Mac's logs only

let arguments = Array(CommandLine.arguments.dropFirst())
let skipQuota = arguments.contains("--no-quota")
let dayCount = arguments.compactMap { Int($0) }.first ?? 14
var onlyAgents = Set(AgentID.allCases)
if let index = arguments.firstIndex(of: "--only"), index + 1 < arguments.count {
    guard let agent = AgentID(rawValue: arguments[index + 1]) else {
        print("--only 只接受：\(AgentID.allCases.map(\.rawValue).joined(separator: " / "))")
        exit(2)
    }
    onlyAgents = [agent]
}

func pad(_ s: String, _ width: Int) -> String {
    s.count >= width ? s : String(repeating: " ", count: width - s.count) + s
}

print("Token bar 诊断：扫描本机日志…")
let started = Date()
let localSnapshot = await UsageScanner().scan(agents: onlyAgents)
// Codex account history: fetched unless --no-quota, else the app's cached copy.
var codexHistory = CodexHistoryStore.standard.load()
if onlyAgents.contains(.codex), !skipQuota, let credentials = CodexCredentials.load() {
    do {
        codexHistory = try await CodexUsageHistory.fetch(credentials: credentials)
        CodexHistoryStore.standard.save(codexHistory!)
    } catch {
        print("Codex 账号用量历史：\(error.localizedDescription)")
    }
}
let snapshot = arguments.contains("--local-only") ? localSnapshot : localSnapshot.applying(codexHistory)
if let h = codexHistory, onlyAgents.contains(.codex), !arguments.contains("--local-only") {
    let range = h.days.keys.sorted()
    print("Codex 账号用量历史：\(h.days.count) 天（\(range.first ?? "-") 至 \(h.statsAsOf ?? range.last ?? "-")）")
}
print(String(format: "扫描完成：%d 个日志文件，用时 %.1f 秒", snapshot.fileCount, Date().timeIntervalSince(started)))

let calendar = Calendar.current
for agent in AgentID.allCases where onlyAgents.contains(agent) {
    let usage = snapshot.usage(for: agent)
    let allTime = usage.allTime
    print("\n== \(agent.displayName) ==  累计 \(TokenFormat.full(allTime.total)) tokens（\(TokenFormat.breakdown(allTime))）")
    if usage.isEmpty {
        print("   没有找到日志")
        continue
    }
    print("   日期            总计        输入        输出      缓存读      缓存写")
    for offset in stride(from: dayCount - 1, through: 0, by: -1) {
        guard let date = calendar.date(byAdding: .day, value: -offset, to: Date()) else { continue }
        let day = DayKey(date, calendar: calendar)
        let t = usage.tokens(on: day)
        print("   \(day)\(pad(TokenFormat.short(t.total), 10))\(pad(TokenFormat.short(t.input), 12))\(pad(TokenFormat.short(t.output), 12))\(pad(TokenFormat.short(t.cacheRead), 12))\(pad(TokenFormat.short(t.cacheWrite), 12))")
    }
}

// API-price equivalent (official list prices; Codex account-only days estimated).
do {
    let book = PriceBook.defaults
    let calendar = Calendar.current
    let today = DayKey(Date(), calendar: calendar)
    let weekStart = DayKey(calendar.dateInterval(of: .weekOfYear, for: Date())?.start ?? Date(), calendar: calendar)
    let monthStart = DayKey(calendar.dateInterval(of: .month, for: Date())?.start ?? Date(), calendar: calendar)
    func money(_ c: CostSummary) -> String { String(format: "%@$%.2f", c.isEstimated ? "~" : "", c.usd) }
    print("\n== 按 API 价折算 ==")
    var all: [String: CostSummary] = [:]
    for agent in AgentID.allCases where onlyAgents.contains(agent) && agent.hasLocalTokenLogs {
        let usage = snapshot.usage(for: agent)
        let rate = agent == .codex ? CostCalculator.blendedRate(localSnapshot.usage(for: .codex), book: book) : nil
        let periods: [(String, ClosedRange<DayKey>?)] = [("今天", today...today), ("本周", weekStart...today), ("本月", monthStart...today), ("累计", nil)]
        var line = "\(agent.displayName)："
        for (name, range) in periods {
            let c = CostCalculator.cost(usage, days: range, book: book, accountOnlyRate: rate)
            all[name] = (all[name] ?? CostSummary()) + c
            line += " \(name) \(money(c))"
        }
        let total = CostCalculator.cost(usage, book: book, accountOnlyRate: rate)
        if total.isEstimated { line += String(format: "（其中估算 $%.2f）", total.estimatedUSD) }
        if total.unpricedTokens > 0 { line += "（未定价 \(TokenFormat.short(total.unpricedTokens)) tokens）" }
        print(line)
        for (model, v) in total.byModel.sorted(by: { $0.value.usd > $1.value.usd }) {
            print(String(format: "   %@  %@ tokens  $%.2f", model, TokenFormat.short(v.tokens), v.usd))
        }
    }
    print("全部：" + ["今天", "本周", "本月", "累计"].map { "\($0) \(money(all[$0] ?? CostSummary()))" }.joined(separator: " "))
}

// Projects, last 30 days (--projects).
if arguments.contains("--projects") {
    let calendar = Calendar.current
    let today = DayKey(Date(), calendar: calendar)
    let start = DayKey(calendar.date(byAdding: .day, value: -29, to: Date()) ?? Date(), calendar: calendar)
    let book = PriceBook.defaults
    for group in [AgentID.allCases.filter { onlyAgents.contains($0) }] + AgentID.allCases.filter { onlyAgents.contains($0) }.map { [$0] } {
        let usages = group.map { agent in
            (agent: agent, usage: snapshot.usage(for: agent),
             accountOnlyRate: agent == .codex ? CostCalculator.blendedRate(localSnapshot.usage(for: .codex), book: book) : nil)
        }
        let report = ProjectReport.build(usages, range: start...today, book: book)
        print("\n== 项目（近 30 天，\(group.map(\.shortName).joined(separator: "+"))）估算总计 \(TokenFormat.usd(report.totalCost.usd, estimated: report.totalCost.isEstimated)) · 会话 \(report.sessions) · 项目 \(report.projectCount) ==")
        for row in report.rows.prefix(12) {
            print("   \(row.name)  \(TokenFormat.usd(row.cost.usd, estimated: row.cost.isEstimated)) · \(TokenFormat.short(row.tokens)) · 会话 \(row.sessions) · \(row.agents.map(\.shortName).joined(separator: "/"))")
        }
    }
}

func printQuota(_ info: QuotaInfo) {
    let plan = info.plan.map { "（\($0)）" } ?? ""
    print("\(info.agent.displayName)\(plan)")
    for window in info.windows {
        print("   \(window.label)：已用 \(Int(window.usedPercent.rounded()))%  \(TokenFormat.resetText(window.resetsAt))")
    }
    if let credits = info.resetCredits {
        let f = DateFormatter()
        f.dateFormat = "M月d日"
        print("   重置卡：完整 \(info.resetCount(.full))，Fable \(info.resetCount(.fable))")
        for credit in credits where credit.count > 0 {
            print("     \(credit.title ?? credit.kind.rawValue) ×\(credit.count)  \(credit.expiresAt.map { f.string(from: $0) + " 到期" } ?? "")")
        }
    }
    if let note = info.sourceNote { print("   \(note)") }
}

if !skipQuota {
    print("\n== 订阅额度 ==")
    if onlyAgents.contains(.claude) {
        do {
            guard let credentials = ClaudeCredentialStore.load() else { throw QuotaError.notLoggedIn("Claude Code：没有找到登录信息") }
            printQuota(try await ClaudeQuotaClient.fetch(credentials: credentials))
        } catch {
            print("Claude Code：\(error.localizedDescription)")
        }
    }
    if onlyAgents.contains(.codex) {
        do {
            guard let credentials = CodexCredentials.load() else { throw QuotaError.notLoggedIn("没有找到 ~/.codex/auth.json") }
            printQuota(try await CodexQuotaClient.fetch(credentials: credentials))
        } catch {
            print("Codex 接口：\(error.localizedDescription)")
        }
        if let limits = snapshot.codexLogRateLimits {
            printQuota(limits.quotaInfo())
        }
    }
    if onlyAgents.contains(.antigravity) {
        do {
            printQuota(try await AntigravityQuotaClient.fetch())
        } catch {
            print("Antigravity：\(error.localizedDescription)")
        }
    }
    if onlyAgents.contains(.gemini) {
        // Only the install path is printed, never the client values.
        if let install = GeminiOAuthClientLocator.locateInstall() {
            print("Gemini CLI 安装：\(install.packageRoot.path)（找到了 OAuth 客户端）")
        } else {
            print("Gemini CLI 安装：没找到 OAuth 客户端")
        }
        do {
            printQuota(try await GeminiQuotaClient.fetch())
        } catch {
            print("Gemini CLI：\(error.localizedDescription)")
        }
    }
}
