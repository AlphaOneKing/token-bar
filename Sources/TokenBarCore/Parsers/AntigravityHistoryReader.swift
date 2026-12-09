import Foundation
import SQLite3

/// A minimal protobuf wire-format reader: enough to walk fields by number.
public struct ProtoReader {
    public enum Value {
        case varint(UInt64)
        case bytes(ArraySlice<UInt8>)
        case fixed
    }

    var bytes: ArraySlice<UInt8>
    public private(set) var isMalformed = false

    public init(_ bytes: ArraySlice<UInt8>) { self.bytes = bytes }
    public init(_ data: Data) { self.bytes = ArraySlice(data) }

    mutating func varint() -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while let byte = bytes.first {
            bytes = bytes.dropFirst()
            guard shift < 64 else { return nil }
            result |= UInt64(byte & 0x7f) << shift
            if byte < 0x80 { return result }
            shift += 7
        }
        return nil
    }

    /// The next field, or nil at the end (or on malformed input).
    public mutating func next() -> (number: Int, value: Value)? {
        guard !bytes.isEmpty, !isMalformed else { return nil }
        guard let key = varint() else { isMalformed = true; return nil }
        let number = Int(key >> 3)
        switch key & 7 {
        case 0:
            guard let v = varint() else { isMalformed = true; return nil }
            return (number, .varint(v))
        case 1:
            guard bytes.count >= 8 else { isMalformed = true; return nil }
            bytes = bytes.dropFirst(8)
            return (number, .fixed)
        case 5:
            guard bytes.count >= 4 else { isMalformed = true; return nil }
            bytes = bytes.dropFirst(4)
            return (number, .fixed)
        case 2:
            guard let length = varint(), length <= UInt64(bytes.count) else { isMalformed = true; return nil }
            let slice = bytes.prefix(Int(length))
            bytes = bytes.dropFirst(Int(length))
            return (number, .bytes(slice))
        default:
            isMalformed = true
            return nil
        }
    }

    /// Calls `visit` for each field; false when the input was malformed.
    @discardableResult
    public static func walk(_ bytes: ArraySlice<UInt8>, _ visit: (Int, Value) -> Void) -> Bool {
        var reader = ProtoReader(bytes)
        while let field = reader.next() { visit(field.number, field.value) }
        return !reader.isMalformed
    }
}

/// Reads Antigravity's per-request token usage from its local conversation
/// databases (`~/.gemini/antigravity/conversations/*.db`, also the CLI's).
/// The layout follows CodexBar's Antigravity local reader (MIT,
/// github.com/steipete/CodexBar): table `gen_metadata(idx, data)`, where
/// `data` is a protobuf with the chat at field 1 (usage at 1.4: #1 model enum,
/// #2 new input, #5 cache read, #9 reasoning, #10 text output; model name at
/// 1.19; time at 1.9.4) and the step UUID at field 4. When the generation
/// has no time, the step with that UUID (`steps.metadata` #12) gives it
/// (`steps.metadata` #1). Databases are copied to a temporary folder and
/// opened read-only there, so Antigravity's own files are never touched.
public enum AntigravityHistoryReader {
    public struct Turn: Equatable, Sendable {
        public var model: String
        public var input: Int
        public var cacheRead: Int
        public var reasoning: Int
        public var output: Int
        public var stepUUID: String?
        public var timestamp: Date?

        public var tokens: TokenCounts {
            TokenCounts(input: input, output: reasoning + output, cacheRead: cacheRead, reasoning: reasoning)
        }
    }

