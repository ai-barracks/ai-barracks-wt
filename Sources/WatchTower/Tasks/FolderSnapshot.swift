import CryptoKit
import Darwin
import Foundation

/// The barrack folder as it was before a task: an APFS clone (instant, no
/// extra space until files change). It is what makes "delete freely inside
/// the folder" safe, and what the list of changed files is compared with —
/// no git needed.
struct FolderSnapshot: Sendable {
    let folder: URL
    let before: URL

    /// Not compared and never undone: history kept by git and aib.
    private static let keptAtRoot: Set<String> = ["sessions", "SESSIONS.md"]
    private static let keptAnywhere: Set<String> = [".git", ".DS_Store"]

    struct Entry: Codable, Equatable, Sendable {
        enum Kind: String, Codable, Sendable { case file, link, directory, other }

        let kind: Kind
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
    }

    /// The changed files and new folders as they were when the task ended.
    struct Ends: Codable, Equatable, Sendable {
        struct File: Codable, Equatable, Sendable { let entry: Entry; let hash: String? }

        var files: [String: File] = [:]
        var folders: [String] = []
    }

    /// false: this disk cannot clone (not APFS, another volume). A copy that
    /// is already there was never recorded as this task's: taken again.
    func take() -> Bool {
        try? FileManager.default.removeItem(at: before)
        return Self.clone(folder, to: before)
    }

    static func clone(_ source: URL, to target: URL) -> Bool {
        clonefile(source.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0
    }

    /// nil when the copy is gone: without it every file would look new.
    /// What cannot be read on either side is left out, not taken for deleted.
    func changes() -> [FileChange]? {
        guard let old = Self.scan(before), let new = Self.scan(folder) else { return nil }
        let hidden = old.unreadable.union(new.unreadable)
        return Set(old.entries.keys).union(new.entries.keys).sorted().compactMap { path in
            guard !hidden.contains(where: { path.hasPrefix($0 + "/") }) else { return nil }
            switch (old.entries[path], new.entries[path]) {
            case let (a?, b?):
                if a.kind == .directory && b.kind == .directory { return nil }
                return isSame(path, a, b) ? nil : FileChange(path: path, kind: .modified)
            case let (a?, nil): return a.kind == .directory ? nil : FileChange(path: path, kind: .deleted)
            case let (nil, b?): return b.kind == .directory ? nil : FileChange(path: path, kind: .added)
            default: return nil
            }
        }
    }

    func ends(of changes: [FileChange]) -> Ends {
        let files = changes.compactMap { change in file(change.path).map { (change.path, $0) } }
        let old = Self.scan(before)?.entries, new = Self.scan(folder)?.entries
        let folders = old.flatMap { old in new?.filter { $0.value.kind == .directory && old[$0.key] == nil }.keys.sorted() } ?? []
        return Ends(files: Dictionary(uniqueKeysWithValues: files), folders: folders)
    }

    /// Puts back what this task changed. A file changed again since then —
    /// by the user or by a later task — is left alone and named.
    func undo(_ changes: [FileChange], ends: Ends) -> UndoResult {
        guard Self.scan(before) != nil else { return UndoResult(restored: 0, skipped: changes.map(\.path)) }
        var restored = 0
        var skipped: [String] = []
        for change in changes {
            let target = folder.appendingPathComponent(change.path)
            // Already back: an undo that broke off is only finished.
            if isInside(target), isBack(change) || (file(change.path) == ends.files[change.path] && putBack(change, at: target)) { restored += 1 }
            else { skipped.append(change.path) }
        }
        // rmdir takes only empty folders.
        for path in ends.folders.sorted(by: { $0.count > $1.count }) where isInside(folder.appendingPathComponent(path)) { rmdir(folder.appendingPathComponent(path).path) }
        return UndoResult(restored: restored, skipped: skipped)
    }

    private func isBack(_ change: FileChange) -> Bool {
        let now = Self.entry(folder.appendingPathComponent(change.path).path)
        guard change.kind != .added else { return now == nil }
        guard let now, let old = Self.entry(before.appendingPathComponent(change.path).path) else { return false }
        return isSame(change.path, old, now)
    }

    private func file(_ path: String) -> Ends.File? {
        let url = folder.appendingPathComponent(path)
        guard let entry = Self.entry(url.path) else { return nil }
        let data = entry.kind == .file ? try? Data(contentsOf: url, options: .mappedIfSafe) : nil
        return Ends.File(entry: entry, hash: data.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() })
    }

    private func putBack(_ change: FileChange, at target: URL) -> Bool {
        let files = FileManager.default
        if change.kind == .added { return unlink(target.path) == 0 }
        let source = before.appendingPathComponent(change.path)
        try? files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = target.deletingLastPathComponent().appendingPathComponent(".aibwt-\(UUID().uuidString.prefix(8))")
        guard Self.clone(source, to: temporary) || (try? files.copyItem(at: source, to: temporary)) != nil else { return false }
        guard rename(temporary.path, target.path) == 0 else {
            try? files.removeItem(at: temporary)
            return false
        }
        return true
    }

    /// The parent, with links followed, is still in this folder.
    private func isInside(_ target: URL) -> Bool {
        var parent = target.deletingLastPathComponent()
        while !FileManager.default.fileExists(atPath: parent.path), parent.path.count > folder.path.count {
            parent.deleteLastPathComponent()
        }
        let root = realPath(folder.path), real = realPath(parent.path)
        return real == root || real.hasPrefix(root + "/")
    }

    private func isSame(_ path: String, _ a: Entry, _ b: Entry) -> Bool {
        guard a.kind == b.kind, a.size == b.size else { return false }
        if a.seconds == b.seconds && a.nanoseconds == b.nanoseconds { return true }
        let old = before.appendingPathComponent(path).path, new = folder.appendingPathComponent(path).path
        if a.kind == .link {
            return (try? FileManager.default.destinationOfSymbolicLink(atPath: old)) == (try? FileManager.default.destinationOfSymbolicLink(atPath: new))
        }
        return FileManager.default.contentsEqual(atPath: old, andPath: new)
    }

    /// Every entry below `root` by relative path, and the folders that could
    /// not be listed. Links are entries, not followed. nil without the root.
    static func scan(_ root: URL) -> (entries: [String: Entry], unreadable: Set<String>)? {
        guard let top = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return nil }
        var entries: [String: Entry] = [:]
        var unreadable: Set<String> = []
        func walk(_ names: [String], prefix: String) {
            for name in names {
                if keptAnywhere.contains(name) || (prefix.isEmpty && keptAtRoot.contains(name)) { continue }
                let path = root.path + "/" + prefix + name
                guard let found = entry(path) else { continue }
                entries[prefix + name] = found
                guard found.kind == .directory else { continue }
                if let inner = try? FileManager.default.contentsOfDirectory(atPath: path) { walk(inner, prefix: prefix + name + "/") }
                else { unreadable.insert(prefix + name) }
            }
        }
        walk(top, prefix: "")
        return (entries, unreadable)
    }

    static func entry(_ path: String) -> Entry? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let kind: Entry.Kind = switch info.st_mode & S_IFMT {
        case S_IFREG: .file
        case S_IFLNK: .link
        case S_IFDIR: .directory
        default: .other
        }
        return Entry(kind: kind, size: kind == .directory ? 0 : Int64(info.st_size),
                     seconds: kind == .directory ? 0 : info.st_mtimespec.tv_sec, nanoseconds: kind == .directory ? 0 : info.st_mtimespec.tv_nsec)
    }
}
