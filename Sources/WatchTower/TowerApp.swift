import AppKit
import SwiftUI

struct TowerApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel()

    var body: some Scene {
        Window(TowerInfo.name, id: "main") {
            MainView(model: model).frame(minWidth: 900, minHeight: 560).task { model.start() }
        }
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(after: .appInfo) { UpdateCommands(updater: model.updater) }
            CommandGroup(replacing: .newItem) {
                Button("New Task") { model.newTask = current }.keyboardShortcut("n").disabled(current == nil)
            }
            CommandGroup(after: .sidebar) {
                Button("내 결정") { model.go(to: .decisions) }.keyboardShortcut("0")
                ForEach(Array(model.barracks.prefix(9).enumerated()), id: \.element.id) { index, barrack in
                    Button(barrack.name) { model.go(to: .barrack(barrack.path)) }.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                }
            }
        }
    }

    /// The barrack on screen, else the first.
    private var current: Barrack? {
        if case let .barrack(path) = model.place { return model.barracks.first { $0.path == path } }
        return model.barracks.first
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Tasks go on without a window, and the Dock keeps the count.
    func applicationShouldTerminateAfterLastWindowClosed(_: NSApplication) -> Bool { false }
    func applicationWillTerminate(_: Notification) { BoundedProcess.shutdown() }
}
