import Foundation

/// `WatchTower --usage [--json] [--days N]`: what the tasks of this app used.
/// Reads files only.
enum UsageCommand {
    static func run(_ arguments: [String], store: TaskStore = .standard) -> Int32 {
        let days = days(arguments)
        guard days.isValid else {
            FileHandle.standardError.write(Data("--days 뒤에는 1 이상의 정수를 적습니다.\n".utf8))
            return 2
        }
        print(output(store, json: arguments.contains("--json"), days: days.count, now: .now))
        return 0
    }

    static func days(_ arguments: [String]) -> (isValid: Bool, count: Int?) {
        guard let index = arguments.firstIndex(of: "--days") else { return (true, nil) }
        let count = arguments.dropFirst(index + 1).first.flatMap { Int($0) } ?? 0
        return (count > 0, count > 0 ? count : nil)
    }

    static func output(_ store: TaskStore, json: Bool, days: Int?, now: Date) -> String {
        let tasks = store.all().filter { task in days.map { now.timeIntervalSince(lastMoved(task)) <= Double($0) * 86400 } ?? true }
            .map { (task: $0, usage: TaskUsage.read($0, in: store)) }
        return json ? self.json(tasks, days: days) : text(tasks, days: days)
    }

    /// Clearing away old copies also saves the state: the end counts first.
    private static func lastMoved(_ task: TaskRecord) -> Date { task.state.endedAt ?? task.state.updatedAt ?? task.spec.createdAt }

    // MARK: Text

    private static func text(_ tasks: [(task: TaskRecord, usage: TaskUsage)], days: Int?) -> String {
        guard !tasks.isEmpty else { return days == nil ? "일감이 없습니다." : "그동안 움직인 일감이 없습니다." }
        let all = TaskUsage(calls: tasks.flatMap(\.usage.calls), hidesHelpers: tasks.contains(where: \.usage.hidesHelpers))
        let blocks = tasks.map { task, usage in
            "\(task.spec.barrackName) · \(task.id) · \(task.state.label)\n  \(task.spec.title.prefix(60))\n" + lines(usage)
        }
        return (blocks + ["모두 \(tasks.count)개\n" + lines(all)] + notes(all)).joined(separator: "\n\n")
    }

    private static func lines(_ usage: TaskUsage) -> String {
        guard !usage.calls.isEmpty else { return "  기록된 호출이 없습니다." }
        let phases = UsagePhase.allCases.filter { !usage.of($0).isEmpty }.flatMap { phase in
            let calls = usage.of(phase), missing = usage.missing(phase)
            return ["  \(phase.label) \(calls.count)번: \(TaskUsage.number(usage.tokens(phase).total))" + (missing > 0 ? " (기록되지 않음 \(missing)번)" : "")]
                + byClient(calls).flatMap { client, models in models.map { "    \(client.label) \($0.model ?? "(모델 모름)"): \(TaskUsage.parts($0.tokens))" } }
        }
        return (phases + ["  합계: \(TaskUsage.number(usage.tokens().total))"]).joined(separator: "\n")
    }

    private static func byClient(_ calls: [UsageCall]) -> [(Client, [ModelUsage])] {
        Client.allCases.map { client in (client, calls.filter { $0.client == client }.compactMap(\.models).reduce([]) { $0.adding($1) }) }.filter { !$0.1.isEmpty }
    }

    private static func notes(_ usage: TaskUsage) -> [String] {
        let notes = (usage.missing() > 0 ? ["기록되지 않음: 중지하거나 실패해 사용량을 알리지 못하고 끝난 호출입니다. 합계에 없습니다."] : [])
            + (usage.hidesHelpers ? ["병렬로 맡긴 Codex가 나눠 맡긴 쪽의 사용량은 Codex가 알려 주지 않아 합계에 없습니다."] : [])
        return notes.isEmpty ? [] : [notes.joined(separator: "\n")]
    }

    // MARK: JSON

    private struct Report: Encodable { var schema = 1; let days: Int?; let tasks: [Item] }
    private struct Item: Encodable {
        let id: String, barrack: String, state: String, createdAt: Date
        let rounds: Int, total: Int, notRecorded: Int
        let codexHelpersMissing: Bool
        let phases: [Part]
    }
    private struct Part: Encodable { let phase: UsagePhase; let calls: Int, notRecorded: Int, total: Int; let models: [Row] }
    private struct Row: Encodable { let client: Client; let model: String?; let total: Int; let tokens: TokenCount }

    /// Without the goal: this is made to be passed on.
    private static func json(_ tasks: [(task: TaskRecord, usage: TaskUsage)], days: Int?) -> String {
        let items = tasks.map { task, usage in
            Item(id: task.id, barrack: task.spec.barrackName, state: task.state.phase.rawValue, createdAt: task.spec.createdAt, rounds: task.state.rounds.count,
                 total: usage.tokens().total, notRecorded: usage.missing(), codexHelpersMissing: usage.hidesHelpers,
                 phases: UsagePhase.allCases.filter { !usage.of($0).isEmpty }.map { phase in
                     Part(phase: phase, calls: usage.of(phase).count, notRecorded: usage.missing(phase), total: usage.tokens(phase).total,
                          models: byClient(usage.of(phase)).flatMap { client, models in models.map { Row(client: client, model: $0.model, total: $0.tokens.total, tokens: $0.tokens) } })
                 })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(Report(days: days, tasks: items))).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }
}
