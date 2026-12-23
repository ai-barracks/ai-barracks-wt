import AppKit
import SwiftUI

/// Updating, against releases made in the scratch folder: never GitHub,
/// never the installed app.
extension Checks {
    private static let appName = "AI Barracks WatchTower.app"

    func updateRules() {
        let ordered = ["0.2.0-beta.2", "0.2.0-beta.10", "0.2.0", "v0.2.1", "0.9.0", "0.10.0", "1.0.0"]
        let versions = ordered.compactMap(ReleaseVersion.init)
        expect(versions.count == ordered.count && versions == versions.sorted() && Set(versions).count == versions.count, "버전 순서: 베타 < 정식, 0.9 < 0.10", "\(versions)")
        expect(ReleaseVersion("0.2") == nil && ReleaseVersion("dev") == nil && ReleaseVersion("0.-2.0") == nil && ReleaseVersion("0.2.0-") == nil && ReleaseVersion("0.2.0-beta..1") == nil && ReleaseVersion("v0.2.0") == ReleaseVersion("0.2.0"), "버전이 아닌 글은 읽지 않는다")
        func tag(_ page: String) -> String? { URL(string: page).flatMap { UpdateFeed.version(at: $0, of: TowerInfo.releases) }?.description }
        expect(tag("https://github.com/o/r/releases/tag/v0.3.0") == "0.3.0", "최신 릴리스가 가리키는 주소에서 버전을 읽는다")
        expect(tag("https://github.com/o/r/releases") == nil && tag("https://github.com/o/r/releases/latest") == nil && tag("https://login.example/releases/tag/v0.3.0") == nil, "릴리스가 없거나 다른 곳으로 보내지면 버전으로 치지 않는다")
        let hash = String(repeating: "ab", count: 32)
        let sums = "\(String(repeating: "cd", count: 32))  a.dmg\n\(hash)  a.app.tar.gz\n"
        expect(UpdateFeed.hash(in: sums, for: "a.app.tar.gz") == hash && UpdateFeed.hash(in: sums, for: "b") == nil && UpdateFeed.hash(in: "abc  b", for: "b") == nil && UpdateFeed.hash(in: String(repeating: "xy", count: 32) + "  b", for: "b") == nil, "SHA256SUMS에서 그 파일의 줄만 읽는다")
        let builds: [([String: Any], String?)] = [
            (["CFBundleIdentifier": TowerInfo.releaseID, "AIBVersionLabel": "0.3.0"], "0.3.0"),
            (["CFBundleIdentifier": TowerInfo.releaseID + ".dev", "AIBVersionLabel": "dev", "CFBundleShortVersionString": "0.3.0"], nil), ([:], nil),
        ]
        expect(builds.allSatisfy { AppUpdater(info: $0.0).current?.description == $0.1 }, "개발판은 업데이트를 확인하지 않는다")
        let copy = folder("up/AppTranslocation/A/d/\(Self.appName)"), kept = folder("up/home/previous/\(Self.appName)"), normal = folder("up/normal/\(Self.appName)")
        expect(refuses(copy) && refuses(URL(fileURLWithPath: "/System/Applications/Calculator.app")) && !refuses(normal), "바꿀 수 없는 곳의 앱은 받기 전에 거절한다")
        expect(refuses(kept, .keptCopy), "남겨 둔 이전 버전을 열어서는 업데이트하지 않는다: 자기를 지우게 된다")
    }

    private func refuses(_ app: URL, _ why: UpdateError? = nil) -> Bool {
        do { try UpdateInstaller.checkReplaceable(app, home: scratch.appendingPathComponent("up/home")); return false } catch { return why == nil || error as? UpdateError == why }
    }

