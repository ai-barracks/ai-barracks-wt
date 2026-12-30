import Foundation

/// One task in the runner: carries out the steps `TaskFlow` decides and
/// saves the state after each, so a crash resumes from the last one.
final class TaskRun {
    private let id: String
    private let store: TaskStore
    private let program: String
    private let spec: TaskSpec
    private var state: TaskState
    private var lastSave = Date.distantPast

    init?(id: String, store: TaskStore, program: String) {
        guard let record = store.load(id) else { return nil }
        self.id = id
        self.store = store
        self.program = program
        spec = record.spec
        state = record.state
    }

    private var folder: URL { URL(fileURLWithPath: realPath(spec.folder), isDirectory: true) }
    private var directory: URL { store.directory(id) }
    private var snapshot: FolderSnapshot { FolderSnapshot(folder: folder, before: store.snapshot(id)) }
    private var endsFile: URL { directory.appendingPathComponent("ends.json") }

    // MARK: Messages

    /// false when what it led to could not be saved: the messages stay.
    @discardableResult
    func readMail() -> Bool {
        let mail = store.mail(id)
        guard !mail.isEmpty else { return true }
        let undo = mail.contains { $0.message.kind == .undo }
        let wasStopped = state.phase == .stopped
        let wasTerminal = state.phase.isTerminal
        for (_, message) in mail { state = TaskFlow.apply(message, to: state) }
        if wasStopped, state.phase == .queued { try? FileManager.default.removeItem(at: store.undone(id)) }
        guard !wasTerminal && state.phase.isTerminal ? end() : saved() else { return false }
        // An undo stays until the folder is free (`undoIfAsked`).
        store.discard(mail.filter { !(undo && $0.message.kind == .undo && state.phase.isTerminal) }.map(\.file))
        return true
    }

    func undoIfAsked() {
        let asked = store.mail(id).filter { $0.message.kind == .undo }.map(\.file)
        guard !asked.isEmpty else { return }
        if state.hasSnapshot, state.undo == nil, let ends = savedEnds, keepForRedo() {
            state.undo = snapshot.undo(state.changes, ends: ends)
            guard saved() else { return }
        }
        store.discard(asked)
    }

    /// What the user made meanwhile looks like the task's work: keep a way
    /// back. One that is there already is from an undo that broke off, and is
    /// the folder as it really was.
    private func keepForRedo() -> Bool {
        FileManager.default.fileExists(atPath: store.undone(id).path) || FolderSnapshot.clone(folder, to: store.undone(id))
    }

    private var savedEnds: FolderSnapshot.Ends? { (try? Data(contentsOf: endsFile)).flatMap { try? JSONDecoder().decode(FolderSnapshot.Ends.self, from: $0) } }

    /// Another task holds the folder: putting files back now would mix with it.
    func refuseUndo() { store.discard(store.mail(id).filter { $0.message.kind == .undo }.map(\.file)) }

    /// Going on with a stopped task: when the folder has changed since, the
    /// old copy would count other changes as this task's.
    private func renewSnapshot() {
        guard let changes = snapshot.changes(), changes == state.changes, snapshot.ends(of: changes) == savedEnds else { return state.hasSnapshot = false }
    }

    // MARK: Steps

