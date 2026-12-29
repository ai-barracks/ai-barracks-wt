import Foundation

/// `WatchTower --runner <folder>`: takes the folder's tasks one after
/// another and ends when nothing can go on without the user. It is a
/// process of its own, so closing the app does not stop the work.
final class TaskRunner {
    private let store: TaskStore
    private let folder: String
    private let program: String
    private static let keepSnapshots: TimeInterval = 14 * 24 * 3600

    init(store: TaskStore, folder: String, program: String) {
        self.store = store
        self.folder = realPath(folder)
        self.program = program
    }

    static func main(folder: String, program: String) async -> Int32 {
        guard let lock = await acquire(folder) else { return 0 }
        await UserShell.resolve()
        let awake = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled, .suddenTerminationDisabled], reason: "맡긴 일감을 진행하는 중")
        TaskRunner(store: .standard, folder: folder, program: program).drain()
        ProcessInfo.processInfo.endActivity(awake)
        withExtendedLifetime(lock) {}
        return 0
    }

    /// Another runner may be about to end: it would miss what was just sent.
    private static func acquire(_ folder: String) async -> FolderLock? {
        for _ in 0..<8 {
            if let lock = FolderLock(folder: folder) { return lock }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return nil
    }

    func drain() {
        removeOldSnapshots(); removeGradeCopies()
        // A task whose state cannot be saved would be picked again forever.
        while let id = pick(), let run = TaskRun(id: id, store: store, program: program), run.go() {}
    }

    private func mine() -> [TaskRecord] { store.all().filter { realPath($0.spec.folder) == folder } }

    /// The next task that can move, after taking in what the user sent.
    private func pick() -> String? {
        for record in mine() where store.hasMail(record.id) {
            guard TaskRun(id: record.id, store: store, program: program)?.readMail() != false else { return nil }
        }
        let records = mine()
        if let holder = records.first(where: { $0.state.phase.holdsFolder }) {
            for record in records where store.hasMail(record.id) { TaskRun(id: record.id, store: store, program: program)?.refuseUndo() }
            return holder.state.phase == .paused || !holder.state.open.isEmpty ? nil : holder.id
        }
        for record in records where record.state.phase.isTerminal { TaskRun(id: record.id, store: store, program: program)?.undoIfAsked() }
        return records.first { $0.state.phase == .queued }?.id
    }

    /// Left by a runner that died while grading. This one holds the folder:
    /// nobody is grading in them now.
    private func removeGradeCopies() {
        for record in mine() { [store.gradeCopy(record.id), store.gradeBefore(record.id)].forEach { try? FileManager.default.removeItem(at: $0) } }
    }

    private func removeOldSnapshots() {
        for record in mine() where record.state.phase.isTerminal && record.state.hasSnapshot {
            guard let ended = record.state.endedAt, Date().timeIntervalSince(ended) > Self.keepSnapshots else { continue }
            var state = record.state
            state.hasSnapshot = false
            try? FileManager.default.removeItem(at: store.snapshot(record.id))
            try? FileManager.default.removeItem(at: store.undone(record.id))
            try? store.save(state, of: record.id)
        }
    }
}

/// Is a runner needed for this folder? The app asks every few seconds, so a
/// message that arrived while a runner was ending is not lost.
enum RunnerNeed {
    /// Paused by a limit whose end is known and has come. An end that was
    /// already past when it was given is not trusted: it would loop.
    static func goesOnAt(_ state: TaskState) -> Date? {
        guard state.phase == .paused, let at = state.resumeAt, let paused = state.updatedAt, at > paused else { return nil }
        return at
    }

    static func canGoOn(_ state: TaskState, now: Date) -> Bool {
        guard let at = goesOnAt(state) else { return false }
        return now.timeIntervalSince(at) > 60
    }

    static func folders(_ records: [TaskRecord], hasMail: (String) -> Bool) -> Set<String> {
        Set(Dictionary(grouping: records) { realPath($0.spec.folder) }.compactMap { folder, tasks in
            if tasks.contains(where: { hasMail($0.id) }) { return folder }
            if let holder = tasks.first(where: { $0.state.phase.holdsFolder }) {
                return holder.state.phase == .paused || !holder.state.open.isEmpty ? nil : folder
            }
            return tasks.contains { $0.state.phase == .queued } ? folder : nil
        })
    }
}
