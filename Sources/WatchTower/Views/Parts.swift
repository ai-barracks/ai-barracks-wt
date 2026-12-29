import SwiftUI

/// The colour a phase has everywhere: list dots, sidebar, detail.
extension Phase {
    var color: Color {
        switch self {
        case .waiting, .paused: Tokens.orange
        case .running, .grading: Tokens.teal
        case .queued, .stopped: Tokens.idle
        case .done: Tokens.green
        }
    }
}

extension TaskState {
    /// One word for the lists.
    var label: String {
        switch phase {
        case .queued: "대기"
        case .running: "진행 중"
        case .grading: "채점 중"
        case .waiting: "결정 필요"
        case .paused: "멈춤"
        case .stopped: "중지함"
        case .done: rounds.last?.isMet == true ? "끝남" : rounds.last?.failsOnlyCheck == true ? "끝냄 (확인 명령 실패)" : "끝냄 (기준 미충족)"
        }
    }

    func time(_ now: Date) -> String {
        if let endedAt { return When.label(endedAt, now: now) }
        return startedAt.map { When.span(since: $0, now: now) } ?? "아직 시작 전"
    }
}

struct Dot: View {
    let color: Color
    var body: some View { Circle().fill(color).frame(width: 7, height: 7).accessibilityHidden(true) }
}

struct CountBadge: View {
    let count: Int
    var body: some View {
        Text("\(count)").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(Tokens.work)
            .padding(.horizontal, 6).padding(.vertical, 1).background(Tokens.orange, in: Capsule())
            .accessibilityLabel("결정 \(count)개")
    }
}

struct Heading: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.system(size: 13, weight: .semibold)).foregroundStyle(Tokens.textPrimary)
            .padding(.top, 20).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
    }
}

/// A row the whole width of which can be pressed.
struct RowButton<Content: View>: View {
    let isOn: Bool
    let action: () -> Void
    @ViewBuilder let content: Content
    @State private var isOver = false

    var body: some View {
        Button(action: action) {
            content.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 10).padding(.vertical, 7).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(isOn ? Tokens.teal.opacity(0.14) : isOver ? Tokens.line.opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: Tokens.Radius.row))
        .onHover { isOver = $0 }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

struct Bullets: View {
    let items: [String]
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Text("•").foregroundStyle(Tokens.textTertiary)
                    Text(inline(item)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .foregroundStyle(Tokens.textPrimary)
    }
}

/// The agent's own report: headings, lists and paragraphs, no web view.
struct ReportText: View {
    let source: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(source.components(separatedBy: .newlines).enumerated()), id: \.offset) { _, line in
                if !line.trimmingCharacters(in: .whitespaces).isEmpty { row(line) }
            }
        }
    }

    private func row(_ line: String) -> some View {
        let isTitle = line.hasPrefix("#")
        let isItem = line.range(of: #"^\s*[-*] "#, options: .regularExpression) != nil
        let bare = line.replacingOccurrences(of: isTitle ? #"^#+\s*"# : #"^\s*[-*] "#, with: "", options: .regularExpression)
        return HStack(alignment: .firstTextBaseline, spacing: 7) {
            if isItem { Text("•").foregroundStyle(Tokens.textTertiary) }
            Text(inline(bare)).fontWeight(isTitle ? .semibold : .regular).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.top, isTitle ? 6 : 0)
    }
}

struct EmptyNote: View {
    let text: String
    var body: some View {
        Text(text).foregroundStyle(Tokens.textSecondary).multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity).padding(40)
    }
}

/// The one button to press on a screen: coloured also while the window is
/// behind others.
struct PrimaryButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .semibold)).foregroundStyle(Tokens.work)
            .padding(.horizontal, 12).padding(.vertical, 5)
            .background(Tokens.teal.opacity(!isEnabled ? 0.4 : configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: Tokens.Radius.row))
            .contentShape(Rectangle())
    }
}

/// A word that can be pressed, inside a line of facts.
struct WordButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(isEnabled ? Tokens.teal : Tokens.textTertiary).underline(isEnabled).opacity(configuration.isPressed ? 0.6 : 1).contentShape(Rectangle())
    }
}

/// The app's own first line, then what a command printed, letter by letter.
func evidence(_ text: String) -> AttributedString {
    guard let end = text.firstIndex(where: \.isNewline) else { return inline(text) }
    return inline(String(text[..<end])) + AttributedString(String(text[end...]))
}

/// `code` and **bold** in one line of an agent's words.
func inline(_ text: String) -> AttributedString {
    (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
}
