import Foundation

/// Which supported agents are installed or have been used on this Mac.
public enum AgentDetector {
    /// Folders or files whose presence means the agent is there.
    public static func markers(for agent: AgentID, home: URL) -> [String] {
        let h = home.path
        switch agent {
        case .claude:
            return ["\(h)/.claude/projects", "\(h)/.config/claude/projects"]
        case .codex:
            return ["\(h)/.codex/sessions", "\(h)/.codex/auth.json"]
        case .gemini:
            return ["\(h)/.gemini/tmp", "\(h)/.gemini/oauth_creds.json"]
        case .antigravity:
            return ["/Applications/Antigravity.app", "\(h)/Applications/Antigravity.app", "\(h)/.gemini/antigravity/conversations"]
        }
    }

    /// The command-line tool, looked up on the login shell's PATH.
    public static func command(for agent: AgentID) -> String? {
        switch agent {
        case .claude: return "claude"
        case .codex: return "codex"
        case .gemini: return "gemini"
        case .antigravity: return nil
        }
    }

    /// `commandsOnPath`: tool names found on PATH (see `lookUpCommands`).
    public static func detect(home: URL = HomeDirectory.url,
                              fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) },
                              commandsOnPath: Set<String>) -> Set<AgentID> {
        var found: Set<AgentID> = []
        for agent in AgentID.allCases {
            if markers(for: agent, home: home).contains(where: fileExists) {
                found.insert(agent)
            } else if let command = command(for: agent), commandsOnPath.contains(command) {
                found.insert(agent)
            }
        }
        return found
    }

    /// Which of the agents' tools the login shell can find (one shell run).
    public static func lookUpCommands() -> Set<String> {
        let names = AgentID.allCases.compactMap(command(for:))
        let script = names.map { "command -v \($0) >/dev/null 2>&1 && echo \($0)" }.joined(separator: "; ")
        guard let output = LoginShell.run(script + "; true", timeout: 5) else { return [] }
        return Set(output.split(whereSeparator: \.isNewline).map(String.init).filter(names.contains))
    }
}

/// How the popover lays out the agents it shows.
public enum SwitcherLayout: Equatable, Sendable {
    /// No supported agent found: an empty state.
    case empty
    /// One agent: no switcher, that agent directly.
    case single(AgentID)
    /// Several: tabs plus 全部.
    case tabs([AgentID])

    public static func of(_ visible: [AgentID]) -> SwitcherLayout {
        switch visible.count {
        case 0: return .empty
        case 1: return .single(visible[0])
        default: return .tabs(visible)
        }
    }
}
