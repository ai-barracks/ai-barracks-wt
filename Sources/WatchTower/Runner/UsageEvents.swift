import Foundation

/// The usage fields of the clients' final events.
enum UsageEvents {
    /// `usage` leaves out helpers, `modelUsage` runs on when a conversation is
    /// resumed, `model_usage_since_last_result` (newer versions) does neither.
    static func claude(_ object: [String: Any]) -> UsageEvent? {
        let event = UsageEvent(turn: models(object["model_usage_since_last_result"]), own: (object["usage"] as? [String: Any]).map(own), conversation: models(object["modelUsage"]))
        return event == UsageEvent() ? nil : event
    }

    /// The thread's running total. Its input counts cached tokens too.
    static func codex(_ object: [String: Any]) -> UsageEvent? {
        guard let usage = object["usage"] as? [String: Any] else { return nil }
        let read = number(usage["cached_input_tokens"]), written = number(usage["cache_write_input_tokens"])
        let tokens = TokenCount(input: max(0, number(usage["input_tokens"]) - read - written), cacheWriteUnknown: written, cacheRead: read, output: number(usage["output_tokens"]))
        return UsageEvent(conversation: [ModelUsage(model: nil, tokens: tokens)])
    }

    private static func own(_ usage: [String: Any]) -> TokenCount {
        let kinds = usage["cache_creation"] as? [String: Any] ?? [:]
        return count(input: usage["input_tokens"], written: usage["cache_creation_input_tokens"], for5m: kinds["ephemeral_5m_input_tokens"], for1h: kinds["ephemeral_1h_input_tokens"],
                     read: usage["cache_read_input_tokens"], output: usage["output_tokens"])
    }

    private static func models(_ value: Any?) -> [ModelUsage]? {
        (value as? [String: Any])?.sorted { $0.key < $1.key }.map { name, value in
            let usage = value as? [String: Any] ?? [:]
            return ModelUsage(model: plain(name), tokens: count(input: usage["inputTokens"], written: usage["cacheCreationInputTokens"], for5m: usage["cacheCreationEphemeral5mInputTokens"],
                                                               for1h: usage["cacheCreationEphemeral1hInputTokens"], read: usage["cacheReadInputTokens"], output: usage["outputTokens"]))
        }
    }

    private static func count(input: Any?, written: Any?, for5m: Any?, for1h: Any?, read: Any?, output: Any?) -> TokenCount {
        let short = number(for5m), long = number(for1h)
        return TokenCount(input: number(input), cacheWrite5m: short, cacheWrite1h: long, cacheWriteUnknown: max(0, number(written) - short - long), cacheRead: number(read), output: number(output))
    }

    /// Never so large that adding up many overflows.
    private static func number(_ value: Any?) -> Int {
        guard let value = (value as? NSNumber)?.doubleValue, value > 0 else { return 0 }
        return Int(min(value, Double(TokenCount.most)))
    }

    /// A name goes into a file and a terminal: one short line.
    private static func plain(_ name: String) -> String { String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.properties.generalCategory != .control }.prefix(80))) }
}
