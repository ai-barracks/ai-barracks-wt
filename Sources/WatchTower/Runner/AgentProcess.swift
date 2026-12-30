import Darwin
import Foundation

/// How a client's turn ended.
enum TurnEnd: Equatable, Sendable {
    case reply(Data)
    case stopped
    case limit(resumeAt: Date?, message: String)
    case failed(String)
}

/// Runs one client turn: prompt on stdin, events read line by line while it
/// runs, the whole process group killed on stop and after the root exits.
final class AgentProcess {
    /// The task it works for.
    let task: String
    let client: Client
    let command: ClientCommand
    let folder: URL
    let log: URL?
    /// Codex writes its final reply here.
    let replyFile: URL?
    /// No event for this long means the client hangs.
    private let silence: TimeInterval = 3 * 3600
    private var reply: Data?
    private var error: String?
    private var isLimit = false
    private var resumeAt: Date?
    /// From the final events; none when the client was killed or broke off.
    private(set) var usage: [UsageEvent] = []

    init(task: String, client: Client, command: ClientCommand, folder: URL, log: URL?, replyFile: URL?) {
        self.task = task
        self.client = client
        self.command = command
        self.folder = folder
        self.log = log
        self.replyFile = replyFile
    }

    func run(onEvent: @escaping (ClientEvent) -> Void, stopped: () -> Bool) -> TurnEnd {
        if let replyFile { try? FileManager.default.removeItem(at: replyFile) }
        var input: [Int32] = [0, 0], output: [Int32] = [0, 0]
        guard pipe(&input) == 0, pipe(&output) == 0 else { return .failed("프로세스를 시작할 수 없습니다.") }
        let errors = FileManager.default.temporaryDirectory.appendingPathComponent("aibwt-\(UUID().uuidString).err")
        let errorFile = open(errors.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        defer { close(errorFile); unlink(errors.path) }
        let pid = BoundedProcess.startInteractive(URL(fileURLWithPath: "/bin/zsh"), Self.shell(command.arguments), cwd: folder,
                                                  environment: Self.environment(task: task), stdin: input[0], stdout: output[1], stderr: errorFile, tag: "agent")
        close(input[0]); close(output[1])
        guard let pid else { close(input[1]); close(output[0]); return .failed("프로세스를 시작할 수 없습니다.") }
        Self.send(command.input, to: input[1])
        let lines = LineReader(output[0])
        let result = follow(pid, lines, onEvent: onEvent, stopped: stopped)
        BoundedProcess.finish(pid)
        return result ?? conclude(lines.rest(), onEvent: onEvent, errors: errors)
    }

    /// nil when the client ended by itself.
    private func follow(_ pid: pid_t, _ lines: LineReader, onEvent: (ClientEvent) -> Void, stopped: () -> Bool) -> TurnEnd? {
        var last = Date()
        while true {
            let batch = lines.take()
            // Only events count: a client stuck in printing warnings is stuck.
            if batch.contains(where: { $0.hasPrefix("{") }) { last = .now }
            batch.forEach { take($0, onEvent) }
            if stopped() { return .stopped }
            if BoundedProcess.isShuttingDown { return .failed("실행기가 멈췄습니다.") }
            var info = siginfo_t()
            // WNOWAIT: `finish` reaps it after killing what it left running.
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0, info.si_pid == pid { return nil }
            if Date().timeIntervalSince(last) > silence { return .failed("세 시간 동안 아무 반응이 없어 멈췄습니다.") }
            usleep(150_000)
        }
    }

    private func take(_ line: String, _ onEvent: (ClientEvent) -> Void) {
        append(line)
        guard let event = ClientEvents.parse(line, from: client) else { return }
        reply = event.reply ?? reply
        error = event.error ?? error
        isLimit = isLimit || event.isLimit
        usage += [event.usage].compactMap { $0 }
        // An end already past when it is given says nothing.
        if let end = event.limitResetsAt { resumeAt = end > .now ? end : nil }
        onEvent(event)
    }

    private func conclude(_ rest: [String], onEvent: (ClientEvent) -> Void, errors: URL) -> TurnEnd {
        rest.forEach { take($0, onEvent) }
        if let reply { return .reply(reply) }
        if let replyFile, let data = try? Data(contentsOf: replyFile), !data.isEmpty { return .reply(data) }
        let stderr = AibJSON.lastLine((try? String(contentsOf: errors, encoding: .utf8)) ?? "")
        let message = error ?? (stderr.isEmpty ? "답 없이 끝났습니다." : stderr)
        if isLimit || ClientEvents.isLimit(message) { return .limit(resumeAt: resumeAt, message: message) }
        return .failed(message)
    }

    private func append(_ line: String) {
        guard let log, let data = (line + "\n").data(using: .utf8) else { return }
        if let handle = try? FileHandle(forWritingTo: log) {
            handle.seekToEndOfFile(); handle.write(data); try? handle.close()
        } else {
            FileManager.default.createFile(atPath: log.path, contents: data, attributes: [.posixPermissions: 0o600])
        }
    }

    /// The user's login shell environment and terminal PATH, without
    /// putting the prompt through shell quoting.
    static func shell(_ arguments: [String]) -> [String] {
        UserShell.loginArguments("exec \"$@\"") + ["zsh"] + arguments
    }

    /// Without the marks of a Claude session this app may have been started from.
    static func environment() -> [String: String] {
        ProcessInfo.processInfo.environment.filter { $0.key != "CLAUDECODE" && !$0.key.hasPrefix("CLAUDE_CODE_") && $0.key != "MAP_SESSION_ID" }
    }

    /// aib refuses to change its automatic commit and push for an agent.
    static func environment(task: String) -> [String: String] {
        environment().merging(["AIBWT_TASK_ID": task]) { $1 }
    }

    private static func send(_ text: String, to pipe: Int32) {
        Thread.detachNewThread {
            signal(SIGPIPE, SIG_IGN)
            let bytes = Array(text.utf8)
            var sent = 0
            while sent < bytes.count {
                let count = bytes[sent...].withUnsafeBytes { write(pipe, $0.baseAddress, $0.count) }
                if count <= 0 { break }
                sent += count
            }
            close(pipe)
        }
    }
}

/// Lines of a pipe, collected on a thread of its own.
private final class LineReader: @unchecked Sendable {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var lines: [String] = []
    private var partial = Data()

    init(_ fd: Int32) {
        Thread.detachNewThread { [self] in
            var buffer = [UInt8](repeating: 0, count: 64 * 1024)
            while true {
                let count = read(fd, &buffer, buffer.count)
                if count <= 0 { break }
                lock.withLock { add(buffer[0..<count]) }
            }
            close(fd)
            done.signal()
        }
    }

    private func add(_ bytes: ArraySlice<UInt8>) {
        partial.append(contentsOf: bytes)
        while let end = partial.firstIndex(of: 0x0A) {
            lines.append(String(decoding: partial[partial.startIndex..<end], as: UTF8.self))
            partial.removeSubrange(partial.startIndex...end)
        }
    }

    func take() -> [String] {
        lock.withLock { defer { lines = [] }; return lines }
    }

    /// After the process ended: what is still in the pipe.
    func rest() -> [String] {
        _ = done.wait(timeout: .now() + 2)
        return lock.withLock {
            defer { lines = []; partial = Data() }
            return lines + (partial.isEmpty ? [] : [String(decoding: partial, as: UTF8.self)])
        }
    }
}
