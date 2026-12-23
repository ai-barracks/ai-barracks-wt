import AppKit
import Observation

/// Looks for a newer release a little after launch and once a day, offers it
/// in the sidebar, and on the user's word puts it in place and restarts.
/// Tasks go on meanwhile: runners are processes of their own.
@MainActor @Observable
final class AppUpdater {
    enum State: Equatable {
        case idle, checking, available(ReleaseInfo), installing(ReleaseInfo)
        /// In place; this process is still the old one.
        case ready(ReleaseInfo)
    }

    private(set) var state: State = .idle
    /// The release the user is being asked about.
    var confirming: ReleaseInfo?
    /// What a check or an install the user asked for came to.
    var notice: String?
    /// The restart button was pressed over something unsaved.
    var isLosing = false
    /// nil in a development build, which has nothing to update to.
    let current: ReleaseVersion?
    /// As shown under the barracks: "v0.3.0", "dev".
    let label: String

    @ObservationIgnored private let source: ReleaseSource
    @ObservationIgnored private let bundleID: String
    @ObservationIgnored private let home: URL
    @ObservationIgnored private var schedule: Task<Void, Never>?
    /// The check under way is to end with an answer.
    @ObservationIgnored private var isAsked = false

    init(info: [String: Any] = Bundle.main.infoDictionary ?? [:], source: ReleaseSource? = nil, home: URL = TaskStore.standard.root.appendingPathComponent("updates", isDirectory: true)) {
        let test = TowerInfo.development("AIBWT_RELEASES").flatMap(URL.init(string:))
        current = Self.version(of: info)
        label = current?.label ?? "개발판"
        bundleID = info["CFBundleIdentifier"] as? String ?? ""
        self.source = source ?? .web(test ?? TowerInfo.releases)
        self.home = home
    }

    /// What an app takes itself for. A development build is no version,
    /// unless it was given releases to try.
    nonisolated static func version(of info: [String: Any]) -> ReleaseVersion? {
        if let version = (info["AIBVersionLabel"] as? String).flatMap(ReleaseVersion.init) { return version }
        return TowerInfo.development("AIBWT_RELEASES") == nil ? nil : (info["CFBundleShortVersionString"] as? String).flatMap(ReleaseVersion.init)
    }

    static let automaticKey = "update.automatic"
    var isAutomatic: Bool {
        get { access(keyPath: \.isAutomatic); return UserDefaults.standard.object(forKey: Self.automaticKey) as? Bool ?? true }
        set { withMutation(keyPath: \.isAutomatic) { UserDefaults.standard.set(newValue, forKey: Self.automaticKey) } }
    }

    var available: ReleaseInfo? { if case let .available(release) = state { release } else { nil } }

    /// Shows `release` as on offer (drawings and checks; a check does it for real).
    func offer(_ release: ReleaseInfo) { state = .available(release) }

    func start() {
        guard schedule == nil, current != nil else { return }
        schedule = Task { [weak self] in
            try? await Task.sleep(for: TowerInfo.firstUpdateCheck)
            while !Task.isCancelled, let self {
                if isAutomatic { await check(userInitiated: false) }
                // For trying it out without a hand on the button.
                if TowerInfo.development("AIBWT_UPDATE_NOW") != nil, let available { await update(to: available) }
                try? await Task.sleep(for: TowerInfo.updateChecks)
            }
        }
    }

    /// On its own it says nothing unless there is something new; asked by
    /// the user it always answers. While a release is being asked about,
    /// that question is the answer and must not change.
    func check(userInitiated: Bool) async {
        guard confirming == nil else { return }
        switch state {
        case .checking: isAsked = isAsked || userInitiated; return
        case .installing: if userInitiated { notice = "새 버전을 설치하는 중입니다." }; return
        case .ready: if userInitiated { notice = "새 버전이 설치돼 있습니다. 다시 시작하면 바뀝니다." }; return
        case .idle, .available: break
        }
        guard let current else { if userInitiated { notice = "개발판은 업데이트를 확인하지 않습니다." }; return }
        isAsked = userInitiated
        let before = state
        state = .checking
        do {
            let release = try await UpdateFeed.newer(than: current, from: source)
            state = release.map { .available($0) } ?? .idle
            guard isAsked else { return }
            if let release { confirming = release } else { notice = "최신 버전입니다. (\(current.label))" }
        } catch {
            state = before
            if isAsked { notice = Self.words(error) }
        }
    }

    /// Asked and agreed: install, then restart unless something unsaved is
    /// on screen; then the sidebar offers the restart.
    func update(to release: ReleaseInfo, over app: URL = Bundle.main.bundleURL, windows: [NSWindow]? = nil, _ restart: (() -> Void)? = nil) async {
        guard await install(release, over: app), !Unsaved.isWriting(in: windows ?? NSApp.windows) else { return }
        if let restart { restart() } else { self.restart(app) }
    }

    /// The button in the sidebar: asks first when something would be lost.
    func restartIfSaved(in windows: [NSWindow] = NSApp.windows, _ restart: (() -> Void)? = nil) {
        guard !Unsaved.isWriting(in: windows) else { isLosing = true; return }
        if let restart { restart() } else { self.restart() }
    }

    /// false: the app is as it was, `notice` says why and the offer stays.
    func install(_ release: ReleaseInfo, over app: URL) async -> Bool {
        guard available == release else { return false }
        state = .installing(release)
        let plan = UpdateInstaller.Plan(release: release, source: source, target: app, bundleID: bundleID, home: home)
        do {
            try await Task.detached { try await UpdateInstaller.install(plan) }.value
            state = .ready(release)
            return true
        } catch {
            state = .available(release)
            notice = Self.words(error)
            return false
        }
    }

    /// Opens `app` when this process has ended, or shows it in the Finder if
    /// it does not open. If this process does not end soon (something
    /// refused to close), quitting later stays just quitting.
    func restart(_ app: URL = Bundle.main.bundleURL) {
        let script = "i=0; while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do i=$((i+1)); [ $i -gt 100 ] && exit 0; /bin/sleep 0.2; done; /usr/bin/open \"$1\" || { /bin/sleep 1; /usr/bin/open \"$1\"; } || /usr/bin/open -R \"$1\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "restart", app.path]
        (process.standardInput, process.standardOutput, process.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice, FileHandle.nullDevice)
        guard (try? process.run()) != nil else { notice = "새 버전을 설치했습니다. 앱을 종료하고 다시 열어 주세요."; return }
        NSApp.terminate(nil)
    }

    private static func words(_ error: Error) -> String { (error as? UpdateError)?.message ?? UpdateError.feed(error.localizedDescription).message }
}

/// Is the user in the middle of writing something a restart would lose: a
/// goal, an answer, a rule being edited? Looks at the fields themselves, so
/// a new screen with one counts without being told.
@MainActor
enum Unsaved {
    static func isWriting(in windows: [NSWindow]) -> Bool {
        windows.contains { $0.attachedSheet != nil || $0.contentView.map(hasText) == true }
    }

    private static func hasText(_ view: NSView) -> Bool {
        // The field being typed in has its text in a text view as well, with
        // what the input method is still composing.
        if let text = view as? NSTextView, text.isEditable, !text.string.isEmpty { return true }
        if let field = view as? NSTextField, field.isEditable, !field.stringValue.isEmpty { return true }
        return view.subviews.contains(where: hasText)
    }
}
