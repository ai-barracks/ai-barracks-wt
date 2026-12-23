import Foundation

/// `WatchTower --guard <folder>`: Claude's PreToolUse check for its file
/// tools. The OS sandbox covers its shell only; without this, Edit and
/// Write could change files outside the barrack. Codex's own sandbox covers
/// both. Anything that cannot be judged is refused.
enum FolderGuard {
    static func run(folder: String, input: Data) -> String {
        guard let event = try? JSONSerialization.jsonObject(with: input) as? [String: Any],
              let arguments = event["tool_input"] as? [String: Any],
              let path = (arguments["file_path"] ?? arguments["notebook_path"]) as? String
        else { return deny("파일 경로를 알 수 없습니다.") }
        let base = event["cwd"] as? String ?? folder
        return allows(path, folder: folder, base: base) ? "{}" : deny("이 폴더 밖의 파일입니다. 필요하면 실행할 명령을 actions에 적으세요: \(path)")
    }

    static func allows(_ path: String, folder: String, base: String) -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        let absolute = expanded.hasPrefix("/") ? expanded : base + "/" + expanded
        let target = resolved(absolute), root = realPath(folder)
        // `.git` holds hooks the user's own git would run later.
        let inside = target.hasPrefix(root + "/")
        return inside && !target.dropFirst(root.count).split(separator: "/").contains(".git")
    }

    /// Links followed for the part that exists, `..` applied to the rest.
    private static func resolved(_ path: String) -> String {
        var existing = URL(fileURLWithPath: path).standardizedFileURL
        // A link at the end counts too: writing through it leaves the folder.
        var rest: [String] = []
        while lstatFails(existing.path), existing.path != "/" {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        // A link to nothing: writing through it would create a file elsewhere.
        guard FileManager.default.fileExists(atPath: existing.path) else { return "/" }
        return ([realPath(existing.path)] + rest).joined(separator: "/")
    }

    private static func lstatFails(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) != 0
    }

    private static func deny(_ reason: String) -> String {
        let body: [String: Any] = ["hookSpecificOutput": ["hookEventName": "PreToolUse", "permissionDecision": "deny", "permissionDecisionReason": reason]]
        return (try? JSONSerialization.data(withJSONObject: body)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
