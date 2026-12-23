import Foundation

/// What a turn of the working agent ends with: the same shape for Claude
/// (`--json-schema`) and Codex (`--output-schema`).
struct AgentReply: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case done, ask, blocked }

    struct Question: Codable, Equatable, Sendable {
        let question: String
        let why: String
        let options: [String]
        let recommend: String
    }

    struct Action: Codable, Equatable, Sendable {
        let title: String
        let command: String
        let why: String
    }

    let state: State
    let summary: String
    /// What the user reads when the result is text (research, a review).
    let report: String
    let done: [String]
    let decided: [String]
    let questions: [Question]
    let actions: [Action]
    let unverified: [String]

    static let schema = """
    {"type":"object","additionalProperties":false,"required":["state","summary","report","done","decided","questions","actions","unverified"],"properties":{\
    "state":{"type":"string","enum":["done","ask","blocked"]},"summary":{"type":"string"},"report":{"type":"string"},\
    "done":{"type":"array","items":{"type":"string"}},"decided":{"type":"array","items":{"type":"string"}},\
    "questions":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["question","why","options","recommend"],"properties":{\
    "question":{"type":"string"},"why":{"type":"string"},"options":{"type":"array","items":{"type":"string"}},"recommend":{"type":"string"}}}},\
    "actions":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["title","command","why"],"properties":{\
    "title":{"type":"string"},"command":{"type":"string"},"why":{"type":"string"}}}},\
    "unverified":{"type":"array","items":{"type":"string"}}}}
    """
}

enum Verdict: String, Codable, Sendable {
    case met, unmet
    case cannotVerify = "cannot_verify"

    var label: String {
        switch self {
        case .met: "충족"
        case .unmet: "미충족"
        case .cannotVerify: "확인 못 함"
        }
    }
}

struct Grade: Codable, Equatable, Sendable, Identifiable {
    let id: String
    let verdict: Verdict
    let evidence: String
}

struct GradeReply: Codable, Equatable, Sendable {
    let results: [Grade]

    static let schema = """
    {"type":"object","additionalProperties":false,"required":["results"],"properties":{"results":{"type":"array","items":{\
    "type":"object","additionalProperties":false,"required":["id","verdict","evidence"],"properties":{"id":{"type":"string"},\
    "verdict":{"type":"string","enum":["met","unmet","cannot_verify"]},"evidence":{"type":"string"}}}}}}
    """

    /// The grades in the criteria's order; nil when one is missing or given
    /// twice — a grading that skipped a criterion is not a grading.
    func covering(_ criteria: [Criterion]) -> [Grade]? {
        let byID = Dictionary(grouping: results, by: \.id)
        let grades = criteria.compactMap { byID[$0.id]?.count == 1 ? byID[$0.id]?.first : nil }
        return grades.count == criteria.count ? grades : nil
    }
}
