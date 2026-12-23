import Foundation

/// The app's names and limits, in one place.
enum TowerInfo {
    static let name = "AI Barracks WatchTower"
    static let releaseID = "com.aibarracks.aibwt"
    static let registry = "~/.aib/barracks.json"
    static let refresh: Duration = .seconds(1)
    static let rendererDirectory = "MarkdownRenderer"
    static let rendererTimeout: Duration = .seconds(3)
    static let maxTextBytes = 2 * 1024 * 1024
}
