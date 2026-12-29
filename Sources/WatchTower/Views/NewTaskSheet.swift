import SwiftUI

/// Who, how far, together or not — then the goal and how it is graded.
struct NewTaskSheet: View {
    let model: AppModel
    let barrack: Barrack
    @State private var choices: TaskDefaults
    @State private var goal = ""
    @State private var criteria = ""
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isGoalFocused: Bool

    init(model: AppModel, barrack: Barrack) {
        self.model = model
        self.barrack = barrack
        var start = model.defaults(for: barrack)
        if !model.installed.contains(start.client), let other = model.installed.first { start.client = other }
        if barrack.asksForAll, start.permission == .full { start.permission = .entrust }
        _choices = State(initialValue: start)
    }

    private var grader: Client { choices.grader(installed: model.installed) }
    private var isReady: Bool { !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.installed.contains(choices.client) }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("\(barrack.name)에 맡기기").font(.system(size: 16, weight: .semibold))
            field("누가") {
                Picker("누가", selection: $choices.client) { ForEach(Client.allCases, id: \.self) { Text($0.label).tag($0) } }.pickerStyle(.segmented).labelsHidden().fixedSize()
                if !model.installed.contains(choices.client) { hint("이 맥에서 \(choices.client.label)를 찾지 못했습니다. 설치하고 로그인한 뒤 다시 열어 주세요.", Tokens.red) }
            }
            field("권한") {
                Picker("권한", selection: $choices.permission) {
                    ForEach(Permission.allCases.filter { $0 != .full || !barrack.asksForAll }, id: \.self) { Text($0.label).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                hint(choices.permission.hint, choices.permission == .full ? Tokens.red : Tokens.textSecondary)
            }
            field("병렬") {
                Picker("병렬", selection: $choices.parallel) { Text("끔").tag(false); Text("켬").tag(true) }.pickerStyle(.segmented).labelsHidden().fixedSize()
                hint("켜면 나눌 수 있는 일을 여러 에이전트가 함께 합니다. 사용량이 늘어납니다.")
            }
            field("목표") { editor($goal, "무엇이 어떻게 되면 좋겠는지", height: 96).focused($isGoalFocused) }
            field("채점 기준") {
                editor($criteria, "한 줄에 하나씩. 예: 모든 페이지가 2초 안에 열린다", height: 84)
                hint(gradingHint)
            }
            HStack {
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("맡기기") { model.hand(goal, criteria: criteria, choices: choices, in: barrack); dismiss() }
                    .buttonStyle(PrimaryButton()).keyboardShortcut(.return, modifiers: .command).disabled(!isReady).help("⌘↩")
            }
        }
        .font(Tokens.Font.body)
        .padding(22).frame(width: 580)
        .onAppear { isGoalFocused = true }
    }

    private var gradingHint: String {
        let who = grader == choices.client ? "일한 대화와 다른 새 \(grader.label)가" : "일하지 않은 \(grader.label)가"
        let check = choices.permission == .readOnly ? nil : barrack.check
        return "\(who) 이 기준으로 채점하고, 못 채우면 다시 시킵니다(최대 \(TaskFlow.maxRounds)회). 비워 두면 목표를 이루었는지만 봅니다." + (check.map { CheckCommand.isUnread($0) ? " agent.yaml의 확인 명령은 읽지 못해 돌리지 못합니다." : " \($0)도 함께 돌립니다." } ?? "")
    }

    private func field(_ name: String, @ViewBuilder _ content: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text(name).foregroundStyle(Tokens.textSecondary).padding(.top, 4).frame(width: 66, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) { content() }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func hint(_ text: String, _ color: Color = Tokens.textSecondary) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(color).fixedSize(horizontal: false, vertical: true)
    }

    private func editor(_ text: Binding<String>, _ placeholder: String, height: CGFloat) -> some View {
        TextEditor(text: text).font(Tokens.Font.body).scrollContentBackground(.hidden).padding(6).frame(height: height)
            .background(Tokens.raised, in: RoundedRectangle(cornerRadius: Tokens.Radius.row))
            .overlay(RoundedRectangle(cornerRadius: Tokens.Radius.row).strokeBorder(Tokens.line))
            .overlay(alignment: .topLeading) {
                if text.wrappedValue.isEmpty { Text(placeholder).foregroundStyle(Tokens.textTertiary).padding(.horizontal, 11).padding(.vertical, 6).allowsHitTesting(false) }
            }
            .accessibilityLabel(placeholder)
    }
}
