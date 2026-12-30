import Foundation

/// A client call as its events tell it.
struct LoggedCall: Equatable, Sendable {
    /// Where in the log it begins.
    let start: Int
    let client: Client
    let models: [ModelUsage]?
}

/// Reads usage out of log.jsonl and grade.jsonl. Both only grow: later rounds
/// are added at the end.
enum UsageLog {
    static func size(_ file: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber)?.intValue ?? 0
    }

    /// The calls in order, and each conversation's running total after them.
    /// What `ledger` covers is a call of its own, even when its first line is lost.
    static func read(_ file: URL, upTo end: Int = .max, ledger: [UsageEntry] = []) -> (calls: [LoggedCall], conversations: [String: [ModelUsage]]) {
        guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return ([], [:]) }
        var reading = Reading(ledger: ledger)
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return }
            let count = min(end, bytes.count)
            var start = 0
            while start < count {
                let length = memchr(base + start, 0x0A, count - start).map { $0 - UnsafeMutableRawPointer(mutating: base + start) } ?? count - start
                let line = UnsafeRawBufferPointer(start: base + start, count: length)
                if mayMatter(line) { reading.take(String(decoding: line, as: UTF8.self), at: start) }
                start += length + 1
            }
        }
        return (reading.calls, reading.conversations)
    }

    /// Most lines are messages and tool output: only a few are worth parsing.
    /// Quotes inside such text are escaped, so these do not match there.
    private static func mayMatter(_ line: UnsafeRawBufferPointer) -> Bool {
        ["\"result\"", "\"init\"", "\"thread.started\"", "\"turn.completed\""].contains { (word: StaticString) in
            memmem(line.baseAddress, line.count, word.utf8Start, word.utf8CodeUnitCount) != nil
        }
    }

    private struct Reading {
        let ledger: [UsageEntry]
        var calls: [LoggedCall] = []
        var conversations: [String: [ModelUsage]] = [:]
        private var session = ""
        private var meter = UsageMeter()

        init(ledger: [UsageEntry]) { self.ledger = ledger }

        private func line(at place: Int) -> Int? { ledger.firstIndex { $0.from <= place && place < $0.to } }

        /// grade.jsonl holds both clients' events; no event belongs to both.
        mutating func take(_ line: String, at start: Int) {
            for client in Client.allCases {
                guard let event = ClientEvents.parse(line, from: client), event.isStart || event.usage != nil else { continue }
                if event.isStart || calls.last?.client != client || calls.last.map({ self.line(at: $0.start) != self.line(at: start) }) ?? true {
                    session = event.session ?? (event.isStart ? "" : session)
                    meter = UsageMeter(conversation: conversations[session] ?? [])
                    calls.append(LoggedCall(start: start, client: client, models: nil))
                }
                guard let usage = event.usage, let call = calls.last else { return }
                meter.take(usage)
                conversations[session] = meter.conversation
                calls[calls.count - 1] = LoggedCall(start: call.start, client: client, models: meter.used)
                return
            }
        }
    }
}
