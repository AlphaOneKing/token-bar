import Foundation

/// Reads Claude Code session logs (`~/.claude/projects/**/*.jsonl`).
///
/// Each assistant line carries `message.usage`. Claude Code writes one line per
/// content block, so the same request can appear several times; every record
/// gets a dedupe key of `message.id` + `requestId` and the scanner keeps only
/// the largest copy.
public enum ClaudeLogParser {
    static let needle = Data("\"usage\"".utf8)

    public static func parse(data: Data, calendar: Calendar) -> [UsageRecord] {
        var records: [UsageRecord] = []
        var models: [String: String] = [:]
        var bucketer = DayBucketer(calendar: calendar)

        JSONLines.forEachObject(in: data, containingAny: [needle]) { object in
            guard (object["type"] as? String) == "assistant",
                  let message = object["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any],
                  let date = Timestamp.parse(object["timestamp"]) else { return }

            let rawModel = (message["model"] as? String) ?? "unknown"
            if rawModel == "<synthetic>" { return }

            let counts = TokenCounts(
                input: Num.int(usage["input_tokens"]) ?? 0,
                output: Num.int(usage["output_tokens"]) ?? 0,
                cacheRead: Num.int(usage["cache_read_input_tokens"]) ?? 0,
                cacheWrite: Num.int(usage["cache_creation_input_tokens"]) ?? 0
            )
            guard counts.total > 0 else { return }

            // Share one string buffer per model name.
            let model: String
            if let existing = models[rawModel] {
                model = existing
            } else {
                models[rawModel] = rawModel
                model = rawModel
            }

            var key: UInt64?
            if let messageID = message["id"] as? String {
                let requestID = (object["requestId"] as? String) ?? (object["request_id"] as? String) ?? ""
                key = StableHash.fnv1a64("claude|\(messageID)|\(requestID)")
            }

            records.append(UsageRecord(day: bucketer.key(for: date), model: model, tokens: counts, dedupeKey: key))
        }
        return records
    }
}
