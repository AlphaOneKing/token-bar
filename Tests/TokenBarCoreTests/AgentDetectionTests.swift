import Foundation
import Testing
@testable import TokenBarCore

struct AgentDetectionTests {
    let home = URL(fileURLWithPath: "/Users/me")

    @Test func detectsByFilesOrCommands() {
        let files: Set<String> = ["/Users/me/.claude/projects", "/Applications/Antigravity.app"]
        let found = AgentDetector.detect(home: home, fileExists: { files.contains($0) }, commandsOnPath: ["codex"])
        #expect(found == [.claude, .codex, .antigravity])
        #expect(AgentDetector.detect(home: home, fileExists: { _ in false }, commandsOnPath: []).isEmpty)
        #expect(AgentDetector.detect(home: home, fileExists: { $0 == "/Users/me/.gemini/oauth_creds.json" }, commandsOnPath: []) == [.gemini])
        // Antigravity has no command-line marker of its own here.
        #expect(AgentDetector.command(for: .antigravity) == nil)
    }

    @Test func switcherRules() {
        #expect(SwitcherLayout.of([]) == .empty)
        #expect(SwitcherLayout.of([.codex]) == .single(.codex))
        #expect(SwitcherLayout.of([.claude, .codex]) == .tabs([.claude, .codex]))
    }
}
