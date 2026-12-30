import CryptoKit
import Foundation

/// One run of the barrack's check: on the finished folder, or on the folder
/// as it was before the task.
struct CheckRun: Codable, Equatable, Sendable {
    let command: String
    /// nil: it did not end, or could not run here. `tail` says why.
    let exitCode: Int32?
    /// The end of the output, 1,500 characters: what the screen and the graders see.
    let tail: String
    /// Of the whole output (`CheckCommand.digest`). nil: nothing to compare.
    let digest: String?

    var shown: String { tail.isEmpty ? "(출력 없음)" : tail }
}

/// A failed check beside the same check before the task.
enum CheckOrigin: String, Codable, Sendable {
    /// Broken before too, perhaps not the same way: sent back once, then asked.
    var isPerhapsNew: Bool { self == .different || self == .incomparable }

    /// It passed before.
    case new
    /// It failed before, with the same output. Not proof of the same failure:
    /// a tool that stops at the first one prints the same with a second one added.
    case same
    /// It failed before, but not the same way.
    case different
    /// It failed before, and there is no output to compare: none, or too much to keep.
    case incomparable
    /// It could not be run on the folder as it was.
    case unknown
}

/// The barrack's own check (agent.yaml `check:`), run by the app on the
/// copy the grader sees. The agent may have changed the scripts it calls,
/// so it gets no network and cannot write to the user's files, nor to the
/// barrack itself and the copy from before, wherever those are.
enum CheckCommand {
    static let id = "check"
    static let timeout: TimeInterval = 1200
    private static let outputLimit = 4 * 1024 * 1024

