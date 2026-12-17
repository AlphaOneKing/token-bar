import AppKit
import SwiftUI
import TokenBarCore

/// `TokenBar --debug-hover`: opens the popover content in a window, shows
/// every kind of hover panel beside it, prints where each panel landed,
/// saves a picture of each panel's content to the Desktop, then quits.
@MainActor
enum HoverSelfCheck {
    static func run() async {
        let model = AppModel()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 372, height: 760),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PopoverView().environment(model))
        if let screen = NSScreen.main?.visibleFrame {
            window.setFrameTopLeftPoint(NSPoint(x: screen.maxX - 400, y: screen.maxY - 10))
        }
        window.orderFrontRegardless()
        print("selfcheck: waiting for data")
        for _ in 0..<60 {
            try? await Task.sleep(for: .seconds(1))
            if model.snapshot.scannedAt != .distantPast, case .loaded? = model.quotas[.claude] { break }
        }
        try? await Task.sleep(for: .seconds(2))
        model.hover.hostWindow = window

        let today = DayKey(Date(), calendar: .current)
        let weekAgo = DayKey(Calendar.current.date(byAdding: .day, value: -6, to: Date())!, calendar: .current)
        let targets: [(String, HoverTarget, CGFloat)] = [
            ("day", .day(today), 470),
            ("range", .range(weekAgo...today), 470),
            ("quota", .quota(.claude), 60),
            ("tile", .period(.week), 300),
            ("agent", .agent(.codex), 10),
            ("projects", .projects, 700),
        ]
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        for (name, target, y) in targets {
            model.hover.show(target, anchor: CGRect(x: 14, y: y, width: 344, height: 40))
            try? await Task.sleep(for: .milliseconds(700))
            model.hover.relayout()
            try? await Task.sleep(for: .milliseconds(300))
            guard let panel = model.hover.debugPanel else { print("selfcheck: \(name) no panel"); continue }
            print("selfcheck: screen=\(NSStringFromRect(window.screen?.visibleFrame ?? .zero))")
            print("selfcheck: \(name) visible=\(panel.isVisible) key=\(panel.isKeyWindow) frame=\(NSStringFromRect(panel.frame)) host=\(NSStringFromRect(window.frame)) child=\(panel.parent === window)")
            for dark in [false] {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                try? await Task.sleep(for: .milliseconds(600))
                guard let view = panel.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                // The glass itself is drawn by the window server and is not
                // in this picture; only the panel's content is.
                view.cacheDisplay(in: view.bounds, to: rep)
                let url = home.appendingPathComponent("token-bar-hover-\(name).png")
                try? rep.representation(using: .png, properties: [:])?.write(to: url)
            }
            NSApp.appearance = nil
        }
        // Behaviour: hover out closes after the delay, Esc-like close works.
        model.hover.leave(.projects)
        try? await Task.sleep(for: .milliseconds(500))
        print("selfcheck: after leave visible=\(model.hover.isShowing)")
        model.hover.enter(.agent(.claude), anchor: CGRect(x: 14, y: 10, width: 60, height: 40))
        try? await Task.sleep(for: .milliseconds(150))
        print("selfcheck: 150 ms after enter visible=\(model.hover.isShowing)")
        try? await Task.sleep(for: .milliseconds(300))
        print("selfcheck: 450 ms after enter visible=\(model.hover.isShowing)")
        model.hover.close()
        print("selfcheck: done")
        NSApp.terminate(nil)
    }
}

/// `TokenBar --debug-appearance`: renders the popover and one hover panel in
/// light and dark to the Desktop (content only; the glass itself is drawn
/// by the window server and is replaced by the window colour here).
@MainActor
enum AppearanceSelfCheck {
    static func run() async {
        let model = AppModel()
        print("appearance: waiting for data")
        for _ in 0..<60 {
            try? await Task.sleep(for: .seconds(1))
            if model.snapshot.scannedAt != .distantPast, case .loaded? = model.quotas[.claude] { break }
        }
        try? await Task.sleep(for: .seconds(2))
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        for dark in [false, true] {
            let scheme: ColorScheme = dark ? .dark : .light
            let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            let views: [(String, AnyView, CGFloat)] = [
                ("popover", AnyView(PopoverView()), 372),
                ("hover", AnyView(HoverDetailContent(target: .period(.week)).padding(14)), 330),
            ]
            for (name, view, width) in views {
                let root = view
                    .frame(width: width)
                    .background(Color(nsColor: .windowBackgroundColor))
                    .environment(model)
                    .environment(\.colorScheme, scheme)
                let hosting = NSHostingView(rootView: root)
                hosting.appearance = appearance
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = appearance
                window.contentView = hosting
                hosting.layoutSubtreeIfNeeded()
                window.setContentSize(hosting.fittingSize)
                window.orderFrontRegardless()
                try? await Task.sleep(for: .milliseconds(800))
                if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                    hosting.cacheDisplay(in: hosting.bounds, to: rep)
                    let url = desktop.appendingPathComponent("token-bar-appearance-\(name)-\(dark ? "dark" : "light").png")
                    try? rep.representation(using: .png, properties: [:])?.write(to: url)
                    print("appearance: wrote \(url.lastPathComponent) \(Int(hosting.bounds.width))x\(Int(hosting.bounds.height))")
                }
                window.orderOut(nil)
            }
        }
        NSApp.terminate(nil)
    }
}

