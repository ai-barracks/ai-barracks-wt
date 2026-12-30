import SwiftUI
import WebKit

/// The runner against stand-ins for `claude` and `codex`: shell scripts that
/// hand out prepared replies in order and may change the folder first.
extension Checks {
    private struct Stage {
        let home: URL, folder: URL, store: TaskStore
    }

    private static let standIn = """
    #!/bin/bash
    # work/N.json, grade/N.json: replies in order, any.json for the others; N.sh runs first.
    who=$(basename "$0"); kind=work; out=""; prev=""
    for a in "$@"; do
      case "$a" in --safe-mode|--ephemeral) kind=grade ;; esac
      [ "$prev" = "-o" ] && out="$a"; prev="$a"
    done
    dir="$AIBWT_FAKE/$kind"; mkdir -p "$dir"
    n=$(( $(cat "$dir/n" 2>/dev/null || echo 0) + 1 )); echo $n > "$dir/n"
    { echo "== $who $n"; printf '%s\\n' "$@"; } >> "$dir/args"; cat > "$dir/prompt-$n"
    if [ "$who" = claude ]; then echo '{"type":"system","subtype":"init","session_id":"sess-1"}'; else echo '{"type":"thread.started","thread_id":"sess-1"}'; fi
    [ -f "$dir/$n.sh" ] && . "$dir/$n.sh"
    reply="$dir/$n.json"; [ -f "$reply" ] || reply="$dir/any.json"
    [ -f "$reply" ] || exit 1
    if [ "$who" = claude ]; then printf '{"type":"result","is_error":false,"session_id":"sess-1","structured_output":%s}\\n' "$(cat "$reply")"; else cat "$reply" > "$out"; fi
    """

