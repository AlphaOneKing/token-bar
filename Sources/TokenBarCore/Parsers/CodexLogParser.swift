import Foundation

/// A rate-limit snapshot that Codex writes into its session logs with every
/// `token_count` event. It is only as fresh as the last time Codex was used.
public struct CodexRateLimitSnapshot: Sendable, Hashable {
    public struct Window: Sendable, Hashable {
        public var usedPercent: Double
        public var windowMinutes: Int?
        public var resetsAt: Date?
    }

    public var primary: Window?
    public var secondary: Window?
    public var planType: String?
    public var observedAt: Date

    public init?(json: [String: Any], observedAt: Date) {
        func window(_ key: String) -> Window? {
            guard let w = json[key] as? [String: Any], let used = Num.double(w["used_percent"]) else { return nil }
            var resets = Timestamp.parse(w["resets_at"])
            if resets == nil, let seconds = Num.double(w["resets_in_seconds"]) {
                resets = observedAt.addingTimeInterval(seconds)
            }
            return Window(usedPercent: used, windowMinutes: Num.int(w["window_minutes"]), resetsAt: resets)
        }
        let p = window("primary")
        let s = window("secondary")
        guard p != nil || s != nil else { return nil }
        primary = p
        secondary = s
        planType = json["plan_type"] as? String
        self.observedAt = observedAt
    }

    /// Converts the snapshot to quota rows. A window whose reset time has
    /// passed is shown as reset (0% used).
    public func quotaInfo(now: Date = Date()) -> QuotaInfo {
        var windows: [QuotaWindow] = []
        for (id, maybeWindow) in [("primary", primary), ("secondary", secondary)] {
            guard let w = maybeWindow else { continue }
            let expired = (w.resetsAt.map { $0 <= now }) ?? false
            windows.append(QuotaWindow(
                id: id,
                label: QuotaWindow.label(minutes: w.windowMinutes),
                usedPercent: expired ? 0 : w.usedPercent,
                resetsAt: expired ? nil : w.resetsAt
            ))
        }
        let f = DateFormatter()
        f.dateFormat = "M月d日 HH:mm"
        return QuotaInfo(
            agent: .codex,
            plan: CodexPlan.displayName(raw: planType),
            windows: windows,
            fetchedAt: observedAt,
            sourceNote: "来自本地日志（\(f.string(from: observedAt))）"
        )
    }
}

/// Reads Codex CLI rollout logs (`~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl`).
///
/// Token usage comes from `event_msg` lines whose payload type is
/// `token_count`: `info.last_token_usage` is the usage of one turn and
/// `info.total_token_usage` the running session total. Codex re-emits the same
/// event at times; an event whose running total did not change is skipped.
/// The model name is taken from the latest `turn_context` line.
public enum CodexLogParser {
    public struct Result: Sendable {
        public var records: [UsageRecord]
        public var latestRateLimits: CodexRateLimitSnapshot?
    }

    static let needles = [Data("token_count".utf8), Data("turn_context".utf8), Data("session_meta".utf8)]

    public static func parse(data: Data, calendar: Calendar, fallbackDate: Date = Date()) -> Result {
        var records: [UsageRecord] = []
        var latest: CodexRateLimitSnapshot?
        var model = "unknown"
        var cwd: String?
        var session: String?
        var previousTotals: [String: Int]?
        var bucketer = DayBucketer(calendar: calendar)

        JSONLines.forEachObject(in: data, containingAny: needles) { object in
            guard let payload = object["payload"] as? [String: Any] else { return }
            let type = object["type"] as? String
            let date = Timestamp.parse(object["timestamp"])

            if type == "session_meta" {
                if let c = payload["cwd"] as? String, !c.isEmpty { cwd = c }
                session = (payload["id"] as? String) ?? (payload["session_id"] as? String) ?? session
                return
            }
            if type == "turn_context" {
                if let c = payload["cwd"] as? String, !c.isEmpty { cwd = c }
                if let m = payload["model"] as? String, !m.isEmpty { model = m }
                return
            }
            guard type == "event_msg", (payload["type"] as? String) == "token_count" else { return }

            if let limits = payload["rate_limits"] as? [String: Any],
               let snapshot = CodexRateLimitSnapshot(json: limits, observedAt: date ?? fallbackDate) {
                if latest == nil || snapshot.observedAt >= latest!.observedAt {
                    latest = snapshot
                }
            }

            let info = payload["info"] as? [String: Any]
            let totalDict = info?["total_token_usage"] as? [String: Any]
            var lastDict = info?["last_token_usage"] as? [String: Any]
            if lastDict == nil, info == nil, payload["input_tokens"] != nil {
                // Older Codex builds put the counts directly in the payload.
                lastDict = payload
            }

            var usage: [String: Int]?
            if let totalDict {
                let totals = intValues(totalDict)
                if let previous = previousTotals, previous == totals { return }
                if let lastDict {
                    usage = intValues(lastDict)
                } else if let previous = previousTotals {
                    usage = totals.merging(previous) { current, old in current - old }
                } else {
                    usage = totals
                }
                previousTotals = totals
            } else if let lastDict {
                usage = intValues(lastDict)
            }
            guard let u = usage else { return }

            let input = u["input_tokens"] ?? 0
            let cached = u["cached_input_tokens"] ?? 0
            let cacheWrite = u["cache_write_input_tokens"] ?? 0
            let output = u["output_tokens"] ?? 0
            let reasoning = u["reasoning_output_tokens"] ?? 0
            // OpenAI counts cached tokens inside input_tokens; newer Codex
            // builds also report cache_write_input_tokens, likewise a part of
            // input_tokens (total_tokens is still input + output).
            let cacheRead = max(0, min(cached, input))
            let written = max(0, min(cacheWrite, input - cacheRead))
            let counts = TokenCounts(
                input: max(0, input - cacheRead - written),
                output: max(0, output),
                cacheRead: cacheRead,
                cacheWrite: written,
                reasoning: max(0, reasoning)
            )
            guard counts.total > 0 else { return }
            // gpt-5.5 bills requests with more than 272K input tokens at a
            // higher rate; they are filed under a long-prompt variant.
            let key = PriceVariant.key(model: model, longPrompt: input > 272_000 && PriceVariant.hasLongPromptTier(model))
            records.append(UsageRecord(day: bucketer.key(for: date ?? fallbackDate), model: key, tokens: counts, dedupeKey: nil,
                                       project: cwd, session: session))
        }
        return Result(records: records, latestRateLimits: latest)
    }

    static func intValues(_ dict: [String: Any]) -> [String: Int] {
        var out: [String: Int] = [:]
        for (k, v) in dict {
            if let i = Num.int(v) { out[k] = i }
        }
        return out
    }
}

extension CodexRateLimitSnapshot.Window: Codable {}
extension CodexRateLimitSnapshot: Codable {}
