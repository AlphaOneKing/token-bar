import AppKit
import SwiftUI
import TokenBarCore

/// Which badge to draw: one agent, or the "全部" tile.
enum AgentIconKind: String {
    case claude, codex, gemini, antigravity, all

    init(_ agent: AgentID) {
        switch agent {
        case .claude: self = .claude
        case .codex: self = .codex
        case .gemini: self = .gemini
        case .antigravity: self = .antigravity
        }
    }

    init(_ selection: Selection) {
        switch selection {
        case .all: self = .all
        case .agent(let agent): self = AgentIconKind(agent)
        }
    }

    /// Top and bottom colours of the badge gradient.
    var colors: (Color, Color) {
        switch self {
        case .claude: return (Color(red: 1.00, green: 0.63, blue: 0.47), Color(red: 0.84, green: 0.40, blue: 0.29))
        case .codex: return (Color(red: 0.30, green: 0.80, blue: 0.68), Color(red: 0.08, green: 0.49, blue: 0.45))
        case .gemini: return (Color(red: 0.47, green: 0.64, blue: 1.00), Color(red: 0.53, green: 0.36, blue: 0.94))
        case .antigravity: return (Color(red: 0.40, green: 0.70, blue: 1.00), Color(red: 0.16, green: 0.42, blue: 0.90))
        case .all: return (Color(white: 0.62), Color(white: 0.42))
        }
    }

    var gradient: LinearGradient {
        LinearGradient(colors: [colors.0, colors.1], startPoint: .top, endPoint: .bottom)
    }
}

/// Original line glyphs, drawn so they stay crisp at 12–16 pt. They are not
/// the vendors' logos: a "C" around a dot for Claude, a shell prompt for
/// Codex, twin rings for Gemini (the twins), four tiles for "全部".
struct AgentGlyph: View {
    let kind: AgentIconKind
    let size: CGFloat

    var body: some View {
        let s = size
        let line = max(1.2, s * 0.11)
        ZStack {
            switch kind {
            case .claude:
                Circle()
                    .trim(from: 0.14, to: 0.86)
                    .stroke(style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .frame(width: s * 0.52, height: s * 0.52)
                Circle()
                    .frame(width: s * 0.14, height: s * 0.14)
            case .codex:
                Path { p in
                    p.move(to: CGPoint(x: s * 0.27, y: s * 0.33))
                    p.addLine(to: CGPoint(x: s * 0.45, y: s * 0.50))
                    p.addLine(to: CGPoint(x: s * 0.27, y: s * 0.67))
                    p.move(to: CGPoint(x: s * 0.54, y: s * 0.68))
                    p.addLine(to: CGPoint(x: s * 0.74, y: s * 0.68))
                }
                .stroke(style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
            case .gemini:
                Circle()
                    .stroke(lineWidth: line * 0.9)
                    .frame(width: s * 0.40, height: s * 0.40)
                    .offset(x: -s * 0.10)
                Circle()
                    .stroke(lineWidth: line * 0.9)
                    .frame(width: s * 0.40, height: s * 0.40)
                    .offset(x: s * 0.10)
            case .antigravity:
                // An arch with a crossbar, rising like a launch.
                Path { p in
                    p.move(to: CGPoint(x: s * 0.27, y: s * 0.72))
                    p.addLine(to: CGPoint(x: s * 0.50, y: s * 0.26))
                    p.addLine(to: CGPoint(x: s * 0.73, y: s * 0.72))
                    p.move(to: CGPoint(x: s * 0.37, y: s * 0.54))
                    p.addLine(to: CGPoint(x: s * 0.63, y: s * 0.54))
                }
                .stroke(style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
            case .all:
                let t = s * 0.38
                VStack(spacing: s * 0.12) {
                    HStack(spacing: s * 0.12) {
                        RoundedRectangle(cornerRadius: t * 0.32, style: .continuous).frame(width: t, height: t)
                        RoundedRectangle(cornerRadius: t * 0.32, style: .continuous).frame(width: t, height: t)
                    }
                    HStack(spacing: s * 0.12) {
                        RoundedRectangle(cornerRadius: t * 0.32, style: .continuous).frame(width: t, height: t)
                        RoundedRectangle(cornerRadius: t * 0.32, style: .continuous).frame(width: t, height: t)
                    }
                }
            }
        }
        .frame(width: s, height: s)
    }
}

/// The icon for one agent. In order: a PNG/PDF the user put at
/// ~/Library/Application Support/TokenBar/Icons/<claude|codex|gemini|all>.png,
/// the icon of the vendor's app if it is installed on this Mac (read at run
/// time, nothing is bundled), or an original drawn badge.
///
/// `size` is the visible size of the squircle. App icons carry a transparent
/// margin, so they are drawn in a larger frame to look the same size.
struct AgentIcon: View {
    let kind: AgentIconKind
    var size: CGFloat = 14

    init(_ kind: AgentIconKind, size: CGFloat = 14) {
        self.kind = kind
        self.size = size
    }

    init(_ agent: AgentID, size: CGFloat = 14) {
        self.init(AgentIconKind(agent), size: size)
    }

    var body: some View {
        if let custom = CustomIconStore.image(named: kind.rawValue) {
            Image(nsImage: custom)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
        } else if let app = InstalledAppIconStore.icon(for: kind) {
            let frame = (size * InstalledAppIconStore.marginScale).rounded()
            Image(nsImage: app)
                .resizable()
                .interpolation(.high)
                .antialiased(true)
                .aspectRatio(contentMode: .fit)
                .frame(width: frame, height: frame)
                .frame(width: size, height: size)
        } else if kind == .all {
            allTiles
        } else {
            badge
        }
    }

    private var badge: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
        return ZStack {
            shape.fill(kind.gradient)
            shape.fill(LinearGradient(colors: [.white.opacity(0.28), .clear], startPoint: .top, endPoint: .center))
            shape.strokeBorder(.white.opacity(0.35), lineWidth: 0.5)
            AgentGlyph(kind: kind, size: size)
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.18), radius: 0.4, y: 0.4)
        }
        .frame(width: size, height: size)
        .shadow(color: kind.colors.1.opacity(0.35), radius: 1.2, y: 0.6)
    }

