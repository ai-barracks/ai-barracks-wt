import Foundation

/// Token usage: what the clients report, and that no call is counted twice.
/// The events have the shape Claude Code 2.1.358 and Codex 0.179.0 gave to a
/// stand-in server (docs/DESIGN.md, "토큰 사용량").
extension Checks {
    private func numbers(_ input: Int, _ write5m: Int, _ write1h: Int, _ read: Int, _ output: Int) -> TokenCount {
        TokenCount(input: input, cacheWrite5m: write5m, cacheWrite1h: write1h, cacheRead: read, output: output)
    }

    private func model(_ name: String, _ count: Int) -> String {
        #""\#(name)":{"inputTokens":\#(100 * count),"outputTokens":\#(7 * count),"cacheReadInputTokens":\#(1000 * count),"cacheCreationInputTokens":\#(30 * count),"cacheCreationEphemeral5mInputTokens":\#(10 * count),"cacheCreationEphemeral1hInputTokens":\#(20 * count),"costUSD":1}"#
    }

    /// `own` requests of the task's own conversation, `turn` with helpers, `total` since the conversation began.
    private func claude(own: Int, turn: Int?, total: Int, session: String = "s", model name: String = "claude-a") -> String {
        let since = turn.map { #","model_usage_since_last_result":{\#(model(name, $0))}"# } ?? ""
        return #"{"duration_ms":1,"session_id":"\#(session)","total_cost_usd":9,"usage":{"input_tokens":\#(100 * own),"cache_creation_input_tokens":\#(30 * own),"cache_read_input_tokens":\#(1000 * own),"output_tokens":\#(7 * own),"cache_creation":{"ephemeral_5m_input_tokens":\#(10 * own),"ephemeral_1h_input_tokens":\#(20 * own)}},"modelUsage":{\#(model(name, total))}\#(since),"is_error":false,"subtype":"success","type":"result"}"#
    }

    private func claudeStart(_ session: String = "s") -> String { #"{"type":"system","subtype":"init","session_id":"\#(session)"}"# }
    private func codexStart(_ thread: String = "t") -> String { #"{"type":"thread.started","thread_id":"\#(thread)"}"# }
    private func codex(_ count: Int) -> String {
        #"{"type":"turn.completed","usage":{"input_tokens":\#(1000 * count),"cached_input_tokens":\#(600 * count),"cache_write_input_tokens":\#(100 * count),"output_tokens":\#(50 * count),"reasoning_output_tokens":\#(5 * count)}}"#
    }
    /// What `codex(1)` means.
    private var codexOnce: TokenCount { TokenCount(input: 300, cacheWriteUnknown: 100, cacheRead: 600, output: 50) }
    private var claudeOnce: TokenCount { numbers(100, 10, 20, 1000, 7) }

    private func metered(_ lines: [String], from client: Client, after conversation: [ModelUsage] = []) -> UsageMeter {
        lines.compactMap { ClientEvents.parse($0, from: client)?.usage }.reduce(into: UsageMeter(conversation: conversation)) { $0.take($1) }
    }

    func usageEvents() {
        let helped = metered([claude(own: 2, turn: 3, total: 3)], from: .claude)
        expect(helped.used == [ModelUsage(model: "claude-a", tokens: numbers(300, 30, 60, 3000, 21))], "Claude: 나눠 맡긴 쪽까지 모델별로 센다", "\(helped)")
        let step = #"{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":""}],"usage":{"input_tokens":100,"output_tokens":7}}}"#
        expect(metered([step, step, claude(own: 1, turn: 1, total: 1)], from: .claude).used?.tokens == claudeOnce, "Claude: 되풀이되는 중간 사용량은 더하지 않는다")
        expect(metered([claude(own: 1, turn: 1, total: 5)], from: .claude).used?.tokens == claudeOnce, "Claude: 이어 한 대화의 누적값이 아니라 이번 것만 센다")
        // Older versions do not say what this turn alone used, with helpers.
        let before = [ModelUsage(model: "claude-a", tokens: numbers(300, 30, 60, 3000, 21))]
        expect(metered([claude(own: 1, turn: nil, total: 5)], from: .claude, after: before).used?.tokens == numbers(200, 20, 40, 2000, 14), "Claude: 누적값만 있으면 앞 호출과의 차이를 센다")
        expect(metered([claude(own: 4, turn: nil, total: 4)], from: .claude, after: before).used?.tokens == numbers(400, 40, 80, 4000, 28), "Claude: 누적이 아닌 값이면 그대로 센다")
        let twice = metered([claude(own: 1, turn: 1, total: 1), claude(own: 1, turn: 1, total: 2)], from: .claude)
        expect(twice.used?.tokens == numbers(200, 20, 40, 2000, 14), "Claude: 한 호출이 답을 두 번 내면 둘 다 센다", "\(twice)")
        let bare = metered([#"{"type":"result","session_id":"s","usage":{"input_tokens":5,"cache_creation_input_tokens":9,"output_tokens":1}}"#], from: .claude)
        expect(bare.used == [ModelUsage(model: nil, tokens: TokenCount(input: 5, cacheWriteUnknown: 9, output: 1))], "Claude: 얼마 동안 남는 캐시인지 모르면 모른다고 둔다", "\(bare)")
        expect(metered([#"{"type":"result","is_error":true,"session_id":"s"}"#], from: .claude).used == nil, "사용량 없이 끝난 호출은 0이 아니라 기록되지 않은 것이다")
        expect(metered([#"{"type":"result","session_id":"s","usage":{"input_tokens":-5,"output_tokens":1e300}}"#], from: .claude).used?.tokens.input == 0, "말이 안 되는 숫자에도 멈추지 않는다")

        let first = metered([codex(1)], from: .codex)
        expect(first.used == [ModelUsage(model: nil, tokens: codexOnce)], "Codex: 입력에서 캐시 읽기와 쓰기를 뺀다", "\(first)")
        expect(metered([codex(3)], from: .codex, after: first.conversation).used?.tokens == numbers(600, 0, 0, 1200, 100) + TokenCount(cacheWriteUnknown: 200), "Codex: 이어 한 대화는 앞 호출과의 차이를 센다")
        expect(metered([codex(1)], from: .codex, after: metered([codex(3)], from: .codex).conversation).used?.tokens == codexOnce, "Codex: 누적값이 줄었으면 새로 센 것으로 본다")
        expect(metered([#"{"type":"turn.failed","error":{"message":"x"}}"#], from: .codex).used == nil, "Codex: 실패한 호출은 기록되지 않은 것이다")
    }

    // MARK: Ledger and logs

    private func task(_ name: String, work: [String] = [], grading: [String] = [], phase: Phase = .done, client: Client = .claude, parallel: Bool = false) -> (TaskStore, TaskRecord) {
        let store = TaskStore(root: scratch.appendingPathComponent("usage-\(name)"))
        try? store.create(spec(client: client, parallel: parallel))
        var state = TaskState(phase: phase)
        state.rounds = [GradeRound(number: 1, by: client.other, at: .now, grades: [])]
        try? store.save(state, of: "t1")
        if !work.isEmpty { write(work.joined(separator: "\n") + "\n", store.log("t1")) }
        if !grading.isEmpty { write(grading.joined(separator: "\n") + "\n", store.gradeLog("t1")) }
        return (store, store.load("t1") ?? TaskRecord(spec: spec(), state: state))
    }

    private func entry(_ from: Int, _ to: Int, _ phase: UsagePhase = .work, _ count: Int? = 1) -> UsageEntry {
        UsageEntry(at: Date(timeIntervalSince1970: 1_798_000_000), phase: phase, round: 2, client: .codex,
                   models: count.map { [ModelUsage(model: nil, tokens: TokenCount(input: $0))] }, conversation: nil, from: from, to: to)
    }

    func usageReading() {
        let old = [claudeStart(), claude(own: 1, turn: nil, total: 1), claudeStart(), "{\"cut", claudeStart(), claude(own: 1, turn: nil, total: 2)]
        let grades = [codexStart("a"), codex(1), codexStart("b"), codex(2), claudeStart("c"), claude(own: 1, turn: 1, total: 1, session: "c", model: "claude-b")]
        let (store, record) = task("old", work: old, grading: grades)
        let usage = TaskUsage.read(record, in: store)
        expect(usage.of(.work).map { $0.models?.tokens } == [claudeOnce, nil, claudeOnce] && usage.missing() == 1, "장부가 없는 전의 일감은 기록에서 읽고, 끊긴 호출은 기록되지 않은 것으로 센다", "\(usage)")
        expect(usage.of(.grading).map(\.client) == [.codex, .codex, .claude] && usage.tokens(.grading) == codexOnce + codexOnce + codexOnce + claudeOnce, "채점 기록에는 앞 회차도 있고, 채점마다 새 대화로 센다", "\(usage.of(.grading))")
        expect(TaskUsage.read(record, in: TaskStore(root: scratch.appendingPathComponent("nowhere"))).calls.isEmpty, "기록이 없으면 센 호출도 없다")

        let codexLog = [codexStart(), codex(1), codexStart(), codexStart(), codex(4)]
        let (part, half) = task("part", work: codexLog, client: .codex)
        let second = codexLog[0].utf8.count + codexLog[1].utf8.count + 2
        UsageLedger.append(entry(0, second), to: part.ledger("t1"))
        let mixed = TaskUsage.read(half, in: part)
        expect(mixed.calls.count == 3 && mixed.tokens() == TokenCount(input: 1) + (codexOnce + codexOnce + codexOnce), "장부에 있는 호출은 기록에서 다시 세지 않고, 없는 것만 기록에서 센다", "\(mixed)")
        UsageLedger.append(entry(second, UsageLog.size(part.log("t1"))), to: part.ledger("t1"))
        expect(TaskUsage.read(half, in: part).tokens().total == 2, "장부가 모두 덮으면 기록은 쓰지 않는다")
        write((text(part.ledger("t1")) ?? "").replacingOccurrences(of: "\"to\":\(second)", with: "\"t"), part.ledger("t1"))
        expect(TaskUsage.read(half, in: part).tokens() == codexOnce + TokenCount(input: 1), "망가진 장부 줄의 호출은 기록에서 센다", "\(TaskUsage.read(half, in: part))")
        let mode = (try? FileManager.default.attributesOfItem(atPath: store.root.path)) == nil ? nil : { UsageLedger.append(self.entry(0, 1), to: store.ledger("t1")); return (try? FileManager.default.attributesOfItem(atPath: store.ledger("t1").path))?[.posixPermissions] as? Int }()
        expect(mode == 0o600, "장부는 본인만 읽는다", "\(String(describing: mode))")

        let (busy, running) = task("busy", work: [claudeStart(), claude(own: 1, turn: 1, total: 1), claudeStart()], phase: .running)
        expect(TaskUsage.read(running, in: busy).calls.count == 1, "아직 도는 호출은 기록되지 않은 것으로 세지 않는다", "\(TaskUsage.read(running, in: busy))")
        let (helped, parallel) = task("helped", work: [codexStart(), codex(1)], client: .codex, parallel: true)
        expect(TaskUsage.read(parallel, in: helped).hidesHelpers && !usage.hidesHelpers, "Codex가 나눠 맡긴 쪽은 빠졌다는 것을 안다")
    }

    /// Files nobody meant to be like this must neither count twice nor end the app.
    func usageDamaged() {
        let glued = [claudeStart(), "{\"cut" + claudeStart(), claude(own: 1, turn: 1, total: 1)]
        let (cut, one) = task("glued", work: glued)
        UsageLedger.append(entry(glued[0].utf8.count + 1 + 5, UsageLog.size(cut.log("t1"))), to: cut.ledger("t1"))
        let read = TaskUsage.read(one, in: cut)
        expect(read.tokens() == TokenCount(input: 1) && read.missing() == 1, "앞 호출이 줄 가운데서 끊겨도 다음 호출을 두 번 세지 않는다", "\(read)")

        let (gone, _) = task("gone", work: [codexStart()], client: .codex)
        let before = [ModelUsage(model: nil, tokens: codexOnce)]
        UsageLedger.append(UsageEntry(at: .now, phase: .work, round: 1, client: .codex, models: before, conversation: before, from: 0, to: 9_000), to: gone.ledger("t1"))
        UsageBook(gone, "t1", .work, round: 2, client: .codex, resumes: "t").close([codex(2)].compactMap { ClientEvents.parse($0, from: .codex)?.usage })
        expect(UsageLedger.read(gone.ledger("t1")).last?.models?.tokens == codexOnce, "기록이 지워져도 이어 한 대화의 앞 사용량을 다시 세지 않는다", "\(UsageLedger.read(gone.ledger("t1")))")

        let (huge, _) = task("huge", work: [claudeStart()])
        UsageLedger.append(entry(0, 1), to: huge.ledger("t1"))
        write((text(huge.ledger("t1")) ?? "").replacingOccurrences(of: "\"input\":1", with: "\"input\":\(Int.max)"), huge.ledger("t1"))
        expect(UsageLedger.read(huge.ledger("t1")).isEmpty, "말이 안 되는 숫자의 장부 줄은 쓰지 않는다")

        let empty = ClientEvents.parse(#"{"type":"result","session_id":"s","structured_output":null}"#, from: .claude)
        expect(empty != nil && empty?.reply == nil, "답이 null인 이벤트를 읽어도 꺼지지 않는다")
    }

    // MARK: Words

    func usageWords() {
        func call(_ phase: UsagePhase, _ tokens: TokenCount?) -> UsageCall { UsageCall(phase: phase, round: 1, client: .claude, at: nil, models: tokens.map { [ModelUsage(model: "m", tokens: $0)] }) }
        var usage = TaskUsage(calls: [call(.work, numbers(1_000, 0, 0, 1_200_000, 0)), call(.grading, numbers(0, 0, 0, 0, 34_567))])
        expect(usage.limitLine(rounds: 3) == "지금까지 3번 채점했고 토큰 1,235,567개를 썼습니다(일 1,201,000 · 채점 34,567). 그중 1,200,000개는 캐시에서 읽은 것입니다.", "채점 횟수에 닿으면 횟수와 쓴 토큰을 알린다", usage.limitLine(rounds: 3))
        expect(usage.fact == "토큰 1,235,567", "일감에 쓴 토큰이 보인다", usage.fact ?? "nil")
        usage.calls.append(call(.work, nil)); usage.hidesHelpers = true
        expect(usage.limitLine(rounds: 3).hasSuffix(" 사용량이 기록되지 않은 호출 1번은 빠져 있습니다. Codex가 나눠 맡긴 쪽의 사용량은 빠져 있습니다.") && usage.fact == "토큰 1,235,567 (일부 빠짐)", "빠진 것이 있으면 전부인 것처럼 보이지 않는다", usage.limitLine(rounds: 3))
        let unknown = TaskUsage(calls: [call(.work, nil)])
        expect(unknown.limitLine(rounds: 3) == "지금까지 3번 채점했습니다. 토큰 사용량은 기록되지 않았습니다." && unknown.fact == "토큰 기록 없음", "기록이 없으면 0이라고 하지 않는다", unknown.limitLine(rounds: 3))
        expect(TaskUsage().fact == nil, "아직 부르지 않은 일감에는 적지 않는다")

        let days = [["--usage"], ["--days", "7"], ["--days"], ["--days", "0"], ["--days", "x"], ["--days", "--json"]].map(UsageCommand.days)
        expect(days.map(\.isValid) == [true, true, false, false, false, false] && days[1].count == 7, "--days는 1 이상의 정수만 받는다", "\(days)")
        let (store, record) = task("command", work: [claudeStart(), claude(own: 1, turn: 1, total: 1)], grading: [codexStart(), codex(1), codexStart()])
        let shown = UsageCommand.output(store, json: false, days: nil, now: .now)
        expect(shown.contains("일 1번: 1,137") && shown.contains("Claude claude-a: 1,137") && shown.contains("채점 2번: 1,050") && shown.contains("기록되지 않음 1번") && shown.contains("합계: 2,187"), "명령은 일감, 단계, 모델별로 적는다", shown)
        let json = (try? JSONSerialization.jsonObject(with: Data(UsageCommand.output(store, json: true, days: 1, now: .now).utf8))) as? [String: Any]
        let one = (json?["tasks"] as? [[String: Any]])?.first
        let phases = one?["phases"] as? [[String: Any]]
        expect(json?["schema"] as? Int == 1 && one?["id"] as? String == "t1" && phases?.map { $0["phase"] as? String } == ["work", "grading"] && phases?.last?["notRecorded"] as? Int == 1, "--json은 같은 것을 schema 1로 낸다", "\(json ?? [:])")
        expect(!UsageCommand.output(store, json: true, days: nil, now: .now).contains(record.spec.goal), "--json에는 목표 글을 넣지 않는다")
        let later = UsageCommand.output(store, json: true, days: 1, now: Date().addingTimeInterval(3 * 86400))
        expect(later.contains("\"tasks\":[]"), "--days는 그동안 움직이지 않은 일감을 뺀다", later)
    }

    // MARK: The runner

    /// The stand-in prints no usage of its own; the script before it does.
    private func says(_ stage: Stage, _ kind: String, _ number: Int, _ line: String) {
        write("printf '%s\\n' '\(line)'", stage.home.appendingPathComponent("fake/\(kind)/\(number).sh"))
    }

    func usageRuns() { usageOfRounds(); usageAfterUpdate(); usageUnwritten() }

    private func usageOfRounds() {
        let stage = stage("usage")
        try? stage.store.create(spec(folder: stage.folder.path, client: .codex))
        for number in 1...3 {
            script(stage, "work", number, reply()); says(stage, "work", number, codex(number))
            grade(stage, number, [.met, .unmet]); says(stage, "grade", number, claude(own: 1, turn: 1, total: 1))
        }
        drain(stage)
        let now = state(stage), lines = UsageLedger.read(stage.store.ledger("t1"))
        expect(lines.map(\.phase) == [.work, .grading, .work, .grading, .work, .grading] && lines.map(\.round) == [1, 1, 2, 2, 3, 3], "호출마다 장부에 한 줄, 회차와 함께 남긴다", "\(lines)")
        expect(lines.filter { $0.phase == .work }.map { $0.models?.tokens } == [codexOnce, codexOnce, codexOnce], "이어 한 Codex 대화도 회차마다 쓴 만큼만 남긴다", "\(lines.map(\.models))")
        guard let task = stage.store.load("t1") else { return expect(false, "일감을 읽는다") }
        let usage = TaskUsage.read(task, in: stage.store)
        expect(usage.calls.count == 6 && usage.missing() == 0 && usage.tokens(.grading) == claudeOnce + claudeOnce + claudeOnce, "장부와 기록에 함께 있어도 한 번만 센다", "\(usage)")
        try? FileManager.default.removeItem(at: stage.store.ledger("t1"))
        expect(TaskUsage.read(task, in: stage.store).models() == usage.models(), "장부를 지워도 기록에서 같은 합계가 나온다")
        expect(now.open.map(\.kind) == [.unmet] && now.rounds.count == 3 && usage.limitLine(rounds: now.rounds.count).hasPrefix("지금까지 3번 채점했고 토큰 6,561개"), "세 번 채점한 뒤의 물음에 쓴 토큰이 붙는다", usage.limitLine(rounds: now.rounds.count))
        let told = (1...3).map { seen(stage, "work/prompt-\($0)") + seen(stage, "grade/prompt-\($0)") }.joined() + (now.open.first.map { $0.title + $0.detail } ?? "")
        expect(!told.contains("토큰"), "사용량은 에이전트와 채점자에게 알리지 않는다")
    }

    /// The first call was made by a version without a ledger.
    private func usageAfterUpdate() {
        let stage = stage("usage-update")
        try? stage.store.create(spec(folder: stage.folder.path, client: .codex))
        try? stage.store.save(TaskState(phase: .running, session: "sess-1", note: "이어서"), of: "t1")
        write([codexStart("sess-1"), codex(2)].joined(separator: "\n") + "\n", stage.store.log("t1"))
        script(stage, "work", 1, reply()); says(stage, "work", 1, codex(3)); grade(stage, 1, [.met, .met])
        drain(stage)
        let lines = UsageLedger.read(stage.store.ledger("t1"))
        expect(lines.first?.models?.tokens == codexOnce, "업데이트 전의 호출은 기록에서 찾아 뺀다", "\(lines)")
        expect(lines.last?.phase == .grading && lines.last?.models == nil, "사용량을 말하지 않은 채점은 기록되지 않은 것으로 남긴다")
        let usage = stage.store.load("t1").map { TaskUsage.read($0, in: stage.store) } ?? TaskUsage()
        expect(usage.calls.count == 3 && usage.tokens() == codexOnce + codexOnce + codexOnce && usage.missing(.grading) == 1, "업데이트 앞뒤의 호출을 한 번씩만 센다", "\(usage)")
    }

    private func usageUnwritten() {
        let stage = stage("usage-unwritten")
        try? stage.store.create(spec(folder: stage.folder.path))
        try? FileManager.default.createDirectory(at: stage.store.ledger("t1"), withIntermediateDirectories: true)
        script(stage, "work", 1, reply()); says(stage, "work", 1, claude(own: 1, turn: 1, total: 1)); grade(stage, 1, [.met, .met])
        drain(stage)
        expect(state(stage).phase == .done, "장부를 쓰지 못해도 일감은 끝까지 간다", state(stage).now)
        let usage = stage.store.load("t1").map { TaskUsage.read($0, in: stage.store) } ?? TaskUsage()
        expect(usage.tokens(.work) == claudeOnce, "장부에 없는 호출은 기록에서 센다", "\(usage)")
    }
}
