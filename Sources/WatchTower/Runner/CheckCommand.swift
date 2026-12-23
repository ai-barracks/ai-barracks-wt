import Foundation

/// The barrack's own check (agent.yaml `check:`), run by the app on the
/// copy the grader sees. The agent may have changed the scripts it calls,
/// so it gets no network and cannot write to the user's files.
enum CheckCommand {
    static let id = "check"
    static let timeout: TimeInterval = 1200

    static func value(inYAML text: String) -> String? {
        for line in text.components(separatedBy: .newlines) where line.hasPrefix("check:") {
            var value = line.dropFirst("check:".count).trimmingCharacters(in: .whitespaces)
            if let quote = value.first, quote == "\"" || quote == "'", let end = value.dropFirst().firstIndex(of: quote) {
                value = String(value[value.index(after: value.startIndex)..<end])
            } else if let comment = value.range(of: #"\s+#.*$"#, options: .regularExpression) {
                value = String(value[..<comment.lowerBound])
            }
            return value.isEmpty || value == "null" || value == "~" ? nil : value
        }
        return nil
    }

    static func run(_ command: String, in copy: URL, stopped: @escaping @Sendable () -> Bool) -> Grade {
        let arguments = ["-p", profile(copy), "/bin/zsh", "-lc", UserShell.pathPrefix + command]
        let options = BoundedProcess.Options(timeout: timeout, outputLimit: 4 * 1024 * 1024, mergeStderr: true, tag: "check")
        let result = BoundedProcess.run(URL(fileURLWithPath: "/usr/bin/sandbox-exec"), arguments, cwd: copy,
                                        environment: AgentProcess.environment(), options: options, cancelled: stopped)
        switch result {
        case let .success(output): return grade(command, status: output.status, output: String(decoding: output.stdout, as: UTF8.self))
        case .failure(.timedOut): return Grade(id: id, verdict: .cannotVerify, evidence: "`\(command)`가 20분 안에 끝나지 않았습니다.")
        case .failure: return Grade(id: id, verdict: .cannotVerify, evidence: "`\(command)`를 실행하지 못했습니다.")
        }
    }

    static func grade(_ command: String, status: Int32, output: String) -> Grade {
        if status == 0 { return Grade(id: id, verdict: .met, evidence: "`\(command)` 종료 코드 0") }
        let tail = String(ActionRunner.tail(output, limit: 1500))
        // Tools that sandbox themselves (SwiftPM) cannot run inside one.
        if output.contains("sandbox_apply") { return Grade(id: id, verdict: .cannotVerify, evidence: "`\(command)`는 격리된 곳에서 실행할 수 없는 명령입니다.") }
        return Grade(id: id, verdict: .unmet, evidence: "`\(command)` 종료 코드 \(status) (인터넷 없이 실행)\n\(tail)")
    }

    private static func profile(_ copy: URL) -> String {
        let home = NSHomeDirectory()
        let writable = [realPath(copy.path), home + "/Library/Caches", home + "/.cache", "/private/tmp", "/private/var/folders"]
        return "(version 1)(allow default)(deny network-outbound (remote ip))(allow network-outbound (remote ip \"localhost:*\"))"
            + "(deny file-write* (subpath \(quote(home))))(allow file-write* \(writable.map { "(subpath \(quote($0)))" }.joined()))"
    }

    private static func quote(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// A command the user approved, run by the app itself in the barrack.
enum ActionRunner {
    static let timeout: TimeInterval = 1200

    static func run(_ command: String, in folder: URL, stopped: @escaping @Sendable () -> Bool) -> CommandOutcome {
        let options = BoundedProcess.Options(timeout: timeout, outputLimit: 4 * 1024 * 1024, mergeStderr: true, tag: "action")
        let result = BoundedProcess.run(URL(fileURLWithPath: "/bin/zsh"), UserShell.loginArguments(command), cwd: folder,
                                        environment: AgentProcess.environment(), options: options, cancelled: stopped)
        switch result {
        case let .success(output): return CommandOutcome(exitCode: output.status, output: tail(String(decoding: output.stdout, as: UTF8.self), limit: 6000))
        case .failure(.couldNotStart), .failure(.notStarted): return CommandOutcome(exitCode: 127, output: "실행하지 못했습니다.")
        case .failure: return CommandOutcome(exitCode: nil, output: "끝나기 전에 멈췄습니다.")
        }
    }

    /// The end of the output without color codes.
    static func tail(_ text: String, limit: Int) -> String {
        let plain = text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.count > limit ? "…" + plain.suffix(limit) : plain
    }
}
