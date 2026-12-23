// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "aibwt",
    platforms: [.macOS(.v14)],
    targets: [
        // The window, and with `--runner` the process that carries out tasks.
        .executableTarget(name: "WatchTower", path: "Sources/WatchTower"),
    ]
    // swift-tools-version 6.x defaults every target to the Swift 6 language mode.
)