    /// false when the state cannot be saved: nothing more to do here.
    func go() -> Bool {
        guard FileManager.default.fileExists(atPath: folder.path) else {
            state = TaskFlow.paused(state, "배럭 폴더를 찾을 수 없습니다: \(spec.folder)")
            return saved()
        }
        guard !(realPath(store.root.path) + "/").hasPrefix(folder.path + "/") else {
            state = TaskFlow.paused(state, "이 폴더에는 WatchTower의 저장소가 들어 있어 맡길 수 없습니다. 더 안쪽 폴더를 배럭으로 만들어 주세요.")
            return saved()
        }
        if state.startedAt == nil { state.startedAt = .now }
        if state.phase == .queued {
            // Now, not when the user asked: other tasks may have run in between.
            if state.hasSnapshot { renewSnapshot() }
            if !state.hasSnapshot {
                state.hasSnapshot = snapshot.take()
                state.checkBefore = nil
                state.roundsBeforeSnapshot = state.rounds.count
            }
        }
        while !state.phase.isTerminal, state.phase != .paused {
            if stopAsked() { return readMail() }
            runApproved()
            if state.phase == .paused { break }
            if stopAsked() { return readMail() }
            state = TaskFlow.settle(spec, state)
            if state.phase.isTerminal { break }
            switch TaskFlow.next(spec, state) {
            case .rest:
                state.changes = snapshotChanges()
                return saved()
            case let .work(prompt): work(prompt)
            case .grade: grade()
            }
        }
        return state.phase.isTerminal ? end() : saved()
    }

    private func stopAsked() -> Bool { store.mail(id).contains { $0.message.kind == .stop } }

    /// Approved commands, once each. "Started" is saved before the command
    /// runs; one found started without an outcome is never run again.
    private func runApproved() {
        guard state.open.isEmpty else { return }
        for index in state.decisions.indices where state.decisions[index].kind == .command && state.decisions[index].answer == Decision.approve {
            guard state.decisions[index].outcome == nil, let command = state.decisions[index].command else { continue }
            guard state.decisions[index].startedAt == nil else {
                state.decisions[index].outcome = CommandOutcome(exitCode: nil, output: "")
                save()
                continue
            }
            state.decisions[index].startedAt = .now
            state.phase = .running
            state.now = "승인한 명령을 실행하는 중: \(command)"
            guard saved() else {
                // Not run, so not "started" either.
                state.decisions[index].startedAt = nil
                return pauseUnsaved()
            }
            let id = id, store = store
            state.decisions[index].outcome = ActionRunner.run(command, for: id, in: folder) { store.mail(id).contains { $0.message.kind == .stop } }
            save()
            if stopAsked() { return }
        }
    }

    private func work(_ prompt: String) {
        state.phase = .running
        state.now = state.session == nil ? "목표를 읽고 시작하는 중" : "이어서 진행하는 중"
        // Kept until the agent acts on it: a turn that dies first is told again.
        state.note = prompt == Prompts.start(spec) ? nil : prompt
        guard saved() else { return pauseUnsaved() }
        let setup = setup(schema: AgentReply.schema, name: "work")
        let command = ClientCommand.work(spec, session: state.session, prompt: TaskFlow.told(prompt, spec, state), hasSnapshot: state.hasSnapshot, setup: setup)
        let process = AgentProcess(task: id, client: spec.client, command: command, folder: folder, log: store.log(id),
                                   replyFile: spec.client == .codex ? setup.reply : nil)
        let book = UsageBook(store, id, .work, round: state.rounds.count + 1, client: spec.client, resumes: state.session)
        let end = process.run(onEvent: { [self] in follow($0) }, stopped: stopCheck())
        book.close(process.usage)
        switch end {
        case .stopped: return
        case let .limit(resumeAt, message): state = TaskFlow.paused(state, "사용 한도에 닿았습니다. \(message)", resumeAt: resumeAt)
        case let .failed(message): state = TaskFlow.paused(state, "진행하지 못했습니다. \(message)")
        case let .reply(data):
            guard let reply = try? JSONDecoder().decode(AgentReply.self, from: data) else {
                state = TaskFlow.paused(state, "에이전트의 답을 읽지 못했습니다.")
                break
            }
            state = TaskFlow.take(reply, permission: spec.permission, into: state)
            state.changes = snapshotChanges()
        }
        save()
    }

    private func follow(_ event: ClientEvent) {
        if let session = event.session, session != state.session {
            state.session = session
            save()
        }
        if let activity = event.activity {
            // The agent has the note once it acts on it.
            state.note = nil
            state.now = activity
            if Date().timeIntervalSince(lastSave) > 1 { save() }
        }
    }

