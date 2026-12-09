import Foundation
import SQLite3
import Testing
@testable import TokenBarCore

/// Builds protobuf bytes for tests.
enum PB {
    static func varint(_ v: UInt64) -> [UInt8] {
        var v = v, out: [UInt8] = []
        repeat { var b = UInt8(v & 0x7f); v >>= 7; if v != 0 { b |= 0x80 }; out.append(b) } while v != 0
        return out
    }
    static func int(_ field: Int, _ v: UInt64) -> [UInt8] { varint(UInt64(field << 3)) + varint(v) }
    static func bytes(_ field: Int, _ b: [UInt8]) -> [UInt8] { varint(UInt64(field << 3 | 2)) + varint(UInt64(b.count)) + b }
    static func string(_ field: Int, _ s: String) -> [UInt8] { bytes(field, Array(s.utf8)) }
    static func time(_ field: Int, _ seconds: UInt64) -> [UInt8] { bytes(field, int(1, seconds) + int(2, 5)) }

    static func turn(model: String?, input: UInt64, cache: UInt64, reasoning: UInt64, output: UInt64,
                     seconds: UInt64?, step: String?) -> Data {
        var usage = int(1, 1535) + int(2, input) + int(3, reasoning + output) + int(9, reasoning) + int(10, output)
        if cache > 0 { usage += int(5, cache) }
        var chat = bytes(4, usage)
        if let seconds { chat += bytes(9, time(4, seconds)) }
        if let model { chat += string(19, model) }
        var root = bytes(1, chat)
        if let step { root += string(4, step) }
        return Data(root)
    }
}

struct AntigravityHistoryTests {
    let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()

    @Test func readsProtobufFields() {
        var reader = ProtoReader(ArraySlice(PB.int(1, 300) + PB.string(2, "hi") + [0x0d, 1, 2, 3, 4]))
        guard case .varint(300)? = reader.next()?.value else { Issue.record("varint"); return }
        guard case .bytes(let b)? = reader.next()?.value else { Issue.record("bytes"); return }
        #expect(String(decoding: b, as: UTF8.self) == "hi")
        guard case .fixed? = reader.next()?.value else { Issue.record("fixed32"); return }
        #expect(reader.next() == nil && !reader.isMalformed)

        var broken = ProtoReader(ArraySlice(PB.varint(UInt64(2 << 3 | 2)) + [50, 1]))
        #expect(broken.next() == nil && broken.isMalformed)
    }

    @Test func parsesTurnUsageModelAndTime() throws {
        let data = PB.turn(model: "gemini-4-neon", input: 1000, cache: 5000, reasoning: 30, output: 70, seconds: 1_796_000_000, step: "s-1")
        let turn = try #require(AntigravityHistoryReader.parseTurn(data))
        #expect(turn.model == "gemini-4-neon")
        #expect(turn.tokens == TokenCounts(input: 1000, output: 100, cacheRead: 5000, reasoning: 30))
        #expect(turn.tokens.total == 6100) // the model enum (#1) is not counted
        #expect(turn.timestamp?.timeIntervalSince1970 ?? 0 > 1_795_999_999)
        #expect(turn.stepUUID == "s-1")
        #expect(AntigravityHistoryReader.parseTurn(Data(PB.string(4, "no-chat"))) == nil)

        let step = Data(PB.time(1, 1_796_000_100) + PB.int(3, 2) + PB.string(12, "s-1"))
        #expect(AntigravityHistoryReader.parseStep(step)?.uuid == "s-1")
    }

    @Test func readsADatabaseCopyWithStepTimeFallbackAndDedupe() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("tb-agy-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let url = dir.appendingPathComponent("session-a.db")

        var db: OpaquePointer?
        #expect(sqlite3_open(url.path, &db) == SQLITE_OK)
        sqlite3_exec(db, "CREATE TABLE gen_metadata (idx integer PRIMARY KEY, data blob, size integer); CREATE TABLE steps (idx integer PRIMARY KEY, metadata blob);", nil, nil, nil)
        func insert(_ sql: String, _ index: Int, _ blob: Data) {
            var st: OpaquePointer?
            sqlite3_prepare_v2(db, sql, -1, &st, nil)
            sqlite3_bind_int64(st, 1, Int64(index))
            _ = blob.withUnsafeBytes { sqlite3_bind_blob(st, 2, $0.baseAddress, Int32(blob.count), nil) }
            sqlite3_step(st); sqlite3_finalize(st)
        }
        // 2026-11-30 10:00 UTC with its own time; the second takes its step time (2026-12-01).
        insert("INSERT INTO gen_metadata (idx, data) VALUES (?, ?)", 0, PB.turn(model: "gemini-4-neon", input: 100, cache: 0, reasoning: 0, output: 10, seconds: 1_796_032_800, step: nil))
        insert("INSERT INTO gen_metadata (idx, data) VALUES (?, ?)", 1, PB.turn(model: "gemini-4-carbon", input: 200, cache: 50, reasoning: 5, output: 5, seconds: nil, step: "u-2"))
        insert("INSERT INTO gen_metadata (idx, data) VALUES (?, ?)", 2, PB.turn(model: "gemini-4-neon", input: 1, cache: 0, reasoning: 0, output: 1, seconds: nil, step: "missing"))
        insert("INSERT INTO steps (idx, metadata) VALUES (?, ?)", 0, Data(PB.time(1, 1_796_119_200) + PB.string(12, "u-2")))
        sqlite3_close(db)
        let before = try Data(contentsOf: url)

        let records = try AntigravityHistoryReader.records(database: url, calendar: utc)
        #expect(records.map(\.model) == ["gemini-4-neon", "gemini-4-carbon"]) // no time: skipped
        #expect(records.map(\.day) == [DayKey(year: 2026, month: 11, day: 30), DayKey(year: 2026, month: 12, day: 1)])
        #expect(try Data(contentsOf: url) == before) // the original is untouched

        // The same rows read twice (e.g. a copied database) count once.
        let usage = UsageAggregator.combine([(keyed: records, unkeyed: [:]), (keyed: records, unkeyed: [:])])
        #expect(usage.allTime.total == 110 + 260)
        let cost = CostCalculator.cost(usage, book: .defaults)
        #expect(abs(cost.usd - ((100 * 3 + 10 * 15) + (200 * 4 + 50 * 0.20 + 10 * 20)) / 1e6) < 1e-12)
        #expect(PriceBook.defaults.price(for: "gemini-4-hydrogen-tiered-high")?.prefix == "gemini-4-hydrogen")
    }
}