/// `TokenBar --debug-glass`: renders the panel at 0/50/100% transparency in
/// light and dark over a colourful backdrop. The glass blur itself is drawn
/// by the window server and is not in these pictures; the backing fill and
/// the content are.
@MainActor
enum GlassSelfCheck {
    static func run() async {
        let model = AppModel()
        for _ in 0..<60 {
            try? await Task.sleep(for: .seconds(1))
            if model.snapshot.scannedAt != .distantPast, case .loaded? = model.quotas[.claude] { break }
        }
        try? await Task.sleep(for: .seconds(2))
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        let saved = model.glassTransparency
        for dark in [false, true] {
            for t in [0.0, 0.5, 1.0] {
                model.glassTransparency = t
                let backdrop = ZStack {
                    LinearGradient(colors: [.orange, .pink, .purple, .blue], startPoint: .topLeading, endPoint: .bottomTrailing)
                    ForEach(0..<6) { i in
                        Text("背景 BACKDROP").font(.system(size: 40, weight: .black)).foregroundStyle(.white.opacity(0.6))
                            .offset(y: CGFloat(i * 130 - 330)).rotationEffect(.degrees(-12))
                    }
                }
                let root = PanelRoot()
                    .padding(20)
                    .background(backdrop)
                    .environment(model)
                    .environment(\.colorScheme, dark ? .dark : .light)
                let hosting = NSHostingView(rootView: root)
                hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 412, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = hosting
                hosting.layoutSubtreeIfNeeded()
                window.setContentSize(hosting.fittingSize)
                window.orderFrontRegardless()
                try? await Task.sleep(for: .milliseconds(800))
                if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                    hosting.cacheDisplay(in: hosting.bounds, to: rep)
                    let url = desktop.appendingPathComponent("token-bar-glass-\(Int(t * 100))-\(dark ? "dark" : "light").png")
                    try? rep.representation(using: .png, properties: [:])?.write(to: url)
                    print("glass: wrote \(url.lastPathComponent)")
                }
                window.orderOut(nil)
            }
        }
        model.glassTransparency = saved // leave the user's setting as it was
        NSApp.terminate(nil)
    }
}

/// `TOKENBAR_SCREEN_HEIGHT=700 TokenBar --debug-scroll`: opens the real
/// panel on a simulated short screen, scrolls it, and saves pictures.
@MainActor
enum ScrollSelfCheck {
    static func run() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let status = AppDelegate.shared?.status else { return }
        let model = status.model
        for _ in 0..<60 {
            try? await Task.sleep(for: .seconds(1))
            if model.snapshot.scannedAt != .distantPast, case .loaded? = model.quotas[.claude] { break }
        }
        try? await Task.sleep(for: .seconds(2))
        status.show()
        try? await Task.sleep(for: .seconds(1.5))
        guard let panel = model.hover.hostWindow, let view = panel.contentView else { print("scroll: no panel"); NSApp.terminate(nil); return }
        print("scroll: limit=\(Int(model.panelMaxHeight)) panel=\(NSStringFromRect(panel.frame)) content=\(Int(model.popoverHeight))")
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        func snap(_ name: String) {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: desktop.appendingPathComponent(name))
        }
        // Scroll to the middle and take a picture with the indicator.
        if let scroll = find(NSScrollView.self, in: view) {
            let clip = scroll.contentView
            let max = Swift.max(0, (scroll.documentView?.frame.height ?? 0) - clip.bounds.height)
            clip.scroll(to: NSPoint(x: 0, y: max / 2))
            scroll.reflectScrolledClipView(clip)
            try? await Task.sleep(for: .milliseconds(600))
            print("scroll: document=\(Int(scroll.documentView?.frame.height ?? 0)) visible=\(Int(clip.bounds.height)) scrolledTo=\(Int(clip.bounds.origin.y)) systemScroller=\(scroll.hasVerticalScroller && !(scroll.verticalScroller?.isHidden ?? true)) scrollViewWidth=\(Int(scroll.frame.width)) panelWidth=\(Int(panel.frame.width))")
            snap("token-bar-scroll-preview.png")
            // The same with legacy ("always show") scroll bars.
            scroll.scrollerStyle = .legacy
            try? await Task.sleep(for: .milliseconds(400))
            print("scroll: legacy style systemScroller=\(scroll.hasVerticalScroller && !(scroll.verticalScroller?.isHidden ?? true))")
        } else {
            print("scroll: no scroll view found")
        }
        status.close()
        NSApp.terminate(nil)
    }

    static func find<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
        if let hit = view as? T { return hit }
        for sub in view.subviews { if let hit = find(type, in: sub) { return hit } }
        return nil
    }
}

