import AppKit
import SwiftUI
import TokenBarCore

/// What the hover panel is about.
enum HoverTarget: Equatable {
    /// A heatmap day, or the heatmap selection.
    case day(DayKey)
    case range(ClosedRange<DayKey>)
    case quota(AgentID)
    case period(AppModel.CostPeriod)
    case agent(AgentID)
    case projects
}

/// Shows a Liquid Glass panel beside the popover with details about the
/// element under the pointer. The panel never takes focus; it opens after
/// a short hover, switches content at once while open, stays while the
/// pointer is inside it, and closes shortly after the pointer leaves both.
@MainActor
@Observable
final class HoverDetailController {
    static let width: CGFloat = 330
    static let showDelay: Duration = .milliseconds(300)
    static let hideDelay: Duration = .milliseconds(250)

    private(set) var target: HoverTarget?

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored weak var hostWindow: NSWindow?
    @ObservationIgnored private var panel: NSPanel?
    @ObservationIgnored private var hosting: NSHostingView<AnyView>?
    @ObservationIgnored private var pending: (target: HoverTarget, anchor: CGRect)?
    @ObservationIgnored private var anchor: CGRect = .zero
    @ObservationIgnored private var showTask: Task<Void, Never>?
    @ObservationIgnored private var hideTask: Task<Void, Never>?
    @ObservationIgnored private var insidePanel = false
    @ObservationIgnored private var hoveredTarget: HoverTarget?
    @ObservationIgnored private var keyMonitor: Any?

    var isShowing: Bool { panel?.isVisible ?? false }
    /// For the --debug-hover self-check.
    var debugPanel: NSPanel? { panel }

    /// The pointer entered an element. `anchor` is its frame in the host
    /// window's SwiftUI (global) coordinates.
    func enter(_ target: HoverTarget, anchor: CGRect) {
        guard model?.hoverDetailsEnabled ?? true else { return }
        hoveredTarget = target
        hideTask?.cancel()
        if isShowing {
            show(target, anchor: anchor)
            return
        }
        pending = (target, anchor)
        showTask?.cancel()
        showTask = Task { [weak self] in
            try? await Task.sleep(for: Self.showDelay)
            guard !Task.isCancelled, let self, let pending = self.pending, pending.target == target else { return }
            self.show(pending.target, anchor: pending.anchor)
        }
    }

    /// The pointer left an element.
    func leave(_ target: HoverTarget) {
        if hoveredTarget == target { hoveredTarget = nil }
        if pending?.target == target { pending = nil; showTask?.cancel() }
        scheduleHide()
    }

    /// Open (or switch to) a target right away, e.g. on click.
    func show(_ target: HoverTarget, anchor: CGRect) {
        guard let host = hostWindow else { return }
        showTask?.cancel()
        hideTask?.cancel()
        self.target = target
        self.anchor = anchor
        let panel = self.panel ?? makePanel()
        if panel.parent == nil { host.addChildWindow(panel, ordered: .above) }
        place(panel, in: host)
        panel.orderFront(nil)
        installKeyMonitor()
    }

    func close() {
        showTask?.cancel()
        hideTask?.cancel()
        pending = nil
        target = nil
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    func panelHover(_ inside: Bool) {
        insidePanel = inside
        if inside { hideTask?.cancel() } else { scheduleHide() }
    }

    /// Re-measure after the content changed size.
    func relayout() {
        guard let panel, let host = hostWindow, panel.isVisible else { return }
        place(panel, in: host)
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(for: Self.hideDelay)
            guard !Task.isCancelled, let self, !self.insidePanel, self.hoveredTarget == nil else { return }
            self.close()
        }
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let root: AnyView = model.map { AnyView(HoverDetailRoot(controller: self).environment($0)) } ?? AnyView(EmptyView())
        let hosting = NSHostingView(rootView: root)
        // Measured through its intrinsic size; the controller sizes and places the panel.
        hosting.sizingOptions = [.intrinsicContentSize]
        panel.contentView = hosting
        self.panel = panel
        self.hosting = hosting
        return panel
    }

    /// Beside the host window on the side with more room, top aligned
    /// with the anchor, kept on screen.
    private func place(_ panel: NSPanel, in host: NSWindow) {
        guard let hosting else { return }
        hosting.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.width, height: max(60, hosting.intrinsicContentSize.height))
        let screen = (host.screen ?? NSScreen.main)?.visibleFrame ?? host.frame
        let gap: CGFloat = 8
        let roomLeft = host.frame.minX - screen.minX
        let roomRight = screen.maxX - host.frame.maxX
        var x = roomLeft >= size.width + gap || roomLeft >= roomRight
            ? host.frame.minX - gap - size.width
            : host.frame.maxX + gap
        x = min(max(x, screen.minX + 4), screen.maxX - size.width - 4)
        let anchorTop = host.frame.maxY - anchor.minY
        var y = anchorTop - size.height
        y = min(max(y, screen.minY + 4), screen.maxY - size.height - 4)
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self, self.isShowing else { return event }
            self.close()
            return nil
        }
    }
}

/// The panel's SwiftUI root: Liquid Glass card with the target's details.
struct HoverDetailRoot: View {
    let controller: HoverDetailController

    var body: some View {
        Group {
            if let target = controller.target {
                HoverDetailContent(target: target)
                    .padding(14)
                    .frame(width: HoverDetailController.width, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .glassEffect(.regular, in: .rect(cornerRadius: 20))
                    .id(target)
            }
        }
        .onHover { controller.panelHover($0) }
        .onChange(of: controller.target) { _, _ in
            DispatchQueue.main.async { controller.relayout() }
        }
    }
}

extension HoverTarget: Hashable {
    func hash(into hasher: inout Hasher) {
        switch self {
        case .day(let d): hasher.combine(0); hasher.combine(d)
        case .range(let r): hasher.combine(1); hasher.combine(r.lowerBound); hasher.combine(r.upperBound)
        case .quota(let a): hasher.combine(2); hasher.combine(a)
        case .period(let p): hasher.combine(3); hasher.combine("\(p)")
        case .agent(let a): hasher.combine(4); hasher.combine(a)
        case .projects: hasher.combine(5)
        }
    }
}

/// Marks a view as a hover target for the detail panel.
struct HoverDetailModifier: ViewModifier {
    @Environment(AppModel.self) private var model
    let target: HoverTarget
    var openOnTap = false
    @StateWrapper private var frame: CGRect = .zero

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
            .onHover { inside in
                if inside { model.hover.enter(target, anchor: frame) } else { model.hover.leave(target) }
            }
            .simultaneousGesture(TapGesture().onEnded {
                if openOnTap { model.hover.show(target, anchor: frame) }
            })
    }
}

extension View {
    func hoverDetail(_ target: HoverTarget, openOnTap: Bool = false) -> some View {
        modifier(HoverDetailModifier(target: target, openOnTap: openOnTap))
    }
}

/// Hands the popover's window to the hover controller.
struct HostWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { onWindow(view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { onWindow(view.window) }
    }
}

/// `hoverDetail` only when there is a target.
struct OptionalHoverDetail: ViewModifier {
    let target: HoverTarget?

    func body(content: Content) -> some View {
        if let target { content.hoverDetail(target) } else { content }
    }
}
