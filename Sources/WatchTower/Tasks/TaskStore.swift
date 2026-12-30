import CryptoKit
import Foundation

/// What the user tells a running or waiting task. One file each; the runner
/// takes it in once and deletes it.
struct TaskMessage: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable { case answer, stop, resume, undo }

    let kind: Kind
    var decision: String?
    var text: String?
    /// With an approved command: same kind of command again in this task.
    var always: Bool?
    var at: Date = .now
}

struct TaskRecord: Equatable, Sendable, Identifiable {
    let spec: TaskSpec
    let state: TaskState
    var id: String { spec.id }
}

/// `tasks/<id>/`: spec.json (app, once), state.json (runner), inbox/ (app →
/// runner), before/ (the folder as it was), log.jsonl (the client's events),
/// grade.jsonl (the grader's), usage.jsonl (tokens per call, `UsageLedger`).
/// Private to the user (0700): it holds a copy of the barrack.
struct TaskStore: Sendable {
    let root: URL
    /// For what every build and aib must see: `occupancy/` and `locks/`.
    let shared: URL

    init(root: URL, shared: URL? = nil) {
        self.root = root
        self.shared = shared ?? root
    }

    static var standard: TaskStore {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        // The dev build and a bare binary keep their own tasks.
        let name = Bundle.main.bundleIdentifier == TowerInfo.releaseID ? "aibwt" : "aibwt-dev"
        let override = ProcessInfo.processInfo.environment["AIBWT_HOME"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        return TaskStore(root: override ?? support.appendingPathComponent(name, isDirectory: true),
                         shared: override ?? support.appendingPathComponent("aibwt", isDirectory: true))
    }

    var occupancy: URL { shared.appendingPathComponent("occupancy", isDirectory: true) }
    var locks: URL { shared.appendingPathComponent("locks", isDirectory: true) }

    var tasks: URL { root.appendingPathComponent("tasks", isDirectory: true) }
    func directory(_ id: String) -> URL { tasks.appendingPathComponent(id, isDirectory: true) }
    func snapshot(_ id: String) -> URL { directory(id).appendingPathComponent("before", isDirectory: true) }
    /// The folder just before an undo.
    func undone(_ id: String) -> URL { directory(id).appendingPathComponent("after", isDirectory: true) }
    /// Where the check and the grader run: gone again after each grading.
    func gradeCopy(_ id: String) -> URL { directory(id).appendingPathComponent("grade", isDirectory: true) }
    func gradeBefore(_ id: String) -> URL { directory(id).appendingPathComponent("grade-before", isDirectory: true) }
    func log(_ id: String) -> URL { directory(id).appendingPathComponent("log.jsonl") }
    func gradeLog(_ id: String) -> URL { directory(id).appendingPathComponent("grade.jsonl") }
    func ledger(_ id: String) -> URL { directory(id).appendingPathComponent("usage.jsonl") }
    private func inbox(_ id: String) -> URL { directory(id).appendingPathComponent("inbox", isDirectory: true) }

    func create(_ spec: TaskSpec) throws {
        let private700: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: private700)
        try FileManager.default.createDirectory(at: inbox(spec.id), withIntermediateDirectories: true, attributes: private700)
        try write(spec, to: directory(spec.id).appendingPathComponent("spec.json"))
    }

    /// Done only when the public record is written too: no agent starts in a
    /// folder that others take for free. A task put back in the queue keeps the
    /// record of its last end, whose files are still there.
    func save(_ state: TaskState, of id: String) throws {
        guard let spec = read(TaskSpec.self, directory(id).appendingPathComponent("spec.json")) else { throw CocoaError(.fileReadCorruptFile) }
        var state = state
        let now = Date()
        state.updatedAt = now
        // Still ahead when the client gave it (`AgentProcess`). A limit that ended
        // since then is over, not unknown (`RunnerNeed.goesOnAt`).
        if state.phase == .paused, let end = state.resumeAt { state.resumeAt = max(end, now.addingTimeInterval(1)) }
        // The end is dated once, at the first save of it.
        if state.phase.isTerminal, state.endedAt == nil { state.endedAt = now }
        // Taken before the state says so, let go after: whichever fails, the
        // folder is never shown as free while the task has it.
        let record = TaskRecord(spec: spec, state: state)
        if !state.phase.isTerminal { try publish(record) }
        try write(state, to: directory(id).appendingPathComponent("state.json"))
        if state.phase.isTerminal { try publish(record) }
    }

