import Darwin
import Foundation

/// `occupancy/<task-id>.json`: which folder a task uses, for programs outside
/// this app. aib leaves such a folder out of its automatic commit and push.
/// The form is a contract (docs/DESIGN.md).
struct Occupancy: Encodable, Equatable, Sendable {
    let task: String
    let folder: String
    let phase: Phase
    /// Unix seconds, once the task is over.
    let endedAt: Int?

    /// nil while the task only waits for its turn.
    /// `written`: the folder in the record there is. What a finished task left
    /// is where it worked, wherever a link leads by now.
    init?(_ record: TaskRecord, written: String? = nil) {
        guard record.state.phase != .queued else { return nil }
        task = record.id
        folder = record.state.phase.isTerminal ? written ?? realPath(record.spec.folder) : realPath(record.spec.folder)
        phase = record.state.phase
        endedAt = phase.isTerminal ? record.state.endedAt.map { Int($0.timeIntervalSince1970) } : nil
    }

    private enum CodingKeys: String, CodingKey { case schema, task, folder, phase, endedAt = "ended_at" }

    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(1, forKey: .schema)
        try values.encode(task, forKey: .task)
        try values.encode(folder, forKey: .folder)
        try values.encode(phase, forKey: .phase)
        // Written as null too: a reader need not tell missing from unknown.
        try values.encode(endedAt, forKey: .endedAt)
    }

    static func file(_ id: String, in directory: URL) -> URL { directory.appendingPathComponent(id + ".json") }

    static func prepare(_ directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// Whole and 0600 from the first moment it can be seen. Without
    /// `replacing`, one that is there already stays.
    func write(in directory: URL, replacing: Bool = true) throws {
        try Self.prepare(directory)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        let new = directory.appendingPathComponent(".\(task)-\(UUID().uuidString).tmp")
        let descriptor = open(new.path, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw Self.failure() }
        defer { unlink(new.path) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
        guard renamex_np(new.path, Self.file(task, in: directory).path, replacing ? 0 : UInt32(RENAME_EXCL)) != 0 else { return }
        if replacing || errno != EEXIST { throw Self.failure() }
    }

    private static func failure() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}

/// What is read back of a record.
private struct WrittenOccupancy: Decodable {
    let folder: String?
    let phase: String?
}

extension TaskStore {
    private func written(_ id: String) -> WrittenOccupancy? {
        (try? Data(contentsOf: Occupancy.file(id, in: occupancy))).flatMap { try? JSONDecoder().decode(WrittenOccupancy.self, from: $0) }
    }

    func publish(_ record: TaskRecord, replacing: Bool = true) throws {
        try Occupancy(record, written: written(record.id)?.folder)?.write(in: occupancy, replacing: replacing)
    }

    /// A state that a runner before 0.6.0 saved, or whose record was lost:
    /// the record follows it.
    func catchUpOccupancy(_ record: TaskRecord) {
        guard record.state.phase != .queued, written(record.id)?.phase != record.state.phase.rawValue else { return }
        try? publish(record)
    }

    /// A task that began and whose spec cannot be read: nobody knows its
    /// folder. aib takes a record without one as "unknown" and holds back.
    private func publishUnknown() -> Bool {
        guard FileManager.default.fileExists(atPath: tasks.path) else { return true }
        guard let ids = try? FileManager.default.contentsOfDirectory(atPath: tasks.path) else { return false }
        var isComplete = true
        for id in ids where load(id) == nil && FileManager.default.fileExists(atPath: directory(id).appendingPathComponent("state.json").path) {
            let file = Occupancy.file(id, in: occupancy)
            guard !FileManager.default.fileExists(atPath: file.path) else { continue }
            let unknown = Data(#"{"ended_at":null,"folder":null,"phase":"unknown","schema":1}"#.utf8)
            do {
                try Occupancy.prepare(occupancy)
                try unknown.write(to: file, options: .atomic)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            } catch { isComplete = false }
        }
        return isComplete
    }

    /// When the app starts: tasks from before 0.6.0 have no record, and one
    /// carried on by an older runner has an old one. The folder is there even
    /// without tasks: aib then knows that this app keeps records.
    /// false when a record could not be written.
    func fillOccupancy() -> Bool {
        var isComplete = publishUnknown()
        for (folder, records) in Dictionary(grouping: all(), by: { realPath($0.spec.folder) }) {
            // A runner at work writes newer ones: then only add what is missing.
            let lock = FolderLock(folder: folder, in: locks)
            for id in records.map(\.id) {
                guard let record = load(id) else { continue }
                if (try? publish(record, replacing: lock != nil)) == nil { isComplete = false }
            }
            withExtendedLifetime(lock) {}
        }
        return (try? Occupancy.prepare(occupancy)) != nil && isComplete
    }
}
