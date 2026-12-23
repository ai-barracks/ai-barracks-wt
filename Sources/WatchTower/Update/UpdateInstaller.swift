import CryptoKit
import Darwin
import Foundation

/// Puts a release in place of the installed app. Nothing changes until every
/// check has passed: the archive has the release's hash and holds one app,
/// which is this app in that version, signed, and runs on this Mac.
///
/// A runner that is at work was started from the old app and keeps running
/// after its file has moved. Its agent asks for `--guard` by the app's path,
/// so from then on the new app answers it, from the same place in the bundle.
enum UpdateInstaller {
    struct Plan: Sendable {
        let release: ReleaseInfo
        let source: ReleaseSource
        /// The installed app.
        let target: URL
        let bundleID: String
        /// `previous/` holds the app that was replaced.
        let home: URL

        var backup: URL { home.appendingPathComponent("previous", isDirectory: true).appendingPathComponent(target.lastPathComponent) }
    }

    /// Where a runner's agent looks for `--guard`: never to be moved.
    static let program = "Contents/MacOS/WatchTower"

    static func install(_ plan: Plan) async throws {
        try checkReplaceable(plan.target, home: plan.home)
        let archive: Data
        do { archive = try await plan.source.read(plan.release.archive) } catch { throw UpdateError.download(why(error)) }
        guard sha256(archive) == plan.release.hash else { throw UpdateError.hashMismatch }
        // On the disk of the installed app, or they could not change places.
        let work: URL
        do { work = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: plan.target, create: true) } catch { throw UpdateError.archive(why(error)) }
        defer { try? FileManager.default.removeItem(at: work) }
        let app = try unpack(archive, in: work)
        run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        try validate(app, bundleID: plan.bundleID, version: plan.release.version)
        try swap(plan.target, with: app, backup: plan.backup)
    }

    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// macOS runs a quarantined app from a read-only copy elsewhere, and a
    /// managed Mac may keep /Applications to its administrators. The app
    /// kept from last time, opened by hand, would make way for itself.
    static func checkReplaceable(_ target: URL, home: URL) throws {
        let folder = target.deletingLastPathComponent().path
        guard !realPath(target.path).hasPrefix(realPath(home.path) + "/") else { throw UpdateError.keptCopy }
        guard !target.path.contains("/AppTranslocation/"), settled({ access(folder, W_OK) }), settled({ access(target.path, W_OK) })
        else { throw UpdateError.notWritable(folder) }
    }

    private static func unpack(_ archive: Data, in work: URL) throws -> URL {
        let files = FileManager.default, folder = work.appendingPathComponent("unpacked", isDirectory: true), file = work.appendingPathComponent("release.tar.gz")
        do {
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try archive.write(to: file)
        } catch { throw UpdateError.archive(why(error)) }
        let status = run("/usr/bin/tar", ["-xzf", file.path, "-C", folder.path])
        let apps = ((try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "app" && !$0.lastPathComponent.hasPrefix("._") }
        guard status == 0, apps.count == 1 else { throw UpdateError.archive(status == 0 ? "앱 \(apps.count)개" : "tar \(status)") }
        return apps[0]
    }

    private static func validate(_ app: URL, bundleID: String, version: ReleaseVersion) throws {
        guard let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String else { throw UpdateError.wrongApp("정보 없음") }
        guard id == bundleID, info["CFBundleExecutable"] as? String == (program as NSString).lastPathComponent else { throw UpdateError.wrongApp(id) }
        // As it will see itself when it looks for the next one.
        guard AppUpdater.version(of: info) == version else { throw UpdateError.wrongApp("버전 \(info["AIBVersionLabel"] as? String ?? "없음")") }
        if let system = info["LSMinimumSystemVersion"] as? String, !runsHere(system) { throw UpdateError.needsSystem(system) }
        guard run("/usr/bin/codesign", ["--verify", "--strict", app.path]) == 0 else { throw UpdateError.damaged("서명이 맞지 않습니다") }
        // One question to it where running agents will ask (FolderGuard).
        guard run(app.appendingPathComponent(program).path, ["--guard", app.path]) == 0 else { throw UpdateError.damaged("프로그램이 이 맥에서 실행되지 않습니다") }
    }

    private static func runsHere(_ system: String) -> Bool {
        let parts = system.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2]))
    }

    /// Exchanged in one step, so there is an app in its place at every
    /// moment; exchanged back when the old one cannot be kept.
    static func swap(_ target: URL, with app: URL, backup: URL) throws {
        let files = FileManager.default
        do { try files.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true) } catch { throw UpdateError.swap(why(error)) }
        guard exchange(app, target) else { throw UpdateError.swap(String(cString: strerror(errno))) }
        // `app` is the old one now. It takes the place of the one kept before.
        if files.fileExists(atPath: backup.path) ? exchange(app, backup) : settled({ rename(app.path, backup.path) }) { return }
        do {
            // Kept on another disk.
            if files.fileExists(atPath: backup.path) { try files.removeItem(at: backup) }
            try files.moveItem(at: app, to: backup)
        } catch {
            // If even this is refused, the new app stays: it passed every check.
            guard exchange(app, target) else { return }
            throw UpdateError.swap(why(error))
        }
    }

    private static func exchange(_ a: URL, _ b: URL) -> Bool { settled { renamex_np(a.path, b.path, UInt32(RENAME_SWAP)) } }

    /// macOS says EPERM when asked whether an app may be written to while it
    /// looks at the app's first start (0.3 s measured, 2026-12-23; moving it
    /// was not refused then, but is tried again all the same). Any other
    /// refusal is final.
    private static func settled(_ call: () -> Int32) -> Bool {
        for _ in 0..<30 {
            if call() == 0 { return true }
            guard errno == EPERM else { return false }
            usleep(100_000)
        }
        return call() == 0
    }

    private static func why(_ error: Error) -> String {
        if case let .feed(why)? = error as? UpdateError { return why }
        return error.localizedDescription
    }

    @discardableResult
    static func run(_ tool: String, _ arguments: [String]) -> Int32 {
        let options = BoundedProcess.Options(timeout: 120, outputLimit: 64 * 1024, mergeStderr: true, tag: "update")
        let result = BoundedProcess.run(URL(fileURLWithPath: tool), arguments, cwd: FileManager.default.temporaryDirectory,
                                        environment: ["PATH": "/usr/bin:/bin", "COPYFILE_DISABLE": "1"], options: options)
        if case let .success(output) = result { return output.status }
        return -1
    }
}