    func updates() async {
        let installed = scratch.appendingPathComponent("up/Applications/\(Self.appName)")
        let good = release("good", "9.9.9")
        guard makeApp(at: installed, version: "0.1.0") else { return expect(false, "업데이트 검사 준비") }

        let updater = updater("0.1.0", good, "ok")
        await updater.check(userInitiated: false)
        guard let offered = updater.available else { return expect(false, "새 버전이 있으면 제안한다", "\(updater.state) \(updater.notice ?? "")") }
        expect(offered.version.description == "9.9.9" && updater.confirming == nil && updater.notice == nil, "새 버전을 찾으면 조용히 제안만 한다")
        await updater.check(userInitiated: true)
        expect(updater.confirming == offered, "직접 확인하면 바로 묻는다")
        write("9.9.10", good.appendingPathComponent("latest"))
        if let next = ReleaseVersion("9.9.10") { write("\(offered.hash)  \(UpdateFeed.archiveName(next))\n", good.appendingPathComponent("download/v9.9.10/\(UpdateFeed.sumsName(next))")) }
        await updater.check(userInitiated: false)
        expect(updater.confirming == offered && updater.available == offered, "묻는 동안에는 제안이 바뀌지 않는다", "\(updater.state)")
        write("9.9.9", good.appendingPathComponent("latest"))
        updater.confirming = nil

        let same = self.updater("9.9.9", good, "same")
        await same.check(userInitiated: false)
        expect(same.state == .idle && same.notice == nil, "같은 버전은 제안하지 않는다", "\(same.state)")
        await same.check(userInitiated: true)
        expect(same.notice?.contains("최신 버전입니다") == true, "직접 확인하면 최신이라고 답한다", same.notice ?? "없음")

        await askedMeanwhile(good)

        await offline(offered)
        for (what, folder, words) in bad() {
            let updater = self.updater("0.1.0", folder, "bad")
            await updater.check(userInitiated: false)
            guard let release = updater.available else { expect(false, "\(what): 설치 전에 거절한다", "제안되지 않음"); continue }
            let ok = await updater.install(release, over: installed)
            expect(!ok && updater.notice?.contains(words) == true && version(of: installed) == "0.1.0" && updater.available == release, "\(what): 설치하지 않고 원래 앱을 둔다", "\(ok) \(updater.notice ?? "") \(version(of: installed) ?? "사라짐")")
        }

        // A runner started from the old app keeps going while it is replaced.
        let running = startStandIn(installed)
        let ok = await updater.install(offered, over: installed)
        expect(ok && version(of: installed) == "9.9.9" && updater.state == .ready(offered), "검증을 통과하면 앱을 바꾼다", "\(ok) \(updater.notice ?? "") \(version(of: installed) ?? "사라짐")")
        let home = scratch.appendingPathComponent("up/ok")
        expect(version(of: home.appendingPathComponent("previous/\(Self.appName)")) == "0.1.0" && (try? FileManager.default.contentsOfDirectory(atPath: home.path)) == ["previous"], "이전 앱 하나를 남기고 받은 파일은 지운다")
        expect(getxattr(installed.path, "com.apple.quarantine", nil, 0, 0, 0) == -1 && errno == ENOATTR, "새 앱에는 격리 속성이 없다")
        expect(running?.isRunning == true && UpdateInstaller.run(installed.appendingPathComponent(UpdateInstaller.program).path, ["--guard", scratch.path]) == 0, "앱을 바꿔도 돌고 있던 실행기는 계속되고, 같은 자리에서 답을 받는다")
        running?.terminate()
        await cannotSwap()
        await writing()
        justStarted()
        swaps()
    }

    /// Installed, but not restarted under what the user is writing.
    private func writing() async {
        for (name, text) in [("written", "쓰던 답"), ("empty", "")] {
            let installed = scratch.appendingPathComponent("up/\(name)/\(Self.appName)")
            guard makeApp(at: installed, version: "0.1.0") else { return expect(false, "업데이트 검사 준비") }
            let updater = updater("0.1.0", scratch.appendingPathComponent("up/releases-good"), "\(name)-home"), window = NSWindow()
            window.isReleasedWhenClosed = false
            window.contentView = NSTextField(string: text)
            await updater.check(userInitiated: false)
            guard let release = updater.available else { return expect(false, "제안") }
            var restarts = 0
            await updater.update(to: release, over: installed, windows: [window]) { restarts += 1 }
            expect(version(of: installed) == "9.9.9" && restarts == (text.isEmpty ? 1 : 0), text.isEmpty ? "업데이트하면 다시 시작한다" : "쓰던 글이 있으면 설치만 하고 다시 시작하지 않는다", "\(restarts)")
        }
    }