    private func tile(_ k: AgentIconKind) -> some View {
        let t = size * 0.44
        return RoundedRectangle(cornerRadius: t * 0.32, style: .continuous)
            .fill(k.gradient)
            .frame(width: t, height: t)
    }

    /// "全部": the three agent colours plus a neutral tile.
    private var allTiles: some View {
        let gap = size * 0.12
        return VStack(spacing: gap) {
            HStack(spacing: gap) {
                tile(.claude)
                tile(.codex)
            }
            HStack(spacing: gap) {
                tile(.gemini)
                tile(.all)
            }
        }
        .frame(width: size, height: size)
    }
}

/// Loads optional user-supplied icons once.
@MainActor
enum CustomIconStore {
    private static var cache: [String: NSImage?] = [:]

    static var directory: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("TokenBar/Icons", isDirectory: true)
    }

    static func image(named name: String) -> NSImage? {
        if let cached = cache[name] { return cached }
        var found: NSImage?
        if let dir = directory {
            for ext in ["png", "pdf", "jpg"] {
                if let image = NSImage(contentsOf: dir.appendingPathComponent("\(name).\(ext)")) {
                    found = image
                    break
                }
            }
        }
        cache[name] = found
        return found
    }
}

/// Icons of the vendors' apps installed on this Mac, looked up once.
@MainActor
enum InstalledAppIconStore {
    /// macOS app icons fill about 80% of their canvas; this enlarges the
    /// frame so the visible squircle matches the drawn badge.
    static let marginScale: CGFloat = 1.25

    static let bundleIDs: [AgentIconKind: [String]] = [
        .claude: ["com.anthropic.claudefordesktop", "com.anthropic.claude"],
        // OpenAI's desktop app reports com.openai.codex on current builds.
        .codex: ["com.openai.codex", "com.openai.chat"],
        .gemini: ["com.google.gemini", "com.google.GeminiMacOS", "com.google.Gemini"],
        .antigravity: ["com.google.antigravity"],
    ]

    static let appNames: [AgentIconKind: [String]] = [
        .claude: ["Claude.app"],
        .codex: ["Codex.app", "ChatGPT.app"],
        .gemini: ["Gemini.app", "Google Gemini.app"],
        .antigravity: ["Antigravity.app"],
    ]

