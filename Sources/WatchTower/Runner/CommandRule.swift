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

    /// Flags that only change how a package is written down. Any other flag
    /// ("-g", "--prefix", "-gf") may put it somewhere else.
    private static let plainFlags: Set<String> = ["-D", "-S", "-E", "-r", "-U", "--save", "--save-dev", "--save-exact", "--dev", "--frozen-lockfile", "--upgrade"]

    /// The kind to remember ("npm install"), or nil when it may only be allowed once.
    static func kind(_ command: String) -> String? {
        let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_.@/=+:,"))
        guard command.unicodeScalars.allSatisfy(plain.contains) else { return nil }
        let words = command.split(separator: " ").map(String.init)
        guard words.count >= 2, installers[words[0]]?.contains(words[1]) == true else { return nil }
        if words[0] == "swift", words.dropFirst(2) != ["resolve"] { return nil }
        let isPlain = words.dropFirst(2).allSatisfy { word in
            word.hasPrefix("-") ? plainFlags.contains(word) : !word.hasPrefix("/") && !word.contains("..") && !word.contains(":")
        }
        return isPlain ? words[0] + " " + words[1] : nil
    }

    static func isAllowed(_ command: String, by allowed: [String]) -> Bool { kind(command).map(allowed.contains) ?? false }
}
