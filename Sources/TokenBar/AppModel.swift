import Foundation
import Observation
import ServiceManagement
import SwiftUI
import TokenBarCore

enum Selection: Hashable {
    case all
    case agent(AgentID)

    init(storageKey: String?) {
        if storageKey == "all" {
            self = .all
        } else if let key = storageKey, let agent = AgentID(rawValue: key) {
            self = .agent(agent)
        } else {
            self = .all
        }
    }

    var storageKey: String {
        switch self {
        case .all: return "all"
        case .agent(let agent): return agent.rawValue
        }
    }
}

enum MenuBarDisplay: String, CaseIterable, Identifiable {
    case remaining
    case todayTokens
    case iconOnly

    var id: String { rawValue }

    var title: String {
        switch self {
        case .remaining: return "剩余额度"
        case .todayTokens: return "今日 token"
        case .iconOnly: return "只显示图标"
        }
    }
}

enum QuotaState {
    case idle
    case loading
    case loaded(QuotaInfo)
    case failed(String)
}

@MainActor
@Observable
final class AppModel {
    // MARK: Settings (saved in UserDefaults)

    var selection: Selection = Selection(storageKey: UserDefaults.standard.string(forKey: Keys.selection)) {
        didSet {
            UserDefaults.standard.set(selection.storageKey, forKey: Keys.selection)
            if selection != oldValue { heatmapSelection = nil }
        }
    }

    var enabledAgents: [AgentID] = AppModel.loadEnabledAgents() {
        didSet {
            UserDefaults.standard.set(enabledAgents.map(\.rawValue), forKey: Keys.enabledAgents)
            fixSelection()
            refreshNow()
        }
    }

    var menuBarDisplay: MenuBarDisplay = MenuBarDisplay(rawValue: UserDefaults.standard.string(forKey: Keys.menuBarDisplay) ?? "") ?? .remaining {
        didSet { UserDefaults.standard.set(menuBarDisplay.rawValue, forKey: Keys.menuBarDisplay) }
    }

    var includeCacheReads: Bool = (UserDefaults.standard.object(forKey: Keys.includeCacheReads) as? Bool) ?? true {
        didSet { UserDefaults.standard.set(includeCacheReads, forKey: Keys.includeCacheReads) }
    }

    var quotaIntervalMinutes: Int = AppModel.loadQuotaInterval() {
        didSet {
            let clamped = QuotaInterval.clamp(quotaIntervalMinutes)
            if clamped != quotaIntervalMinutes { quotaIntervalMinutes = clamped; return }
            UserDefaults.standard.set(quotaIntervalMinutes, forKey: Keys.quotaInterval)
            if quotaIntervalMinutes != oldValue { startTimers() }
        }
    }

    /// How account emails appear (显示 / 打码 / 隐藏).
    var accountDisplay: AccountDisplay = AccountDisplay(rawValue: UserDefaults.standard.string(forKey: "accountDisplay") ?? "") ?? .show {
        didSet { UserDefaults.standard.set(accountDisplay.rawValue, forKey: "accountDisplay") }
    }

    /// Signed-in accounts read from local files (memory only).
    private(set) var localAccounts: [AgentID: String] = [:]

    /// The account text to show for an agent, after 显示 / 打码 / 隐藏.
    func accountText(for agent: AgentID) -> String? {
        var email = localAccounts[agent]
        if email == nil, case .loaded(let info)? = quotas[agent] { email = info.account }
        // For screenshots in the self-checks: a placeholder instead of the real address.
        if email != nil, let fake = ProcessInfo.processInfo.environment["TOKENBAR_FAKE_ACCOUNT"] { email = fake }
        return accountDisplay.text(email)
    }

    func reloadAccounts() {
        Task.detached(priority: .utility) {
            var found: [AgentID: String] = [:]
            for agent in AgentID.allCases { if let e = AccountReader.email(for: agent) { found[agent] = e } }
            await MainActor.run { self.localAccounts = found }
        }
    }

    /// Also show a Dock icon (off: menu bar only).
    var showInDock: Bool = UserDefaults.standard.bool(forKey: DockPresence.key) {
        didSet {
            UserDefaults.standard.set(showInDock, forKey: DockPresence.key)
            DockPresence.apply(showInDock)
        }
    }

