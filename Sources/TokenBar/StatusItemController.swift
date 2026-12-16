import AppKit
import SwiftUI
import TokenBarCore

/// The menu bar item and the panel it opens. Replaces SwiftUI's
/// MenuBarExtra so that the panel can be opened from code (the Dock icon)
/// and its window can be made truly transparent for the glass setting.
@MainActor
final class StatusItemController: NSObject {
    let model: AppModel
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var panel: PopoverPanel?
    private var hosting: NSHostingView<AnyView>?
    private var outsideClickMonitor: Any?
    private var keyMonitor: Any?

    init(model: AppModel) {
        self.model = model
        super.init()
        if let button = item.button {
            button.target = self
            button.action = #selector(toggle)
            button.imagePosition = .imageLeading
        }
        updateLabel()
    }

    var isShown: Bool { panel?.isVisible ?? false }

    // MARK: Menu bar label

    /// Keeps the glyph and the number in step with the model.
    private func updateLabel() {
        withObservationTracking {
            guard let button = item.button else { return }
            button.image = MonoGlyphStore.menuBarImage(for: AgentIconKind(model.selection))
            let text = model.menuBarText
            button.title = text.isEmpty ? "" : " " + text
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        } onChange: { [weak self] in
            DispatchQueue.main.async { self?.updateLabel() }
        }
    }

    // MARK: Panel

    @objc func toggle() {
        isShown ? close() : show()
    }

    func show() {
        let panel = self.panel ?? makePanel()
        model.panelMaxHeight = availableHeight()
        model.popoverOpened()
        NSApp.activate()
        position(panel)
        panel.makeKeyAndOrderFront(nil)
        model.hover.hostWindow = panel
        item.button?.highlight(true)
        installMonitors()
    }

    func close(_ reason: String = "") {
        guard let panel, panel.isVisible else { return }
        panel.endTextEditing()
        model.hover.close()
        model.heatmapSelection = nil
        panel.orderOut(nil)
        item.button?.highlight(false)
        removeMonitors()
    }

    private func makePanel() -> PopoverPanel {
        let panel = PopoverPanel(contentRect: NSRect(x: 0, y: 0, width: 372, height: 600),
                                 styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary, .moveToActiveSpace]
        let root = AnyView(PanelRoot().environment(model))
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        // Close when the user switches to another app (clicks elsewhere are
        // caught by the outside-click monitor).
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close("resign-active") }
        }
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: hosting, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel, panel.isVisible else { return }
                self.position(panel)
            }
        }
        hosting.postsFrameChangedNotifications = true
        self.panel = panel
        self.hosting = hosting
        return panel
    }

    /// From just under the menu bar to the bottom of the visible screen.
    private func availableHeight() -> CGFloat {
        let anchor = item.button?.window?.frame ?? NSRect(x: 200, y: (NSScreen.main?.frame.maxY ?? 900) - 24, width: 30, height: 24)
        let screen = (item.button?.window?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        if let forced = ProcessInfo.processInfo.environment["TOKENBAR_SCREEN_HEIGHT"].flatMap(Double.init) {
            return CGFloat(forced) - 30
        }
        return min(anchor.minY - 4, screen.maxY) - screen.minY - 8
    }

    /// Under the menu bar item, top edge fixed, kept on screen.
    private func position(_ panel: NSPanel) {
        guard let hosting else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = hosting.intrinsicContentSize
        let width = size.width > 0 ? size.width : 372
        let height = size.height > 0 ? size.height : 600
        let anchor = item.button?.window?.frame ?? NSRect(x: 200, y: (NSScreen.main?.frame.maxY ?? 900) - 24, width: 30, height: 24)
        let screen = (item.button?.window?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        var x = anchor.midX - width / 2
        x = min(max(x, screen.minX + 6), screen.maxX - width - 6)
        let top = min(anchor.minY - 4, screen.maxY)
        let y = max(top - height, screen.minY + 4)
        panel.setFrame(NSRect(x: x, y: y, width: width, height: min(height, top - screen.minY - 4)), display: true)
    }

    private func installMonitors() {
        removeMonitors()
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { self?.close("outside-click") }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Esc while typing in a field only ends the editing.
            if event.keyCode == 53, let self, self.panel?.endTextEditing() == true { return nil }
            // Esc closes the panel unless something inside uses it first.
            if event.keyCode == 53, let self, self.isShown, !self.model.hover.isShowing, self.model.heatmapSelection == nil {
                self.close("esc")
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        outsideClickMonitor = nil
        keyMonitor = nil
    }
}

/// A borderless panel that can take keyboard focus (for the settings fields).
/// Ends text editing when the user clicks anywhere outside the field being
/// edited, presses Return or Esc, or the panel loses focus, so the field
/// commits its value and drops the blue focus ring.
final class PopoverPanel: NSPanel {
    override var canBecomeKey: Bool { true }

    /// The text field being edited, if any.
    var editingField: NSTextField? {
        guard let editor = firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor.delegate as? NSTextField
    }

    /// Commits and leaves the field being edited. Returns whether one was.
    @discardableResult
    func endTextEditing() -> Bool {
        guard editingField != nil else { return false }
        makeFirstResponder(nil)
        return true
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown || event.type == .rightMouseDown, let field = editingField {
            let point = field.convert(event.locationInWindow, from: nil)
            if !field.bounds.contains(point) { endTextEditing() }
        }
        if event.type == .keyDown, editingField != nil, event.keyCode == 36 || event.keyCode == 76 {
            super.sendEvent(event)
            endTextEditing()
            return
        }
        super.sendEvent(event)
    }

    override func resignKey() {
        endTextEditing()
        super.resignKey()
    }
}

/// The popover content on its own glass background, whose see-through level
/// follows the 玻璃透明度 setting (the window itself is clear).
struct PanelRoot: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        PopoverView()
            .background {
                Color.clear.tbGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}
