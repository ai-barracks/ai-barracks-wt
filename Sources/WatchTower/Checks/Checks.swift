import Foundation

/// `WatchTower --selftest`: the rules and the runner, without a window.
/// This toolchain has no XCTest (Command Line Tools only), so the checks
/// live in the app, as CommandCenter's do. Exit 1 when one fails.
@MainActor
final class Checks {
    private var failures: [String] = []
    private var count = 0
    let scratch = URL(fileURLWithPath: realPath(NSTemporaryDirectory())).appendingPathComponent("aibwt-checks-\(UUID().uuidString.prefix(8))", isDirectory: true)

    static func run() async -> Int32 {
        let checks = Checks()
        try? FileManager.default.createDirectory(at: checks.scratch, withIntermediateDirectories: true)
        defer { if ProcessInfo.processInfo.environment["AIBWT_KEEP"] == nil { try? FileManager.default.removeItem(at: checks.scratch) } }
        checks.specs(); checks.replies(); checks.commands(); checks.events(); checks.rules()
        checks.guards(); checks.snapshots(); checks.stores(); checks.occupancies(); checks.documents(); checks.flows(); checks.gradePrompts(); checks.updateRules(); checks.unsaved()
        checks.usageEvents(); checks.usageReading(); checks.usageDamaged(); checks.usageWords()
        checks.runners(); await checks.app(); await checks.limitEnds(); await checks.updates(); await checks.liveUpdate(); await checks.renderer()
        print(checks.failures.isEmpty ? "ALL PASS (\(checks.count))" : "\(checks.failures.count) of \(checks.count) FAILED:\n  " + checks.failures.joined(separator: "\n  "))
        return checks.failures.isEmpty ? 0 : 1
    }

    func expect(_ ok: Bool, _ what: String, _ got: @autoclosure () -> String = "") {
        count += 1
        if !ok { failures.append(what) }
        print((ok ? "PASS " : "FAIL ") + what + (ok ? "" : ": " + got()))
    }

    func spec(_ id: String = "t1", folder: String = "/tmp/x", client: Client = .claude, permission: Permission = .entrust, parallel: Bool = false,
              grader: Client? = nil, check: String? = nil, criteria: String = "하나\n둘") -> TaskSpec {
        TaskSpec(id: id, barrackName: "demo", folder: folder, goal: "목표 글", criteria: Criterion.list(from: criteria), client: client, permission: permission,
                 parallel: parallel, grader: grader ?? client.other, check: check, createdAt: Date(timeIntervalSince1970: 1_798_000_000))
    }

    func reply(_ state: AgentReply.State = .done, questions: [AgentReply.Question] = [], actions: [AgentReply.Action] = []) -> AgentReply {
        AgentReply(state: state, summary: "요약", report: "", done: ["했음"], decided: ["정함"], questions: questions, actions: actions, unverified: [])
    }

    func write(_ text: String, _ file: URL) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: file)
    }

    func text(_ file: URL) -> String? { try? String(contentsOf: file, encoding: .utf8) }

    func folder(_ name: String, _ files: [String: String] = [:]) -> URL {
        let url = scratch.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for (path, content) in files { write(content, url.appendingPathComponent(path)) }
        return url
    }
}
