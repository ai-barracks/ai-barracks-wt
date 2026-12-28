import Foundation

enum Client: String, Codable, CaseIterable, Sendable {
    case claude, codex

    var label: String { self == .claude ? "Claude" : "Codex" }
    var other: Client { self == .claude ? .codex : .claude }
}

/// How far a task may go without asking.
enum Permission: String, Codable, CaseIterable, Sendable {
    /// Free inside the folder; anything that leaves it is asked.
    case entrust
    case readOnly
    /// No sandbox and no questions about commands.
    case full

    var label: String {
        switch self {
        case .entrust: "맡기기"
        case .readOnly: "읽기만"
        case .full: "모두 허용"
        }
    }

    var hint: String {
        switch self {
        case .entrust: "이 폴더 안의 일은 알아서 합니다. 올리기, 외부로 보내기, 폴더 밖을 바꾸는 일은 물어봅니다."
        case .readOnly: "파일을 바꾸지 않습니다. 조사와 검토에 씁니다."
        case .full: "아무것도 묻지 않고 실행합니다. 되돌릴 수 없는 일도 포함됩니다."
        }
    }
}

struct Criterion: Codable, Equatable, Sendable, Identifiable {
    /// c1, c2 … — graders answer by id, so none can go missing unnoticed.
    let id: String
    let text: String

    static func list(from text: String) -> [Criterion] {
        text.components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: #"^\s*([-*•]|\d+[.)])\s+"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .enumerated().map { Criterion(id: "c\($0.offset + 1)", text: $0.element) }
    }
}

/// What the user handed over. Written once by the app, never changed.
struct TaskSpec: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let barrackName: String
    let folder: String
    let goal: String
    let criteria: [Criterion]
    let client: Client
    let permission: Permission
    let parallel: Bool
    /// Who grades first (`graders`).
    let grader: Client
    /// agent.yaml `check:` as it was when the task was handed over.
    let check: String?
    let createdAt: Date

    /// Who may see the finished folder, in order. The client that did the work has
    /// seen it already, so it can step in for the other one. Never the other way
    /// round: a task graded by its own client may have to stay with one company.
    var graders: [Client] { grader == client ? [client] : [grader, client] }

    /// A graded task always has at least one criterion.
    var gradedCriteria: [Criterion] {
        criteria.isEmpty ? [Criterion(id: "c1", text: "목표에 적은 것이 모두 이루어졌다")] : criteria
    }

    var title: String {
        let first = goal.components(separatedBy: .newlines).first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? goal
        return first.trimmingCharacters(in: .whitespaces)
    }

    static func newID(_ now: Date = .now) -> String {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyyMMdd-HHmmss"
        return format.string(from: now) + "-" + UUID().uuidString.prefix(6).lowercased()
    }
}
