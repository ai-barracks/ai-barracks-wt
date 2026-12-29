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
        let command = (check ?? "").replacingOccurrences(of: "\\ ", with: " ")
        return changes.filter { isNamed($0.path, in: command) || isTest($0.path) }
    }

    /// The path as a whole word, spaces and all. Not a shell: a path put
    /// together from variables is not found.
    private static func isNamed(_ path: String, in command: String) -> Bool {
        func isEdge(_ character: Character?) -> Bool { character.map { $0.isWhitespace || "\"'();&|<>=".contains($0) } ?? true }
        var rest = command[...]
        while !path.isEmpty, let found = rest.range(of: path) {
            var start = command[..<found.lowerBound]
            if start.hasSuffix("./") { start = start.dropLast(2) }
            if isEdge(start.last), isEdge(command[found.upperBound...].first) { return true }
            rest = command[command.index(after: found.lowerBound)...]
        }
        return false
    }

    static func isInstalled(_ path: String) -> Bool { path.split(separator: "/").contains { installed.contains(String($0)) } }

    private static func isTest(_ path: String) -> Bool {
        guard !isInstalled(path) else { return false }
        let parts = path.split(separator: "/").map(String.init)
        return parts.contains { folders.contains($0.lowercased()) } || parts.last?.range(of: names, options: .regularExpression) != nil
    }
}
