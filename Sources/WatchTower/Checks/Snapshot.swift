import AppKit
import SwiftUI

/// `WatchTower --snapshot <png> [--view task|decisions|new|done|update|check|accepted|slipped|limit] [--light]`:
/// draws a screen with made-up content, off screen. For looking at the
/// design and for the README; nothing is read or started.
@MainActor
enum Snapshot {
    static func run(_ arguments: [String]) -> Int32 {
        guard let out = value("--snapshot", in: arguments) else { return 2 }
        let view = value("--view", in: arguments) ?? "task"
        let place: Place = view == "decisions" ? .decisions : .barrack(Demo.barracks[0].path)
        let checks = ["check": Demo.brokenCheck(accepted: false), "accepted": Demo.brokenCheck(accepted: true), "slipped": Demo.slipped, "limit": Demo.limit]
        let model = AppModel(barracks: Demo.barracks, tasks: checks[view].map { [$0] } ?? Demo.tasks, place: place,
                             selected: checks[view]?.id ?? (view == "done" ? "4" : "1"), updater: Demo.updater(offers: view == "update"), usage: Demo.usage)
        let light = arguments.contains("--light")
        NSApplication.shared.appearance = NSAppearance(named: light ? .aqua : .darkAqua)
        let size = view == "new" ? NSSize(width: 580, height: 560) : NSSize(width: 1180, height: 780)
        let root: AnyView = view == "new" ? AnyView(NewTaskSheet(model: model, barrack: Demo.barracks[0]).background(Tokens.work)) : AnyView(MainView(model: model))
        let host = NSHostingView(rootView: root.environment(\.colorScheme, light ? .light : .dark).frame(width: size.width, height: size.height))
        host.appearance = NSApplication.shared.appearance
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -4000, y: -4000), size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return 1 }
        host.cacheDisplay(in: host.bounds, to: bitmap)
        guard let png = bitmap.representation(using: .png, properties: [:]), (try? png.write(to: URL(fileURLWithPath: out))) != nil else { return 1 }
        print("\(Int(size.width))x\(Int(size.height)) \(out)")
        return 0
    }

    private static func value(_ name: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil }
    }
}

@MainActor
private enum Demo {
    private static let home = FileManager.default.temporaryDirectory.appendingPathComponent("aibwt-drawing", isDirectory: true)
    /// Empty folders: a barrack that is missing has no task page.
    static let barracks = ["shop-api", "blog", "study-notes"].map { name in
        let folder = home.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return Barrack(name: name, path: folder.path)
    }

    static func updater(offers: Bool) -> AppUpdater {
        let updater = AppUpdater(info: ["AIBVersionLabel": "0.3.0"], home: home)
        if offers, let next = ReleaseVersion("0.4.0") { updater.offer(ReleaseInfo(version: next, page: TowerInfo.releases, archive: TowerInfo.releases, hash: "")) }
        return updater
    }

    static func spec(_ id: String, _ barrack: String, _ goal: String, _ client: Client, _ criteria: String, parallel: Bool = false) -> TaskSpec {
        TaskSpec(id: id, barrackName: barrack, folder: home.appendingPathComponent(barrack).path, goal: goal, criteria: Criterion.list(from: criteria), client: client, permission: .entrust,
                 parallel: parallel, grader: client.other, check: barrack == "shop-api" ? "npm test" : nil, createdAt: .now)
    }

    /// A check that failed before the task too: asked about, then ended all the same.
    static func brokenCheck(accepted: Bool) -> TaskRecord {
        let spec = spec("5", "shop-api", "주문 목록을 최근 순서로 보여 준다", .claude, "최근 주문이 맨 위에 나온다")
        let run = CheckRun(command: "npm test", exitCode: 1, tail: "FAIL test/export.test.ts\n  쉼표가 든 상품명을 따옴표로 감싼다\nTests: 1 failed, 41 passed", digest: "same")
        let round = GradeRound(number: 1, by: .codex, at: .now, grades: [Grade(id: "c1", verdict: .met, evidence: "주문 세 건을 넣어 보니 최근 것부터 나옵니다.")],
                               check: CheckCommand.grade(run, before: run, origin: .same, askedOnce: false), checkOrigin: .same)
        var state = TaskFlow.take(round, spec: spec, into: TaskState(phase: .grading, summary: "목록을 최근 순서로 바꿨습니다."))
        state.startedAt = Date().addingTimeInterval(-9 * 60)
        guard accepted else { return TaskRecord(spec: spec, state: state) }
        state = TaskFlow.apply(TaskMessage(kind: .answer, decision: state.open.first?.id, text: Decision.accept), to: state)
        return TaskRecord(spec: spec, state: TaskFlow.settle(spec, state))
    }

    /// Met in the first grading, unmet in the second.
    static var slipped: TaskRecord {
        let spec = spec("6", "shop-api", "주문 목록을 최근 순서로 보여 준다", .claude, "최근 주문이 맨 위에 나온다\n주문 5만 건에서 2초 안에 열린다")
        let rounds = [("주문 세 건을 넣어 보니 최근 것부터 나옵니다.", Verdict.met, "5만 건에서 6.1초 걸렸습니다.", Verdict.unmet),
                      ("캐시를 넣은 뒤 새 주문이 목록에 바로 나오지 않습니다.", .unmet, "5만 건에서 0.8초 걸렸습니다.", .met)]
        var state = TaskState(phase: .grading, summary: "목록을 캐시에서 읽게 바꿨습니다.")
        for (index, round) in rounds.enumerated() {
            let grades = [Grade(id: "c1", verdict: round.1, evidence: round.0), Grade(id: "c2", verdict: round.3, evidence: round.2)]
            let check = Grade(id: CheckCommand.id, verdict: .met, evidence: "`npm test` 종료 코드 0")
            state = TaskFlow.take(GradeRound(number: index + 1, by: .codex, at: .now, grades: grades, check: check), spec: spec, into: state)
        }
        (state.phase, state.now) = (.running, "고치는 중: src/orders/cache.ts")
        state.startedAt = Date().addingTimeInterval(-14 * 60)
        return TaskRecord(spec: spec, state: state)
    }

