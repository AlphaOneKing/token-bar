import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Menu bar only: no Dock icon, also when run straight from Xcode
        // without the Info.plist that build-app.sh adds.
        NSApp.setActivationPolicy(.accessory)
        if CommandLine.arguments.contains("--debug-hover") {
            Task { @MainActor in await HoverSelfCheck.run() }
        }
        if CommandLine.arguments.contains("--debug-appearance") {
            Task { @MainActor in await AppearanceSelfCheck.run() }
        }
    }
}

@main
struct TokenBarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateWrapper private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            PopoverView()
                .environment(model)
        } label: {
            MenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}
