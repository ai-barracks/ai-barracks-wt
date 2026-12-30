import SwiftUI

/// One thing to decide, answered here: the task goes on in the same
/// conversation.
struct DecisionCard: View {
    let decision: Decision
    /// A fact the app adds. Not part of the decision: that goes to the agent.
    var note: String?
    let answer: (String, Bool) -> Void
    @State private var text = ""

    private var isCommand: Bool { decision.kind == .command }

    var body: some View {
        VStack(alignment: .leading, spacing: Tokens.Spacing.s) {
            Text(isCommand ? "이 명령을 실행할까요? \(decision.title)" : decision.title)
                .font(Tokens.Font.title).foregroundStyle(Tokens.textPrimary).fixedSize(horizontal: false, vertical: true)
            if !decision.detail.isEmpty {
                Text(detail).foregroundStyle(Tokens.textSecondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let note { Text(note).font(Tokens.Font.meta).monospacedDigit().foregroundStyle(Tokens.textSecondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            if let command = decision.command { commandBox(command) }
            choices
            HStack(spacing: Tokens.Spacing.s) {
                TextField(placeholder, text: $text).textFieldStyle(.roundedBorder).onSubmit(send)
                Button("보내기", action: send).disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Tokens.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: Tokens.Radius.card))
        .accessibilityElement(children: .contain)
    }

    /// These two carry what the check printed.
    private var detail: AttributedString {
        decision.criterion == CheckCommand.id || decision.kind == .unmet ? evidence(decision.detail) : inline(decision.detail)
    }

    private var placeholder: String {
        switch decision.kind {
        case .command: "실행하지 않고 다른 말 전하기"
        case .confirm: decision.isAboutFailedCheck ? "어떻게 할지 직접 말하기" : "아니라면 무엇이 다른지"
        case .unmet, .blocked: "어떻게 할지 직접 말하기"
        case .question: "직접 답하기"
        }
    }

    private func commandBox(_ command: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(command).font(.system(size: 12, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                .background(Tokens.work, in: RoundedRectangle(cornerRadius: Tokens.Radius.row))
            Text("승인하면 WatchTower가 이 명령만 한 번 실행하고 결과를 에이전트에게 알려 줍니다.").font(Tokens.Font.meta).foregroundStyle(Tokens.textSecondary)
        }
    }

    @ViewBuilder
    private var choices: some View {
        if isCommand {
            FlowRow {
                Button(Decision.approve) { answer(Decision.approve, false) }
                if let kind = decision.command.flatMap(CommandRule.kind) {
                    Button("이 일감 동안 \(kind) 허용") { answer(Decision.approve, true) }.help("이 일감에서는 같은 종류의 설치를 다시 묻지 않습니다.")
                }
                Button(Decision.deny) { answer(Decision.deny, false) }
            }
        } else if !decision.options.isEmpty {
            FlowRow {
                ForEach(Array(decision.options.enumerated()), id: \.offset) { _, option in
                    if option == decision.recommend {
                        Button("\(option) (추천)") { answer(option, false) }.buttonStyle(PrimaryButton())
                    } else {
                        Button(option) { answer(option, false) }
                    }
                }
            }
        }
    }

    private func send() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        // Typed words are never an approval of a command.
        answer(isCommand && words == Decision.approve ? "\(words)이라고 적음" : words, false)
        text = ""
    }
}

/// Buttons side by side, onto the next line when they do not fit.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let rows = rows(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? rows.map(\.width).max() ?? 0, height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        var y = bounds.minY
        for row in rows(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.items {
                let size = size(subviews[index], width: bounds.width)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func size(_ view: LayoutSubview, width: CGFloat) -> CGSize {
        let ideal = view.sizeThatFits(.unspecified)
        return ideal.width <= width ? ideal : view.sizeThatFits(ProposedViewSize(width: width, height: nil))
    }

    private func rows(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows = [Row()]
        for index in subviews.indices {
            let size = size(subviews[index], width: width)
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + size.width > width { rows.append(Row()) }
            rows[rows.count - 1].width += (rows[rows.count - 1].items.isEmpty ? 0 : spacing) + size.width
            rows[rows.count - 1].height = max(rows[rows.count - 1].height, size.height)
            rows[rows.count - 1].items.append(index)
        }
        return rows
    }
}
