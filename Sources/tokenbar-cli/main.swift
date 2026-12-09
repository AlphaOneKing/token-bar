import Foundation
import TokenBarCore

// Diagnostics: prints what Token bar reads from this Mac, so the numbers can
// be checked against other tools (for example `npx ccusage`).
//
//   swift run tokenbar-cli            # last 14 days + quotas
//   swift run tokenbar-cli 30         # last 30 days
//   swift run tokenbar-cli --no-quota # skip the network calls
//   swift run tokenbar-cli --only codex    # one agent (claude, codex, antigravity)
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
}
