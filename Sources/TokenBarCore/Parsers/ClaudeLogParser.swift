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
        var sessionProjects: [String: String] = [:]
        var bucketer = DayBucketer(calendar: calendar)

        JSONLines.forEachObject(in: data, containingAny: [needle]) { object in
            guard (object["type"] as? String) == "assistant",
                  let message = object["message"] as? [String: Any],
                  let usage = message["usage"] as? [String: Any],
                  let date = Timestamp.parse(object["timestamp"]) else { return }

            let rawModel = (message["model"] as? String) ?? "unknown"
            if rawModel == "<synthetic>" { return }

            let written = Num.int(usage["cache_creation_input_tokens"]) ?? 0
            let creation = usage["cache_creation"] as? [String: Any]
            let written1h = min(written, Num.int(creation?["ephemeral_1h_input_tokens"]) ?? 0)
            let counts = TokenCounts(
                input: Num.int(usage["input_tokens"]) ?? 0,
                output: Num.int(usage["output_tokens"]) ?? 0,
                cacheRead: Num.int(usage["cache_read_input_tokens"]) ?? 0,
                cacheWrite: written,
                cacheWrite1h: written1h
            )
            guard counts.total > 0 else { return }

            // Requests priced differently from the model's base rate are
            // filed under a variant of the model name (see PriceBook).
            let rawKey = PriceVariant.key(
                model: rawModel,
                fast: (usage["speed"] as? String) == "fast",
                usOnly: (usage["inference_geo"] as? String) == "us",
                longPrompt: counts.input + counts.cacheRead + counts.cacheWrite > 100_000
                    && PriceVariant.hasLongPromptTier(rawModel)
            )
            // Share one string buffer per model name.
            let model: String
            if let existing = models[rawKey] {
                model = existing
            } else {
                models[rawKey] = rawKey
                model = rawKey
            }

            var key: UInt64?
            if let messageID = message["id"] as? String {
                let requestID = (object["requestId"] as? String) ?? (object["request_id"] as? String) ?? ""
                key = StableHash.fnv1a64("claude|\(messageID)|\(requestID)")
            }

            // Project and session, sharing one string per distinct value.
            func shared(_ value: String?) -> String? {
                guard let value, !value.isEmpty else { return nil }
                if let existing = models[value] { return existing }
                models[value] = value
                return value
            }
            // A session belongs to the folder Claude Code was started in,
            // even when it later works in a subfolder.
            let session = shared(object["sessionId"] as? String)
            var project = shared(object["cwd"] as? String)
            if let session {
                if let first = sessionProjects[session] { project = first } else if let project { sessionProjects[session] = project }
            }
            records.append(UsageRecord(day: bucketer.key(for: date), model: model, tokens: counts, dedupeKey: key,
                                       project: project, session: session))
        }
        return records
    }
}
