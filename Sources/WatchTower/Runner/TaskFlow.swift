import Foundation

/// The rules of a task without any process: what a message, a reply and a
/// grading do to its state, and what comes next.
enum TaskFlow {
    static let maxRounds = 3

    enum Step: Equatable { case work(String), grade, rest }

    // MARK: What the user said

    static func apply(_ message: TaskMessage, to state: TaskState) -> TaskState {
        var state = state
        switch message.kind {
        case .answer:
            guard let index = state.decisions.firstIndex(where: { $0.id == message.decision && $0.answer == nil }),
                  let text = message.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return state }
            state.decisions[index].answer = text
            if message.always == true, text == Decision.approve, let kind = state.decisions[index].command.flatMap(CommandRule.kind), !state.allowed.contains(kind) {
                state.allowed.append(kind)
            }
        case .stop:
            guard !state.phase.isTerminal else { return state }
            state.phase = .stopped
            state.now = "중지했습니다. 지금까지 바꾼 파일은 그대로 있습니다."
            state.isUnreadable = nil
            // Answers given stay given, and a command that began may have done
            // its work: the agent hears both when the task goes on.
            let kept = state.decisions.filter { $0.startedAt != nil || ($0.kind == .question && $0.answer != nil) || $0.isDenied }
            if !kept.isEmpty { state.note = Prompts.answers(kept) }
            state.answered += kept
            state.decisions = []
        case .resume:
            guard state.isUnreadable != true else { return state }
            if state.phase == .paused { state.phase = .running; state.resumeAt = nil }
            if state.phase == .stopped { state.phase = .queued; state.undo = nil; state.endedAt = nil }
        case .undo: break
        }
        return state
    }

    /// What to do with a task that holds the folder or was just picked up.
    static func next(_ spec: TaskSpec, _ state: TaskState) -> Step {
        guard state.open.isEmpty else { return .rest }
        if state.gradeNext { return .grade }
        let start = Prompts.start(spec)
        guard state.session != nil else {
            // Without a conversation the note alone would lose the goal.
            guard let note = state.note, !note.hasPrefix(start) else { return .work(state.note ?? start) }
            return .work(start + "\n\n" + note)
        }
        if let note = state.note { return .work(note) }
        return .work(Prompts.goOn(spec))
    }

    /// What the agent hears. Which criteria were met in the grading before is
    /// not kept in the note but read from the rounds now, as the screen does: a
    /// stopped task may go on from a new copy, and 0.4.0 kept notes without it.
    static func told(_ prompt: String, _ spec: TaskSpec, _ state: TaskState) -> String {
        let slipped = state.slipped, start = Prompts.start(spec) + "\n\n"
        let note = prompt.hasPrefix(start) ? String(prompt.dropFirst(start.count)) : prompt
        guard let round = state.rounds.last, !slipped.isEmpty, Prompts.isRework(note, of: round, criteria: spec.gradedCriteria) else { return prompt }
        return prompt + Prompts.slipped(round.unmet.filter { slipped.contains($0.id) }, criteria: spec.gradedCriteria)
    }

    /// Takes in fully answered decisions: confirms, "여기서 끝내기" and "실패를
    /// 알고 끝내기" settle here; everything else becomes the next prompt.
    static func settle(_ spec: TaskSpec, _ state: TaskState) -> TaskState {
        guard !state.decisions.isEmpty, state.open.isEmpty else { return state }
        var state = state
        let decided = state.decisions
        state.answered += decided
        state.decisions = []
        if decided.contains(where: { [.unmet, .blocked].contains($0.kind) && $0.answer == Decision.finish }) {
            return finished(state, "여기서 끝내기로 했습니다.")
        }
        guard decided.contains(where: { $0.kind == .confirm || $0.kind == .unmet }), var round = state.rounds.last else {
            let retry = decided.allSatisfy { $0.kind == .blocked && $0.answer == Decision.retry }
            state.note = retry ? Prompts.goOn(spec) : Prompts.answers(decided)
            return state
        }
        state.roundsUsed = 0
        let confirmed = Set(decided.filter { $0.kind == .confirm && !$0.isAboutFailedCheck && $0.answer == Decision.confirmed }.compactMap(\.criterion))
        let grades = round.grades.map { confirmed.contains($0.id) ? Grade(id: $0.id, verdict: .met, evidence: "사용자가 직접 확인했습니다.") : $0 }
        let check = round.check.map { confirmed.contains($0.id) ? Grade(id: $0.id, verdict: .met, evidence: "사용자가 확인했습니다.") : $0 }
        round = GradeRound(number: round.number, by: round.by, at: round.at, grades: grades, check: check, checkOrigin: round.checkOrigin)
        state.rounds[state.rounds.count - 1] = round
        if round.isMet { return finished(state, "기준을 모두 충족했습니다.") }
        // The check stays failed: the user knows, and that is all that changed.
        if decided.contains(where: \.acceptsFailedCheck), round.grades.allSatisfy({ $0.verdict == .met }) {
            return finished(state, "기준은 모두 충족했습니다. 확인 명령은 실패한 채로 끝냈습니다.")
        }
        let words = decided.filter { !$0.acceptsFailedCheck }.compactMap(\.answer).filter { ![Decision.confirmed, Decision.retry].contains($0) }
        state.note = Prompts.rework(round, criteria: spec.gradedCriteria, word: words.isEmpty ? nil : words.joined(separator: "\n"))
        return state
    }

    // MARK: What the agent said

    static func take(_ reply: AgentReply, permission: Permission, into state: TaskState) -> TaskState {
        var state = state
        state.note = nil
        state.summary = reply.summary
        if !reply.report.isEmpty { state.report = reply.report }
        state.done = merged(state.done, reply.done)
        state.decided = merged(state.decided, reply.decided)
        state.unverified = reply.unverified
        state.decisions = reply.questions.map { question in
            Decision(id: newID(), kind: .question, title: question.question, detail: question.why,
                     options: question.options, recommend: question.recommend)
        } + reply.actions.map { action in
            var decision = Decision(id: newID(), kind: .command, title: action.title, detail: action.why, command: action.command)
            if permission == .full || CommandRule.isAllowed(action.command, by: state.allowed), !isRepeating(action.command, state) { decision.answer = Decision.approve }
            return decision
        }
        if state.decisions.isEmpty, reply.state == .blocked {
            state.decisions = [Decision(id: newID(), kind: .blocked, title: "더 진행하지 못하고 있습니다. 어떻게 할까요?", detail: reply.summary,
                                        options: [Decision.retry, Decision.finish])]
        }
        state.gradeNext = state.decisions.isEmpty
        return resting(state)
    }

    /// Commands that need no answer could go round forever: the same one a
    /// third time, or very many, is asked again.
    private static func isRepeating(_ command: String, _ state: TaskState) -> Bool {
        let ran = state.answered.compactMap(\.command)
        return ran.filter { $0 == command }.count >= 2 || ran.count >= 20
    }

    // MARK: Grading

    static func take(_ round: GradeRound, spec: TaskSpec, into state: TaskState) -> TaskState {
        var state = state
        state.rounds.append(round)
        state.roundsUsed += 1
        state.gradeNext = false
        if round.isMet { return finished(state, "기준을 모두 충족했습니다.") }
        guard round.unmet.isEmpty else {
            if state.roundsUsed < maxRounds {
                state.note = Prompts.rework(round, criteria: spec.gradedCriteria, word: nil)
                return state
            }
            state.decisions = [Decision(id: newID(), kind: .unmet, title: "\(state.roundsUsed)번 채점했지만 기준 \(round.unmet.count)개를 채우지 못했습니다. 더 시킬까요?",
                                        detail: round.unmet.map(\.evidence).joined(separator: "\n"), options: [Decision.retry, Decision.finish])]
            return resting(state)
        }
        let names = Dictionary(uniqueKeysWithValues: spec.gradedCriteria.map { ($0.id, $0.text) })
        state.decisions = round.unverified.map { grade in
            let failed = grade.id == CheckCommand.id ? failedCheck(round.checkOrigin, before: state.checkBefore) : nil
            return Decision(id: newID(), kind: .confirm, title: failed ?? "직접 확인해 주세요: \(names[grade.id] ?? "확인 명령")", detail: grade.evidence,
                            options: [failed == nil ? Decision.confirmed : Decision.accept], criterion: grade.id)
        }
        return resting(state)
    }

    /// What to ask about a check that failed before the task too.
    private static func failedCheck(_ origin: CheckOrigin?, before: CheckRun?) -> String? {
        switch origin {
        case .same: "확인 명령이 시작 전부터 실패합니다. 이대로 끝낼까요?"
        case .different: "확인 명령이 시작 전과 다르게 실패합니다. 이대로 끝낼까요?"
        case .incomparable: "확인 명령이 시작 전에도 실패했습니다. \(CheckCommand.incomparable(before)) 같은 실패인지 알 수 없습니다. 이대로 끝낼까요?"
        case .new, .unknown, nil: nil
        }
    }

    /// Never used again: an answer that arrives late must not fit another decision.
    private static func newID() -> String { UUID().uuidString.lowercased() }

    // MARK: Ends

    static func finished(_ state: TaskState, _ line: String) -> TaskState {
        var state = state
        state.phase = .done
        state.now = line
        state.note = nil
        state.gradeNext = false
        return state
    }

    static func paused(_ state: TaskState, _ message: String, resumeAt: Date? = nil) -> TaskState {
        var state = state
        state.phase = .paused
        state.now = message
        state.resumeAt = resumeAt
        return state
    }

    private static func resting(_ state: TaskState) -> TaskState {
        var state = state
        guard !state.open.isEmpty else { return state }
        state.phase = .waiting
        state.now = "결정을 기다리는 중입니다. 나머지 일은 끝냈습니다."
        return state
    }

    private static func merged(_ old: [String], _ new: [String]) -> [String] { old + new.filter { !old.contains($0) } }
}
