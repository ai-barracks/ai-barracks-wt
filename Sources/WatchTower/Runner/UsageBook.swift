import Foundation

/// Keeps the usage of one client call. Nothing here can fail the task: what
/// could not be written is still in the log.
struct UsageBook {
    private let store: TaskStore
    private let id: String
    private let phase: UsagePhase
    private let round: Int
    private let client: Client
    /// The conversation the call goes on with.
    private let resumes: String?
    private let log: URL
    private let from: Int

    /// Before the call starts.
    init(_ store: TaskStore, _ id: String, _ phase: UsagePhase, round: Int, client: Client, resumes: String?) {
        (self.store, self.id, self.phase, self.round, self.client, self.resumes) = (store, id, phase, round, client, resumes)
        log = phase == .work ? store.log(id) : store.gradeLog(id)
        from = UsageLog.size(log)
    }

    /// After it ended, however it did.
    func close(_ events: [UsageEvent]) {
        let isRunning = events.contains { $0.turn == nil && $0.conversation != nil }
        var meter = UsageMeter(conversation: isRunning ? before() : [])
        events.forEach { meter.take($0) }
        UsageLedger.append(UsageEntry(at: .now, phase: phase, round: round, client: client, models: meter.used,
                                      conversation: isRunning ? meter.conversation : nil, from: from, to: UsageLog.size(log)), to: store.ledger(id))
    }

    /// The running total when this call began. The ledger has it only when its
    /// last line is about the call just before this one, or the log it is about is gone.
    private func before() -> [ModelUsage] {
        guard let resumes else { return [] }
        if let last = UsageLedger.read(store.ledger(id)).last(where: { $0.phase == phase }), last.to == from || from < last.to, let total = last.conversation { return total }
        return UsageLog.read(log, upTo: from).conversations[resumes] ?? []
    }
}
