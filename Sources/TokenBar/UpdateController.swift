import AppKit
import SwiftUI
import TokenBarCore
import UserNotifications

/// Checks GitHub for a newer release: at launch and every 24 hours while
/// 自动检查更新 is on, or on demand. Never downloads or installs anything.
@MainActor
@Observable
final class UpdateController {
    static let pretendVersion = ProcessInfo.processInfo.environment["TOKENBAR_PRETEND_VERSION"]

    var autoCheck: Bool = (UserDefaults.standard.object(forKey: "autoCheckUpdates") as? Bool) ?? true {
        didSet {
            UserDefaults.standard.set(autoCheck, forKey: "autoCheckUpdates")
            schedule()
            if autoCheck { checkIfDue() }
        }
    }
    private(set) var lastChecked: Date? = UserDefaults.standard.object(forKey: "updateLastChecked") as? Date
    private(set) var available: ReleaseInfo?
    private(set) var isChecking = false
    private(set) var lastCheckFailed = false

    @ObservationIgnored private var timer: Timer?

    var currentVersion: String {
        Self.pretendVersion ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.0.0"
    }

    init() {
        // The last answer is kept so the badge survives a relaunch offline.
        if let version = UserDefaults.standard.string(forKey: "updateLatestVersion"),
           let link = UserDefaults.standard.string(forKey: "updateLatestURL").flatMap(URL.init(string:)) {
            let release = ReleaseInfo(version: version, url: link)
            if release.isNewer(than: currentVersion) { available = release }
        }
        schedule()
        checkIfDue()
    }

    private func schedule() {
        timer?.invalidate()
        guard autoCheck else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.checkIfDue() }
        }
    }

    /// Checks when the last check is more than a day old (or never ran).
    func checkIfDue() {
        guard autoCheck else { return }
        if let last = lastChecked, Date().timeIntervalSince(last) < 24 * 3600, Self.pretendVersion == nil { return }
        check()
    }

    func check() {
        guard !isChecking else { return }
        isChecking = true
        let etag = Self.pretendVersion == nil ? UserDefaults.standard.string(forKey: "updateETag") : nil
        let current = currentVersion
        Task {
            let outcome = await UpdateChecker.fetch(currentVersion: current, etag: etag)
            isChecking = false
            switch outcome {
            case .failed:
                lastCheckFailed = true
                return
            case .notModified:
                lastCheckFailed = false
            case .release(let release, let newTag):
                lastCheckFailed = false
                let defaults = UserDefaults.standard
                defaults.set(newTag, forKey: "updateETag")
                defaults.set(release.version, forKey: "updateLatestVersion")
                defaults.set(release.url.absoluteString, forKey: "updateLatestURL")
                available = release.isNewer(than: current) ? release : nil
            }
            lastChecked = Date()
            UserDefaults.standard.set(lastChecked, forKey: "updateLastChecked")
            if let available { notifyOnce(available) }
        }
    }

    func openReleasePage() {
        if let url = available?.url { NSWorkspace.shared.open(url) }
    }

    /// One notification per new version, only if notifications are allowed.
    private func notifyOnce(_ release: ReleaseInfo) {
        let key = "updateNotifiedVersion"
        guard UserDefaults.standard.string(forKey: key) != release.version, Bundle.main.bundleIdentifier != nil else { return }
        UserDefaults.standard.set(release.version, forKey: key)
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { settings in
            guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else { return }
            let content = UNMutableNotificationContent()
            content.title = "Token bar 有新版本 v\(release.version)"
            content.body = "打开设置里的“查看更新”可以前往下载页面。"
            center.add(UNNotificationRequest(identifier: "update-\(release.version)", content: content, trigger: nil))
        }
    }
}

/// 自动检查更新 in settings.
struct UpdateSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let updates = model.updates
        @Bindable var bindable = updates
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Toggle("自动检查更新", isOn: $bindable.autoCheck)
                Spacer()
                Button(updates.isChecking ? "正在检查…" : "立即检查") { updates.check() }
                    .disabled(updates.isChecking)
                    .controlSize(.small)
            }
            if let release = updates.available {
                Button {
                    updates.openReleasePage()
                } label: {
                    HStack(spacing: 4) {
                        Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                        Text("发现新版本 v\(release.version) · 查看更新")
                        Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                }
                .buttonStyle(.plain)
            } else if updates.lastChecked != nil, !updates.lastCheckFailed {
                Text("已是最新版本 v\(updates.currentVersion)").font(.caption2).foregroundStyle(.secondary)
            }
            Text(statusLine(updates)).font(.caption2).foregroundStyle(.tertiary)
        }
    }

    func statusLine(_ updates: UpdateController) -> String {
        var line = updates.lastChecked.map { "上次检查：" + $0.formatted(date: .abbreviated, time: .shortened) } ?? "还没检查过"
        if updates.lastCheckFailed { line += " · 这次没连上 GitHub，稍后会再试" }
        return line
    }
}

/// The small "新版本" pill in the popover's bottom bar.
struct UpdatePill: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if let release = model.updates.available {
            Button {
                model.updates.openReleasePage()
            } label: {
                Text("新版本 v\(release.version)")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Color.accentColor))
            }
            .buttonStyle(.plain)
            .help("在浏览器里打开新版本的下载页面")
        }
    }
}