    /// macOS refuses changes to an app for about 0.3 s after its first start.
    private func justStarted() {
        var refused = 0
        for number in 0..<6 {
            let app = scratch.appendingPathComponent("up/new-\(number)/\(Self.appName)")
            guard makeApp(at: app, version: "0.1.\(number)"), let running = startStandIn(app) else { return expect(false, "업데이트 검사 준비") }
            usleep(20_000)
            let new = folder("up/new-\(number)/new.app")
            let isRefused = number < 3 ? refuses(app) : (try? UpdateInstaller.swap(app, with: new, backup: scratch.appendingPathComponent("up/new-\(number)/old.app"))) == nil
            if isRefused { refused += 1 }
            running.terminate()
        }
        expect(refused == 0, "처음 켜진 직후라도 잠깐 기다려 업데이트한다", "\(refused)/6")
    }

    /// Never a moment without an app in its place, and back to the old one
    /// when that cannot be kept.
    private func swaps() {
        let root = folder("up/swap"), target = root.appendingPathComponent("here/\(Self.appName)"), new = root.appendingPathComponent("new/\(Self.appName)")
        let backup = root.appendingPathComponent("previous/\(Self.appName)")
        func put(_ app: URL, _ text: String) { write(text, app.appendingPathComponent("v")) }
        func at(_ app: URL) -> String { text(app.appendingPathComponent("v")) ?? "없음" }
        func swap() -> Bool { (try? UpdateInstaller.swap(target, with: new, backup: backup)) != nil }
        put(target, "old"); put(new, "new"); put(backup, "older")
        expect(swap() && at(target) == "new" && at(backup) == "old", "맞바꾸고 바로 앞의 것만 남긴다", "\(at(target)) \(at(backup))")
        try? FileManager.default.removeItem(at: new)
        expect(!swap() && at(target) == "new" && at(backup) == "old", "새 앱이 없으면 있던 앱과 남겨 둔 앱을 그대로 둔다", "\(at(target)) \(at(backup))")
        put(new, "newer")
        try? FileManager.default.removeItem(at: backup)
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: backup.deletingLastPathComponent().path)
        expect(!swap() && at(target) == "new", "이전 것을 남기지 못하면 원래대로 돌린다", at(target))
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backup.deletingLastPathComponent().path)

        let watch = Watch(target.appendingPathComponent("v").path)
        for number in 0..<100 { put(new, "\(number)"); _ = swap() }
        let (looks, misses) = watch.end()
        expect(at(target) == "99" && looks > 100 && misses == 0, "바꾸는 동안에도 앱의 자리가 비지 않는다", "\(misses)/\(looks)")
    }

    /// With `AIBWT_LIVE=1`, after a release: GitHub's latest is offered to an
    /// app that takes itself for 0.0.1, and replaces it in the scratch folder.
    func liveUpdate() async {
        guard ProcessInfo.processInfo.environment["AIBWT_LIVE"] != nil else { return }
        let installed = scratch.appendingPathComponent("up/live/\(Self.appName)")
        let updater = AppUpdater(info: ["CFBundleIdentifier": TowerInfo.releaseID, "AIBVersionLabel": "0.0.1"], home: scratch.appendingPathComponent("up/live-home"))
        guard makeApp(at: installed, version: "0.0.1") else { return expect(false, "업데이트 검사 준비") }
        await updater.check(userInitiated: true)
        guard let release = updater.confirming else { return expect(false, "GitHub의 최신 릴리스를 제안한다", updater.notice ?? "") }
        let ok = await updater.install(release, over: installed)
        expect(ok && version(of: installed) == release.version.description, "GitHub의 \(release.version.label)을 내려받아 바꾼다", updater.notice ?? "")
    }

    /// The user asks while the app is looking on its own.
    private func askedMeanwhile(_ good: URL) async {
        let (gate, opener) = AsyncStream<Void>.makeStream()
        let slow = AppUpdater(info: ["CFBundleIdentifier": TowerInfo.releaseID, "AIBVersionLabel": "9.9.9"], source: ReleaseSource(base: good) {
            for await _ in gate { break }
            return good.appendingPathComponent("tag/v9.9.9")
        } read: { try Data(contentsOf: $0) }, home: scratch.appendingPathComponent("up/slow"))
        let quiet = Task { await slow.check(userInitiated: false) }
        for _ in 0..<500 where slow.state != .checking { try? await Task.sleep(for: .milliseconds(10)) }
        await slow.check(userInitiated: true)
        opener.yield()
        await quiet.value
        expect(slow.notice?.contains("최신 버전입니다") == true, "저절로 확인하는 중에 물어도 답한다", slow.notice ?? "없음")
    }

    /// Without a network: silent on its own, an answer when asked, and what
    /// was offered before stays.
    private func offline(_ offered: ReleaseInfo) async {
        let updater = updater("0.1.0", scratch.appendingPathComponent("up/nowhere"), "offline")
        updater.offer(offered)
        await updater.check(userInitiated: false)
        expect(updater.available == offered && updater.notice == nil, "저절로 한 확인이 실패하면 말하지 않고 앞의 제안을 남긴다", "\(updater.state) \(updater.notice ?? "")")
        await updater.check(userInitiated: true)
        expect(updater.notice?.contains("확인하지 못했습니다") == true && updater.available == offered, "직접 확인이 실패하면 까닭을 말한다", updater.notice ?? "없음")
        let bare = release("bare", "9.9.9")
        try? FileManager.default.removeItem(at: bare.appendingPathComponent("download/v9.9.9/\(UpdateFeed.sumsName(offered.version))"))
        let other = self.updater("0.1.0", bare, "bare")
        await other.check(userInitiated: true)
        expect(other.available == nil && other.notice != nil, "확인할 해시가 없는 릴리스는 제안하지 않는다", "\(other.state)")
    }

    private func bad() -> [(String, URL, String)] {
        [("해시가 다름", release("hash", "9.9.9", hash: String(repeating: "0", count: 64)), "SHA256SUMS와 다릅니다"),
         ("다른 앱", release("other", "9.9.9", id: "com.example.other"), "이 앱이 아닙니다"),
         ("다른 버전이 든 압축", release("version", "9.9.9", inside: "9.9.8"), "이 앱이 아닙니다"),
         ("스스로를 다른 버전으로 아는 앱", release("label", "9.9.9", label: "dev"), "이 앱이 아닙니다"),
         ("프로그램의 자리가 다름", release("program", "9.9.9", executable: "Tower"), "이 앱이 아닙니다"),
         ("이 맥보다 새 macOS가 필요", release("system", "9.9.9", system: "99.0"), "macOS 99.0"),
         ("서명이 깨짐", release("signature", "9.9.9", breaks: true), "서명"),
         ("실행되지 않음", release("dead", "9.9.9", program: "/bin/sh"), "실행되지 않습니다")]
    }

    /// The old app is put back when the new one cannot take its place.
    private func cannotSwap() async {
        let installed = scratch.appendingPathComponent("up/keep/\(Self.appName)")
        let updater = updater("0.1.0", release("keep", "9.9.9"), "keep-home")
        guard makeApp(at: installed, version: "0.1.0") else { return expect(false, "업데이트 검사 준비") }
        await updater.check(userInitiated: false)
        write("막음", scratch.appendingPathComponent("up/keep-home/previous"))
        guard let release = updater.available else { return expect(false, "제안") }
        let ok = await updater.install(release, over: installed)
        expect(!ok && version(of: installed) == "0.1.0" && updater.notice?.contains("그대로") == true, "바꾸다 실패하면 원래 앱이 그대로 있다", "\(ok) \(updater.notice ?? "")")
    }

    /// Restarting must not throw away what the user is writing.
    func unsaved() {
        func window(_ view: some View) -> NSWindow {
            let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 300, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: view)
            window.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
            return window
        }
        let editor = window(TextEditor(text: .constant("쓰던 목표"))), field = window(TextField("답", text: .constant("쓰던 답")))
        let empty = window(VStack { TextEditor(text: .constant("")); TextField("답", text: .constant("")); Text("읽는 글").textSelection(.enabled) })
        expect(Unsaved.isWriting(in: [editor]) && Unsaved.isWriting(in: [empty, field]), "쓰던 글이 있으면 저절로 다시 시작하지 않는다")
        expect(!Unsaved.isWriting(in: [empty]), "쓰던 글이 없으면 다시 시작해도 된다")
        let half = window(TextField("답", text: .constant("")))
        func textField(in view: NSView) -> NSTextField? { (view as? NSTextField) ?? view.subviews.lazy.compactMap(textField(in:)).first }
        half.makeFirstResponder(half.contentView.flatMap(textField(in:)))
        (half.firstResponder as? NSTextView)?.setMarkedText("하", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        expect(half.firstResponder is NSTextView && Unsaved.isWriting(in: [half]), "조합 중인 글자도 쓰던 글이다")

        let updater = updater("0.1.0", scratch, "restart")
        var restarts = 0
        updater.restartIfSaved(in: [editor]) { restarts += 1 }
        expect(restarts == 0 && updater.isLosing, "다시 시작 버튼도 쓰던 글이 있으면 먼저 묻는다")
        updater.restartIfSaved(in: [empty]) { restarts += 1 }
        expect(restarts == 1, "쓰던 글이 없으면 바로 다시 시작한다")
    }

    // MARK: Stand-ins

    private func updater(_ version: String, _ releases: URL, _ home: String) -> AppUpdater {
        AppUpdater(info: ["CFBundleIdentifier": TowerInfo.releaseID, "AIBVersionLabel": version], source: .folder(releases),
                   home: scratch.appendingPathComponent("up/\(home)"))
    }

    private func version(of app: URL) -> String? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["AIBVersionLabel"] as? String }

    /// A signed app around a copy of this very program.
    private func makeApp(at app: URL, id: String = TowerInfo.releaseID, version: String, label: String? = nil, system: String = "14.0", program: String? = nil, executable: String = "WatchTower") -> Bool {
        let contents = app.appendingPathComponent("Contents"), files = FileManager.default
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "AIBVersionLabel": label ?? version, "CFBundleExecutable": executable,
                                   "CFBundlePackageType": "APPL", "CFBundleName": "standin", "LSMinimumSystemVersion": system]
        guard let program = program ?? Bundle.main.executablePath,
              (try? files.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)) != nil,
              (try? files.copyItem(atPath: program, toPath: contents.appendingPathComponent("MacOS/\(executable)").path)) != nil,
              (info as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"), atomically: true) else { return false }
        return UpdateInstaller.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path]) == 0
    }

    /// `<name>/latest` names the version; `<name>/download/v…/` has its files.
    private func release(_ name: String, _ number: String, id: String = TowerInfo.releaseID, inside: String? = nil, label: String? = nil, hash: String? = nil,
                         system: String = "14.0", program: String? = nil, executable: String = "WatchTower", breaks: Bool = false) -> URL {
        let root = scratch.appendingPathComponent("up/releases-\(name)"), stage = root.appendingPathComponent("stage")
        guard let version = ReleaseVersion(number), makeApp(at: stage.appendingPathComponent(Self.appName), id: id, version: inside ?? number, label: label, system: system, program: program, executable: executable) else { return root }
        if breaks { write("바뀜", stage.appendingPathComponent("\(Self.appName)/Contents/Resources/added.txt")) }
        let files = root.appendingPathComponent("download/v\(number)"), archive = files.appendingPathComponent(UpdateFeed.archiveName(version))
        write(number, root.appendingPathComponent("latest"))
        try? FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        guard UpdateInstaller.run("/usr/bin/tar", ["-czf", archive.path, "-C", stage.path, Self.appName]) == 0, let data = try? Data(contentsOf: archive) else { return root }
        write("\(hash ?? UpdateInstaller.sha256(data))  \(archive.lastPathComponent)\n", files.appendingPathComponent(UpdateFeed.sumsName(version)))
        try? FileManager.default.removeItem(at: stage)
        return root
    }

    /// Waits for its input, as a runner waits for its agent.
    private func startStandIn(_ app: URL) -> Process? {
        let process = Process()
        process.executableURL = app.appendingPathComponent("Contents/MacOS/WatchTower")
        process.arguments = ["--guard", scratch.path]
        (process.standardInput, process.standardOutput) = (Pipe(), Pipe())
        return (try? process.run()) == nil ? nil : process
    }
}

/// Looks again and again whether a file is there, on a thread of its own.
private final class Watch: @unchecked Sendable {
    private let lock = NSLock()
    private let done = DispatchSemaphore(value: 0)
    private var isOver = false
    private var looks = 0, misses = 0

    init(_ path: String) {
        Thread.detachNewThread { [self] in
            while !lock.withLock({ isOver }) {
                let isThere = access(path, F_OK) == 0
                lock.withLock { looks += 1; misses += isThere ? 0 : 1 }
            }
            done.signal()
        }
    }

    func end() -> (looks: Int, misses: Int) {
        lock.withLock { isOver = true }
        done.wait()
        return (looks, misses)
    }
}
