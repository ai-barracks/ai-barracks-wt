import Foundation

/// A barrack registered with aib (`~/.aib/barracks.json`). Only aib writes it.
struct Barrack: Identifiable, Hashable, Decodable, Sendable {
    let name: String
    let path: String

    var id: String { path }
    var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// nil when the file is missing, empty or not a list — aib may be
    /// writing it — which is not the same as "no barracks".
    static func registered(_ registry: String = TowerInfo.registry) -> [Barrack]? {
        guard let data = FileManager.default.contents(atPath: (registry as NSString).expandingTildeInPath), !data.isEmpty else { return nil }
        return try? JSONDecoder().decode([Barrack].self, from: data)
    }

    var exists: Bool { FileManager.default.fileExists(atPath: path) }
    private var yaml: String { (try? String(contentsOf: url.appendingPathComponent("agent.yaml"), encoding: .utf8)) ?? "" }
    var check: String? { CheckCommand.value(inYAML: yaml) }
    /// `approval: all` barracks ask before everything: "모두 허용" is not offered.
    var asksForAll: Bool { yaml.range(of: #"(?m)^approval:\s*["']?all\b"#, options: .regularExpression) != nil }
}

/// What New Task starts with in a barrack: the last choices made there.
struct TaskDefaults: Codable, Equatable, Sendable {
    var client: Client = .claude
    var permission: Permission = .entrust
    var parallel = false
    /// Grade with the same client: the barrack's files stay with one company.
    var sameGrader = false

    func grader(installed: Set<Client>) -> Client {
        !sameGrader && installed.contains(client.other) ? client.other : client
    }
}

struct DefaultsFile: Sendable {
    let file: URL

    func load() -> [String: TaskDefaults] {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: TaskDefaults].self, from: $0) } ?? [:]
    }

    func save(_ values: [String: TaskDefaults]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? encoder.encode(values).write(to: file, options: .atomic)
    }
}
