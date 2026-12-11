import Foundation

/// Reads Gemini CLI chat recordings (`~/.gemini/tmp/<project>/chats/session-*.json[l]`).
///
/// Gemini CLI 0.38 and earlier write one JSON document with a `messages`
/// array. Newer builds write JSON Lines whose `$set.messages` records are full
/// snapshots of the conversation. Both are read here; messages are merged by
/// `id`, so a message that appears in many snapshots is counted once, and a
/// message that a later snapshot dropped (a rewind) still counts, because its
/// tokens were spent.
///
/// `tokens.input` is Gemini's `promptTokenCount`, which already includes the
/// cached part, so the cached part is subtracted. Thoughts are billed as
/// output; tool-use prompt tokens as input.
public enum GeminiLogParser {
    public static func parse(data: Data, sessionHint: String, fallbackDate: Date, calendar: Calendar) -> [UsageRecord] {
        var byID: [String: [String: Any]] = [:]
        var order: [String] = []
        var sessionID = sessionHint

        func absorb(_ list: [Any]) {
            for item in list {
                guard let message = item as? [String: Any] else { continue }
                let id = (message["id"] as? String)
                    ?? "\((message["timestamp"] as? String) ?? "")|\((message["type"] as? String) ?? "")"
                if byID[id] == nil { order.append(id) }
                byID[id] = message
            }
        }

        func handle(_ object: [String: Any]) {
            if let sid = object["sessionId"] as? String, !sid.isEmpty { sessionID = sid }
            if let set = object["$set"] as? [String: Any] {
                if let messages = set["messages"] as? [Any] { absorb(messages) }
                for (key, value) in set where key.hasPrefix("messages.") {
                    if let message = value as? [String: Any] { absorb([message]) }
                }
            } else if let messages = object["messages"] as? [Any] {
                absorb(messages)
            } else if object["type"] is String, object["tokens"] != nil || object["id"] != nil {
                absorb([object])
            }
        }

        if let root = (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any] {
            handle(root)
        } else {
            JSONLines.forEachObject(in: data) { handle($0) }
        }

        var bucketer = DayBucketer(calendar: calendar)
        var records: [UsageRecord] = []
        for id in order {
            guard let message = byID[id],
                  (message["type"] as? String) == "gemini",
                  let tokens = message["tokens"] as? [String: Any] else { continue }
            let input = Num.int(tokens["input"]) ?? 0
            let cached = Num.int(tokens["cached"]) ?? 0
            let output = Num.int(tokens["output"]) ?? 0
            let thoughts = Num.int(tokens["thoughts"]) ?? 0
            let tool = Num.int(tokens["tool"]) ?? 0
            let counts = TokenCounts(
                input: max(0, input - cached) + max(0, tool),
                output: max(0, output) + max(0, thoughts),
                cacheRead: max(0, min(cached, input)),
                cacheWrite: 0,
                reasoning: max(0, thoughts)
            )
            guard counts.total > 0 else { continue }
            let date = Timestamp.parse(message["timestamp"]) ?? fallbackDate
            records.append(UsageRecord(
                day: bucketer.key(for: date),
                model: (message["model"] as? String) ?? "gemini",
                tokens: counts,
                dedupeKey: StableHash.fnv1a64("gemini|\(sessionID)|\(id)")
            ))
        }
        return records
    }
}