    // MARK: Grading

    private func grade() {
        state.phase = .grading
        state.changes = snapshotChanges()
        state.now = "\(spec.grader.label)가 채점하는 중"
        guard saved() else { return pauseUnsaved() }
        let copy = store.gradeCopy(id)
        try? FileManager.default.removeItem(at: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        guard FolderSnapshot.clone(folder, to: copy) || (try? FileManager.default.copyItem(at: folder, to: copy)) != nil else {
            state = TaskFlow.paused(state, "채점할 복사본을 만들지 못했습니다. 디스크 공간을 확인해 주세요.")
            return
        }
        let check = spec.permission == .readOnly ? nil : spec.check.map { measure($0, in: copy) }
        if stopAsked() { return }
        if let check, !checkBefore(check) { return }
        let origin = check.flatMap { CheckCommand.origin(now: $0, before: state.checkBefore) }
        // Sent back over a comparison with an older copy does not count here.
        let compared = state.rounds.dropFirst(state.roundsBeforeSnapshot ?? 0).suffix(state.roundsUsed)
        let askedOnce = compared.contains { $0.checkOrigin?.isPerhapsNew == true }
        let checkGrade = check.map { CheckCommand.grade($0, before: state.checkBefore, origin: origin, askedOnce: askedOnce) }
        var failures: [GraderFailure] = []
        for client in spec.graders {
            switch askGrader(client, in: copy, check: check, origin: origin) {
            case let .success(grades):
                let round = GradeRound(number: state.rounds.count + 1, by: client, at: .now, grades: grades, check: checkGrade, checkOrigin: origin)
                state = TaskFlow.take(round, spec: spec, into: state)
                return save()
            case let .failure(failure):
                if failure.isStop { return }
                failures.append(failure)
            }
        }
        state = TaskFlow.paused(state, "채점하지 못했습니다. " + failures.map(\.message).joined(separator: " "), resumeAt: failures.compactMap(\.resumeAt).min())
    }

    private func measure(_ command: String, in copy: URL) -> CheckRun {
        let id = id, store = store
        return CheckCommand.measure(command, in: copy, keeping: [folder, snapshot.before]) { store.mail(id).contains { $0.message.kind == .stop } }
    }

    /// A check that failed is run on the folder as it was before the task too,
    /// to tell what this task broke from what was broken. The result is kept,
    /// also of one that took too long: twenty minutes more in every grading
    /// would tell nothing new. One the user stopped is run again next time.
    /// false: stopped, or the state cannot be saved.
    private func checkBefore(_ now: CheckRun) -> Bool {
        guard let code = now.exitCode, code != 0, state.checkBefore == nil, state.hasSnapshot else { return true }
        let copy = store.gradeBefore(id)
        try? FileManager.default.removeItem(at: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        guard FolderSnapshot.clone(snapshot.before, to: copy) else { return true }
        let line = state.now
        state.now = "시작 전 상태에서도 확인 명령을 돌려 보는 중"
        save()
        let before = measure(now.command, in: copy)
        if stopAsked() { return false }
        // Broken off with the runner: says nothing about the folder.
        if !BoundedProcess.isShuttingDown { state.checkBefore = before }
        state.now = line
        guard saved() else { pauseUnsaved(); return false }
        return true
    }

    private struct GraderFailure: Error { let message: String; var isStop = false; var resumeAt: Date? }

    /// A grading that skips a criterion is asked again once.
    private func askGrader(_ client: Client, in copy: URL, check: CheckRun?, origin: CheckOrigin?) -> Result<[Grade], GraderFailure> {
        let setup = setup(schema: GradeReply.schema, name: "grade")
        let prompt = Prompts.grade(spec, state: state, before: state.hasSnapshot ? snapshot.before.path : nil, check: check, origin: origin)
        var message = "\(client.label)의 채점에 빠진 기준이 있습니다."
        for _ in 0..<2 {
            let process = AgentProcess(task: id, client: client, command: .grade(by: client, prompt: prompt, setup: setup), folder: copy,
                                       log: store.gradeLog(id), replyFile: client == .codex ? setup.reply : nil)
            let book = UsageBook(store, id, .grading, round: state.rounds.count + 1, client: client, resumes: nil)
            let end = process.run(onEvent: { _ in }, stopped: stopCheck())
            book.close(process.usage)
            switch end {
            case .stopped: return .failure(GraderFailure(message: "", isStop: true))
            case let .limit(resumeAt, text): return .failure(GraderFailure(message: "\(client.label): 사용 한도에 닿았습니다. \(text)", resumeAt: resumeAt))
            case let .failed(text): return .failure(GraderFailure(message: "\(client.label): \(text)"))
            case let .reply(data):
                if let grades = (try? JSONDecoder().decode(GradeReply.self, from: data))?.covering(spec.gradedCriteria) { return .success(grades) }
                message = "\(client.label)의 채점에 빠진 기준이 있습니다."
            }
        }
        return .failure(GraderFailure(message: message))
    }

    // MARK: Helpers

    /// The inbox is a folder read; once a second is often enough.
    private func stopCheck() -> () -> Bool {
        var last = Date.distantPast
        return { [self] in
            guard Date().timeIntervalSince(last) > 0.7 else { return false }
            last = .now
            return stopAsked()
        }
    }

    private func setup(schema: String, name: String) -> ClientCommand.Setup {
        let file = directory.appendingPathComponent("\(name)-schema.json")
        try? Data(schema.utf8).write(to: file, options: .atomic)
        let servers = spec.client == .codex && spec.permission != .full && name == "work" ? CodexServers.names(in: folder) : []
        return ClientCommand.Setup(schema: file, reply: directory.appendingPathComponent("\(name)-reply.json"), program: program, codexServers: servers)
    }

    private func snapshotChanges() -> [FileChange] { state.hasSnapshot ? snapshot.changes() ?? state.changes : [] }

    private func end() -> Bool {
        state.changes = snapshotChanges()
        state.endedAt = .now
        if state.hasSnapshot, snapshot.changes() == nil { state.hasSnapshot = false }
        if state.hasSnapshot, let data = try? JSONEncoder().encode(snapshot.ends(of: state.changes)) { try? data.write(to: endsFile, options: .atomic) }
        return saved()
    }

    private func save() { _ = saved() }

    private func saved() -> Bool {
        lastSave = .now
        return (try? store.save(state, of: id)) != nil
    }

    private func pauseUnsaved() { state = TaskFlow.paused(state, "상태를 저장하지 못했습니다. 디스크 공간을 확인해 주세요.") }
}

/// The MCP servers written in Codex's config, which have to be turned off by
/// name. Those that plugins bring (`codex mcp list` shows them too) go with
/// `--disable plugins`; naming one is a config error.
enum CodexServers {
    static func names(in folder: URL) -> [String] {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"
        let files = [URL(fileURLWithPath: home).appendingPathComponent("config.toml"), folder.appendingPathComponent(".codex/config.toml")]
        return Array(Set(files.flatMap { names(inTOML: (try? String(contentsOf: $0, encoding: .utf8)) ?? "") })).sorted()
    }

    /// Without quotes: `-c` splits its key at dots and keeps quotes as text.
    static func names(inTOML text: String) -> [String] {
        text.components(separatedBy: .newlines).compactMap { line in
            guard let range = line.range(of: #"^\s*\[mcp_servers\.("[^"]+"|'[^']+'|[A-Za-z0-9_-]+)"#, options: .regularExpression) else { return nil }
            return line[range].range(of: "mcp_servers.").map { line[$0.upperBound..<range.upperBound].trimmingCharacters(in: CharacterSet(charactersIn: "\"'")) }
        }
    }
}
