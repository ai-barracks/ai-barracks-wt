import Foundation

struct FileNode: Identifiable, Hashable, Sendable {
    let url: URL
    let isDirectory: Bool
    let depth: Int
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

/// The folder as a tree: folders first, by name. A folder is read when opened.
enum FileTree {
    static func rows(_ root: URL, open: Set<String>, depth: Int = 0) -> [FileNode] {
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let nodes = entries.map { FileNode(url: $0.standardizedFileURL, isDirectory: (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false, depth: depth) }
            .sorted { $0.isDirectory != $1.isDirectory ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return nodes.flatMap { $0.isDirectory && open.contains($0.id) ? [$0] + rows($0.url, open: open, depth: depth + 1) : [$0] }
    }
}

enum FileContent: Equatable, Sendable {
    /// Pictures carry their time: the same path may get another picture.
    case markdown(String), text(String), image(Date?), pdf(Date?), unavailable(String)

    var text: String? {
        switch self {
        case let .markdown(text), let .text(text): text
        default: nil
        }
    }

    static func of(_ file: URL, limit: Int = TowerInfo.maxTextBytes) -> FileContent {
        let type = file.pathExtension.lowercased()
        let time = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        if ["png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp", "icns"].contains(type) { return .image(time) }
        if type == "pdf" { return .pdf(time) }
        guard let size = (try? file.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return .unavailable("파일을 찾을 수 없습니다.") }
        guard size <= limit else { return .unavailable("파일이 커서 여기서 열지 않습니다. Finder에서 여세요.") }
        guard let data = try? Data(contentsOf: file), !data.contains(0), let text = String(data: data, encoding: .utf8) else { return .unavailable("미리 볼 수 없는 형식입니다.") }
        return ["md", "markdown", "mdx"].contains(type) ? .markdown(text) : .text(text)
    }
}

enum BarrackDocument {
    enum Saved: Equatable { case saved, conflict, failed }

    /// Session records and aib's own files are kept as they are.
    static func isEditable(_ file: URL, in barrack: URL) -> Bool {
        let root = realPath(barrack.path) + "/", path = realPath(file.path)
        guard path.hasPrefix(root) else { return false }
        let relative = String(path.dropFirst(root.count))
        return relative != "SESSIONS.md" && !relative.hasPrefix("sessions/")
    }

    /// Only when the file still holds what was opened: an agent may have
    /// written to it meanwhile. Links are written through, not replaced.
    static func save(_ edited: String, original: String, to file: URL) -> Saved {
        let target = URL(fileURLWithPath: realPath(file.path))
        guard let current = try? String(contentsOf: target, encoding: .utf8) else { return .failed }
        guard current == original else { return .conflict }
        return (try? Data(edited.utf8).write(to: target, options: .atomic)) != nil ? .saved : .failed
    }

    /// aib keeps notes to agents in HTML comments; the reader leaves them out.
    static func display(_ source: String) -> String {
        source.replacingOccurrences(of: #"(?s)<!--.*?-->[ \t]*\n?"#, with: "", options: .regularExpression)
    }
}

/// A wiki topic as `wiki/Index.md` lists it.
struct WikiTopic: Identifiable, Equatable, Sendable {
    let name: String
    let file: URL
    let updated: String
    let summary: String
    var id: String { file.path }

    /// The Index's order and words, then files the Index does not list.
    static func all(in barrack: URL) -> [WikiTopic] {
        let wiki = barrack.appendingPathComponent("wiki", isDirectory: true)
        let index = (try? String(contentsOf: wiki.appendingPathComponent("Index.md"), encoding: .utf8)) ?? ""
        let listed = index.components(separatedBy: .newlines).compactMap { row($0, wiki: wiki) }.filter { FileManager.default.fileExists(atPath: $0.file.path) }
        let known = Set(listed.map(\.file.lastPathComponent))
        let topics = wiki.appendingPathComponent("topics", isDirectory: true)
        let rest = ((try? FileManager.default.contentsOfDirectory(at: topics, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "md" && !known.contains($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { WikiTopic(name: $0.deletingPathExtension().lastPathComponent, file: $0, updated: "", summary: "") }
        return listed + rest
    }

    static func row(_ line: String, wiki: URL) -> WikiTopic? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("|") else { return nil }
        let cells = trimmed.dropFirst().split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard cells.count >= 4, let open = cells[1].range(of: "]("), let close = cells[1].range(of: ")", range: open.upperBound..<cells[1].endIndex) else { return nil }
        let link = String(cells[1][open.upperBound..<close.lowerBound])
        guard link.hasSuffix(".md"), !link.contains(".."), !link.hasPrefix("/") else { return nil }
        return WikiTopic(name: cells[0], file: wiki.appendingPathComponent(link), updated: cells[2], summary: cells[3])
    }
}

/// A session record (`sessions/<id>.md`) for the history list.
struct SessionNote: Identifiable, Equatable, Sendable {
    let file: URL
    let task: String
    let client: String
    let started: String
    var id: String { file.lastPathComponent }

    /// Newest first; sessions that never got a task are left out.
    static func all(in barrack: URL) -> [SessionNote] {
        let folder = barrack.appendingPathComponent("sessions", isDirectory: true)
        return ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "md" }.compactMap(read)
            .sorted { $0.started != $1.started ? $0.started > $1.started : $0.id > $1.id }
    }

    private static func read(_ file: URL) -> SessionNote? {
        guard let handle = try? FileHandle(forReadingFrom: file), let data = try? handle.read(upToCount: 8192) else { return nil }
        try? handle.close()
        let head = String(decoding: data, as: UTF8.self)
        let task = field("Task", head)
        guard !task.isEmpty, task != "(pending)" else { return nil }
        return SessionNote(file: file, task: task, client: field("Client", head), started: field("Started", head))
    }

    private static func field(_ name: String, _ text: String) -> String {
        for line in text.components(separatedBy: .newlines) {
            if let range = line.range(of: "**\(name)**:") { return line[range.upperBound...].trimmingCharacters(in: .whitespaces) }
        }
        return ""
    }
}
