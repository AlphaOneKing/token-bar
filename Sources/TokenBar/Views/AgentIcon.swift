import AppKit
import SwiftUI
import TokenBarCore

/// Which badge to draw: one agent, or the "全部" tile.
enum AgentIconKind: String {
    case claude, codex, gemini, all

    init(_ agent: AgentID) {
        switch agent {
        case .claude: self = .claude
        case .codex: self = .codex
        case .gemini: self = .gemini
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

/// A small app-style badge: gradient squircle, hairline highlight, white glyph.
/// A PNG/PDF at ~/Library/Application Support/TokenBar/Icons/<claude|codex|gemini|all>.png
/// replaces the drawn badge, if you prefer your own artwork.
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
