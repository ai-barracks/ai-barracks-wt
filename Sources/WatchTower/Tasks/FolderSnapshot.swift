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

    /// The changed paths as they were when the task ended.
    typealias Ends = [String: Entry]

    /// false: this disk cannot clone (not APFS, another volume).
    func take() -> Bool {
        guard !FileManager.default.fileExists(atPath: before.path) else { return true }
        return Self.clone(folder, to: before)
    }

    static func clone(_ source: URL, to target: URL) -> Bool {
        clonefile(source.path, target.path, UInt32(CLONE_NOFOLLOW)) == 0
    }

    func changes() -> [FileChange] {
        let old = Self.entries(of: before), new = Self.entries(of: folder)
        return Set(old.keys).union(new.keys).sorted().compactMap { path in
            switch (old[path], new[path]) {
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
        Dictionary(uniqueKeysWithValues: changes.compactMap { change in
            Self.entry(folder.appendingPathComponent(change.path).path).map { (change.path, $0) }
        })
    }

    /// Puts back what this task changed. A file changed again since then —
    /// by the user or by a later task — is left alone and named.
    func undo(_ changes: [FileChange], ends: Ends) -> UndoResult {
        var restored = 0
        var skipped: [String] = []
        for change in changes {
            let target = folder.appendingPathComponent(change.path)
            guard isInside(target), Self.entry(target.path) == ends[change.path], putBack(change, at: target) else {
                skipped.append(change.path)
                continue
            }
            restored += 1
        }
        removeNewEmptyDirectories()
        return UndoResult(restored: restored, skipped: skipped)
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

    private func removeNewEmptyDirectories() {
        let old = Self.entries(of: before)
        let added = Self.entries(of: folder).filter { $0.value.kind == .directory && old[$0.key] == nil }.keys
        for path in added.sorted(by: { $0.count > $1.count }) { rmdir(folder.appendingPathComponent(path).path) }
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

    /// Every entry below `root` by relative path. Links are entries, not followed.
    static func entries(of root: URL) -> [String: Entry] {
        var result: [String: Entry] = [:]
        func walk(_ directory: String, prefix: String) {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory)) ?? [] {
                if keptAnywhere.contains(name) || (prefix.isEmpty && keptAtRoot.contains(name)) { continue }
                let path = directory + "/" + name
                guard let found = entry(path) else { continue }
                result[prefix + name] = found
                if found.kind == .directory { walk(path, prefix: prefix + name + "/") }
            }
        }
        walk(root.path, prefix: "")
        return result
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
