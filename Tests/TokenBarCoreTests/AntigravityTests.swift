import Foundation
import Testing
@testable import TokenBarCore

struct AntigravityTests {
    func json(_ s: String) -> [String: Any] {
        (try! JSONSerialization.jsonObject(with: Data(s.utf8))) as! [String: Any]
    }

    @Test func findsLanguageServerInPsOutput() {
        let current = "13390 /Applications/Antigravity.app/Contents/Resources/bin/language_server --standalone --override_ide_name antigravity --https_server_port 0 --app_data_dir antigravity --read_host_bridge_token_from_stdin"
        let match = AntigravityProcessLocator.parse(psLine: current)
        #expect(match?.pid == 13390)
        #expect(AntigravityProcessLocator.flag("--csrf_token", in: match?.arguments ?? []) == nil)

        let older = "  812 /Users/me/.antigravity/bin/language_server_macos_arm --csrf_token abc-123 --extension_server_port 61000 --extension_server_csrf_token=def"
        let old = AntigravityProcessLocator.parse(psLine: older)
        #expect(old?.pid == 812)
        #expect(AntigravityProcessLocator.flag("--csrf_token", in: old!.arguments) == "abc-123")
        #expect(AntigravityProcessLocator.flag("--extension_server_port", in: old!.arguments) == "61000")
        #expect(AntigravityProcessLocator.flag("--extension_server_csrf_token", in: old!.arguments) == "def")

        #expect(AntigravityProcessLocator.parse(psLine: "500 /usr/local/bin/language_server --app_data_dir windsurf") == nil)
        #expect(AntigravityProcessLocator.parse(psLine: "501 /Applications/Antigravity.app/Contents/MacOS/Antigravity") == nil)
    }

    @Test func readsCsrfFromEnvironmentAndPortsFromLsof() {
        let env = "/Applications/Antigravity.app/Contents/Resources/bin/language_server --standalone HOME=/Users/me ANTIGRAVITY_SERVER_CSRF_TOKEN=tok-1 PATH=/usr/bin"
        #expect(AntigravityProcessLocator.csrfFromEnvironment(psOutput: env) == "tok-1")
        #expect(AntigravityProcessLocator.csrfFromEnvironment(psOutput: "language_server HOME=/x ANTIGRAVITY_SERVER_CSRF_TOKEN=") == nil)
        #expect(AntigravityProcessLocator.parseLsof("p13390\nf4\nn127.0.0.1:57667\nf8\nn127.0.0.1:57668\nf9\nn[::1]:57667\n") == [57667, 57668])
    }

    @Test func parsesQuotaSummary() {
        let body = json(#"""
        {"response":{"groups":[
          {"displayName":"Gemini Models","buckets":[
            {"bucketId":"gemini-weekly","window":"weekly","remainingFraction":0.55,"resetTime":"2099-12-13T01:53:41Z"},
            {"bucketId":"gemini-5h","window":"5h","remainingFraction":0.995,"resetTime":"2001-01-01T00:00:00Z"}]},
          {"displayName":"Claude and GPT models","buckets":[
            {"bucketId":"3p-weekly","window":"weekly","remainingFraction":1},
            {"bucketId":"3p-5h","displayName":"Five Hour Limit Remaining","remaining":{"remainingFraction":0.25}},
            {"bucketId":"broken"}]}]}}
        """#)
        let windows = AntigravityQuotaClient.parseSummary(body)
        #expect(windows.map(\.label) == ["Gemini · 5 小时", "Gemini · 每周", "Claude/GPT · 5 小时", "Claude/GPT · 每周"])
        #expect(abs(windows[1].usedPercent - 45) < 0.001)
        #expect(windows[0].resetsAt == nil) // reset time already passed
        #expect(windows[1].resetsAt == Timestamp.parse("2099-12-13T01:53:41Z"))
        #expect(abs(windows[2].usedPercent - 75) < 0.001)
        #expect(AntigravityQuotaClient.parseSummary([:]).isEmpty)
    }

    @Test func parsesLegacyModelConfigsAndPlan() {
        let body = json(#"""
        {"userStatus":{"name":"x","email":"x@example.com","planStatus":{"planInfo":{"planName":"Pro"}},
         "cascadeModelConfigData":{"clientModelConfigs":[
           {"label":"Gemini 4 Neon (High)","quotaInfo":{"remainingFraction":0.8,"resetTime":"2099-12-09T06:53:55Z"}},
           {"label":"Claude Opus","quotaInfo":{"remainingFraction":0.1,"resetTime":4102444800}},
           {"label":"No quota"}]}}}
        """#)
        let windows = AntigravityQuotaClient.parseModelConfigs(body)
        #expect(windows.map(\.label) == ["Claude Opus", "Gemini 4 Neon (High)"])
        #expect(windows[0].resetsAt == Date(timeIntervalSince1970: 4_102_444_800))
        #expect(AntigravityQuotaClient.planName(body) == "Pro")
        #expect(AntigravityQuotaClient.planName([:]) == nil)
    }

    @Test func snapshotRoundTripsWithAge() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tb-ag-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = AntigravitySnapshotStore(url: url)
        let fetched = Date(timeIntervalSince1970: 2_000_000_000)
        store.save(QuotaInfo(agent: .antigravity, plan: "Pro", windows: [
            QuotaWindow(id: "a", label: "Gemini · 每周", usedPercent: 40, resetsAt: fetched.addingTimeInterval(3600)),
            QuotaWindow(id: "b", label: "Gemini · 5 小时", usedPercent: 90, resetsAt: fetched.addingTimeInterval(60)),
        ], fetchedAt: fetched))
        let loaded = try #require(store.load(now: fetched.addingTimeInterval(600)))
        #expect(loaded.plan == "Pro")
        #expect(loaded.windows[0].usedPercent == 40)
        #expect(loaded.windows[1].usedPercent == 0) // its reset time passed
        #expect(loaded.sourceNote?.hasPrefix("10 分钟前") == true)
    }
}