    func runners() {
        let bin = folder("bin")
        for name in ["claude", "codex"] {
            write(Self.standIn, bin.appendingPathComponent(name))
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent(name).path)
        }
        UserShell.use(bin.path + ":/usr/bin:/bin:/usr/sbin:/sbin")
        wholeTask(); occupiesFirst(); rework(); graderFallsBack(); staysOneSided(); graderLimited(); limitEndsMeanwhile(); limitEndsFirst(); neverTwice(); stops(); limits(); queue(); undoes(); folderGone(); diskFull(); aroundStore(); answerKept(); resumedAfterAnother(); brokenCheck()
        unsetenv("AIBWT_FAKE")
    }

    /// The app hands over, a runner process of its own does the work, and the
    /// app sees it end — through the files only.
    @MainActor
    func app() async {
        let stage = stage("app")
        setenv("AIBWT_HOME", stage.store.root.path, 1)
        defer { unsetenv("AIBWT_HOME"); unsetenv("AIBWT_FAKE") }
        script(stage, "work", 1, reply(.ask, questions: [.init(question: "색?", why: "", options: ["파랑"], recommend: "파랑")]))
        script(stage, "work", 2, reply()); grade(stage, 1, [.met])
        let barrack = Barrack(name: "demo", path: stage.folder.path)
        let model = AppModel(store: stage.store)
        model.hand("  목표 글\n", criteria: "하나", choices: TaskDefaults(parallel: true), in: barrack)
        expect(model.tasks.first?.spec.goal == "목표 글" && model.selected == model.tasks.first?.id && model.defaults(for: barrack).parallel, "맡기면 그 일감이 열리고 고른 값을 기억한다")
        await wait(model) { $0.phase == .waiting }
        guard let task = model.tasks.first, let question = task.state.open.first else { return expect(false, "앱이 띄운 실행기가 질문까지 간다", model.tasks.first?.state.now ?? "없음") }
        expect(model.count == 1 && model.waiting(in: barrack) == 1, "내 결정에 하나가 뜬다")
        model.answer(task, question, "파랑")
        expect(model.count == 0, "답한 결정은 바로 사라진다")
        await wait(model) { $0.phase == .done }
        expect(model.tasks.first?.state.phase == .done, "답하면 끝까지 가고 앱이 안다", model.tasks.first?.state.now ?? "없음")
        expect(Notifier.line(task.state, model.tasks[0].state) == "일감이 끝났습니다" && Notifier.line(TaskState(phase: .running), task.state) == "결정이 필요합니다", "결정과 끝남만 알린다")
        model.remove(model.tasks[0])
        expect(model.tasks.isEmpty && !FileManager.default.fileExists(atPath: stage.store.directory(task.id).path), "지운 일감은 복제본까지 사라진다")
    }

    /// Nobody presses anything: the app itself goes on once the limit is over.
    /// The clock is not moved; the saved times are, by the same amount.
    @MainActor
    func limitEnds() async {
        let stage = stage("limit-ends")
        setenv("AIBWT_HOME", stage.store.root.path, 1)
        defer { unsetenv("AIBWT_HOME"); unsetenv("AIBWT_FAKE") }
        try? stage.store.create(spec(folder: stage.folder.path, client: .codex))
        limitGrading(stage)
        drain(stage)
        let limited = state(stage), model = AppModel(store: stage.store)
        func isLeftAlone(_ state: TaskState) -> Bool {
            put(state, stage)
            model.refresh(); model.runWhatIsNeeded()
            return !stage.store.hasMail("t1") && self.state(stage).phase == .paused
        }
        expect(isLeftAlone(limited), "채점 한도가 풀리기 전에는 앱이 이어 가지 않는다")
        var unknown = limited
        unknown.resumeAt = nil
        expect(isLeftAlone(unknown), "풀리는 때를 모르면 앱이 저절로 이어 가지 않는다")
        // The app has read "paused"; the runner then saves the stop and takes the message away.
        var due = limited
        due.resumeAt = Date().addingTimeInterval(-120)
        due.updatedAt = Date().addingTimeInterval(-240)
        put(due, stage)
        model.refresh()
        put(TaskFlow.apply(TaskMessage(kind: .stop), to: due), stage)
        model.runWhatIsNeeded()
        expect(!stage.store.hasMail("t1") && self.state(stage).phase == .stopped, "그사이 중지한 일감을 앱이 되살리지 않는다")
        stage.store.discard(stage.store.mail("t1").map(\.file))
        grade(stage, 3, [.met, .met])
        var over = limited
        let passed = limited.resumeAt.map { $0.timeIntervalSinceNow + 120 } ?? 0
        over.resumeAt = limited.resumeAt?.addingTimeInterval(-passed)
        over.updatedAt = limited.updatedAt?.addingTimeInterval(-passed)
        put(over, stage)
        await wait(model) { $0.phase == .done }
        let now = state(stage)
        expect(now.phase == .done && seen(stage, "work/n").hasPrefix("1") && seen(stage, "grade/n").hasPrefix("3"), "한도가 풀리면 앱이 저절로, 일을 다시 하지 않고 채점부터 이어 간다",
               "\(now.phase) \(now.now) work \(seen(stage, "work/n")) grade \(seen(stage, "grade/n"))")
    }

    /// The state with its own times: `save` would stamp it with now.
    private func put(_ state: TaskState, _ stage: Stage) {
        write(String(decoding: (try? JSONEncoder().encode(state)) ?? Data(), as: UTF8.self), stage.store.directory("t1").appendingPathComponent("state.json"))
    }

    @MainActor
    private func wait(_ model: AppModel, _ isThere: (TaskState) -> Bool) async {
        for _ in 0..<100 {
            model.refresh()
            if let state = model.tasks.first?.state, isThere(state) { return }
            model.runWhatIsNeeded()
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    private func stage(_ name: String, _ files: [String: String] = ["old.txt": "old"]) -> Stage {
        let home = folder("run-\(name)")
        setenv("AIBWT_FAKE", home.appendingPathComponent("fake").path, 1)
        return Stage(home: home, folder: folder("run-\(name)/barrack", files), store: TaskStore(root: home.appendingPathComponent("home")))
    }

    private func script(_ stage: Stage, _ kind: String, _ number: Int, _ value: some Encodable, shell: String? = nil) {
        let directory = stage.home.appendingPathComponent("fake/\(kind)")
        write(String(decoding: (try? JSONEncoder().encode(value)) ?? Data(), as: UTF8.self), directory.appendingPathComponent("\(number).json"))
        if let shell { write(shell, directory.appendingPathComponent("\(number).sh")) }
    }

    private func grade(_ stage: Stage, _ number: Int, _ verdicts: [Verdict]) {
        script(stage, "grade", number, GradeReply(results: verdicts.enumerated().map { Grade(id: "c\($0.offset + 1)", verdict: $0.element, evidence: "근거\(number)") }))
    }

    private func drain(_ stage: Stage) { TaskRunner(store: stage.store, folder: stage.folder.path, program: "/usr/bin/true").drain() }
    private func state(_ stage: Stage, _ id: String = "t1") -> TaskState { stage.store.load(id)?.state ?? TaskState() }
    private func seen(_ stage: Stage, _ file: String) -> String { text(stage.home.appendingPathComponent("fake/\(file)")) ?? "" }

    private func wholeTask() {
        let stage = stage("whole")
        try? stage.store.create(spec(folder: stage.folder.path))
        let action = AgentReply.Action(title: "기록", command: "echo ran >> ../ran.txt; echo 출력", why: "")
        script(stage, "work", 1, reply(.ask, questions: [.init(question: "색?", why: "", options: ["파랑"], recommend: "파랑")], actions: [action]), shell: "echo new > made.txt; rm old.txt")
        script(stage, "work", 2, reply(.done), shell: "echo 파랑 > color.txt")
        grade(stage, 1, [.met, .met])
        drain(stage)
        var now = state(stage)
        expect(now.phase == .waiting && now.open.count == 2 && now.session == "sess-1", "나머지를 끝내고 질문과 명령만 남긴다", "\(now.phase) \(now.now)")
        expect(now.changes.map(\.path) == ["made.txt", "old.txt"], "기다리는 동안에도 바뀐 파일이 보인다", "\(now.changes)")
        expect(!FileManager.default.fileExists(atPath: stage.home.appendingPathComponent("ran.txt").path), "승인 전에는 명령을 실행하지 않는다")
        guard now.open.count == 2 else { return }
        try? stage.store.send(TaskMessage(kind: .answer, decision: now.open[0].id, text: "파랑"), to: "t1")
        try? stage.store.send(TaskMessage(kind: .answer, decision: now.open[1].id, text: Decision.approve), to: "t1")
        drain(stage)
        now = state(stage)
        expect(now.phase == .done && now.rounds.count == 1 && now.rounds[0].by == .codex, "답을 받아 이어서 끝내고 다른 쪽이 채점한다", "\(now.phase) \(now.now)")
        expect(text(stage.home.appendingPathComponent("ran.txt")) == "ran\n", "승인한 명령을 한 번 실행한다")
        let told = seen(stage, "work/prompt-2")
        expect(told.contains("답: 파랑") && told.contains("종료 코드 0") && told.contains("| 출력"), "답과 명령의 결과를 에이전트가 받는다", told)
        expect(seen(stage, "grade/prompt-1").contains("> 종료 코드 0\n> 출력"), "채점자는 앱이 실행한 명령과 결과도 본다", seen(stage, "grade/prompt-1"))
        expect(seen(stage, "work/args").contains("--resume\nsess-1"), "같은 대화를 이어 간다")
        expect(!FileManager.default.fileExists(atPath: stage.store.directory("t1").appendingPathComponent("grade").path), "채점용 복제본은 지운다")
    }

    /// Read by the agents themselves, before they do anything.
    private func occupiesFirst() {
        let stage = stage("occupied")
        try? stage.store.create(spec(folder: stage.folder.path))
        let seenFile = ShellQuote.quote(stage.home.appendingPathComponent("fake/seen").path)
        let look = "{ echo \"$AIBWT_TASK_ID\"; cat \(ShellQuote.quote(Occupancy.file("t1", in: stage.store.occupancy).path)); echo; } >> \(seenFile)"
        script(stage, "work", 1, reply(), shell: look); grade(stage, 1, [.met, .met])
        write(look, stage.home.appendingPathComponent("fake/grade/1.sh"))
        // Nothing can be recorded: a file is where the folder should be.
        write("x", stage.store.occupancy)
        drain(stage)
        expect(seen(stage, "work/n").isEmpty && state(stage).phase != .done, "폴더를 쓴다고 적지 못하면 에이전트를 돌리지 않는다", "\(state(stage).phase) \(seen(stage, "work/n"))")
        try? FileManager.default.removeItem(at: stage.store.occupancy)
        if state(stage).phase == .paused { try? stage.store.send(TaskMessage(kind: .resume), to: "t1") }
        drain(stage)
        let lines = seen(stage, "seen").split(separator: "\n").map(String.init)
        expect(lines.count == 4 && lines[0] == "t1" && lines[1].contains(#""phase":"running""#), "에이전트가 시작하기 전에 폴더를 쓴다고 적고, 일감의 이름을 환경 변수로 준다", "\(lines)")
        expect(lines.count == 4 && lines[2] == "t1" && lines[3].contains(#""phase":"grading""#), "채점하는 에이전트에도 똑같이 한다", "\(lines)")
        expect(occupancy("t1", in: stage.store)?["phase"] as? String == "done" && occupancy("t1", in: stage.store)?["ended_at"] as? Int != nil, "끝나면 끝난 때를 적는다")
    }

    private func rework() {
        let stage = stage("rework", ["old.txt": "old", "check.sh": "test -f fixed.txt"])
        try? stage.store.create(spec(folder: stage.folder.path, client: .codex, check: "sh check.sh"))
        script(stage, "work", 1, reply()); grade(stage, 1, [.met, .met])
        script(stage, "work", 2, reply(), shell: "echo x > fixed.txt"); grade(stage, 2, [.met, .unmet])
        script(stage, "work", 3, reply())
        script(stage, "grade", 3, GradeReply(results: [Grade(id: "c1", verdict: .met, evidence: "")])); grade(stage, 4, [.met, .met])
        drain(stage)
        let now = state(stage)
        expect(now.phase == .done && now.rounds.map(\.isMet) == [false, false, true], "확인 명령과 기준을 모두 채울 때까지 다시 시킨다", "\(now.phase) \(now.rounds.map(\.isMet)) \(now.now)")
        expect(seen(stage, "work/prompt-2").contains("종료 코드 1") && seen(stage, "work/prompt-3").contains("근거2"), "왜 못 채웠는지 에이전트가 받는다")
        expect(seen(stage, "work/prompt-3").contains("직전 회차에는 충족이었던 기준:\n- c2 둘\n") && !seen(stage, "work/prompt-2").contains("직전 회차"), "직전 회차에는 충족이던 기준인지도 받는다", seen(stage, "work/prompt-3"))
        expect(seen(stage, "grade/n").hasPrefix("4"), "빠진 기준이 있는 채점은 다시 시킨다", seen(stage, "grade/n"))
        expect(seen(stage, "grade/args").contains("== claude"), "Codex가 한 일은 Claude가 채점한다")
        let toml = "[mcp_servers.mail]\ncommand = \"x\"\n[mcp_servers.mail.env]\nA = \"1\"\n[mcp_servers.\"my.tool\"]\n# [mcp_servers.off]\n[features]\n"
        expect(CodexServers.names(inTOML: toml) == ["mail", "mail", "my.tool"], "Codex 설정에 적힌 연결 도구를 찾는다", "\(CodexServers.names(inTOML: toml))")
    }

    private func graderFallsBack() {
        let stage = stage("fallback")
        try? stage.store.create(spec(folder: stage.folder.path))
        script(stage, "work", 1, reply())
        grade(stage, 2, [.met, .met])
        drain(stage)
        let now = state(stage)
        expect(now.phase == .done && now.rounds.first?.by == .claude, "채점할 쪽을 쓸 수 없으면 같은 쪽의 새 실행이 채점한다", "\(now.phase) \(now.now)")
    }

    /// "한쪽에만 보여야 하면": the copy of the folder never reaches the other company.
    private func staysOneSided() {
        let stage = stage("one-side")
        try? stage.store.create(spec(folder: stage.folder.path, grader: .claude))
        script(stage, "work", 1, reply())
        // The first grading fails; the other client would have an answer ready.
        grade(stage, 2, [.met, .met])
        drain(stage)
        let now = state(stage)
        expect(!seen(stage, "grade/args").contains("== codex"), "같은 쪽이 채점하는 일감은 채점하지 못해도 다른 쪽에 넘기지 않는다", "\(now.rounds.map(\.by))")
        expect(now.phase == .paused && now.now.contains("채점하지 못했습니다"), "넘기는 대신 멈추고 알린다", "\(now.phase) \(now.now)")
    }

    /// The first grading meets a usage limit that ends in 2096; the other client fails too.
    private func limitGrading(_ stage: Stage) {
        script(stage, "work", 1, reply())
        write("echo '{\"type\":\"rate_limit_event\",\"rate_limit_info\":{\"status\":\"rejected\",\"resetsAt\":4000000000}}'", stage.home.appendingPathComponent("fake/grade/1.sh"))
    }

    private func graderLimited() {
        let stage = stage("grade-limit")
        try? stage.store.create(spec(folder: stage.folder.path, client: .codex))
        limitGrading(stage)
        drain(stage)
        let now = state(stage)
        expect(now.phase == .paused && RunnerNeed.goesOnAt(now) == Date(timeIntervalSince1970: 4_000_000_000), "채점 중 한도도 풀리는 때를 남긴다", "\(String(describing: now.resumeAt))")
        expect(now.now.contains("Claude: 사용 한도") && now.now.contains("Codex:"), "채점하지 못한 두 쪽의 이유를 모두 알린다", now.now)
        grade(stage, 3, [.met, .met])
        try? stage.store.send(TaskMessage(kind: .resume), to: "t1")
        drain(stage)
        expect(state(stage).phase == .done && seen(stage, "work/n").hasPrefix("1"), "이어 하기를 누르면 일을 다시 하지 않고 채점부터 한다", "\(state(stage).phase) \(seen(stage, "work/n"))")
    }

    /// Claude's word that a limit ends in so many seconds.
    private static func limit(in seconds: Int) -> String {
        #"echo "{\"type\":\"rate_limit_event\",\"rate_limit_info\":{\"status\":\"rejected\",\"resetsAt\":$(( $(date +%s) + \#(seconds) ))}}""#
    }

    /// The limit ends before the client that named its end has quit, or before the state is written.
    private func limitEndsFirst() {
        for (name, kind, script) in [("work", "work", Self.limit(in: 2) + "; sleep 3"), ("grade", "grade", Self.limit(in: 2) + "; sleep 3"), ("past", "grade", Self.limit(in: -60))] {
            let stage = stage("limit-first-\(name)")
            try? stage.store.create(spec(folder: stage.folder.path, grader: .claude))
            if kind == "grade" { self.script(stage, "work", 1, reply()) }
            write(script, stage.home.appendingPathComponent("fake/\(kind)/1.sh"))
            drain(stage)
            let now = state(stage)
            expect(now.phase == .paused && (RunnerNeed.goesOnAt(now) != nil) == (name != "past"),
                   name == "past" ? "받을 때 이미 지난 때는 믿지 않는다" : "클라이언트가 끝나기 전에 한도가 풀려도 앱이 이어 갈 수 있다 (\(name))",
                   "\(now.phase) \(String(describing: now.resumeAt)) \(String(describing: now.updatedAt))")
        }
        // Clearing the grader's copy of a big folder takes a while.
        let stage = stage("limit-first-save")
        try? stage.store.create(spec(folder: stage.folder.path))
        try? stage.store.save(TaskFlow.paused(TaskState(), "", resumeAt: Date().addingTimeInterval(-1)), of: "t1")
        expect(RunnerNeed.goesOnAt(state(stage)) != nil, "상태를 적는 사이에 한도가 풀려도 앱이 이어 갈 수 있다")
    }

    /// The limit of the first grader ends while the second one is still trying.
    private func limitEndsMeanwhile() {
        let stage = stage("grade-limit-over")
        try? stage.store.create(spec(folder: stage.folder.path, client: .codex))
        script(stage, "work", 1, reply())
        write(Self.limit(in: 2), stage.home.appendingPathComponent("fake/grade/1.sh"))
        write("sleep 3", stage.home.appendingPathComponent("fake/grade/2.sh"))
        drain(stage)
        let now = state(stage)
        expect(now.phase == .paused && RunnerNeed.goesOnAt(now) != nil, "다른 쪽이 채점해 보는 사이에 한도가 풀려도 앱이 이어 갈 수 있다", "\(String(describing: now.resumeAt)) \(String(describing: now.updatedAt))")
    }

    private func neverTwice() {
        let stage = stage("crash")
        try? stage.store.create(spec(folder: stage.folder.path))
        // Killed right after the approved command started.
        var state = TaskState(phase: .running, session: "sess-1")
        state.decisions = [Decision(id: "a1", kind: .command, title: "", detail: "", command: "echo again >> ../ran.txt", answer: Decision.approve, startedAt: .now)]
        try? stage.store.save(state, of: "t1")
        script(stage, "work", 1, reply()); grade(stage, 1, [.met, .met])
        drain(stage)
        expect(!FileManager.default.fileExists(atPath: stage.home.appendingPathComponent("ran.txt").path), "실행 중에 꺼졌던 명령을 다시 실행하지 않는다")
        expect(seen(stage, "work/prompt-1").contains("결과를 확인하지 못했다"), "결과를 모른다고 에이전트에게 말한다", seen(stage, "work/prompt-1"))
    }

    private func stops() {
        let stage = stage("stop")
        try? stage.store.create(spec(folder: stage.folder.path))
        script(stage, "work", 1, reply(), shell: "echo half > half.txt; sleep 30; echo late > late.txt")
        let store = stage.store
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { try? store.send(TaskMessage(kind: .stop), to: "t1") }
        let start = Date()
        drain(stage)
        let now = state(stage)
        expect(now.phase == .stopped && Date().timeIntervalSince(start) < 10, "중지하면 돌고 있는 에이전트가 바로 멈춘다", "\(now.phase) \(Date().timeIntervalSince(start))")
        expect(now.changes.map(\.path) == ["half.txt"] && now.endedAt != nil, "중지해도 바꾼 파일은 남고 보인다", "\(now.changes)")
        script(stage, "work", 2, reply()); grade(stage, 1, [.met, .met])
        try? stage.store.send(TaskMessage(kind: .resume), to: "t1")
        drain(stage)
        expect(state(stage).phase == .done && seen(stage, "work/prompt-2").contains("목표 글"), "다시 시키면 목표와 함께 이어 간다", "\(state(stage).now)")
    }

    private func limits() {
        let stage = stage("limit")
        try? stage.store.create(spec(folder: stage.folder.path, client: .codex))
        write("echo '{\"type\":\"turn.failed\",\"error\":{\"message\":\"You have hit your usage limit.\"}}'", stage.home.appendingPathComponent("fake/work/1.sh"))
        drain(stage)
        expect(state(stage).phase == .paused && state(stage).now.contains("한도"), "한도에 닿으면 멈추고 알린다", state(stage).now)
        script(stage, "work", 2, reply()); grade(stage, 1, [.met, .met])
        try? stage.store.send(TaskMessage(kind: .resume), to: "t1")
        drain(stage)
        expect(state(stage).phase == .done, "이어 하기를 누르면 끝까지 간다", state(stage).now)
    }

    private func queue() {
        let stage = stage("queue")
        try? stage.store.create(spec("t1", folder: stage.folder.path)); try? stage.store.create(spec("t2", folder: stage.folder.path))
        script(stage, "work", 1, reply(.ask, questions: [.init(question: "?", why: "", options: [], recommend: "")]))
        drain(stage)
        expect(state(stage, "t1").phase == .waiting && state(stage, "t2").phase == .queued, "앞 일감이 기다리면 뒤 일감은 시작하지 않는다")
        script(stage, "work", 2, reply()); script(stage, "work", 3, reply())
        grade(stage, 1, [.met, .met]); grade(stage, 2, [.met, .met])
        try? stage.store.send(TaskMessage(kind: .answer, decision: state(stage, "t1").open.first?.id, text: "네"), to: "t1")
        drain(stage)
        expect(state(stage, "t1").phase == .done && state(stage, "t2").phase == .done, "앞이 끝나면 다음 일감이 이어서 끝난다")
    }

    private func undoes() {
        let stage = stage("undo")
        try? stage.store.create(spec(folder: stage.folder.path))
        script(stage, "work", 1, reply(), shell: "rm old.txt; echo n > new.txt"); grade(stage, 1, [.met, .met])
        drain(stage)
        try? stage.store.send(TaskMessage(kind: .undo), to: "t1")
        drain(stage)
        expect(text(stage.folder.appendingPathComponent("old.txt")) == "old" && !FileManager.default.fileExists(atPath: stage.folder.appendingPathComponent("new.txt").path),
               "끝난 일감을 시작 전으로 되돌린다", "\(state(stage).undo.map { "\($0)" } ?? "nil")")
        let kept = stage.store.directory("t1").appendingPathComponent("after")
        expect(text(kept.appendingPathComponent("new.txt")) == "n\n", "되돌리기 직전 상태도 남겨 둔다: 그사이 사용자가 만든 파일일 수 있다")
        expect(state(stage).undo == UndoResult(restored: 2, skipped: []) && !stage.store.hasMail("t1"), "몇 개를 되돌렸는지 남긴다")
    }

    /// Nothing can be saved: end instead of trying forever.
    private func diskFull() {
        let stage = stage("full")
        try? stage.store.create(spec(folder: stage.folder.path))
        script(stage, "work", 1, reply())
        let directory = stage.store.directory("t1").path
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
        let start = Date()
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory) }
        drain(stage)
        expect(Date().timeIntervalSince(start) < 4 && seen(stage, "work/n").isEmpty, "상태를 저장하지 못하면 에이전트를 돌리지 않고 끝난다", "\(Date().timeIntervalSince(start))초, \(seen(stage, "work/n"))")
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
    }

    /// The answer cannot be saved: it stays in the inbox for the next try.
    private func answerKept() {
        let stage = stage("kept")
        try? stage.store.create(spec(folder: stage.folder.path))
        var state = TaskState(phase: .waiting, session: "s")
        state.decisions = [Decision(id: "q", kind: .question, title: "색?", detail: "")]
        try? stage.store.save(state, of: "t1")
        try? stage.store.send(TaskMessage(kind: .answer, decision: "q", text: "파랑"), to: "t1")
        let directory = stage.store.directory("t1").path
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory)
        drain(stage)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory)
        expect(stage.store.hasMail("t1"), "답을 저장하지 못하면 답을 버리지 않는다")
        script(stage, "work", 1, reply()); grade(stage, 1, [.met, .met])
        drain(stage)
        expect(self.state(stage).phase == .done && seen(stage, "work/prompt-1").contains("답: 파랑"), "저장할 수 있게 되면 그 답으로 이어 간다", self.state(stage).now)
    }

    /// A stopped task goes on after another one worked in the same folder.
    private func resumedAfterAnother() {
        let stage = stage("after-another")
        try? stage.store.create(spec("t1", folder: stage.folder.path)); try? stage.store.create(spec("t2", folder: stage.folder.path))
        script(stage, "work", 1, reply(.ask, questions: [.init(question: "?", why: "", options: [], recommend: "")]), shell: "echo a > a.txt")
        drain(stage)
        try? stage.store.send(TaskMessage(kind: .stop), to: "t1")
        script(stage, "work", 2, reply(.ask, questions: [.init(question: "?", why: "", options: [], recommend: "")]))
        drain(stage)
        // t2 waits; t1 asks to go on; then t2 makes a file and ends.
        try? stage.store.send(TaskMessage(kind: .resume), to: "t1")
        drain(stage)
        script(stage, "work", 3, reply(), shell: "echo b > b.txt"); grade(stage, 1, [.met, .met])
        script(stage, "work", 4, reply(), shell: "echo c > c.txt"); grade(stage, 2, [.met, .met])
        try? stage.store.send(TaskMessage(kind: .answer, decision: state(stage, "t2").open.first?.id, text: "네"), to: "t2")
        drain(stage)
        expect(state(stage, "t1").phase == .done && state(stage, "t1").changes.map(\.path) == ["c.txt"], "이어 한 일감이 다른 일감의 파일을 제 것으로 세지 않는다", "\(state(stage, "t1").phase) \(state(stage, "t1").changes.map(\.path))")
    }

    // MARK: A check that failed before the task

    /// Every turn says it is done and every grading gives `verdicts`; `works` change the folder first.
    private func checked(_ name: String, _ check: String, works: [Int: String] = [:], verdicts: [Verdict] = [.met, .met]) -> (stage: Stage, state: TaskState) {
        let stage = stage("check-\(name)", ["result.txt": "1 failed\n"])
        try? stage.store.create(spec(folder: stage.folder.path, check: check))
        for number in 1...9 {
            script(stage, "work", number, reply(), shell: works[number])
            grade(stage, number, verdicts)
        }
        drain(stage)
        return (stage, state(stage))
    }

    private func told(_ stage: Stage, _ state: TaskState) -> String {
        "work \(seen(stage, "work/n")) \(state.phase) \(state.rounds.map { "\(String(describing: $0.checkOrigin)) \(String(describing: $0.check?.verdict))" }) \(state.open.map { "\($0.kind) \($0.options)" }) \(state.now)"
    }

    private func brokenCheck() {
        failedBefore(); failedByTask(); failsOtherwise(); requiredByGoal(); comparedOnce(); comparesAgain(); countsAgain(); countsAgainAfterLimit(); checkLine(); stoppedWhileComparing(); originalStays(); leftovers()
    }

    private func failedBefore() {
        let (stage, asked) = checked("same", "cat result.txt; exit 1", works: [1: "echo x > made.txt"])
        expect(seen(stage, "work/n") == "1\n" && asked.phase == .waiting && asked.rounds.map(\.checkOrigin) == [.same] && asked.open.map(\.options) == [[Decision.accept]],
               "시작 전에도 같은 내용으로 실패한 확인은 다시 시키지 않고 묻는다", told(stage, asked))
        let prompt = seen(stage, "grade/prompt-1")
        expect(prompt.contains("> cat result.txt; exit 1\n> 종료 코드 1\n> 1 failed\n시작 전에도 같은 내용으로 실패했다."), "채점자는 확인 명령과 그 결과, 시작 전과의 구분을 받는다", prompt)
        try? stage.store.send(TaskMessage(kind: .answer, decision: asked.open.first?.id, text: Decision.accept), to: "t1")
        drain(stage)
        let now = state(stage)
        expect(now.phase == .done && now.rounds.last?.isMet == false && now.rounds.last?.checkOrigin == .same && now.label == "끝냄 (확인 명령 실패)", "알고 끝내도 충족으로 바꾸지 않는다", "\(told(stage, now)) \(now.label)")
    }

    private func failedByTask() {
        let (stage, now) = checked("new", "test ! -f bad.txt", works: [1: "echo x > bad.txt"])
        expect(seen(stage, "work/n") == "3\n" && now.rounds.map(\.checkOrigin) == [.new, .new, .new] && now.open.map(\.kind) == [.unmet], "시작 전에는 통과한 확인이 실패하면 세 번까지 다시 시킨다", told(stage, now))
    }

    private func failsOtherwise() {
        let (stage, now) = checked("different", "cat result.txt; exit 1", works: [1: "echo '2 failed' >> result.txt"])
        expect(seen(stage, "work/n") == "2\n" && now.rounds.map { $0.check?.verdict } == [.unmet, .cannotVerify] && now.open.map(\.options) == [[Decision.accept]], "내용이 다르면 한 번만 다시 시키고 묻는다", told(stage, now))
        let (silent, end) = checked("silent", "exit 1")
        expect(seen(silent, "work/n") == "2\n" && end.rounds.map { $0.check?.verdict } == [.unmet, .cannotVerify] && end.open.map(\.options) == [[Decision.accept]], "출력이 없는 실패는 같은 실패로 보지 않는다", told(silent, end))
        let words = [end.open.first?.title, end.open.first?.detail, end.rounds.first?.check?.evidence].map { $0 ?? "" }
        expect(words.allSatisfy { $0.contains("출력이 없어 같은 실패인지 알 수 없습니다.") && !$0.contains("다르") && !$0.contains("다릅") }, "출력이 없으면 내용이 다르다고 하지 않는다", "\(words)")
    }

    private func requiredByGoal() {
        let (stage, now) = checked("goal", "cat result.txt; exit 1", verdicts: [.unmet, .met])
        expect(seen(stage, "work/n") == "3\n" && now.rounds.map(\.checkOrigin) == [.same, .same, .same] && now.open.map(\.kind) == [.unmet], "기준이 그 확인의 통과를 요구하면 시작 전부터 실패했어도 다시 시킨다", told(stage, now))
        let (sealed, asked) = checked("sealed", "echo 'sandbox-exec: sandbox_apply: Operation not permitted'; exit 1")
        expect(asked.checkBefore == nil && asked.phase == .waiting && asked.open.map(\.options) == [[Decision.confirmed]], "돌려 보지 못한 확인은 시작 전과 견주지 않고 지금처럼 묻는다", told(sealed, asked))
    }

    private func comparedOnce() {
        let places = scratch.appendingPathComponent("places")
        let (stage, now) = checked("once", "pwd >> \(ShellQuote.quote(places.path)); test ! -f bad.txt", works: [1: "echo x > bad.txt"])
        let ran = (text(places) ?? "").split(separator: "\n").map { ($0 as NSString).lastPathComponent }
        expect(now.rounds.count == 3 && ran == ["grade", "grade-before", "grade", "grade"], "끝까지 돈 시작 전 확인은 다시 돌리지 않는다", "\(ran) \(told(stage, now))")
        expect(!FileManager.default.fileExists(atPath: stage.store.directory("t1").appendingPathComponent("grade-before").path), "시작 전 확인에 쓴 복제본은 지운다")
    }

    /// What was measured belongs to the copy it was measured on.
    private func comparesAgain() {
        let stage = stage("check-again", ["result.txt": "1 failed\n"])
        try? stage.store.create(spec(folder: stage.folder.path, check: "cat result.txt; exit 1"))
        var old = TaskState()
        old.checkBefore = CheckRun(command: "", exitCode: 0, tail: "", digest: nil)
        try? stage.store.save(old, of: "t1")
        script(stage, "work", 1, reply()); grade(stage, 1, [.met, .met])
        drain(stage)
        expect(state(stage).rounds.map(\.checkOrigin) == [.same], "시작 전 복제를 새로 뜨면 시작 전 확인도 새로 한다", told(stage, state(stage)))
    }

    /// Sent back over another failure before the copy was taken again: that was a different comparison.
    private func countsAgain() {
        let stage = stage("check-count", ["result.txt": "1 failed\n"])
        try? stage.store.create(spec(folder: stage.folder.path, check: "cat result.txt; exit 1"))
        var old = TaskState(session: "sess-1")
        old.rounds = [GradeRound(number: 1, by: .codex, at: .now, grades: [], check: Grade(id: "check", verdict: .unmet, evidence: ""), checkOrigin: .different)]
        old.roundsUsed = 1
        try? stage.store.save(old, of: "t1")
        script(stage, "work", 1, reply(), shell: "echo '2 failed' >> result.txt"); script(stage, "work", 2, reply())
        grade(stage, 1, [.met, .met]); grade(stage, 2, [.met, .met])
        drain(stage)
        let now = state(stage)
        expect(now.rounds.map { $0.check?.verdict } == [.unmet, .unmet, .cannotVerify] && seen(stage, "work/n") == "2\n", "시작 전 복제를 새로 뜨면 다시 시킨 횟수도 새로 센다", told(stage, now))
    }

    /// The new comparison is saved, and then no grader can answer.
    private func countsAgainAfterLimit() {
        let stage = stage("check-count-limit", ["result.txt": "1 failed\n"])
        try? stage.store.create(spec(folder: stage.folder.path, check: "cat result.txt; exit 1"))
        var old = TaskState(session: "sess-1")
        old.rounds = [GradeRound(number: 1, by: .codex, at: .now, grades: [], check: Grade(id: "check", verdict: .unmet, evidence: ""), checkOrigin: .different)]
        old.roundsUsed = 1
        try? stage.store.save(old, of: "t1")
        script(stage, "work", 1, reply(), shell: "echo '2 failed' >> result.txt"); script(stage, "work", 2, reply())
        limitGrading(stage)
        for number in 3...6 { grade(stage, number, [.met, .met]) }
        drain(stage)
        let limited = state(stage)
        try? stage.store.send(TaskMessage(kind: .resume), to: "t1")
        drain(stage)
        let now = state(stage)
        expect(limited.phase == .paused && limited.checkBefore != nil && now.rounds.map { $0.check?.verdict } == [.unmet, .unmet, .cannotVerify] && now.roundsUsed == 3,
               "새로 견준 뒤 채점이 끊겨도 이전 복제와 견준 것은 세지 않는다", told(stage, limited) + " → " + told(stage, now))
    }

    /// From agent.yaml to the end of the task.
    private func checkLine() {
        func ended(_ name: String, _ line: String) -> TaskState {
            let stage = stage("check-line-" + name, ["agent.yaml": line + "\n", "verify all.sh": "echo 1 failed; exit 1\n"])
            try? stage.store.create(spec(folder: stage.folder.path, check: Barrack(name: "demo", path: stage.folder.path).check))
            script(stage, "work", 1, reply()); grade(stage, 1, [.met, .met])
            drain(stage)
            return state(stage)
        }
        let quoted = ended("quoted", "check: 'sh ''verify all.sh'''")
        expect(quoted.phase == .waiting && quoted.rounds.first?.check?.evidence.contains("1 failed") == true, "따옴표가 든 확인 명령도 잘리지 않고 돈다", "\(quoted.phase) \(quoted.now)")
        let broken = ended("broken", "check: 'sh' 'verify all.sh'")
        expect(broken.phase == .waiting && broken.rounds.first?.check?.verdict == .cannotVerify && broken.open.first?.detail.contains("읽지 못했습니다") == true, "읽지 못한 확인 명령은 사용자에게 묻는다", "\(broken.phase) \(broken.now)")
    }

    /// Both runs of the check, on a barrack outside the home folder.
    private func originalStays() {
        let place = scratch.appendingPathComponent("run-check-original").path
        let folder = ShellQuote.quote(place + "/barrack"), before = ShellQuote.quote(place + "/home/tasks/t1/before")
        let (stage, now) = checked("original", "rm -f \(folder)/result.txt \(before)/result.txt; echo x > \(folder)/more.txt; echo done; exit 1")
        let left = ["barrack", "home/tasks/t1/before"].map { text(stage.home.appendingPathComponent($0 + "/result.txt")) }
        expect(now.rounds.count == 1 && left == ["1 failed\n", "1 failed\n"] && now.changes.isEmpty, "확인 명령은 채점하는 동안 원래 폴더와 시작 전 상태를 바꾸지 못한다", "\(left) \(now.changes) \(told(stage, now))")
    }

    /// Copies left by a runner that died in the middle of a check.
    private func leftovers() {
        let stage = stage("check-left"), directory = stage.store.directory("t1")
        try? stage.store.create(spec(folder: stage.folder.path))
        var ended = TaskState(phase: .done)
        ended.endedAt = .now
        try? stage.store.save(ended, of: "t1")
        for name in ["grade", "grade-before"] { write("x", directory.appendingPathComponent(name + "/a.txt")) }
        drain(stage)
        expect(!["grade", "grade-before"].contains { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) }, "실행기가 죽어 남은 채점용 복제본을 다음 실행기가 지운다")
    }

    private func stoppedWhileComparing() {
        let stage = stage("check-stop"), store = stage.store
        let go = stage.home.appendingPathComponent("go"), ran = stage.home.appendingPathComponent("ran")
        let check = "case $PWD in *grade-before) echo x >> \(ShellQuote.quote(ran.path)); [ -f \(ShellQuote.quote(go.path)) ] || sleep 30;; esac; echo 1 failed; exit 1"
        try? store.create(spec(folder: stage.folder.path, check: check))
        script(stage, "work", 1, reply()); script(stage, "work", 2, reply()); grade(stage, 1, [.met, .met])
        let seen = Seen()
        DispatchQueue.global().async {
            // Not before the check has begun: the release build is fast.
            for _ in 0..<100 where !seen.line.hasPrefix("시작 전") || (try? Data(contentsOf: ran))?.isEmpty != false {
                usleep(200_000)
                seen.line = store.load("t1")?.state.now ?? ""
            }
            seen.sent = .now
            try? store.send(TaskMessage(kind: .stop), to: "t1")
        }
        drain(stage)
        let now = state(stage)
        expect(seen.line == "시작 전 상태에서도 확인 명령을 돌려 보는 중", "시작 전 확인을 하는 동안 그렇게 보인다", seen.line)
        expect(now.phase == .stopped && now.checkBefore == nil && Date().timeIntervalSince(seen.sent) < 10, "시작 전 확인을 하다 중지하면 바로 멈추고 그 결과는 남기지 않는다", told(stage, now))
        write("", go)
        try? store.send(TaskMessage(kind: .resume), to: "t1")
        drain(stage)
        expect(state(stage).rounds.map(\.checkOrigin) == [.same] && text(ran) == "x\nx\n", "중지로 끊긴 시작 전 확인은 이어 하면 다시 돌린다", told(stage, state(stage)))
    }

    private final class Seen: @unchecked Sendable { var line = "", sent = Date.distantPast }

    /// The app's own store inside the barrack cannot be copied into itself.
    private func aroundStore() {
        let stage = stage("around")
        let store = TaskStore(root: stage.folder.appendingPathComponent("inside"))
        try? store.create(spec(folder: stage.folder.path))
        script(stage, "work", 1, reply())
        TaskRunner(store: store, folder: stage.folder.path, program: "/usr/bin/true").drain()
        expect(store.load("t1")?.state.phase == .paused && seen(stage, "work/n").isEmpty, "앱의 저장소를 품은 폴더(홈 폴더 등)에는 맡기지 않는다", store.load("t1")?.state.now ?? "")
    }

    private func folderGone() {
        let stage = stage("gone")
        try? stage.store.create(spec(folder: stage.folder.path))
        try? FileManager.default.removeItem(at: stage.folder)
        drain(stage)
        expect(state(stage).phase == .paused && !FileManager.default.fileExists(atPath: stage.folder.path), "폴더가 없으면 만들지 않고 멈춘다", state(stage).now)
    }
}

extension Checks {
    /// Only in the packaged app: a bare binary has no renderer beside it.
    func renderer() async {
        guard Bundle.main.resourceURL.map({ FileManager.default.fileExists(atPath: $0.appendingPathComponent(TowerInfo.rendererDirectory).path) }) == true else { return }
        var hasFailed = false
        let coordinator = MarkdownWebView.Coordinator { hasFailed = true }
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), configuration: WKWebViewConfiguration())
        view.navigationDelegate = coordinator
        coordinator.load(into: view)
        coordinator.show("# 제목\n\n- 항목 **굵게**\n\n<script>x</script>", in: view)
        var text = ""
        for _ in 0..<50 where !text.contains("항목") && !hasFailed {
            try? await Task.sleep(for: .milliseconds(100))
            text = (try? await view.evaluateJavaScript("document.body.innerText")) as? String ?? ""
        }
        let hasTitle = (try? await view.evaluateJavaScript("document.querySelector('h1') !== null")) as? Bool ?? false
        expect(!hasFailed && hasTitle && text.contains("항목 굵게"), "문서를 서식대로 그린다", "\(hasFailed) \(text)")
    }
}
