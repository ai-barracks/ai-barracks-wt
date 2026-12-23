// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "aibwt",
    platforms: [.macOS(.v14)],
    targets: [
        // Decisions, results and state of every barrack. Reads `aib items`.
        .executableTarget(name: "WatchTower", path: "Sources/WatchTower"),
    ]
    // swift-tools-version 6.x defaults every target to the Swift 6 language mode.
)
