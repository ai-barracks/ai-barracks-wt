import AppKit
import Observation

enum Place: Hashable { case decisions, barrack(String) }

enum BarrackTab: String, CaseIterable, Identifiable {
    case task = "Task", history = "히스토리", files = "파일", rules = "룰", wiki = "위키", settings = "설정"
    var id: String { rawValue }
}

/// What the window shows. It reads what the runners write and leaves them
/// messages; it never runs a task itself.
@MainActor @Observable
final class AppModel {
    private(set) var barracks: [Barrack] = []
    private(set) var tasks: [TaskRecord] = []
    private(set) var registryMissing = false
    private(set) var installed: Set<Client> = Set(Client.allCases)
    private(set) var sent: Set<String> = []
    /// By task, for those that were on the screen.
    private(set) var usage: [String: TaskUsage] = [:]
    @ObservationIgnored private var isDrawing = false
    var place: Place = .decisions
    var tab: BarrackTab = .task
    var selected: String?
    var isAdding = false
    /// The barrack New Task is open for.
    var newTask: Barrack?
    var problem: String?

    let updater: AppUpdater
    @ObservationIgnored let store: TaskStore
    @ObservationIgnored private let defaultsFile: DefaultsFile
    @ObservationIgnored private let launcher = RunnerLauncher()
    @ObservationIgnored private let notifier = Notifier()
    @ObservationIgnored private var stamps: [String: Date] = [:]
    /// How often a sent answer was neither waiting nor taken in.
    @ObservationIgnored private var misses: [String: Int] = [:]
    /// Folders whose runner does not get going.
    private(set) var stuck: Set<String> = []
    @ObservationIgnored private var loop: Task<Void, Never>?
    private var defaults: [String: TaskDefaults]

    init(store: TaskStore = .standard) {
        self.store = store
        updater = AppUpdater()
        defaultsFile = DefaultsFile(file: store.root.appendingPathComponent("defaults.json"))
        defaults = defaultsFile.load()
    }

    /// For drawings: fixed content, nothing read or started.
    init(barracks: [Barrack], tasks: [TaskRecord], place: Place, selected: String?, updater: AppUpdater, usage: [String: TaskUsage] = [:]) {
        self.updater = updater
        store = TaskStore(root: FileManager.default.temporaryDirectory.appendingPathComponent("aibwt-drawing"))
        defaultsFile = DefaultsFile(file: store.root.appendingPathComponent("defaults.json"))
        defaults = [:]
        (self.barracks, self.tasks, self.place, self.selected) = (barracks, tasks, place, selected)
        (self.usage, isDrawing) = (usage, true)
    }

    func start() {
        guard loop == nil else { return }
        notifier.onOpen = { [weak self] id in self?.show(id) }
        updater.start()
        if !store.fillOccupancy() { problem = "일감이 쓰는 폴더를 기록하지 못했습니다. 디스크 공간을 확인해 주세요. 그동안 aib의 자동 커밋·푸시가 이 폴더를 피하지 못할 수 있습니다." }
        loop = Task { [weak self] in
            self?.refresh()
            if self?.place == .decisions, self?.waiting.isEmpty == true, let first = self?.barracks.first { self?.go(to: .barrack(first.path)) }
            if let tab = TowerInfo.development("AIBWT_TAB").flatMap(BarrackTab.init) { self?.tab = tab }
            await UserShell.resolve()
            await self?.findClients()
            while !Task.isCancelled {
                self?.refresh()
                self?.runWhatIsNeeded()
                try? await Task.sleep(for: TowerInfo.refresh)
            }
        }
    }

    private func findClients() async {
        let found = await AibShell.run("for c in claude codex; do command -v $c >/dev/null && echo \"has:$c\"; done", in: NSHomeDirectory())
        installed = Set(Client.allCases.filter { found.contains("has:\($0.rawValue)") })
    }

    // MARK: Reading