    public static func roots(home: URL = HomeDirectory.url, environment: [String: String] = ProcessInfo.processInfo.environment) -> [URL] {
        let base = environment["GEMINI_CLI_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".gemini", isDirectory: true)
        return [
            base.appendingPathComponent("antigravity/conversations", isDirectory: true),
            base.appendingPathComponent("antigravity-cli/conversations", isDirectory: true),
        ]
    }

    // MARK: Protobuf

    static func timestamp(_ bytes: ArraySlice<UInt8>) -> Date? {
        var seconds: UInt64?
        var nanos: UInt64 = 0
        ProtoReader.walk(bytes) { number, value in
            if case .varint(let v) = value {
                if number == 1 { seconds = v }
                if number == 2 { nanos = v }
            }
        }
        guard let seconds, seconds > 0, seconds <= 253_402_300_799, nanos <= 999_999_999 else { return nil }
        return Date(timeIntervalSince1970: Double(seconds) + Double(nanos) / 1e9)
    }

    /// One `gen_metadata.data` blob.
    public static func parseTurn(_ data: Data) -> Turn? {
        var chat: ArraySlice<UInt8>?
        var stepUUID: String?
        let ok = ProtoReader.walk(ArraySlice(data)) { number, value in
            guard case .bytes(let b) = value else { return }
            if number == 1 { chat = b }
            if number == 4 { stepUUID = String(decoding: b, as: UTF8.self) }
        }
        guard ok, let chat else { return nil }

        var usage: [Int: UInt64] = [:]
        var model: String?
        var time: Date?
        var hasUsage = false
        guard ProtoReader.walk(chat, { number, value in
            switch (number, value) {
            case (4, .bytes(let b)):
                hasUsage = true
                ProtoReader.walk(b) { n, v in if case .varint(let x) = v { usage[n] = x } }
            case (9, .bytes(let b)):
                ProtoReader.walk(b) { n, v in
                    if n == 4, case .bytes(let ts) = v { time = timestamp(ts) ?? time }
                }
            case (19, .bytes(let b)):
                let name = String(decoding: b, as: UTF8.self).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { model = name }
            default:
                break
            }
        }), hasUsage else { return nil }

        func count(_ n: Int) -> Int { Int(min(usage[n] ?? 0, UInt64(Int32.max))) }
        let fallbackModel = usage[1].map { "antigravity-model-\($0)" } ?? "antigravity"
        return Turn(model: model ?? fallbackModel, input: count(2), cacheRead: count(5),
                    reasoning: count(9), output: count(10), stepUUID: stepUUID, timestamp: time)
    }

    /// One `steps.metadata` blob: its UUID (#12) and time (#1).
    public static func parseStep(_ data: Data) -> (uuid: String, time: Date)? {
        var uuid: String?
        var time: Date?
        ProtoReader.walk(ArraySlice(data)) { number, value in
            guard case .bytes(let b) = value else { return }
            if number == 1 { time = timestamp(b) }
            if number == 12 { uuid = String(decoding: b, as: UTF8.self) }
        }
        guard let uuid, let time else { return nil }
        return (uuid, time)
    }

    // MARK: SQLite

    public enum ReadError: Error { case copy, open, query }

    /// All usage records in one conversation database. Each record's
    /// dedupe key is the session (file name) plus the row index.
    /// Copies a database and its WAL into a new temporary folder; the caller
    /// removes the folder.
    static func copyDatabase(_ url: URL) throws -> (folder: URL, copy: URL) {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("TokenBar-agy-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        let copy = work.appendingPathComponent("conversation.db")
        do {
            try fm.copyItem(at: url, to: copy)
            let wal = URL(fileURLWithPath: url.path + "-wal")
            if fm.fileExists(atPath: wal.path) {
                try fm.copyItem(at: wal, to: URL(fileURLWithPath: copy.path + "-wal"))
            }
        } catch {
            try? fm.removeItem(at: work)
            throw ReadError.copy
        }
        return (work, copy)
    }

    /// Conversation id → workspace folder, from `conversation_summaries.db`
    /// next to a conversations folder (`workspace_uris`: a JSON list of
    /// file URIs; the first is used).
    public static func workspaces(conversationsFolder: URL) -> [String: String] {
        let summaries = conversationsFolder.deletingLastPathComponent().appendingPathComponent("conversation_summaries.db")
        guard FileManager.default.fileExists(atPath: summaries.path),
              let (folder, copy) = try? copyDatabase(summaries) else { return [:] }
        defer { try? FileManager.default.removeItem(at: folder) }
        var db: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            return [:]
        }
        defer { sqlite3_close(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT conversation_id, workspace_uris FROM conversation_summaries", -1, &statement, nil) == SQLITE_OK else { return [:] }
        defer { sqlite3_finalize(statement) }
        var map: [String: String] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = sqlite3_column_text(statement, 0), let uris = sqlite3_column_text(statement, 1) else { continue }
            if let path = workspacePath(fromURIs: String(cString: uris)) { map[String(cString: id)] = path }
        }
        return map
    }

    /// The first file URI of a JSON list such as `["file:///Users/me/app"]`.
    public static func workspacePath(fromURIs text: String) -> String? {
        guard let list = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String],
              let first = list.first, let url = URL(string: first), url.isFileURL else { return nil }
        let path = url.path
        return path.isEmpty ? nil : path
    }

    public static func records(database url: URL, calendar: Calendar, project: String? = nil) throws -> [UsageRecord] {
        let (work, copy) = try copyDatabase(url)
        defer { try? FileManager.default.removeItem(at: work) }

        // The copy is opened read-write so SQLite can replay the copied
        // write-ahead log (a read-only open cannot build the -shm index).
        // Only the temporary copy is ever opened.
        var db: OpaquePointer?
        guard sqlite3_open_v2(copy.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw ReadError.open
        }
        defer { sqlite3_close(db) }

        func blobs(_ sql: String, _ row: (Int64, Data) -> Void) throws {
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { throw ReadError.query }
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW {
                let index = sqlite3_column_int64(statement, 0)
                guard let pointer = sqlite3_column_blob(statement, 1) else { continue }
                let length = Int(sqlite3_column_bytes(statement, 1))
                row(index, Data(bytes: pointer, count: length))
            }
        }

        var turns: [(Int64, Turn)] = []
        try blobs("SELECT idx, data FROM gen_metadata") { index, data in
            if let turn = parseTurn(data) { turns.append((index, turn)) }
        }
        guard !turns.isEmpty else { return [] }
        var stepTimes: [String: Date] = [:]
        if turns.contains(where: { $0.1.timestamp == nil }) {
            try? blobs("SELECT idx, metadata FROM steps WHERE metadata IS NOT NULL") { _, data in
                if let step = parseStep(data), stepTimes[step.uuid] == nil { stepTimes[step.uuid] = step.time }
            }
        }

        let session = url.deletingPathExtension().lastPathComponent
        var bucketer = DayBucketer(calendar: calendar)
        var records: [UsageRecord] = []
        for (index, turn) in turns {
            guard let time = turn.timestamp ?? turn.stepUUID.flatMap({ stepTimes[$0] }) else { continue }
            let tokens = turn.tokens
            guard tokens.total > 0 else { continue }
            records.append(UsageRecord(day: bucketer.key(for: time), model: turn.model, tokens: tokens,
                                       dedupeKey: StableHash.fnv1a64("antigravity|\(session)|\(index)"),
                                       project: project, session: session))
        }
        return records
    }
}
