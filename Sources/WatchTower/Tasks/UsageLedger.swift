import Foundation

enum UsagePhase: String, Codable, CaseIterable, Sendable {
    case work, grading
    var label: String { self == .work ? "일" : "채점" }
}

/// One finished client call, one line of `usage.jsonl`. Numbers and names only.
struct UsageEntry: Codable, Equatable, Sendable {
    var version = 1
    let at: Date
    let phase: UsagePhase
    let round: Int
    let client: Client
    /// nil: the call ended without saying what it used.
    let models: [ModelUsage]?
    /// The running total a next call has to be compared with, when the client
    /// gives only that.
    let conversation: [ModelUsage]?
    /// The bytes this call wrote to its log (log.jsonl or grade.jsonl): what the
    /// ledger has is not read from the log again.
    let from: Int
    let to: Int
}

enum UsageLedger {
    /// One write at the end of the file. A line that was cut off spoils itself
    /// and the next one; both calls are then read from the log.
    @discardableResult
    static func append(_ entry: UsageEntry, to file: URL) -> Bool {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        guard let line = try? encoder.encode(entry) + Data([0x0A]) else { return false }
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        return line.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) } == line.count
    }

    static func read(_ file: URL) -> [UsageEntry] {
        guard let data = try? Data(contentsOf: file) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(UsageEntry.self, from: $0) }
            .filter { $0.version == 1 && (($0.models ?? []) + ($0.conversation ?? [])).allSatisfy(\.tokens.isPlausible) }
    }
}
