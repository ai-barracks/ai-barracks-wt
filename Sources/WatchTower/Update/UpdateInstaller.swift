import CryptoKit
import Darwin
import Foundation

/// Puts a release in place of the installed app. Nothing changes until every
/// check has passed: the archive has the release's hash and holds one app,
/// which is this app in that version, signed, and runs on this Mac.
///
/// A runner that is at work was started from the old app and keeps running
/// after its file has moved. Its agent asks for `--guard` by the app's path,
/// so from then on the new app answers it; should it call in between, that
/// one edit is refused (ClientCommand).
enum UpdateInstaller {
    struct Plan: Sendable {
        let release: ReleaseInfo
        let source: ReleaseSource
        /// The installed app.
        let target: URL
        let bundleID: String
        /// `download/` while it works, `previous/` for the app it replaced.
        let home: URL

        var work: URL { home.appendingPathComponent("download", isDirectory: true) }
        var backup: URL { home.appendingPathComponent("previous", isDirectory: true).appendingPathComponent(target.lastPathComponent) }
    }

    static func install(_ plan: Plan) async throws {
        try checkWritable(plan.target)
        defer { try? FileManager.default.removeItem(at: plan.work) }
        let archive: Data
        do { archive = try await plan.source.read(plan.release.archive) } catch { throw UpdateError.download(why(error)) }
        guard sha256(archive) == plan.release.hash else { throw UpdateError.hashMismatch }
        let app = try unpack(archive, in: plan.work)
        run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", app.path])
        try validate(app, bundleID: plan.bundleID, version: plan.release.version)
        try swap(plan.target, with: app, backup: plan.backup)
    }

    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// macOS runs a quarantined app from a read-only copy elsewhere, and a
    /// managed Mac may keep /Applications to its administrators.
    static func checkWritable(_ target: URL) throws {
        let folder = target.deletingLastPathComponent().path
        guard !target.path.contains("/AppTranslocation/"), FileManager.default.isWritableFile(atPath: folder), FileManager.default.isWritableFile(atPath: target.path)
        else { throw UpdateError.notWritable(folder) }
    }

    private static func unpack(_ archive: Data, in work: URL) throws -> URL {
        let files = FileManager.default, folder = work.appendingPathComponent("unpacked", isDirectory: true), file = work.appendingPathComponent("release.tar.gz")
        do {
            if files.fileExists(atPath: work.path) { try files.removeItem(at: work) }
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
              let id = info["CFBundleIdentifier"] as? String, let program = info["CFBundleExecutable"] as? String else { throw UpdateError.wrongApp("정보 없음") }
        guard id == bundleID else { throw UpdateError.wrongApp(id) }
        let number = info["CFBundleShortVersionString"] as? String ?? ""
        guard ReleaseVersion(number) == version else { throw UpdateError.wrongApp("버전 \(number)") }
        if let system = info["LSMinimumSystemVersion"] as? String, !runsHere(system) { throw UpdateError.needsSystem(system) }
        guard run("/usr/bin/codesign", ["--verify", "--strict", app.path]) == 0 else { throw UpdateError.damaged("서명이 맞지 않습니다") }
        // One question to it, as its agents will ask (FolderGuard).
        guard run(app.appendingPathComponent("Contents/MacOS/\(program)").path, ["--guard", app.path]) == 0 else { throw UpdateError.damaged("프로그램이 이 맥에서 실행되지 않습니다") }
    }

    private static func runsHere(_ system: String) -> Bool {
        let parts = system.split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        return ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: parts[0], minorVersion: parts[1], patchVersion: parts[2]))
    }

    /// Exchanged in one step, so that quitting halfway leaves an app where
    /// it was. A disk that cannot, or a download on another one: moved aside,
    /// and moved back if the new app does not take its place.
    static func swap(_ target: URL, with app: URL, backup: URL, inOneStep: Bool = true) throws {
        let files = FileManager.default
        do {
            try files.createDirectory(at: backup.deletingLastPathComponent(), withIntermediateDirectories: true)
            if inOneStep, renamex_np(app.path, target.path, UInt32(RENAME_SWAP)) == 0 {
                // `app` is the old one now. It is a spare: not worth failing for.
                try? files.removeItem(at: backup)
                try? files.moveItem(at: app, to: backup)
                return
            }
            guard files.fileExists(atPath: app.path) else { throw CocoaError(.fileNoSuchFile) }
            if files.fileExists(atPath: backup.path) { try files.removeItem(at: backup) }
            try files.moveItem(at: target, to: backup)
        } catch { throw UpdateError.swap(why(error)) }
        do { try files.moveItem(at: app, to: target) } catch {
            try? files.moveItem(at: backup, to: target)
            throw UpdateError.swap(why(error))
        }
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