/// `TOKENBAR_PRETEND_VERSION=0.0.9 TOKENBAR_FAKE_ACCOUNT=user@example.com
/// TokenBar --debug-ui`: opens the real panel, checks that no scroll view
/// shows a system scroller, and saves pictures of the main view and of the
/// settings (update rows, price table).
@MainActor
enum UISelfCheck {
    static func run() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        guard let status = AppDelegate.shared?.status else { return }
        let model = status.model
        for _ in 0..<60 {
            try? await Task.sleep(for: .seconds(1))
            if model.snapshot.scannedAt != .distantPast, case .loaded? = model.quotas[.claude] { break }
        }
        try? await Task.sleep(for: .seconds(3))
        status.show()
        try? await Task.sleep(for: .seconds(1.5))
        guard let panel = model.hover.hostWindow, let view = panel.contentView else { NSApp.terminate(nil); return }
        let desktop = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")
        func snap(_ name: String) -> NSImage? {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: rep)
            let image = NSImage(size: view.bounds.size)
            image.addRepresentation(rep)
            return image
        }
        func scrollers(_ label: String) {
            var all: [NSScrollView] = []
            func walk(_ v: NSView) { if let s = v as? NSScrollView { all.append(s) }; v.subviews.forEach(walk) }
            walk(view)
            for style in [NSScroller.Style.overlay, .legacy] {
                all.forEach { $0.scrollerStyle = style }
                let shown = all.filter { $0.hasVerticalScroller && !($0.verticalScroller?.isHidden ?? true) }.count
                print("ui: \(label) scrollViews=\(all.count) systemScrollersShown(\(style == .legacy ? "always" : "overlay"))=\(shown)")
            }
        }
        print("ui: update available=\(model.updates.available?.version ?? "none") current=\(model.updates.currentVersion)")
        print("ui: accounts found=\(AgentID.allCases.map { "\($0.rawValue):\(model.accountText(for: $0) != nil ? "found" : "not found")" }.joined(separator: " "))")
        scrollers("main")
        let main = snap("main")
        model.showingSettings = true
        try? await Task.sleep(for: .seconds(1))
        scrollers("settings")
        let settingsTop = snap("settings")
        // Scroll the settings down to the price table.
        var outer: NSScrollView?
        func walk(_ v: NSView) { if outer == nil, let s = v as? NSScrollView { outer = s }; v.subviews.forEach(walk) }
        walk(view)
        if let outer, let doc = outer.documentView {
            outer.contentView.scroll(to: NSPoint(x: 0, y: max(0, doc.frame.height - outer.contentView.bounds.height)))
            outer.reflectScrolledClipView(outer.contentView)
        }
        try? await Task.sleep(for: .milliseconds(800))
        let settingsBottom = snap("settings-bottom")
        // One picture: main, settings top, settings bottom side by side.
        let parts = [main, settingsTop, settingsBottom].compactMap { $0 }
        let w = parts.reduce(0) { $0 + $1.size.width + 20 }
        let h = parts.map(\.size.height).max() ?? 0
        let sheet = NSImage(size: NSSize(width: w, height: h))
        sheet.lockFocus()
        NSColor(white: 0.9, alpha: 1).setFill(); NSRect(x: 0, y: 0, width: w, height: h).fill()
        var x: CGFloat = 0
        for p in parts { p.draw(in: NSRect(x: x, y: h - p.size.height, width: p.size.width, height: p.size.height)); x += p.size.width + 20 }
        sheet.unlockFocus()
        if let tiff = sheet.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
            try? rep.representation(using: .png, properties: [:])?.write(to: desktop.appendingPathComponent("token-bar-update-preview.png"))
            print("ui: wrote token-bar-update-preview.png")
        }
        model.showingSettings = false
        status.close()
        NSApp.terminate(nil)
    }
}