    /// Three gradings and still short.
    static var limit: TaskRecord {
        let spec = spec("7", "shop-api", "주문 목록을 2초 안에 연다", .claude, "주문 5만 건에서 2초 안에 열린다")
        var state = TaskState(phase: .grading, summary: "인덱스를 추가하고 목록을 나눠 읽게 바꿨습니다.")
        for (index, seconds) in ["6.1", "3.4", "2.6"].enumerated() {
            let grade = Grade(id: "c1", verdict: .unmet, evidence: "5만 건에서 \(seconds)초 걸렸습니다.")
            state = TaskFlow.take(GradeRound(number: index + 1, by: .codex, at: .now, grades: [grade]), spec: spec, into: state)
        }
        state.startedAt = Date().addingTimeInterval(-38 * 60)
        return TaskRecord(spec: spec, state: state)
    }

    static var usage: [String: TaskUsage] {
        func call(_ phase: UsagePhase, _ client: Client, _ tokens: TokenCount) -> UsageCall { UsageCall(phase: phase, round: 1, client: client, at: .now, models: [ModelUsage(model: nil, tokens: tokens)]) }
        return ["7": TaskUsage(calls: [call(.work, .claude, TokenCount(input: 4_210, cacheWrite1h: 96_400, cacheRead: 1_830_500, output: 41_300)),
                                       call(.grading, .codex, TokenCount(input: 88_200, cacheRead: 402_100, output: 9_640))])]
    }

    static var tasks: [TaskRecord] {
        let now = Date()
        var asks = TaskState(phase: .waiting, now: "결정을 기다리는 중입니다. 나머지 일은 끝냈습니다.")
        asks.startedAt = now.addingTimeInterval(-42 * 60)
        asks.summary = "느린 원인은 인덱스가 없는 정렬이었습니다. 새 인덱스를 추가했고 가장 느린 응답이 148ms입니다."
        asks.decisions = [
            Decision(id: "q1", kind: .question, title: "오래된 주문 인덱스를 지울까요?", detail: "새 인덱스로 응답이 빨라졌고 옛 인덱스는 이제 쓰이지 않습니다. 지우면 되돌리는 데 시간이 걸립니다.", options: ["남겨 두기", "지우기"], recommend: "남겨 두기"),
            Decision(id: "a1", kind: .command, title: "변경 사항 올리기", detail: "목표의 마지막 단계입니다.", command: "git push origin main"),
        ]
        asks.decided = ["캐시 대신 인덱스를 추가했습니다. 바꾸는 곳이 가장 적습니다.", "시험 데이터는 10만 건으로 만들었습니다."]
        asks.changes = [FileChange(path: "migrations/014_orders_index.sql", kind: .added), FileChange(path: "src/orders/query.ts", kind: .modified)]
        var runs = TaskState(phase: .running, now: "읽는 중: march-review.md")
        runs.startedAt = now.addingTimeInterval(-11 * 60)
        var done = TaskState(phase: .done, now: "기준을 모두 충족했습니다.")
        (done.startedAt, done.endedAt, done.hasSnapshot) = (now.addingTimeInterval(-7200), now.addingTimeInterval(-3600), true)
        done.summary = "로그에 남기기 전에 전화번호를 가립니다."
        done.rounds = [GradeRound(number: 2, by: .claude, at: now.addingTimeInterval(-3600), grades: [
            Grade(id: "c1", verdict: .met, evidence: "표본 로그 3종을 새로 만들어 찾아봤고 0건입니다."), Grade(id: "c2", verdict: .met, evidence: "문의 화면에서 뒤 네 자리가 보입니다."),
        ], check: Grade(id: "check", verdict: .met, evidence: "`npm test` 종료 코드 0"))]
        done.decided = ["뒤 네 자리는 남겼습니다. 문의 대응에 쓰이고 있어서입니다."]
        done.changes = [FileChange(path: "src/log/mask.ts", kind: .added), FileChange(path: "test/mask.test.ts", kind: .added)]
        return [
            TaskRecord(spec: spec("1", "shop-api", "주문 조회 API가 느린 원인을 찾아 고친다", .claude, "조회 응답이 200ms 아래로 나온다\n바꾼 이유가 문서에 남아 있다", parallel: true), state: asks),
            TaskRecord(spec: spec("2", "shop-api", "결제 실패 안내 문구를 이해하기 쉽게 바꾼다", .codex, "실패 사유 8가지 모두에 다음 행동이 적혀 있다"), state: TaskState()),
            TaskRecord(spec: spec("3", "blog", "지난달 글 6편으로 월간 회고 초안을 쓴다", .claude, "글 6편이 모두 인용된다"), state: runs),
            TaskRecord(spec: spec("4", "shop-api", "로그에서 전화번호를 가린다", .codex, "로그 어디에도 전화번호 전체가 나오지 않는다\n문의 대응에 필요한 뒤 네 자리는 남는다"), state: done),
        ]
    }
}
