import Foundation

/// The changed files a grader looks at first: a test that was made easier
/// passes like one that was made right. Known by name and place only.
enum TestFiles {
    private static let folders: Set<String> = ["test", "tests", "__tests__", "spec", "specs"]
    private static let names = #"^test_|_test\.|\.test\.|\.spec\.|Tests\."#
    /// Packages bring thousands of tests that are not this barrack's.
    private static let installed: Set<String> = ["node_modules", "site-packages", ".venv", "venv", "vendor", "Pods"]

    /// Tests, and the files the check names ("sh ./check.sh"), in the order given.
    static func among(_ changes: [FileChange], check: String?) -> [FileChange] {
        let quotes = CharacterSet(charactersIn: "\"'();&|")
        let named = Set((check ?? "").components(separatedBy: .whitespaces).map { word in
            let path = word.trimmingCharacters(in: quotes)
            return path.hasPrefix("./") ? String(path.dropFirst(2)) : path
        })
        return changes.filter { named.contains($0.path) || isTest($0.path) }
    }

    static func isInstalled(_ path: String) -> Bool { path.split(separator: "/").contains { installed.contains(String($0)) } }

    private static func isTest(_ path: String) -> Bool {
        guard !isInstalled(path) else { return false }
        let parts = path.split(separator: "/").map(String.init)
        return parts.contains { folders.contains($0.lowercased()) } || parts.last?.range(of: names, options: .regularExpression) != nil
    }
}