/// `TokenBar --debug-claude`: loads the Claude quota, opens the popover and
/// refreshes several times, and reports how often the login was read and
/// whether the password-asking keychain API was ever used.
@MainActor
enum ClaudeLoginSelfCheck {
    static func run() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let model = AppModel()
        for _ in 0..<40 {
            try? await Task.sleep(for: .seconds(1))
            if case .loaded? = model.quotas[.claude] { break }
            if case .failed? = model.quotas[.claude] { break }
        }
        func state() -> String {
            switch model.quotas[.claude] ?? .idle {
            case .loaded: return "loaded"
            case .failed(let m): return "failed(\(m))"
            default: return "pending"
            }
        }
        print("claude: first load \(state()) reads=\(ClaudeCredentialStore.reads)")
        for i in 1...4 {
            model.popoverOpened()
            model.refreshNow()
            try? await Task.sleep(for: .seconds(4))
            print("claude: refresh \(i) \(state()) reads=\(ClaudeCredentialStore.reads)")
        }
        NSApp.terminate(nil)
    }
}

/// `TokenBar --debug-credits <dir>`: waits for the Codex quota, reports
/// whether it carries credits, and renders the Codex card and its hover
/// panel into <dir> (use TOKENBAR_FAKE_ACCOUNT to keep the email out).
@MainActor
enum CreditsSelfCheck {
    static func run() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let args = CommandLine.arguments
        let dir = args.firstIndex(of: "--debug-credits").flatMap { args.indices.contains($0 + 1) ? URL(fileURLWithPath: args[$0 + 1]) : nil }
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let model = AppModel()
        for _ in 0..<40 {
            try? await Task.sleep(for: .seconds(1))
            if case .loaded? = model.quotas[.codex] { break }
        }
        if case .loaded(let info)? = model.quotas[.codex] {
            print("credits: codex shown=\(info.credits != nil) row=\(info.credits?.summary ?? "-") local=\(info.credits?.localMessages.map { "\($0)" } ?? "-") cloud=\(info.credits?.cloudMessages.map { "\($0)" } ?? "-")")
        } else {
            print("credits: codex quota not loaded")
        }
        print("credits: codex plan=\(model.detectedPlan(for: .codex) ?? "-") tier=\(model.codexProTier.rawValue) fee=\(model.monthlyFee(for: .codex).map { "\($0)" } ?? "-") override=\(model.feeOverrides[.codex] != nil)")
        for _ in 0..<15 {
            if model.quotaFailures[.claude] != nil { break }
            if case .loaded? = model.quotas[.claude] { break }
            try? await Task.sleep(for: .seconds(1))
        }
        if case .loaded(let info)? = model.quotas[.claude] {
            print("credits: claude loaded windows=\(info.windows.map(\.label)) plan=\(info.plan ?? "-") source=\(model.claudeLoginSource?.rawValue ?? "-")")
        }
        if let f = model.quotaFailures[.claude] { print("credits: claude failure: \(f.reason)") }
        if case .loaded(let info)? = model.quotas[.claude] {
            print("credits: claude extra usage shown=\(info.extraUsage != nil)")
        }
        let views: [(String, AnyView, CGFloat)] = [
            ("card", AnyView(AgentQuotaRows(agent: .codex, compact: false).padding(14)), 372),
            ("compact", AnyView(AgentQuotaRows(agent: .codex, compact: true).padding(14)), 372),
            ("hover", AnyView(HoverDetailContent(target: .quota(.codex)).padding(14)), 330),
            ("claude", AnyView(AgentQuotaRows(agent: .claude, compact: true).padding(14)), 372),
            ("claude-hover", AnyView(HoverDetailContent(target: .quota(.claude)).padding(14)), 330),
        ]
        for (name, view, width) in views {
            let hosting = NSHostingView(rootView: view.frame(width: width).background(Color(nsColor: .windowBackgroundColor)).environment(model))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            window.setContentSize(hosting.fittingSize)
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(600))
            if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("credits-\(name).png"))
            }
            window.orderOut(nil)
        }
        print("credits: done")
        NSApp.terminate(nil)
    }
}