    /// nil when the spec is missing or unreadable. A task without a state
    /// has not been picked up yet.
    func load(_ id: String) -> TaskRecord? {
        guard let spec = read(TaskSpec.self, directory(id).appendingPathComponent("spec.json")) else { return nil }
        let file = directory(id).appendingPathComponent("state.json")
        guard FileManager.default.fileExists(atPath: file.path) else { return TaskRecord(spec: spec, state: TaskState()) }
        guard let state = read(TaskState.self, file) else {
            // Never start over on files a half-known task already changed.
            var broken = TaskState()
            broken.phase = .paused
            broken.isUnreadable = true
            broken.hasSnapshot = FileManager.default.fileExists(atPath: snapshot(id).path)
            broken.now = "이 일감의 상태를 읽지 못해 이어 할 수 없습니다. 중지한 뒤 바뀐 파일을 확인해 주세요."
            return TaskRecord(spec: spec, state: broken)
        }
        return TaskRecord(spec: spec, state: state)
    }

    /// Oldest first (ids start with the time).
    func all() -> [TaskRecord] {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: tasks.path)) ?? []
        return ids.sorted().compactMap(load)
    }

    func send(_ message: TaskMessage, to id: String) throws {
        let stamp = String(format: "%020.6f", message.at.timeIntervalSince1970)
        try write(message, to: inbox(id).appendingPathComponent("\(stamp)-\(UUID().uuidString.prefix(8)).json"))
    }

    func hasMail(_ id: String) -> Bool { !letters(id).isEmpty }

    /// The waiting messages, oldest first. They stay until `discard`: the
    /// runner deletes one only after the state it led to is saved.
    func mail(_ id: String) -> [(file: URL, message: TaskMessage)] {
        letters(id).compactMap { file in
            // Unreadable now may be readable later; damaged stays damaged.
            guard let data = try? Data(contentsOf: file) else { return nil }
            guard let message = try? JSONDecoder().decode(TaskMessage.self, from: data) else {
                try? FileManager.default.moveItem(at: file, to: file.deletingPathExtension().appendingPathExtension("bad"))
                return nil
            }
            return (file, message)
        }
    }

    func discard(_ files: [URL]) { files.forEach { try? FileManager.default.removeItem(at: $0) } }

    /// The task on screen may be a second old: one that goes on is not
    /// deleted under its runner. Mail first: it is only thrown away after the
    /// state it led to is saved. The record goes first too: without the task
    /// nobody would take it away.
    func remove(_ id: String) throws {
        guard !hasMail(id), load(id)?.state.phase.isTerminal ?? true else { throw RemoveError.goesOn }
        let record = Occupancy.file(id, in: occupancy)
        if FileManager.default.fileExists(atPath: record.path) { try FileManager.default.removeItem(at: record) }
        try FileManager.default.removeItem(at: directory(id))
    }

    private func letters(_ id: String) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: inbox(id), includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    private func write(_ value: some Encodable, to file: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(value).write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    private func read<T: Decodable>(_ type: T.Type, _ file: URL) -> T? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}

enum RemoveError: LocalizedError {
    case goesOn

    var errorDescription: String? { "다시 시작한 일감입니다." }
}

/// One runner per real folder, whichever app or build started it.
final class FolderLock {
    private let descriptor: Int32

    /// nil when another runner has it. The kernel drops it with the process.
    init?(folder: String, in directory: URL = FolderLock.shared) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = open(Self.file(folder, in: directory).path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard file >= 0 else { return nil }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else { close(file); return nil }
        descriptor = file
    }

    deinit { close(descriptor) }

    static func isHeld(_ folder: String, in directory: URL = FolderLock.shared) -> Bool {
        FileManager.default.fileExists(atPath: file(folder, in: directory).path) && FolderLock(folder: folder, in: directory) == nil
    }

    static var shared: URL { TaskStore.standard.locks }

    private static func file(_ folder: String, in directory: URL) -> URL {
        let hash = SHA256.hash(data: Data(realPath(folder).utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(hash + ".lock")
    }
}

/// The folder without symlinks, `..` and case differences.
func realPath(_ path: String) -> String {
    guard let resolved = realpath(path, nil) else { return URL(fileURLWithPath: path).standardizedFileURL.path }
    defer { free(resolved) }
    return String(cString: resolved)
}
