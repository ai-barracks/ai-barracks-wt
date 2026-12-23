import Darwin
import Foundation

/// Starts the runner as a process of its own session: quitting or updating
/// the app leaves it alone.
@MainActor
final class RunnerLauncher {
    private var last: [String: (at: Date, tries: Int)] = [:]
    private var exits: [pid_t: DispatchSourceProcess] = [:]

    /// Starts one for each folder that needs it and has none. A folder whose
    /// runner keeps ending without progress is tried less and less often.
    func start(for folders: Set<String>, now: Date = .now) {
        last = last.filter { folders.contains($0.key) }
        for folder in folders {
            let (at, tries) = last[folder] ?? (.distantPast, 0)
            guard now.timeIntervalSince(at) >= min(60, 2 * pow(2, Double(min(tries, 5)))), !FolderLock.isHeld(folder) else { continue }
            last[folder] = (now, tries + 1)
            launch(folder)
        }
    }

    /// Tried again and again, and nothing moved.
    func isStuck(_ folder: String) -> Bool { (last[realPath(folder)]?.tries ?? 0) >= 5 && !FolderLock.isHeld(folder) }

    /// The user just did something here: do not wait for the next try.
    func nudge(_ folder: String) { last[realPath(folder)] = nil }

    private func launch(_ folder: String) {
        guard let program = Bundle.main.executablePath else { return }
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer { posix_spawn_file_actions_destroy(&actions); posix_spawnattr_destroy(&attributes) }
        for descriptor: Int32 in 0...2 { posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", descriptor == 0 ? O_RDONLY : O_WRONLY, 0) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var environment = AgentProcess.environment()
        environment["AIBWT_PATH"] = UserShell.path
        let words: [String] = [program, "--runner", folder]
        let argv: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        let envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { argv.forEach { free($0) }; envp.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, program, &actions, &attributes, argv, envp) == 0 else { return }
        reap(pid)
    }

    private func reap(_ pid: pid_t) {
        let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        source.setEventHandler { [weak self] in
            var status: Int32 = 0
            waitpid(pid, &status, 0)
            MainActor.assumeIsolated { self?.exits.removeValue(forKey: pid)?.cancel() }
        }
        exits[pid] = source
        source.resume()
    }
}
