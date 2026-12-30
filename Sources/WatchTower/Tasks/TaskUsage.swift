import Foundation

struct UsageCall: Equatable, Sendable {
    let phase: UsagePhase
    /// nil: read from a log, which does not say.
    let round: Int?
    let client: Client
    let at: Date?
    let models: [ModelUsage]?
}

/// What one task used so far, each call from one source.
struct TaskUsage: Equatable, Sendable {
    var calls: [UsageCall] = []
    /// Codex does not report what its helpers used.
    var hidesHelpers = false

    func models(_ phase: UsagePhase? = nil) -> [ModelUsage] { of(phase).compactMap(\.models).reduce([]) { $0.adding($1) } }
    func tokens(_ phase: UsagePhase? = nil) -> TokenCount { models(phase).tokens }
    func missing(_ phase: UsagePhase? = nil) -> Int { of(phase).filter { $0.models == nil }.count }
    func of(_ phase: UsagePhase?) -> [UsageCall] { calls.filter { phase == nil || $0.phase == phase } }

    /// The ledger first; from the logs only calls that no ledger line covers:
    /// those from before there was a ledger, and one whose line could not be written.
    static func read(_ task: TaskRecord, in store: TaskStore) -> TaskUsage {
        let ledger = UsageLedger.read(store.ledger(task.id))
        let written = ledger.map { UsageCall(phase: $0.phase, round: $0.round, client: $0.client, at: $0.at, models: $0.models) }
        let calls = written + UsagePhase.allCases.flatMap { phase in
            let lines = ledger.filter { $0.phase == phase }, log = phase == .work ? store.log(task.id) : store.gradeLog(task.id)
            return unwritten(UsageLog.read(log, ledger: lines).calls, lines, isBusy: isBusy(task.state, phase))
                .map { UsageCall(phase: phase, round: nil, client: $0.client, at: nil, models: $0.models) }
        }
        return TaskUsage(calls: calls, hidesHelpers: task.spec.client == .codex && task.spec.parallel && calls.contains { $0.phase == .work })
    }

    private static func isBusy(_ state: TaskState, _ phase: UsagePhase) -> Bool { state.phase == (phase == .work ? .running : .grading) }

    /// The last call of a log has no final event while it runs: not missing, not there yet.
    private static func unwritten(_ calls: [LoggedCall], _ ledger: [UsageEntry], isBusy: Bool) -> [LoggedCall] {
        (isBusy && calls.last?.models == nil ? calls.dropLast() : calls[...]).filter { call in !ledger.contains { $0.from <= call.start && call.start < $0.to } }
    }
}
