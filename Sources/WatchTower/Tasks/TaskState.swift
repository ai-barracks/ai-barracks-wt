import Foundation

enum Phase: String, Codable, Sendable {
    case queued, running, grading
    /// The user has something to decide.
    case waiting
    /// Usage limit or an error: goes on when the user says so.
    case paused
    case done, stopped

    var isTerminal: Bool { self == .done || self == .stopped }
    /// Half-changed files belong to this task: nothing else runs in its folder.
    var holdsFolder: Bool { !isTerminal && self != .queued }
}

/// One thing only the user can settle.
struct Decision: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable {
        case question
        /// A command the app runs itself, once, after approval.
        case command
        /// A criterion the grader could not check.
        case confirm
        /// Still short of the criteria after the last grading.
        case unmet
        /// The agent cannot go on.
        case blocked
    }

    let id: String
    let kind: Kind
    let title: String
    let detail: String
    var options: [String] = []
    var recommend = ""
    var command: String?
    /// c1 … for `confirm`.
    var criterion: String?
    var answer: String?
    /// Set and saved before the command starts: a crash in between must not
    /// run it again.
    var startedAt: Date?
    var outcome: CommandOutcome?

    static let approve = "실행"
    static let deny = "실행하지 않음"
    static let finish = "여기서 끝내기"
    static let retry = "더 시키기"
    static let confirmed = "충족"
    /// The check failed before the task too. It stays failed.
    static let accept = "실패를 알고 끝내기"

    /// A command the user said no to, with or without other words.
    var isDenied: Bool { kind == .command && answer != nil && answer != Self.approve }
    var isAboutFailedCheck: Bool { kind == .confirm && options.contains(Self.accept) }
    /// "충족" typed by hand means the same here: a check that failed never becomes met.
    var acceptsFailedCheck: Bool { isAboutFailedCheck && (answer == Self.accept || answer == Self.confirmed) }
}

struct CommandOutcome: Codable, Equatable, Sendable {
    /// nil: the app stopped before it saw the end.
    let exitCode: Int32?
    let output: String
}

struct GradeRound: Codable, Equatable, Sendable {
    let number: Int
    let by: Client
    let at: Date
    let grades: [Grade]
    /// agent.yaml `check:` run by the app, when the barrack has one.
    var check: Grade?
    /// Only of a failed check. nil also in rounds saved before 0.4.0.
    var checkOrigin: CheckOrigin?

    var isMet: Bool { (grades + [check].compactMap { $0 }).allSatisfy { $0.verdict == .met } }
    /// Every criterion is met; the check failed, and still does.
    var failsOnlyCheck: Bool { grades.allSatisfy { $0.verdict == .met } && check.map { $0.verdict == .unmet || ($0.verdict == .cannotVerify && checkOrigin != nil) } == true }
    var unmet: [Grade] { (grades + [check].compactMap { $0 }).filter { $0.verdict == .unmet } }
    var unverified: [Grade] { (grades + [check].compactMap { $0 }).filter { $0.verdict == .cannotVerify } }
}

/// Everything the runner knows about a task. Only the runner writes it.
struct TaskState: Codable, Equatable, Sendable {
    var phase: Phase = .queued
    /// The client's own conversation id, to go on in the same one.
    var session: String?
    /// One line about what is happening.
    var now = ""
    var decisions: [Decision] = []
    /// Answered decisions, as the user gave them.
    var answered: [Decision] = []
    var summary = ""
    var report = ""
    var done: [String] = []
    var decided: [String] = []
    var unverified: [String] = []
    var changes: [FileChange] = []
    var rounds: [GradeRound] = []
    /// Rounds since the user last said "더 시키기".
    var roundsUsed = 0
    /// The agent said it is done; grading comes before anything else.
    var gradeNext = false
    var allowed: [String] = []
    var hasSnapshot = false
    /// The check on the folder as it was before the task: run only after it
    /// failed on the finished folder, and not again once it ran to its end.
    var checkBefore: CheckRun?
    /// How many of `rounds` were compared with an older copy of the folder.
    var roundsBeforeSnapshot: Int?
    /// Written to the agent when the task goes on.
    var note: String?
    var resumeAt: Date?
    /// The saved state was damaged: it can only be stopped.
    var isUnreadable: Bool?
    var undo: UndoResult?
    var startedAt: Date?
    var endedAt: Date?
    var updatedAt: Date?

    /// Unmet now, met in the grading just before: the work in between may have
    /// broken it, or the verdict moved. Another grader may simply judge
    /// otherwise, so then only the check, which the app runs, is compared. Not
    /// across a new copy of the folder: others changed it too.
    var slipped: Set<String> {
        let last = rounds.dropFirst(roundsBeforeSnapshot ?? 0).suffix(2)
        guard last.count == 2, let before = last.first, let now = last.last else { return [] }
        let met = ((before.by == now.by ? before.grades : []) + [before.check].compactMap { $0 }).filter { $0.verdict == .met }
        return Set(met.map(\.id)).intersection(now.unmet.map(\.id))
    }

    var open: [Decision] { decisions.filter { $0.answer == nil } }
}

struct FileChange: Codable, Equatable, Sendable, Identifiable {
    enum Kind: String, Codable, Sendable { case added, modified, deleted }

    let path: String
    let kind: Kind
    var id: String { path }
}

struct UndoResult: Codable, Equatable, Sendable {
    let restored: Int
    /// Changed again after the task ended, so left as they are.
    let skipped: [String]
}