    func refresh() {
        if let read = Barrack.registered() {
            if read != barracks { barracks = read }
            registryMissing = false
        } else if barracks.isEmpty { registryMissing = true }
        let ids = ((try? FileManager.default.contentsOfDirectory(atPath: store.tasks.path)) ?? []).sorted()
        var changed = ids.count != tasks.count
        let old = Dictionary(uniqueKeysWithValues: tasks.map { ($0.id, $0) })
        let new = ids.compactMap { id -> TaskRecord? in
            let stamp = (try? FileManager.default.attributesOfItem(atPath: store.directory(id).appendingPathComponent("state.json").path))?[.modificationDate] as? Date
            if let known = old[id], stamps[id] == stamp { return known }
            stamps[id] = stamp
            changed = true
            let record = store.load(id)
            if let record { store.catchUpOccupancy(record) }
            return record
        }
        restoreLostAnswers()
        guard changed else { return }
        notifier.tell(from: old, to: new)
        tasks = new
        sent = sent.filter { key in new.contains { task in task.state.open.contains { "\(task.id)/\($0.id)" == key } } }
        NSApp?.dockTile.badgeLabel = count == 0 ? nil : "\(count)"
    }

    /// An answer that is no longer on its way and changed nothing: ask again
    /// instead of hiding the question.
    private func restoreLostAnswers() {
        for key in sent {
            guard let id = key.split(separator: "/").first.map(String.init), !store.hasMail(id) else { misses[key] = 0; continue }
            misses[key, default: 0] += 1
            if misses[key, default: 0] > 3 { sent.remove(key); misses[key] = nil }
        }
    }

    func retry(_ task: TaskRecord) { launcher.nudge(task.spec.folder); stuck.remove(task.spec.folder) }

    func runWhatIsNeeded() {
        for task in tasks where RunnerNeed.canGoOn(task.state, now: .now) && !store.hasMail(task.id) {
            // A stop may have been carried out since `refresh`. The runner takes a
            // message away only after saving, so with none waiting the file is current.
            if let now = store.load(task.id), RunnerNeed.canGoOn(now.state, now: .now) { resume(now) }
        }
        let folders = RunnerNeed.folders(tasks) { store.hasMail($0) }
        launcher.start(for: folders)
        let now = Set(tasks.map(\.spec.folder).filter { folders.contains(realPath($0)) && launcher.isStuck($0) })
        if now != stuck { stuck = now }
    }

    // MARK: Usage

    /// Changes when a call has ended. An old runner that is still at work writes no
    /// ledger: then the phase and the rounds tell.
    func usageStamp(_ task: TaskRecord) -> String {
        "\(task.id) \(task.state.phase.rawValue) \(task.state.rounds.count) \(UsageLog.size(store.ledger(task.id)))"
    }

    /// Logs can be long: read beside the screen, not in its way.
    func readUsage(_ task: TaskRecord) async {
        guard !isDrawing else { return }
        let store = store
        let read = await Task.detached { TaskUsage.read(task, in: store) }.value
        if !Task.isCancelled { usage[task.id] = read }
    }

    /// Beside the question whether to go on after the last grading.
    func note(on decision: Decision, of task: TaskRecord) -> String? {
        decision.kind == .unmet ? usage[task.id]?.limitLine(rounds: task.state.rounds.count) : nil
    }

    // MARK: Rules of the screen

    /// Tasks with something for the user: newest question last.
    var waiting: [TaskRecord] { tasks.filter { !unsent($0).isEmpty || $0.state.phase == .paused } }
    var count: Int { waiting.map(load).reduce(0, +) }
    func waiting(in barrack: Barrack) -> Int { waiting.filter { isIn($0, barrack) }.map(load).reduce(0, +) }
    /// Decisions, not tasks; a paused task is one thing to look at.
    private func load(_ task: TaskRecord) -> Int { max(1, unsent(task).count) }
    func isRunning(in barrack: Barrack) -> Bool { tasks.contains { isIn($0, barrack) && [.running, .grading].contains($0.state.phase) } }
    func isIn(_ task: TaskRecord, _ barrack: Barrack) -> Bool { task.spec.folder == barrack.path }

