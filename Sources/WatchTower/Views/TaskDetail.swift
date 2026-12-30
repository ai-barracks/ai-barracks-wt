import SwiftUI

/// Everything about one task: what to decide first, then where it stands,
/// how it was graded, what the agent chose by itself and what changed.
struct TaskDetail: View {
    let model: AppModel
    let task: TaskRecord
    var now = Date()
    @State private var asksUndo = false
    @State private var asksRemove = false
    @State private var showsAllFiles = false

    private var spec: TaskSpec { task.spec }
    private var state: TaskState { task.state }
    private static let shownFiles = 30

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(spec.title).font(.system(size: 17, weight: .semibold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            facts.padding(.top, 4)
            decisions
            if !state.now.isEmpty || state.phase == .queued { Heading("지금"); standing }
            if !state.report.isEmpty { Heading("결과"); ReportText(source: state.report) }
            Heading("채점 기준"); criteria
            if !state.unverified.isEmpty { Heading("확인하지 못한 것"); Bullets(items: state.unverified) }
            if !state.answered.isEmpty { Heading("내가 정한 것"); Bullets(items: state.answered.map(Self.line)) }
            if !state.decided.isEmpty { Heading("에이전트가 알아서 정한 것"); Bullets(items: state.decided) }
            if !state.changes.isEmpty { Heading("바뀐 파일"); files }
            if spec.goal != spec.title { Heading("맡긴 목표"); Text(spec.goal).textSelection(.enabled).foregroundStyle(Tokens.textSecondary).fixedSize(horizontal: false, vertical: true) }
        }
        .font(Tokens.Font.body)
        .foregroundStyle(Tokens.textPrimary)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 22).padding(.vertical, 18)
        .readsUsage(of: task, model)
        .confirmationDialog("이 일감이 바꾼 파일을 시작 전으로 되돌릴까요?", isPresented: $asksUndo) {
            Button("되돌리기", role: .destructive) { model.undo(task) }
            Button("취소", role: .cancel) {}
        } message: { Text("파일 \(state.changes.count)개가 대상입니다. 끝난 뒤에 다시 바뀐 파일은 그대로 둡니다. 이미 올리거나 보낸 것은 되돌리지 못합니다.") }
        .confirmationDialog("이 일감을 목록에서 지울까요?", isPresented: $asksRemove) {
            Button("지우기", role: .destructive) { model.remove(task) }
            Button("취소", role: .cancel) {}
        } message: { Text("바뀐 파일은 그대로 있습니다. 시작 전으로 되돌릴 수는 없게 됩니다.") }
    }

    private var facts: some View {
        FlowRow(spacing: 12) {
            HStack(spacing: 6) { Dot(color: state.phase.color); Text(state.label) }
            Text(spec.client.label)
            Text("권한: \(spec.permission.label)")
            Text("병렬 \(spec.parallel ? "켬" : "끔")")
            Text(state.time(now))
            if let usage = model.usage[task.id], let fact = usage.fact { Text(fact).monospacedDigit().help(usage.breakdown) }
            controls
        }
        .font(.system(size: 12)).foregroundStyle(Tokens.textSecondary)
    }

    @ViewBuilder
    private var controls: some View {
        switch state.phase {
        case .running, .grading, .waiting, .queued: Button("중지") { model.stop(task) }.buttonStyle(WordButton())
        case .paused:
            if state.isUnreadable != true { Button("이어 하기") { model.resume(task) }.buttonStyle(WordButton()) }
            Button("중지") { model.stop(task) }.buttonStyle(WordButton())
        case .done, .stopped:
            if state.phase == .stopped, state.undo == nil { Button("이어 하기") { model.resume(task) }.buttonStyle(WordButton()) }
            if state.hasSnapshot, state.undo == nil, !state.changes.isEmpty {
                Button("시작 전으로 되돌리기") { asksUndo = true }.buttonStyle(WordButton()).disabled(model.isFolderBusy(task))
                    .help(model.isFolderBusy(task) ? "이 배럭에서 진행 중인 일감이 끝나면 되돌릴 수 있습니다." : "")
            }
            Button("지우기") { asksRemove = true }.buttonStyle(WordButton())
        }
    }

    @ViewBuilder
    private var decisions: some View {
        let open = model.unsent(task)
        ForEach(open) { decision in
            DecisionCard(decision: decision, note: model.note(on: decision, of: task)) { text, always in model.answer(task, decision, text, always: always) }.padding(.top, 12)
        }
        if open.isEmpty, !state.open.isEmpty { Text("답을 전했습니다. 곧 이어서 진행합니다.").foregroundStyle(Tokens.textSecondary).padding(.top, 12) }
    }

    @ViewBuilder
    private var standing: some View {
        if model.stuck.contains(spec.folder) {
            HStack(spacing: 8) {
                Text("일감을 진행할 프로그램이 시작되지 않고 있습니다. 앱을 다시 열거나 디스크 공간을 확인해 주세요.").foregroundStyle(Tokens.orange).fixedSize(horizontal: false, vertical: true)
                Button("다시 시도") { model.retry(task) }.buttonStyle(WordButton())
            }
        }
        if state.phase == .queued {
            Text(model.isFolderBusy(task) ? "같은 배럭의 앞 일감이 끝나면 시작합니다." : "곧 시작합니다.")
        } else {
            Text(state.now).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if state.phase.isTerminal || state.phase == .waiting, !state.summary.isEmpty, state.summary != state.report {
                Text(inline(state.summary)).foregroundStyle(Tokens.textSecondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }
            if let at = RunnerNeed.goesOnAt(state) { Text("한도가 풀리면 앱이 이어서 진행합니다: \(When.label(at, now: now))").foregroundStyle(Tokens.textSecondary).padding(.top, 4) }
            if let undo = state.undo { undone(undo) }
        }
    }

    private func undone(_ undo: UndoResult) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("파일 \(undo.restored)개를 시작 전으로 되돌렸습니다.")
            Button("되돌리기 직전 상태 보기") { NSWorkspace.shared.open(model.store.undone(task.id)) }.buttonStyle(WordButton())
            if !undo.skipped.isEmpty { Text("그 뒤에 다시 바뀌어 그대로 둔 파일: \(undo.skipped.joined(separator: ", "))").foregroundStyle(Tokens.orange) }
        }
        .padding(.top, 4)
    }

    private var criteria: some View {
        let round = state.rounds.last
        let grades = Dictionary(uniqueKeysWithValues: (round?.grades ?? []).map { ($0.id, $0) })
        let slipped = state.slipped
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(spec.gradedCriteria) { criterion in row(criterion.text, grades[criterion.id], slipped: slipped.contains(criterion.id)) }
            if let check = round?.check { row("이 배럭의 확인 명령", check, slipped: slipped.contains(check.id)) }
            else if let check = spec.check, spec.permission != .readOnly { row("이 배럭의 확인 명령: \(check)", nil) }
            Divider()
            if let round {
                Text("\(round.by.label)가 \(round.number)번째로 채점 · \(When.label(round.at, now: now))").font(Tokens.Font.meta).foregroundStyle(Tokens.textSecondary).padding(.top, 6)
            }
        }
    }

    private func row(_ text: String, _ grade: Grade?, slipped: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider()
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(grade?.verdict.label ?? "채점 전").font(.system(size: 12, weight: .semibold)).foregroundStyle(color(grade?.verdict)).frame(width: 66, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(text)
                    if slipped { Text("직전 회차에는 충족이었습니다.").font(.system(size: 12)).foregroundStyle(Tokens.orange) }
                    if let grade, !grade.evidence.isEmpty { Text(grade.id == CheckCommand.id ? evidence(grade.evidence) : inline(grade.evidence)).font(.system(size: 12)).foregroundStyle(Tokens.textSecondary) }
                }
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 8)
        }
    }

    private func color(_ verdict: Verdict?) -> Color {
        switch verdict {
        case .met: Tokens.green
        case .unmet: Tokens.red
        case .cannotVerify: Tokens.orange
        case nil: Tokens.textTertiary
        }
    }

    private var files: some View {
        let shown = showsAllFiles ? state.changes : Array(state.changes.prefix(Self.shownFiles))
        return VStack(alignment: .leading, spacing: 4) {
            ForEach(shown) { change in
                HStack(spacing: 8) {
                    Text(Self.word(change.kind)).font(Tokens.Font.meta).foregroundStyle(Tokens.textSecondary).frame(width: 34, alignment: .leading)
                    if change.kind == .deleted {
                        Text(change.path).strikethrough().foregroundStyle(Tokens.textSecondary)
                    } else {
                        Button(change.path) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: spec.folder).appendingPathComponent(change.path)]) }
                            .buttonStyle(WordButton()).help("Finder에서 보기")
                    }
                }
            }
            if state.changes.count > shown.count { Button("나머지 \(state.changes.count - shown.count)개 보기") { showsAllFiles = true }.buttonStyle(WordButton()) }
        }
    }

    private static func word(_ kind: FileChange.Kind) -> String {
        switch kind {
        case .added: "추가"
        case .modified: "수정"
        case .deleted: "삭제"
        }
    }

    static func line(_ decision: Decision) -> String {
        guard let command = decision.command else { return "\(decision.title) → \(decision.answer ?? "")" }
        guard decision.answer == Decision.approve else { return "실행하지 않음: \(command)" + (decision.answer == Decision.deny ? "" : " (\(decision.answer ?? ""))") }
        guard let code = decision.outcome?.exitCode else { return "실행했지만 결과를 확인하지 못함: \(command)" }
        return code == 0 ? "실행함: \(command)" : "실행했지만 실패함 (종료 코드 \(code)): \(command)"
    }
}