    /// nil: the barrack has no check. A line that cannot be read comes back
    /// whole, key and all (`isUnread`): part of a command may pass.
    static func value(inYAML text: String) -> String? {
        let lines = text.components(separatedBy: .newlines)
        guard let index = lines.firstIndex(where: { $0.hasPrefix("check:") }) else { return nil }
        let next = lines[(index + 1)...].first { $0.range(of: #"^\s*(#|$)"#, options: .regularExpression) == nil }
        let goesOnBelow = next?.first?.isWhitespace == true
        guard !goesOnBelow, let value = scalar(String(lines[index].dropFirst("check:".count))) else { return unread + lines[index].dropFirst("check:".count).trimmingCharacters(in: .whitespaces) }
        return value.trimmingCharacters(in: .whitespaces).isEmpty || value == "null" || value == "~" ? nil : value
    }

    /// A plain command cannot start like this: YAML would take it for a key.
    /// Compared by bytes: an accent after the space would make one letter of both.
    private static let unread = "check: "
    static func isUnread(_ check: String) -> Bool { check.utf8.starts(with: unread.utf8) }

    private static let escapes: [Character: Character] = ["\"": "\"", "\\": "\\", "/": "/", "n": "\n", "r": "\r", "t": "\t"]

    /// One YAML value on one line, without its comment. nil: not one this can read.
    private static func scalar(_ text: String) -> String? {
        // The shell would get only what is before a NUL.
        guard !text.contains("\0") else { return nil }
        let value = text.trimmingCharacters(in: .whitespaces)
        guard let quote = value.first, quote == "\"" || quote == "'" else {
            if value.hasPrefix("|") || value.hasPrefix(">") { return nil }
            return text.replacingOccurrences(of: #"(^|\s)#.*$"#, with: "", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        }
        var result = "", rest = value.dropFirst()
        while let character = rest.popFirst() {
            if character == "\\", quote == "\"" {
                guard let plain = rest.popFirst().flatMap({ escapes[$0] }) else { return nil }
                result.append(plain)
            } else if character != quote {
                result.append(character)
            } else if quote == "'", rest.first == quote {
                result.append(rest.removeFirst())
            } else {
                return rest.isEmpty || rest.range(of: #"^\s+#"#, options: .regularExpression) != nil ? result : nil
            }
        }
        return nil
    }

    static func measure(_ command: String, in copy: URL, keeping kept: [URL], stopped: @escaping @Sendable () -> Bool) -> CheckRun {
        guard !isUnread(command), !command.contains("\0") else { return CheckRun(command: command, exitCode: nil, tail: "agent.yaml의 확인 명령을 읽지 못했습니다: `\(command)`", digest: nil) }
        let arguments = ["-p", profile(copy, keeping: kept), "/bin/zsh", "-lc", UserShell.pathPrefix + command]
        var options = BoundedProcess.Options(timeout: timeout, outputLimit: outputLimit, mergeStderr: true, tag: "check")
        options.keepsEnd = true
        let result = BoundedProcess.run(URL(fileURLWithPath: "/usr/bin/sandbox-exec"), arguments, cwd: copy,
                                        environment: AgentProcess.environment(), options: options, cancelled: stopped)
        switch result {
        case let .success(output): return measured(command, status: output.status, output: output.stdout, in: copy)
        case .failure(.timedOut): return CheckRun(command: command, exitCode: nil, tail: "`\(command)`가 20분 안에 끝나지 않았습니다.", digest: nil)
        case .failure: return CheckRun(command: command, exitCode: nil, tail: "`\(command)`를 실행하지 못했습니다.", digest: nil)
        }
    }

    static func measured(_ command: String, status: Int32, output: Data, in copy: URL) -> CheckRun {
        let text = String(decoding: output, as: UTF8.self)
        // Tools that sandbox themselves (SwiftPM) cannot run inside one.
        if status != 0, text.range(of: sandboxError, options: .regularExpression) != nil {
            return CheckRun(command: command, exitCode: nil, tail: "`\(command)`는 격리된 곳에서 실행할 수 없는 명령입니다.", digest: nil)
        }
        return CheckRun(command: command, exitCode: status, tail: ActionRunner.tail(text, limit: 1500), digest: output.count < outputLimit ? digest(text, in: copy) : nil)
    }

    /// A line of its own, as `sandbox-exec` prints it (SwiftPM 6.3, measured
    /// 2026-12-29). A test about sandboxes may print the words too.
    private static let sandboxError = #"(?m)^[ \t]*(sandbox-exec: )?sandbox_apply: .*not permitted\s*$"#

    /// "0.12s", "35 ms", "1m 2s", with the brackets some tools put around it
    /// (and leave out when a test is fast). Only as a word: "timeout[5s]" is a
    /// test's own name, and so is "5s.test.ts".
    private static let timeTaken = #"(?m)(^|[ \t])[(\[]?(\d+m[ \t]?)?\d+(\.\d+)?[ \t]?(ms|µs|μs|us|ns|s|secs?|seconds?)(?=[\s,;:)\]]|\.?(\s|$))[)\]]?"#

    /// The output without what differs from run to run: colours, the place of
    /// the copy and times taken. Other numbers stay ("3 failed" is not "4
    /// failed"), and so does the order: the same lines may name another test.
    static func digest(_ output: String, in copy: URL) -> String? {
        let places = Set([realPath(copy.path), copy.path]).sorted { $0.count > $1.count }
        let text = places.reduce(ActionRunner.plain(output)) { $0.replacingOccurrences(of: $1, with: ".") }
            .replacingOccurrences(of: timeTaken, with: "", options: .regularExpression)
        let lines = text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        return SHA256.hash(data: Data(lines.joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// nil when the check did not fail now: there is nothing to tell apart.
    static func origin(now: CheckRun, before: CheckRun?) -> CheckOrigin? {
        guard let code = now.exitCode, code != 0 else { return nil }
        guard let before, let old = before.exitCode else { return .unknown }
        guard old != 0 else { return .new }
        if now.tail.isEmpty && before.tail.isEmpty { return .incomparable }
        // One of them silent, or another code: not the same, whatever they say.
        guard old == code, !now.tail.isEmpty, !before.tail.isEmpty else { return .different }
        guard let digest = now.digest, let other = before.digest else { return .incomparable }
        return digest == other ? .same : .different
    }

    /// `askedOnce`: the agent was already sent back once over a failure that
    /// was there before in another form. After that only the user can tell.
    static func grade(_ now: CheckRun, before: CheckRun?, origin: CheckOrigin?, askedOnce: Bool) -> Grade {
        guard let code = now.exitCode else { return Grade(id: id, verdict: .cannotVerify, evidence: now.tail) }
        if code == 0 { return Grade(id: id, verdict: .met, evidence: "`\(now.command)` 종료 코드 0") }
        let failed = "`\(now.command)` 종료 코드 \(code) (인터넷 없이 실행)\n"
        switch origin {
        case .new: return Grade(id: id, verdict: .unmet, evidence: failed + "시작 전 상태에서는 통과했습니다.\n" + now.tail)
        case .same:
            return Grade(id: id, verdict: .cannotVerify, evidence: failed + "시작 전에도 같은 내용으로 실패했습니다. 이 결과만으로는 새로 망가진 것이 있는지 알 수 없습니다.\n" + now.tail)
        case .different:
            let words = "시작 전에도 실패했지만 내용이 다릅니다. 새로 생긴 실패가 섞였을 수 있습니다.\n지금:\n\(now.shown)\n시작 전:\n\(before?.shown ?? "")"
            return Grade(id: id, verdict: askedOnce ? .cannotVerify : .unmet, evidence: failed + words)
        case .incomparable:
            let words = "시작 전에도 실패했습니다. \(incomparable(before)) 같은 실패인지 알 수 없습니다." + (now.tail.isEmpty ? "" : "\n지금:\n\(now.tail)\n시작 전:\n\(before?.shown ?? "")")
            return Grade(id: id, verdict: askedOnce ? .cannotVerify : .unmet, evidence: failed + words)
        case .unknown, nil: return Grade(id: id, verdict: .unmet, evidence: failed + "시작 전 상태에서 돌려 보지 못해 비교할 수 없습니다.\n" + now.tail)
        }
    }

    /// Why it cannot be told, for the user and the grader. Of outputs too long
    /// to keep, the ends are there to read.
    static func incomparable(_ before: CheckRun?) -> String { before?.tail.isEmpty == false ? "출력을 다 견줄 수 없어" : "비교할 출력이 없어" }

    /// What `grade` wrote about a failed check: the app's own lines, and the
    /// output after them. Rounds saved before 0.4.0 have one line of the app's.
    static func parts(of evidence: String, origin: CheckOrigin?) -> (own: String, output: String) {
        let lines = evidence.components(separatedBy: .newlines), own = origin == nil ? 1 : 2
        return (lines.prefix(own).joined(separator: "\n"), lines.dropFirst(own).joined(separator: "\n"))
    }

    /// The last rule that fits decides: `kept` stays closed also where writing is
    /// allowed (a barrack on another disk or in /private/tmp).
    private static func profile(_ copy: URL, keeping kept: [URL]) -> String {
        let home = NSHomeDirectory()
        let writable = [realPath(copy.path), home + "/Library/Caches", home + "/.cache", "/private/tmp", "/private/var/folders"]
        return "(version 1)(allow default)(deny network-outbound (remote ip))(allow network-outbound (remote ip \"localhost:*\"))"
            + "(deny file-write* (subpath \(quote(home))))(allow file-write* \(writable.map { "(subpath \(quote($0)))" }.joined()))"
            + kept.map { closed(realPath($0.path)) }.joined()
    }

    /// The folder, and the names of those above it: renaming one would move it away.
    private static func closed(_ path: String) -> String {
        let above = sequence(first: (path as NSString).deletingLastPathComponent) { $0 == "/" ? nil : ($0 as NSString).deletingLastPathComponent }
        return "(deny file-write* (subpath \(quote(path)))\(above.map { "(literal \(quote($0)))" }.joined()))"
    }

    private static func quote(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

/// A command the user approved, run by the app itself in the barrack.
enum ActionRunner {
    static let timeout: TimeInterval = 1200

    static func run(_ command: String, for task: String, in folder: URL, stopped: @escaping @Sendable () -> Bool) -> CommandOutcome {
        let options = BoundedProcess.Options(timeout: timeout, outputLimit: 4 * 1024 * 1024, mergeStderr: true, tag: "action")
        let result = BoundedProcess.run(URL(fileURLWithPath: "/bin/zsh"), UserShell.loginArguments(command), cwd: folder,
                                        environment: AgentProcess.environment(task: task), options: options, cancelled: stopped)
        switch result {
        case let .success(output): return CommandOutcome(exitCode: output.status, output: tail(String(decoding: output.stdout, as: UTF8.self), limit: 6000))
        case .failure(.couldNotStart), .failure(.notStarted): return CommandOutcome(exitCode: 127, output: "실행하지 못했습니다.")
        case .failure: return CommandOutcome(exitCode: nil, output: "끝나기 전에 멈췄습니다.")
        }
    }

    static func plain(_ text: String) -> String {
        text.replacingOccurrences(of: "\u{1B}\\[[0-9;?]*[ -/]*[@-~]", with: "", options: .regularExpression)
    }

    /// The end of the output without color codes.
    static func tail(_ text: String, limit: Int) -> String {
        let plain = plain(text).trimmingCharacters(in: .whitespacesAndNewlines)
        return plain.count > limit ? "…" + plain.suffix(limit) : plain
    }
}
