import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor static var shared: AppDelegate?
    @MainActor var status: StatusItemController?

    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        AppDelegate.shared = self
        // Menu bar only unless "在 Dock 中显示" is on.
        DockPresence.apply(UserDefaults.standard.bool(forKey: DockPresence.key))
        let selfCheck = CommandLine.arguments.contains { $0.hasPrefix("--debug-") && $0 != "--debug-dock" && $0 != "--debug-scroll" && $0 != "--debug-ui" }
        if !selfCheck { status = StatusItemController(model: AppModel()) }
        if CommandLine.arguments.contains("--debug-hover") {
            Task { @MainActor in await HoverSelfCheck.run() }
        }
        if CommandLine.arguments.contains("--debug-appearance") {
            Task { @MainActor in await AppearanceSelfCheck.run() }
        }
        if CommandLine.arguments.contains("--debug-loading") {
            Task { @MainActor in await LoadingSelfCheck.run() }
        }
        if CommandLine.arguments.contains("--debug-focus") {
            Task { @MainActor in await FocusSelfCheck.run() }
        }
        if CommandLine.arguments.contains("--debug-credits") {
            Task { @MainActor in await CreditsSelfCheck.run() }
        }
        if CommandLine.arguments.contains("--debug-claude") {
            Task { @MainActor in await ClaudeLoginSelfCheck.run() }
        }
        if CommandLine.arguments.contains("--debug-glass") {
            Task { @MainActor in await GlassSelfCheck.run() }
        }
        if CommandLine.arguments.contains("--debug-ui") {
            Task { @MainActor in await UISelfCheck.run() }
        }
        if CommandLine.arguments.contains("--debug-scroll") {
            Task { @MainActor in await ScrollSelfCheck.run() }
        }
        if CommandLine.arguments.contains("--debug-dock") {
            Task { @MainActor in await DockPresence.selfCheck() }
        }
    }

    /// Clicking the Dock icon opens the menu bar panel.
    @MainActor func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        DockPresence.openPopover()
        return false
    }
}

/// Whether Token bar also shows in the Dock (and the app switcher).
@MainActor
enum DockPresence {
    static let key = "showInDock"

    static func apply(_ show: Bool) {
        NSApp.setActivationPolicy(show ? .regular : .accessory)
    }

    @discardableResult
    static func openPopover() -> Bool {
        guard let status = AppDelegate.shared?.status else { return false }
        status.show()
        return true
    }

    /// `TokenBar --debug-dock`: turns the Dock icon on, "clicks" it, turns it
    /// off again, and reports each step.
    static func selfCheck() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        try? await Task.sleep(for: .seconds(3))
        apply(true)
        try? await Task.sleep(for: .seconds(1))
        print("dock: on policy=\(NSApp.activationPolicy() == .regular) icon=\(NSApp.applicationIconImage.size)")
        _ = AppDelegate.shared?.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false)
        // A scripted run cannot keep the app frontmost, so the panel closes
        // again when focus returns to the terminal; check it right away.
        print("dock: reopen shows panel=\(AppDelegate.shared?.status?.isShown ?? false)")
        try? await Task.sleep(for: .seconds(1))
        AppDelegate.shared?.status?.close()
        apply(false)
        try? await Task.sleep(for: .seconds(1))
        print("dock: off policy=\(NSApp.activationPolicy() == .accessory) panel closed=\(!(AppDelegate.shared?.status?.isShown ?? true))")
        NSApp.terminate(nil)
    }
}

@main
struct TokenBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // The menu bar item and its panel are made by AppDelegate
        // (StatusItemController); this scene only gives the app its menus.
        Settings { EmptyView() }
    }
}