    private static var cache: [AgentIconKind: NSImage?] = [:]

    static func icon(for kind: AgentIconKind) -> NSImage? {
        if let cached = cache[kind] { return cached }
        let image = appURL(for: kind).map { NSWorkspace.shared.icon(forFile: $0.path) }
        cache[kind] = image
        return image
    }

    static func appURL(for kind: AgentIconKind) -> URL? {
        for id in bundleIDs[kind] ?? [] {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) { return url }
        }
        let folders = [URL(fileURLWithPath: "/Applications"),
                       FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
        for folder in folders {
            for name in appNames[kind] ?? [] {
                let url = folder.appendingPathComponent(name)
                if FileManager.default.fileExists(atPath: url.path) { return url }
            }
        }
        return nil
    }
}

/// Monochrome glyphs for the switcher and the menu bar, drawn as templates
/// so they take the surrounding colour. Lookup order:
/// 1. ~/Library/Application Support/TokenBar/Icons/<name>-mono.(pdf|png|svg)
/// 2. the provider icons of CodexBar, if it is installed (read at run time,
///    nothing is bundled)
/// 3. Token bar's own line glyphs (AgentGlyph)
@MainActor
enum MonoGlyphStore {
    private static var cache: [AgentIconKind: NSImage?] = [:]
    private static var menuBarCache: [AgentIconKind: NSImage] = [:]

    static let codexBarNames: [AgentIconKind: String] = [
        .claude: "ProviderIcon-claude",
        .codex: "ProviderIcon-codex",
        .gemini: "ProviderIcon-gemini",
        .antigravity: "ProviderIcon-antigravity",
    ]

    /// Where the glyph comes from, for diagnostics.
    static func source(for kind: AgentIconKind) -> String {
        if customURL(for: kind) != nil { return "custom" }
        if codexBarURL(for: kind) != nil { return "CodexBar" }
        return "built-in"
    }

    static func image(for kind: AgentIconKind) -> NSImage? {
        if let cached = cache[kind] { return cached }
        let url = customURL(for: kind) ?? codexBarURL(for: kind)
        let image = url.flatMap { NSImage(contentsOf: $0) }
        image?.isTemplate = true
        cache[kind] = image
        return image
    }

    static func customURL(for kind: AgentIconKind) -> URL? {
        guard let dir = CustomIconStore.directory else { return nil }
        for ext in ["pdf", "png", "svg"] {
            let url = dir.appendingPathComponent("\(kind.rawValue)-mono.\(ext)")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    static func codexBarURL(for kind: AgentIconKind) -> URL? {
        guard let name = codexBarNames[kind] else { return nil }
        var apps: [URL] = []
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.steipete.codexbar") { apps.append(url) }
        apps.append(URL(fileURLWithPath: "/Applications/CodexBar.app"))
        for app in apps {
            let url = app.appendingPathComponent("Contents/Resources/\(name).svg")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    /// A template image for the status item, `points` high.
    static func menuBarImage(for kind: AgentIconKind, points: CGFloat = 16) -> NSImage {
        if let cached = menuBarCache[kind] { return cached }
        let result: NSImage
        if let source = image(for: kind) {
            result = NSImage(size: NSSize(width: points, height: points), flipped: false) { rect in
                source.draw(in: rect)
                return true
            }
        } else {
            let renderer = ImageRenderer(content: AgentGlyph(kind: kind, size: points).foregroundStyle(.black))
            renderer.scale = 2
            result = renderer.nsImage ?? NSImage(size: NSSize(width: points, height: points))
            result.size = NSSize(width: points, height: points)
        }
        result.isTemplate = true
        menuBarCache[kind] = result
        return result
    }
}

/// A monochrome agent glyph that follows `foregroundStyle`.
struct MonoAgentGlyph: View {
    let kind: AgentIconKind
    var size: CGFloat = 16

    var body: some View {
        if let image = MonoGlyphStore.image(for: kind) {
            Image(nsImage: image)
                .renderingMode(.template)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else if kind == .all {
            // Four tiles read heavier than line glyphs; draw them a bit smaller.
            AgentGlyph(kind: kind, size: size * 0.9).frame(width: size, height: size)
        } else {
            AgentGlyph(kind: kind, size: size * 1.25).frame(width: size, height: size)
        }
    }
}
