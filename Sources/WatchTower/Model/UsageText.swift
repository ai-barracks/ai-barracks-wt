import Foundation

/// Usage in words: facts only, no advice and no money.
extension TaskUsage {
    /// Under the question that comes when the round limit was reached.
    func limitLine(rounds: Int) -> String {
        let read = tokens().cacheRead
        guard hasNumbers else { return "지금까지 \(rounds)번 채점했습니다. 토큰 사용량은 기록되지 않았습니다." }
        return "지금까지 \(rounds)번 채점했고 토큰 \(Self.number(tokens().total))개를 썼습니다(일 \(Self.number(tokens(.work).total)) · 채점 \(Self.number(tokens(.grading).total)))."
            + (read > 0 ? " 그중 \(Self.number(read))개는 캐시에서 읽은 것입니다." : "") + (gaps.map { " " + $0 } ?? "")
    }

    /// Among the facts of a task. nil: nothing to say yet.
    var fact: String? {
        guard !calls.isEmpty else { return nil }
        return hasNumbers ? "토큰 \(Self.number(tokens().total))" + (gaps == nil ? "" : " (일부 빠짐)") : "토큰 기록 없음"
    }

    /// The same, in full.
    var breakdown: String {
        (UsagePhase.allCases.filter { !models($0).isEmpty }.map { "\($0.label) \(Self.parts(tokens($0)))" } + [gaps].compactMap { $0 }).joined(separator: "\n")
    }

    private var hasNumbers: Bool { calls.contains { $0.models != nil } }

    /// What the numbers leave out.
    private var gaps: String? {
        let words = (missing() > 0 ? ["사용량이 기록되지 않은 호출 \(missing())번은 빠져 있습니다."] : [])
            + (hidesHelpers ? ["Codex가 나눠 맡긴 쪽의 사용량은 빠져 있습니다."] : [])
        return words.isEmpty ? nil : words.joined(separator: " ")
    }

    /// "1,137 (입력 100 · 캐시 쓰기 30(5분 10, 1시간 20) · 캐시 읽기 1,000 · 출력 7)"
    static func parts(_ tokens: TokenCount) -> String {
        let kinds = [("5분", tokens.cacheWrite5m), ("1시간", tokens.cacheWrite1h), ("시간 모름", tokens.cacheWriteUnknown)].filter { $0.1 > 0 }
        let written = kinds.isEmpty ? "" : "(" + kinds.map { "\($0.0) \(number($0.1))" }.joined(separator: ", ") + ")"
        return "\(number(tokens.total)) (입력 \(number(tokens.input)) · 캐시 쓰기 \(number(tokens.cacheWrite))\(written) · 캐시 읽기 \(number(tokens.cacheRead)) · 출력 \(number(tokens.output)))"
    }

    static func number(_ value: Int) -> String { value.formatted(.number.locale(Locale(identifier: "en_US"))) }
}
