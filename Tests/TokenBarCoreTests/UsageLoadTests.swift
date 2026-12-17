import Foundation
import Testing
@testable import TokenBarCore

struct UsageLoadTests {
    @Test func loadingIsNotEmpty() {
        #expect(UsageLoadState.of(scannedAt: .distantPast, fromCache: false) == .loading)
        #expect(!UsageLoadState.loading.hasNumbers)
        #expect(UsageLoadState.of(scannedAt: Date(), fromCache: true) == .cached)
        #expect(UsageLoadState.of(scannedAt: Date(), fromCache: false) == .ready)
        #expect(UsageLoadState.ready.hasNumbers && UsageLoadState.cached.hasNumbers)
    }

    @Test func snapshotRoundTrip() throws {
        var day = DayUsage()
        day.add(TokenCounts(input: 10, output: 5), model: "model-a", project: "/tmp/demo", session: "s1")
        let snapshot = UsageSnapshot(agents: [.claude: AgentUsage(days: [DayKey(year: 2026, month: 1, day: 2): day])],
                                     scannedAt: Date(timeIntervalSince1970: 1_800_000_000), fileCount: 3)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tb-snapshot-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = UsageSnapshotStore(url: url)
        store.save(snapshot)
        let loaded = try #require(store.load())
        #expect(loaded.fileCount == 3)
        #expect(loaded.scannedAt == snapshot.scannedAt)
        #expect(loaded.usage(for: .claude).tokens(on: DayKey(year: 2026, month: 1, day: 2)).total == 15)
        #expect(loaded.usage(for: .claude).days.first?.value.projects["/tmp/demo"]?.sessions == ["s1"])
    }
}
