import Foundation

let arguments = CommandLine.arguments
func value(_ name: String) -> String? { arguments.firstIndex(of: name).flatMap { $0 + 1 < arguments.count ? arguments[$0 + 1] : nil } }

if arguments.contains("--selftest") { exit(await Checks.run()) }
// Claude's check before its file tools (ClientCommand): one JSON line in, one out.
if let folder = value("--guard") {
    print(FolderGuard.run(folder: folder, input: FileHandle.standardInput.readDataToEndOfFile()))
    exit(0)
}
// The work itself, in a process that outlives the app's window.
if let folder = value("--runner") { exit(await TaskRunner.main(folder: folder, program: Bundle.main.executablePath ?? arguments[0])) }
if arguments.contains("--usage") { exit(UsageCommand.run(arguments)) }
if arguments.contains("--snapshot") { exit(Snapshot.run(arguments)) }
TowerApp.main()