    /// Decisions still to answer: one just sent is not shown again while the
    /// runner takes it in.
    func unsent(_ task: TaskRecord) -> [Decision] { task.state.open.filter { !sent.contains("\(task.id)/\($0.id)") } }

    /// What needs the user first, then what runs, what waits, what ended.
    func list(in barrack: Barrack) -> [TaskRecord] {
        func rank(_ task: TaskRecord) -> Int {
            switch task.state.phase {
            case .waiting, .paused: 0
            case .running, .grading: 1
            case .queued: 2
            case .done, .stopped: 3
            }
        }
        return tasks.filter { isIn($0, barrack) }.sorted { a, b in
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            return rank(a) == 3 ? (a.state.endedAt ?? .distantPast) > (b.state.endedAt ?? .distantPast) : a.id < b.id
        }
    }

    func isFolderBusy(_ task: TaskRecord) -> Bool { tasks.contains { $0.spec.folder == task.spec.folder && $0.state.phase.holdsFolder } }

    // MARK: Moving around

    func go(to place: Place) {
        self.place = place
        if case let .barrack(path) = place, let barrack = barracks.first(where: { $0.path == path }) {
            tab = .task
            selected = list(in: barrack).first?.id
        }
    }

    func show(_ id: String) {
        guard let task = tasks.first(where: { $0.id == id }) else { return }
        place = .barrack(task.spec.folder)
        tab = .task
        selected = id
        NSApp.activate()
    }

    // MARK: Doing

    func defaults(for barrack: Barrack) -> TaskDefaults { defaults[barrack.path] ?? TaskDefaults() }

    func setDefaults(_ value: TaskDefaults, for barrack: Barrack) {
        defaults[barrack.path] = value
        defaultsFile.save(defaults)
    }

    func hand(_ goal: String, criteria: String, choices: TaskDefaults, in barrack: Barrack) {
        let spec = TaskSpec(id: TaskSpec.newID(), barrackName: barrack.name, folder: barrack.path, goal: goal.trimmingCharacters(in: .whitespacesAndNewlines),
                            criteria: Criterion.list(from: criteria), client: choices.client, permission: choices.permission, parallel: choices.parallel,
                            grader: choices.grader(installed: installed), check: barrack.check, createdAt: .now)
        do {
            try store.create(spec)
            setDefaults(choices, for: barrack)
            notifier.ask()
            launcher.nudge(barrack.path)
            refresh()
            (place, tab, selected) = (.barrack(barrack.path), .task, spec.id)
        } catch { problem = "일감을 저장하지 못했습니다. \(error.localizedDescription)" }
    }

    func answer(_ task: TaskRecord, _ decision: Decision, _ text: String, always: Bool = false) {
        guard send(TaskMessage(kind: .answer, decision: decision.id, text: text, always: always ? true : nil), to: task) else { return }
        sent.insert("\(task.id)/\(decision.id)")
        NSApp?.dockTile.badgeLabel = count == 0 ? nil : "\(count)"
    }

    func stop(_ task: TaskRecord) { send(TaskMessage(kind: .stop), to: task) }
    func resume(_ task: TaskRecord) { send(TaskMessage(kind: .resume), to: task) }
    func undo(_ task: TaskRecord) { send(TaskMessage(kind: .undo), to: task) }

    func remove(_ task: TaskRecord) {
        guard task.state.phase.isTerminal else { return }
        do { try store.remove(task.id); usage[task.id] = nil } catch { problem = "지우지 못했습니다. \(error.localizedDescription)" }
        refresh()
        if case let .barrack(path) = place, let barrack = barracks.first(where: { $0.path == path }) { selected = list(in: barrack).first?.id }
    }

    @discardableResult
    private func send(_ message: TaskMessage, to task: TaskRecord) -> Bool {
        do {
            try store.send(message, to: task.id)
            launcher.nudge(task.spec.folder)
            return true
        } catch {
            problem = "전하지 못했습니다. \(error.localizedDescription)"
            return false
        }
    }
}
