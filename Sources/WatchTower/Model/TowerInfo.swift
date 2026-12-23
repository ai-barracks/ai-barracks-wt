import Foundation

/// The app's names and limits, in one place.
enum TowerInfo {
    static let name = "AI Barracks WatchTower"
    static let releaseID = "com.aibarracks.aibwt"
    static var registry: String { development("AIBWT_REGISTRY") ?? "~/.aib/barracks.json" }
    /// Another list of barracks or a first tab, for looking at a development
    /// build; the released app does not listen.
    static func development(_ name: String) -> String? { Bundle.main.bundleIdentifier == releaseID ? nil : ProcessInfo.processInfo.environment[name] }
    static let refresh: Duration = .seconds(1)
    static let releases = URL(string: "https://github.com/ai-barracks/ai-barracks-wt/releases")!
    /// Not in the way of the start; then daily while the app stays open.
    static let firstUpdateCheck: Duration = .seconds(10)
    static let updateChecks: Duration = .seconds(24 * 3600)
    static let rendererDirectory = "MarkdownRenderer"
    static let rendererTimeout: Duration = .seconds(3)
    static let maxTextBytes = 2 * 1024 * 1024
}
