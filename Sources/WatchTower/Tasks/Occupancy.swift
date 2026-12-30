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
    init?(_ record: TaskRecord) {
        guard record.state.phase != .queued else { return nil }
        task = record.id
        folder = realPath(record.spec.folder)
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

extension TaskStore {
    /// When the app starts: tasks from before 0.5.0 have no record, and one
    /// carried on by an older runner has an old one. The folder is there even
    /// without tasks: aib then knows that this app keeps records.
    /// false when a record could not be written.
    func fillOccupancy() -> Bool {
        var isComplete = true
        for (folder, records) in Dictionary(grouping: all(), by: { realPath($0.spec.folder) }) {
            // A runner at work writes newer ones: then only add what is missing.
            let lock = FolderLock(folder: folder, in: locks)
            for id in records.map(\.id) {
                guard let record = load(id), let occupancy = Occupancy(record) else { continue }
                if (try? occupancy.write(in: self.occupancy, replacing: lock != nil)) == nil { isComplete = false }
            }
            withExtendedLifetime(lock) {}
        }
        return (try? Occupancy.prepare(occupancy)) != nil && isComplete
    }
}