/// `TokenBar --debug-focus`: a number field in a PopoverPanel; checks that a
/// click outside it, Return, Esc and losing key status each end editing and
/// commit the typed value.
@MainActor
enum FocusSelfCheck {
    final class Box: ObservableObject { @Published var value: Double = 20 }
    struct Fields: View {
        @ObservedObject var box: Box
        var body: some View {
            VStack(alignment: .leading, spacing: 20) {
                Text("月费标签")
                TextField("月费", value: $box.value, format: .number).frame(width: 80)
                Toggle("开关", isOn: .constant(true))
            }
            .padding(30)
            .frame(width: 300, height: 220)
        }
    }

    static func run() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let box = Box()
        let panel = PopoverPanel(contentRect: NSRect(x: 200, y: 200, width: 300, height: 220), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = NSHostingView(rootView: Fields(box: box))
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        try? await Task.sleep(for: .milliseconds(500))
        func field(_ view: NSView) -> NSTextField? {
            if let f = view as? NSTextField, f.isEditable { return f }
            for sub in view.subviews { if let f = field(sub) { return f } }
            return nil
        }
        guard let textField = field(panel.contentView!) else { print("focus: no field"); NSApp.terminate(nil); return }
        func type(_ text: String) async {
            panel.makeFirstResponder(textField)
            try? await Task.sleep(for: .milliseconds(150))
            (panel.firstResponder as? NSTextView)?.string = text
            (panel.firstResponder as? NSTextView)?.didChangeText()
        }
        func click(at point: NSPoint) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let e = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                    panel.sendEvent(e)
                }
            }
        }
        func key(_ code: UInt16, _ chars: String) {
            if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                        windowNumber: panel.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                panel.sendEvent(e)
            }
        }
        await type("75"); click(at: NSPoint(x: 250, y: 30)); try? await Task.sleep(for: .milliseconds(200))
        print("focus: click outside editing=\(panel.editingField != nil) value=\(box.value)")
        await type("130"); click(at: NSPoint(x: 40, y: 190)); try? await Task.sleep(for: .milliseconds(200))
        print("focus: click on label editing=\(panel.editingField != nil) value=\(box.value)")
        await type("140"); key(36, "\r"); try? await Task.sleep(for: .milliseconds(200))
        print("focus: return editing=\(panel.editingField != nil) value=\(box.value)")
        await type("150"); panel.resignKey(); try? await Task.sleep(for: .milliseconds(200))
        print("focus: resign key editing=\(panel.editingField != nil) value=\(box.value)")
        await type("160"); let r = panel.endTextEditing(); try? await Task.sleep(for: .milliseconds(200))
        print("focus: esc path ended=\(r) editing=\(panel.editingField != nil) value=\(box.value)")
        await type("170"); let inside = textField.convert(NSPoint(x: textField.bounds.midX, y: textField.bounds.midY), to: nil); click(at: inside); try? await Task.sleep(for: .milliseconds(200))
        print("focus: click inside field keeps editing=\(panel.editingField != nil)")
        NSApp.terminate(nil)
    }
}

/// `TokenBar --debug-loading <dir>`: renders the popover right after launch
/// and again once the first scan is done, and reports the load state.
@MainActor
enum LoadingSelfCheck {
    static func run() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let args = CommandLine.arguments
        let dir = args.firstIndex(of: "--debug-loading").flatMap { args.indices.contains($0 + 1) ? URL(fileURLWithPath: args[$0 + 1]) : nil }
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let started = Date()
        let model = AppModel()
        func snap(_ name: String) async {
            let hosting = NSHostingView(rootView: PopoverView().frame(width: 372).background(Color(nsColor: .windowBackgroundColor)).environment(model))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 372, height: 900), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            window.setContentSize(hosting.fittingSize)
            window.orderFrontRegardless()
            try? await Task.sleep(for: .milliseconds(300))
            if let rep = hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds) {
                hosting.cacheDisplay(in: hosting.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("loading-\(name).png"))
            }
            window.orderOut(nil)
        }
        print("loading: at launch state=\(model.usageLoadState) scanning=\(model.isScanning)")
        await snap("start")
        while model.usageLoadState != .ready, Date().timeIntervalSince(started) < 120 { try? await Task.sleep(for: .milliseconds(200)) }
        print("loading: ready after \(String(format: "%.1f", Date().timeIntervalSince(started))) s, claude has tokens=\(model.snapshot.usage(for: .claude).allTime.total > 0)")
        await snap("done")
        try? await Task.sleep(for: .seconds(3))
        print("loading: snapshot saved=\(UsageSnapshotStore.standard.load() != nil)")
        NSApp.terminate(nil)
    }
}
