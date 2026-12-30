import Foundation

/// Tokens as the clients report them, each kind once: `input` is only what was
/// neither read from a cache nor written to one.
struct TokenCount: Codable, Equatable, Sendable {
    var input = 0
    var cacheWrite5m = 0
    var cacheWrite1h = 0
    /// Written to a cache; the client does not say for how long.
    var cacheWriteUnknown = 0
    var cacheRead = 0
    var output = 0

    var cacheWrite: Int { cacheWrite5m + cacheWrite1h + cacheWriteUnknown }
    var total: Int { input + cacheWrite + cacheRead + output }

    /// No call uses more, and adding up many of these does not overflow.
    static let most = 1_000_000_000_000
    var isPlausible: Bool { [input, cacheWrite5m, cacheWrite1h, cacheWriteUnknown, cacheRead, output].allSatisfy { (0...Self.most).contains($0) } }

    static func + (a: TokenCount, b: TokenCount) -> TokenCount {
        TokenCount(input: a.input + b.input, cacheWrite5m: a.cacheWrite5m + b.cacheWrite5m, cacheWrite1h: a.cacheWrite1h + b.cacheWrite1h,
                   cacheWriteUnknown: a.cacheWriteUnknown + b.cacheWriteUnknown, cacheRead: a.cacheRead + b.cacheRead, output: a.output + b.output)
    }

    /// At least as much of every kind.
    func covers(_ other: TokenCount) -> Bool {
        input >= other.input && cacheWrite >= other.cacheWrite && cacheRead >= other.cacheRead && output >= other.output
    }

    /// What was added to a running total. nil: it is not the same total going on.
    func since(_ before: TokenCount) -> TokenCount? {
        guard covers(before) else { return nil }
        var added = TokenCount(input: input - before.input, cacheWrite5m: cacheWrite5m - before.cacheWrite5m, cacheWrite1h: cacheWrite1h - before.cacheWrite1h,
                               cacheWriteUnknown: cacheWriteUnknown - before.cacheWriteUnknown, cacheRead: cacheRead - before.cacheRead, output: output - before.output)
        // One of the two totals did not say for how long.
        if min(added.cacheWrite5m, added.cacheWrite1h, added.cacheWriteUnknown) < 0 {
            (added.cacheWrite5m, added.cacheWrite1h, added.cacheWriteUnknown) = (0, 0, cacheWrite - before.cacheWrite)
        }
        return added
    }
}

struct ModelUsage: Codable, Equatable, Sendable {
    /// nil: the client does not say (Codex).
    var model: String?
    var tokens: TokenCount
}

extension [ModelUsage] {
    var tokens: TokenCount { map(\.tokens).reduce(TokenCount(), +) }

    func adding(_ others: [ModelUsage]) -> [ModelUsage] {
        others.reduce(self) { sum, other in
            guard sum.contains(where: { $0.model == other.model }) else { return sum + [other] }
            return sum.map { $0.model == other.model ? ModelUsage(model: $0.model, tokens: $0.tokens + other.tokens) : $0 }
        }
    }

    /// nil when this is not `before` with more added.
    func since(_ before: [ModelUsage]) -> [ModelUsage]? {
        guard before.allSatisfy({ old in contains { $0.model == old.model && $0.tokens.covers(old.tokens) } }) else { return nil }
        return compactMap { now in
            let old = before.first { $0.model == now.model }?.tokens ?? TokenCount()
            return now.tokens.since(old).map { ModelUsage(model: now.model, tokens: $0) }
        }.filter { $0.tokens.total > 0 }
    }
}

/// The usage in one final event of a client. Which of these are there depends
/// on the client and its version (docs/DESIGN.md, "토큰 사용량").
struct UsageEvent: Equatable, Sendable {
    /// Of this turn alone, helpers included.
    var turn: [ModelUsage]?
    /// Of this turn alone, without helpers.
    var own: TokenCount?
    /// Of the whole conversation so far, earlier calls included.
    var conversation: [ModelUsage]?
}

/// Turns the final events of one call into what that call used.
struct UsageMeter: Equatable, Sendable {
    /// The conversation's running total, as last reported.
    var conversation: [ModelUsage] = []
    /// nil until a final event came: not recorded, which is not zero.
    private(set) var used: [ModelUsage]?

    mutating func take(_ event: UsageEvent) {
        guard let turn = event.turn ?? added(event) else { return }
        used = (used ?? []).adding(turn)
        if let total = event.conversation, !total.isEmpty { conversation = total }
    }

    /// From the running total, which starts over in some cases (a new
    /// conversation, a version that does not carry it on). Then the difference
    /// cannot hold what the turn itself is known to have used.
    private func added(_ event: UsageEvent) -> [ModelUsage]? {
        guard let total = event.conversation, !total.isEmpty else { return event.own.map { [ModelUsage(model: nil, tokens: $0)] } }
        guard let added = total.since(conversation), event.own.map(added.tokens.covers) ?? true else { return total }
        return added
    }
}
