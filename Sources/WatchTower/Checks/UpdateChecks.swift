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
        expect(ReleaseVersion("0.2") == nil && ReleaseVersion("dev") == nil && ReleaseVersion("0.-2.0") == nil && ReleaseVersion("v0.2.0") == ReleaseVersion("0.2.0"), "버전이 아닌 글은 읽지 않는다")
        func tag(_ page: String) -> String? { URL(string: page).flatMap(UpdateFeed.version(at:))?.description }
        expect(tag("https://github.com/o/r/releases/tag/v0.3.0") == "0.3.0", "최신 릴리스가 가리키는 주소에서 버전을 읽는다")
        expect(tag("https://github.com/o/r/releases") == nil && tag("https://github.com/o/r/releases/latest") == nil && tag("https://login.example/v0.3.0") == nil, "릴리스가 없거나 다른 곳으로 보내지면 버전으로 치지 않는다")
        let hash = String(repeating: "ab", count: 32)
        let sums = "\(String(repeating: "cd", count: 32))  a.dmg\n\(hash)  a.app.tar.gz\n"
        expect(UpdateFeed.hash(in: sums, for: "a.app.tar.gz") == hash && UpdateFeed.hash(in: sums, for: "b") == nil && UpdateFeed.hash(in: "abc  b", for: "b") == nil, "SHA256SUMS에서 그 파일의 줄만 읽는다")
        let builds: [([String: Any], String?)] = [
            (["CFBundleIdentifier": TowerInfo.releaseID, "AIBVersionLabel": "0.3.0"], "0.3.0"),
            (["CFBundleIdentifier": TowerInfo.releaseID + ".dev", "AIBVersionLabel": "dev", "CFBundleShortVersionString": "0.3.0"], nil), ([:], nil),
        ]
        expect(builds.allSatisfy { AppUpdater(info: $0.0).current?.description == $0.1 }, "개발판은 업데이트를 확인하지 않는다")
        expect(refuses(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/A/d/\(Self.appName)")) && refuses(URL(fileURLWithPath: "/System/Applications/Calculator.app")), "바꿀 수 없는 곳의 앱은 받기 전에 거절한다")
    }

    private func refuses(_ app: URL) -> Bool { (try? UpdateInstaller.checkWritable(app)) == nil }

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

        let same = self.updater("9.9.9", good, "same")
        await same.check(userInitiated: false)
        expect(same.state == .idle && same.notice == nil, "같은 버전은 제안하지 않는다", "\(same.state)")
        await same.check(userInitiated: true)
        expect(same.notice?.contains("최신 버전입니다") == true, "직접 확인하면 최신이라고 답한다", same.notice ?? "없음")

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
        expect(version(of: home.appendingPathComponent("previous/\(Self.appName)")) == "0.1.0" && !exists(home.appendingPathComponent("download")), "이전 앱 하나를 남기고 받은 파일은 지운다")
        expect(UpdateInstaller.run("/usr/bin/xattr", ["-p", "com.apple.quarantine", installed.path]) != 0, "새 앱에는 격리 속성이 없다")
        expect(running?.isRunning == true, "앱을 바꿔도 돌고 있던 실행기는 계속된다")
        running?.terminate()
        await cannotSwap()
        swaps()
    }

    /// In one step, and in two where the disk cannot; with nowhere to keep
    /// the old app the new one is still in place.
    private func swaps() {
        for (what, inOneStep) in [("한 번에", true), ("두 단계로", false)] {
            let root = folder("up/swap-\(inOneStep)"), target = root.appendingPathComponent("here/\(Self.appName)"), new = root.appendingPathComponent("new/\(Self.appName)")
            let backup = root.appendingPathComponent("previous/\(Self.appName)")
            for (app, text) in [(target, "old"), (new, "new"), (backup, "older")] { write(text, app.appendingPathComponent("v")) }
            let ok = (try? UpdateInstaller.swap(target, with: new, backup: backup, inOneStep: inOneStep)) != nil
            expect(ok && text(target.appendingPathComponent("v")) == "new" && text(backup.appendingPathComponent("v")) == "old", "\(what) 맞바꾸고 이전 것 하나만 남긴다", "\(ok) \(text(target.appendingPathComponent("v")) ?? "") \(text(backup.appendingPathComponent("v")) ?? "")")
            let gone = (try? UpdateInstaller.swap(target, with: new, backup: backup, inOneStep: inOneStep)) == nil
            expect(gone && text(target.appendingPathComponent("v")) == "new", "\(what): 새 앱을 놓지 못하면 있던 앱이 제자리에 있다", text(target.appendingPathComponent("v")) ?? "사라짐")
        }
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
    }

    // MARK: Stand-ins

    private func updater(_ version: String, _ releases: URL, _ home: String) -> AppUpdater {
        AppUpdater(info: ["CFBundleIdentifier": TowerInfo.releaseID, "AIBVersionLabel": version], source: .folder(releases),
                   home: scratch.appendingPathComponent("up/\(home)"))
    }

    private func version(of app: URL) -> String? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["AIBVersionLabel"] as? String }
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// A signed app around a copy of this very program.
    private func makeApp(at app: URL, id: String = TowerInfo.releaseID, version: String, system: String = "14.0", program: String? = nil) -> Bool {
        let contents = app.appendingPathComponent("Contents"), files = FileManager.default
        let info: [String: Any] = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "AIBVersionLabel": version, "CFBundleExecutable": "WatchTower",
                                   "CFBundlePackageType": "APPL", "CFBundleName": "standin", "LSMinimumSystemVersion": system]
        guard let program = program ?? Bundle.main.executablePath,
              (try? files.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)) != nil,
              (try? files.copyItem(atPath: program, toPath: contents.appendingPathComponent("MacOS/WatchTower").path)) != nil,
              (info as NSDictionary).write(to: contents.appendingPathComponent("Info.plist"), atomically: true) else { return false }
        return UpdateInstaller.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path]) == 0
    }

    /// `<name>/latest` names the version; `<name>/download/v…/` has its files.
    private func release(_ name: String, _ number: String, id: String = TowerInfo.releaseID, inside: String? = nil, hash: String? = nil,
                         system: String = "14.0", program: String? = nil, breaks: Bool = false) -> URL {
        let root = scratch.appendingPathComponent("up/releases-\(name)"), stage = root.appendingPathComponent("stage")
        guard let version = ReleaseVersion(number), makeApp(at: stage.appendingPathComponent(Self.appName), id: id, version: inside ?? number, system: system, program: program) else { return root }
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
