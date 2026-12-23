import Foundation

/// "이 일감 동안 허용": only for installing packages, only a single plain
/// command, and only the same kind again. Uploading and sending are asked
/// every time.
enum CommandRule {
    private static let installers: [String: Set<String>] = [
        "npm": ["install", "i", "ci", "add"], "pnpm": ["install", "i", "add"], "yarn": ["install", "add"], "bun": ["install", "add"],
        "pip": ["install"], "pip3": ["install"], "uv": ["sync", "add"], "poetry": ["install", "add"], "bundle": ["install"],
        "cargo": ["fetch", "add"], "go": ["get"], "swift": ["package"], "composer": ["install", "require"],
    ]

    /// The kind to remember ("npm install"), or nil when it may only be allowed once.
    static func kind(_ command: String) -> String? {
        guard command.rangeOfCharacter(from: CharacterSet(charactersIn: ";|&<>$`()\n\r\\\"'{}*?#~")) == nil else { return nil }
        let words = command.split(separator: " ").map(String.init)
        guard words.count >= 2, installers[words[0]]?.contains(words[1]) == true else { return nil }
        // Another place than this folder is not the same kind.
        let elsewhere: Set = ["-g", "--global", "--location", "--prefix", "--target", "-t", "--root", "--user", "--cwd", "-C", "--dir"]
        guard !words.dropFirst(2).contains(where: { word in elsewhere.contains { word == $0 || word.hasPrefix($0 + "=") } }) else { return nil }
        if words[0] == "swift", words.count < 3 || words[2] != "resolve" { return nil }
        return words[0] + " " + words[1]
    }

    static func isAllowed(_ command: String, by allowed: [String]) -> Bool { kind(command).map(allowed.contains) ?? false }
}