    /// 0 = solid … 1 = clear.
    var glassTransparency: Double = (UserDefaults.standard.object(forKey: "glassTransparency") as? Double) ?? GlassTransparency.defaultValue {
        didSet { UserDefaults.standard.set(glassTransparency, forKey: "glassTransparency") }
    }

    var appearance: AppAppearance = AppAppearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "appearance")
            appearance.apply()
        }
    }

    /// Quota refreshes paused after HTTP 429, per agent.
    @ObservationIgnored private var backoffUntil: [AgentID: Date] = [:]
    @ObservationIgnored private var lastBackoff: [AgentID: TimeInterval] = [:]

    var launchAtLogin: Bool = (SMAppService.mainApp.status == .enabled) {
        didSet { applyLaunchAtLogin(oldValue: oldValue) }
    }

    /// API prices used for the cost estimates; edited in settings.
    var priceBook: PriceBook = PriceStore.standard.load() {
        didSet { PriceStore.standard.save(priceBook) }
    }

    /// Monthly fee per agent set in settings (USD); nil = from the detected plan.
    var feeOverrides: [AgentID: Double] = AppModel.loadFeeOverrides() {
        didSet {
            UserDefaults.standard.set(Dictionary(uniqueKeysWithValues: feeOverrides.map { ($0.key.rawValue, $0.value) }), forKey: Keys.feeOverrides)
        }
    }

    /// Off by default: renew an expired Claude Code login by running the
    /// terminal `claude` once (see ClaudeRenewal).
    var claudeAutoRenew: Bool = UserDefaults.standard.bool(forKey: "claudeAutoRenew") {
        didSet { UserDefaults.standard.set(claudeAutoRenew, forKey: "claudeAutoRenew") }
    }
    @ObservationIgnored private var lastClaudeRenewal: Date?
    /// Which login the Claude quota was last read with (shown on hover).
    private(set) var claudeLoginSource: ClaudeCredentials.Source?
    /// Hashes of desktop tokens the usage API rejected (memory only).
    @ObservationIgnored private var rejectedDesktopTokens: Set<Int> = []

    /// Which Pro tier the Codex account is on; the API only says "pro".
    var codexProTier: CodexPlan.ProTier = CodexPlan.ProTier(rawValue: UserDefaults.standard.string(forKey: "codexProTier") ?? "") ?? .auto {
        didSet { UserDefaults.standard.set(codexProTier.rawValue, forKey: "codexProTier") }
    }

    /// Show the detail panel beside the popover on hover.
    var hoverDetailsEnabled: Bool = (UserDefaults.standard.object(forKey: "hoverDetails") as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(hoverDetailsEnabled, forKey: "hoverDetails")
            if !hoverDetailsEnabled { hover.close() }
        }
    }

    @ObservationIgnored let hover = HoverDetailController()
    @ObservationIgnored let updates = UpdateController()

    /// Tallest the panel may be on this screen (set when it opens).
    var panelMaxHeight: CGFloat = .infinity
    /// The popover's laid-out height.
    @ObservationIgnored var popoverHeight: CGFloat = 0

    /// Room for the scrolling middle: the panel limit minus the pinned
    /// switcher, footer and padding (about 130 pt together).
    var scrollAreaMaxHeight: CGFloat {
        panelMaxHeight.isFinite ? max(200, panelMaxHeight - 130) : .infinity
    }

    // MARK: UI state

    var heatmapMode: HeatmapMode = .daily {
        didSet { if heatmapMode != oldValue { heatmapSelection = nil } }
    }
    /// Cells picked on the heatmap (click or drag); nil shows the default summary.
    var heatmapSelection: HeatmapSelection?
    var showingSettings = false
    var loginItemError: String?

    // MARK: Data

    private(set) var snapshot: UsageSnapshot = .empty
    /// The scan before Codex's account history is applied.
    @ObservationIgnored private var localSnapshot: UsageSnapshot = .empty
    /// Whether the numbers shown come from the saved snapshot (until the
    /// first scan of this launch finishes).
    private(set) var usageFromCache = false
    @ObservationIgnored private var snapshotSavedAt: Date?
    var usageLoadState: UsageLoadState { UsageLoadState.of(scannedAt: snapshot.scannedAt, fromCache: usageFromCache) }
    @ObservationIgnored private var codexHistory: CodexUsageHistory? = CodexHistoryStore.standard.load()
    @ObservationIgnored private var codexHistoryInFlight = false
    private(set) var quotas: [AgentID: QuotaState] = [:]
    /// The latest failed read per agent; cleared by a successful one.
    private(set) var quotaFailures: [AgentID: QuotaFailure] = [:]
    @ObservationIgnored private var lastQuotaSuccess: [AgentID: Date] = [:]
    private(set) var isScanning = false

    private let scanner = UsageScanner()
    @ObservationIgnored private var usageTimer: Timer?
    @ObservationIgnored private var detectTimer: Timer?
    @ObservationIgnored private var quotaTimer: Timer?
    @ObservationIgnored private var claudeCredentials: ClaudeCredentials?
    @ObservationIgnored private var claudeCredentialsReadAt: Date?
    @ObservationIgnored private var claudeCredentialsRejected = false
    @ObservationIgnored private var keychainAPIUsed = false
    @ObservationIgnored private var quotaInFlight: Set<AgentID> = []
    @ObservationIgnored private var lastQuotaRefresh: Date?
    @ObservationIgnored private var revertingLoginItem = false

    private enum Keys {
        static let selection = "selection"
        static let enabledAgents = "enabledAgents"
        static let knownAgents = "knownAgents"
        static let feeOverrides = "subscriptionFees"
        static let menuBarDisplay = "menuBarDisplay"
        static let includeCacheReads = "includeCacheReads"
        static let quotaInterval = "quotaIntervalMinutes"
    }

    init() {
        if let saved = UsageSnapshotStore.standard.load() {
            localSnapshot = saved
            snapshot = saved.applying(codexHistory)
            usageFromCache = true
        }
        hover.model = self
        appearance.apply()
        fixSelection()
        startTimers()
        refreshNow()
        redetectAgents()
    }

    private static func loadEnabledAgents() -> [AgentID] {
        let defaults = UserDefaults.standard
        // Agents added in a newer version start enabled.
        let known = Set((defaults.array(forKey: Keys.knownAgents) as? [String]) ?? ["claude", "codex"])
        defaults.set(AgentID.allCases.map(\.rawValue), forKey: Keys.knownAgents)
        let defaultAgents = AgentID.allCases
        var agents = defaultAgents
        if let raw = defaults.array(forKey: Keys.enabledAgents) as? [String] {
            agents = raw.compactMap(AgentID.init(rawValue:))
            for agent in defaultAgents where !known.contains(agent.rawValue) && !agents.contains(agent) {
                agents.append(agent)
            }
        }
        // Saved right away: knownAgents now lists every agent, so the
        // migration above cannot be worked out again on the next launch.
        defaults.set(agents.map(\.rawValue), forKey: Keys.enabledAgents)
        return agents
    }

    private static func loadFeeOverrides() -> [AgentID: Double] {
        let raw = UserDefaults.standard.dictionary(forKey: Keys.feeOverrides) as? [String: Double] ?? [:]
        var out: [AgentID: Double] = [:]
        for (key, value) in raw { if let agent = AgentID(rawValue: key) { out[agent] = value } }
        return out
    }

    private static func loadQuotaInterval() -> Int {
        QuotaInterval.clamp(UserDefaults.standard.integer(forKey: Keys.quotaInterval))
    }

    // MARK: Derived values

    /// Agents found on this Mac (re-checked at launch and every 5 minutes).
    private(set) var detectedAgents: Set<AgentID> = Set(AgentID.allCases.filter { agent in
        AgentDetector.markers(for: agent, home: HomeDirectory.url).contains { FileManager.default.fileExists(atPath: $0) }
    })

    /// Detected and switched on in settings.
    var visibleAgents: [AgentID] {
        AgentID.allCases.filter { enabledAgents.contains($0) && detectedAgents.contains($0) }
    }

    var switcherLayout: SwitcherLayout { SwitcherLayout.of(visibleAgents) }

    func redetectAgents() {
        reloadAccounts()
        Task.detached(priority: .utility) {
            let found = AgentDetector.detect(commandsOnPath: AgentDetector.lookUpCommands())
            await MainActor.run {
                guard found != self.detectedAgents else { return }
                self.detectedAgents = found
                self.fixSelection()
                self.refreshNow()
            }
        }
    }

    var selectedAgents: [AgentID] {
        switch selection {
        case .all: return visibleAgents
        case .agent(let agent): return [agent]
        }
    }

    var currentUsage: AgentUsage {
        snapshot.combined(selectedAgents)
    }

    func displayTotal(_ counts: TokenCounts) -> Int {
        counts.total(includeCacheRead: includeCacheReads)
    }

    var todayTokens: TokenCounts {
        currentUsage.tokens(on: DayKey(Date(), calendar: .current))
    }

    var weekTokens: TokenCounts {
        let calendar = Calendar.current
        let now = Date()
        let start = calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now
        return currentUsage.tokens(from: DayKey(start, calendar: calendar), through: DayKey(now, calendar: calendar))
    }

    var allTimeTokens: TokenCounts {
        currentUsage.allTime
    }

    /// Shown in place of the grid summary when the selection has no records.
    var emptyUsageText: String? {
        guard snapshot.scannedAt != .distantPast, currentUsage.isEmpty else { return nil }
        switch selection {
        case .all: return "本机没有找到 token 记录"
        case .agent(let agent): return "本机没有 \(agent.displayName) 的 token 记录"
        }
    }

    /// Where the selection's token history comes from, when it needs saying.
    var heatmapSourceNote: String? {
        selectedAgents.contains(.antigravity) ? "Antigravity 来自本地对话数据库，仅含本机" : nil
    }

    // MARK: Projects

    /// Usage of some agents with the rate for Codex's account-only tokens.
    func pricedUsages(_ agents: [AgentID]) -> [PricedUsage] {
        let rate = CostCalculator.blendedRate(localSnapshot.usage(for: .codex), book: priceBook)
        return agents.map { ($0, snapshot.usage(for: $0), $0 == .codex ? rate : nil) }
    }

    var last30Days: ClosedRange<DayKey> {
        let calendar = Calendar.current
        let today = DayKey(Date(), calendar: calendar)
        return DayKey(calendar.date(byAdding: .day, value: -29, to: Date()) ?? Date(), calendar: calendar)...today
    }

    func projectReport(range: ClosedRange<DayKey>, agents: [AgentID]? = nil) -> ProjectReport {
        ProjectReport.build(pricedUsages(agents ?? selectedAgents), range: range, book: priceBook)
    }

    /// The heatmap selection's days, or the last 30 days.
    var projectRange: (range: ClosedRange<DayKey>, label: String) {
        let heat = heatmap
        if let selection = heatmapSelection, let range = selection.dayRange(in: heat, mode: heatmapMode) {
            let from = HeatmapRangeSummary.dayText(range.lowerBound), to = HeatmapRangeSummary.dayText(range.upperBound)
            return (range, range.lowerBound == range.upperBound ? from : "\(from) – \(to)")
        }
        let calendar = Calendar.current
        let today = DayKey(Date(), calendar: calendar)
        let start = DayKey(calendar.date(byAdding: .day, value: -29, to: Date()) ?? Date(), calendar: calendar)
        return (start...today, "近 30 天")
    }

    /// Usage per project for the selected agents and `projectRange`.
    var projectReport: ProjectReport {
        let usages = selectedAgents.map { agent in
            (agent: agent, usage: snapshot.usage(for: agent),
             accountOnlyRate: agent == .codex ? CostCalculator.blendedRate(localSnapshot.usage(for: .codex), book: priceBook) : nil)
        }
        return ProjectReport.build(usages, range: projectRange.range, book: priceBook)
    }

    /// The heatmap summary for the current selection, or nil for the default.
    func heatmapSelectionText(_ heat: HeatmapModel) -> String? {
        guard let selection = heatmapSelection,
              let range = selection.dayRange(in: heat, mode: heatmapMode) else { return nil }
        return HeatmapRangeSummary.text(
            mode: heatmapMode, range: range, single: selection.isSingle,
            values: currentUsage.dailyTotals(includeCacheRead: includeCacheReads),
            cost: cost(days: range))
    }

    var heatmap: HeatmapModel {
        HeatmapBuilder.build(
            values: currentUsage.dailyTotals(includeCacheRead: includeCacheReads),
            mode: heatmapMode,
            weeks: 24
        )
    }

    func remainingPercent(for agent: AgentID) -> Double? {
        guard case .loaded(let info)? = quotas[agent] else { return nil }
        return info.windows.map(\.remainingPercent).min()
    }

    // MARK: API-price equivalent

    enum CostPeriod { case today, week, month, allTime }

    func dayRange(_ period: CostPeriod) -> ClosedRange<DayKey>? {
        let calendar = Calendar.current
        let now = Date()
        let today = DayKey(now, calendar: calendar)
        switch period {
        case .today: return today...today
        case .week: return DayKey(calendar.dateInterval(of: .weekOfYear, for: now)?.start ?? now, calendar: calendar)...today
        case .month: return DayKey(calendar.dateInterval(of: .month, for: now)?.start ?? now, calendar: calendar)...today
        case .allTime: return nil
        }
    }

    /// The selection's usage priced at API list prices. Codex days known
    /// only as account totals are estimated from recent local detail.
    func cost(_ period: CostPeriod) -> CostSummary {
        cost(days: dayRange(period))
    }

    func cost(days range: ClosedRange<DayKey>?) -> CostSummary {
        return selectedAgents.filter(\.hasLocalTokenLogs).reduce(CostSummary()) { sum, agent in
            let rate = agent == .codex ? CostCalculator.blendedRate(localSnapshot.usage(for: .codex), book: priceBook) : nil
            return sum + CostCalculator.cost(snapshot.usage(for: agent), days: range, book: priceBook, accountOnlyRate: rate)
        }
    }

    func detectedPlan(for agent: AgentID) -> String? {
        guard case .loaded(let info)? = quotas[agent] else { return nil }
        if agent == .codex, info.plan == "Pro", codexProTier != .auto { return codexProTier.title }
        return info.plan
    }

    /// Whether the Codex plan is a Pro plan whose tier the API cannot tell.
    var codexTierIsAmbiguous: Bool {
        if case .loaded(let info)? = quotas[.codex] { return info.plan == "Pro" }
        return false
    }

    /// The monthly fee used for the comparison: the user's figure, or the
    /// list price of the detected plan.
    func monthlyFee(for agent: AgentID) -> Double? {
        feeOverrides[agent] ?? SubscriptionFees.defaultFee(agent: agent, plan: detectedPlan(for: agent))
    }

    var selectedMonthlyFees: [(agent: AgentID, fee: Double)] {
        selectedAgents.filter(\.hasLocalTokenLogs).compactMap { agent in monthlyFee(for: agent).map { (agent, $0) } }
    }

    /// The first window (5-hour where there is one) of an agent's quota.
    func primaryUsedPercent(for agent: AgentID) -> Double? {
        guard case .loaded(let info)? = quotas[agent] else { return nil }
        return info.windows.first?.usedPercent
    }

    var menuBarSymbol: String {
        switch selection {
        case .all: return "chart.bar.xaxis"
        case .agent(let agent): return agent.symbol
        }
    }

    var menuBarText: String {
        switch menuBarDisplay {
        case .iconOnly:
            return ""
        case .todayTokens:
            return TokenFormat.short(displayTotal(todayTokens))
        case .remaining:
            let remaining = selectedAgents.compactMap { remainingPercent(for: $0) }.min()
            return remaining.map { "\(Int($0.rounded()))%" } ?? "–"
        }
    }

    var statusText: String {
        if isScanning { return usageFromCache ? "正在更新日志…" : "正在读取日志…" }
        guard snapshot.scannedAt != .distantPast else { return "" }
        return "更新于 " + snapshot.scannedAt.formatted(date: .omitted, time: .shortened)
    }

    // MARK: Actions

    func popoverOpened() {
        heatmapSelection = nil
        Task { await refreshUsage() }
        if let last = lastQuotaRefresh, Date().timeIntervalSince(last) < 60 { return }
        refreshQuotas()
    }

    func refreshNow() {
        Task {
            await refreshUsage()
            refreshQuotas()
        }
    }

    func setAgent(_ agent: AgentID, enabled: Bool) {
        if enabled {
            if !enabledAgents.contains(agent) { enabledAgents.append(agent) }
        } else {
            enabledAgents.removeAll { $0 == agent }
        }
    }

    private func fixSelection() {
        if case .agent(let agent) = selection, !visibleAgents.contains(agent) {
            selection = visibleAgents.first.map { Selection.agent($0) } ?? Selection.all
        }
        if case .all = selection, visibleAgents.count < 2, let only = visibleAgents.first {
            selection = .agent(only)
        }
    }

    private func startTimers() {
        usageTimer?.invalidate()
        quotaTimer?.invalidate()
        usageTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.refreshUsage() }
        }
        detectTimer?.invalidate()
        detectTimer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.redetectAgents() }
        }
        quotaTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(quotaIntervalMinutes * 60), repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshQuotas() }
        }
    }

    func refreshUsage() async {
        guard !isScanning else { return }
        isScanning = true
        let agents = Set(visibleAgents)
        let result = await scanner.scan(agents: agents)
        localSnapshot = result
        snapshot = result.applying(codexHistory)
        usageFromCache = false
        isScanning = false
        if snapshotSavedAt.map({ Date().timeIntervalSince($0) > 600 }) ?? true {
            snapshotSavedAt = Date()
            Task.detached(priority: .utility) { UsageSnapshotStore.standard.save(result) }
        }
        // Codex: if the live endpoint failed, show the newer log snapshot.
        if case .failed? = quotas[.codex], let limits = result.codexLogRateLimits {
            quotas[.codex] = .loaded(limits.quotaInfo())
        }
    }

    func refreshQuotas() {
        lastQuotaRefresh = Date()
        for agent in visibleAgents {
            Task { await refreshQuota(agent) }
        }
    }

    private func refreshQuota(_ agent: AgentID) async {
        guard !quotaInFlight.contains(agent) else { return }
        if let until = backoffUntil[agent], until > Date() { return }
        quotaInFlight.insert(agent)
        defer { quotaInFlight.remove(agent) }

        if quotas[agent] == nil { quotas[agent] = .loading }
        if case .idle? = quotas[agent] { quotas[agent] = .loading }

        do {
            let info: QuotaInfo
            switch agent {
            case .claude:
                let credentials = try await loadClaudeCredentials()
                info = try await ClaudeQuotaClient.fetch(credentials: credentials)
            case .codex:
                guard let credentials = CodexCredentials.load() else {
                    throw QuotaError.notLoggedIn("没有找到 Codex 的 ChatGPT 登录信息（~/.codex/auth.json）")
                }
                info = try await CodexQuotaClient.fetch(credentials: credentials)
                Task { await refreshCodexHistory(credentials) }
            case .antigravity:
                info = try await AntigravityQuotaClient.fetch()
            }
            quotas[agent] = .loaded(info)
            quotaFailures[agent] = nil
            lastQuotaSuccess[agent] = Date()
            lastBackoff[agent] = nil
            backoffUntil[agent] = nil
        } catch {
            if let quotaError = error as? QuotaError, case .http(429) = quotaError {
                let wait = QuotaInterval.backoff(intervalMinutes: quotaIntervalMinutes, previous: lastBackoff[agent])
                lastBackoff[agent] = wait
                backoffUntil[agent] = Date().addingTimeInterval(wait)
            }
            var error = error
            if agent == .claude, let quotaError = error as? QuotaError, case .expired = quotaError {
                // Rejected by the API: drop it and look again on the next
                // refresh (a newer desktop session may carry a fresh login).
                if let rejected = claudeCredentials, rejected.source == .desktop {
                    rejectedDesktopTokens.insert(rejected.accessToken.hashValue)
                    error = QuotaError.expired(ClaudeLoginSource.desktopRejected)
                }
                claudeCredentials = nil
                claudeCredentialsRejected = true
            }
            // The card says the read failed, why, and when it is tried again.
            let retry = backoffUntil[agent] ?? Date().addingTimeInterval(TimeInterval(quotaIntervalMinutes * 60))
            let reason = QuotaFailure.reason(for: error, retryAt: retry)
            quotaFailures[agent] = QuotaFailure(reason: reason, at: Date(), lastSuccess: lastQuotaSuccess[agent], nextRetry: retry)
            if agent == .codex, let limits = snapshot.codexLogRateLimits {
                quotas[agent] = .loaded(limits.quotaInfo())
                return
            }
            // Keep the last good numbers (shown dimmed) when a refresh fails.
            if case .loaded? = quotas[agent] { return }
            quotas[agent] = .failed(reason)
        }
    }

    /// Codex's account-level daily totals, at most every 30 minutes, on the
    /// quota timer. Kept on disk so the heatmap has them offline.
    private func refreshCodexHistory(_ credentials: CodexCredentials) async {
        guard !codexHistoryInFlight, codexHistory?.isStale() ?? true else { return }
        codexHistoryInFlight = true
        defer { codexHistoryInFlight = false }
        guard let history = try? await CodexUsageHistory.fetch(credentials: credentials) else { return }
        codexHistory = history
        CodexHistoryStore.standard.save(history)
        snapshot = localSnapshot.applying(history)
    }

    /// Claude Code's login, from memory when possible. The store is read
    /// again only when CredentialRefreshPolicy says so, and through the
    /// `security` tool, which needs no password dialog. The keychain API
    /// (which can ask) is tried at most once per launch, as a fallback.
    private func loadClaudeCredentials() async throws -> ClaudeCredentials {
        if CredentialRefreshPolicy.needsRead(cached: claudeCredentials, rejected: claudeCredentialsRejected, lastRead: claudeCredentialsReadAt) {
            let rejected = rejectedDesktopTokens
            let desktop = await Task.detached { ClaudeDesktopLogin.find(skipping: { rejected.contains($0.hashValue) }) }.value
            var terminal: ClaudeCredentials?
            if desktop == nil {
                let allowAPI = !keychainAPIUsed
                terminal = await Task.detached { ClaudeCredentialStore.load(allowKeychainAPI: allowAPI) }.value
                if terminal == nil { keychainAPIUsed = true }
            }
            claudeCredentialsReadAt = Date()
            claudeCredentialsRejected = false
            switch ClaudeLoginSource.choose(desktop: desktop, terminal: terminal) {
            case .success(let credentials):
                claudeCredentials = credentials
            case .failure(let problem):
                // Keep an expired terminal login only for the renewal below.
                claudeCredentials = terminal
                if !(claudeAutoRenew && terminal != nil) {
                    claudeCredentials = nil
                    throw problem
                }
            }
        }
        if ClaudeRenewal.shouldRun(enabled: claudeAutoRenew, credentials: claudeCredentials, lastRun: lastClaudeRenewal) {
            lastClaudeRenewal = Date()
            await Task.detached { ClaudeRenewal.run() }.value
            claudeCredentials = await Task.detached { ClaudeCredentialStore.load() }.value
            claudeCredentialsReadAt = Date()
        }
        if claudeCredentials?.isExpired ?? true { claudeCredentials = nil; throw QuotaError.notLoggedIn(ClaudeLoginSource.desktopNotRunning) }
        claudeLoginSource = claudeCredentials?.source
        return claudeCredentials!
    }

    private func applyLaunchAtLogin(oldValue: Bool) {
        guard !revertingLoginItem, launchAtLogin != oldValue else { return }
        do {
            if launchAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = "开机启动设置失败：\(error.localizedDescription)（需要先用 build-app.sh 打包成 .app）"
            revertingLoginItem = true
            launchAtLogin = oldValue
            revertingLoginItem = false
        }
    }
}

extension AgentID {
    var symbol: String {
        switch self {
        case .claude: return "asterisk"
        case .codex: return "terminal"
        case .antigravity: return "triangle"
        }
    }

    var tint: Color {
        switch self {
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: return Color(red: 0.30, green: 0.72, blue: 0.62)
        case .antigravity: return Color(red: 0.26, green: 0.56, blue: 0.96)
        }
    }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    /// Applies to every window of the app (popover and hover panel).
    @MainActor func apply() {
        switch self {
        case .system: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }
}
