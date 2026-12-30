import Foundation

/// What one line of a client's event stream means to the runner.
struct ClientEvent: Equatable, Sendable {
    var session: String?
    /// One line for the screen: what the agent is doing.
    var activity: String?
    /// Claude's final reply, as JSON.
    var reply: Data?
    var error: String?
    var limitResetsAt: Date?
    var isLimit = false
    /// A call begins with this one.
    var isStart = false
    var usage: UsageEvent?
}

enum ClientEvents {
    static func parse(_ line: String, from client: Client) -> ClientEvent? {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any], let type = object["type"] as? String else { return nil }
        return client == .claude ? claude(type, object) : codex(type, object)
    }

    private static func claude(_ type: String, _ object: [String: Any]) -> ClientEvent? {
        switch type {
        case "system": return object["subtype"] as? String == "init" ? ClientEvent(session: object["session_id"] as? String, isStart: true) : nil
        case "assistant":
            let content = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            // A subagent's steps are not the task's own line.
            guard object["parent_tool_use_id"] as? String == nil else { return nil }
            return content.last { $0["type"] as? String == "tool_use" }.flatMap(claudeTool).map { ClientEvent(activity: $0) }
        case "rate_limit_event":
            let info = object["rate_limit_info"] as? [String: Any] ?? [:]
            guard info["status"] as? String == "rejected" else { return nil }
            return ClientEvent(limitResetsAt: (info["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) }, isLimit: true)
        case "result":
            var event = ClientEvent(session: object["session_id"] as? String, usage: UsageEvents.claude(object))
            if let structured = object["structured_output"], JSONSerialization.isValidJSONObject(structured) { event.reply = try? JSONSerialization.data(withJSONObject: structured) }
            if object["is_error"] as? Bool == true {
                let text = object["result"] as? String ?? (object["errors"] as? [String])?.joined(separator: " ") ?? object["subtype"] as? String ?? "오류"
                event.error = text
                event.isLimit = isLimit(text)
            }
            return event
        default: return nil
        }
    }

    private static func claudeTool(_ block: [String: Any]) -> String? {
        let input = block["input"] as? [String: Any] ?? [:]
        let file = (input["file_path"] as? String).map { ($0 as NSString).lastPathComponent }
        switch block["name"] as? String {
        case "Bash": return short(input["description"] as? String ?? input["command"] as? String ?? "명령 실행")
        case "Read": return "읽는 중: \(file ?? "파일")"
        case "Edit", "Write", "NotebookEdit": return "고치는 중: \(file ?? "파일")"
        case "Glob", "Grep": return "파일을 찾는 중"
        case "WebSearch": return short("검색: \(input["query"] as? String ?? "")")
        case "WebFetch": return short("웹 문서 읽는 중: \(input["url"] as? String ?? "")")
        case "Agent": return short("나눠 맡김: \(input["description"] as? String ?? "")")
        case "StructuredOutput": return "결과를 정리하는 중"
        default: return nil
        }
    }

    private static func codex(_ type: String, _ object: [String: Any]) -> ClientEvent? {
        switch type {
        case "thread.started": return ClientEvent(session: object["thread_id"] as? String, isStart: true)
        case "turn.completed": return UsageEvents.codex(object).map { ClientEvent(usage: $0) }
        case "item.started":
            let item = object["item"] as? [String: Any] ?? [:]
            switch item["type"] as? String {
            case "command_execution": return ClientEvent(activity: short("명령 실행: \(plain(item["command"] as? String ?? ""))"))
            case "file_change": return ClientEvent(activity: "파일을 고치는 중")
            case "web_search": return ClientEvent(activity: short("검색: \(item["query"] as? String ?? "")"))
            default: return nil
            }
        case "turn.failed", "error":
            let text = (object["error"] as? [String: Any])?["message"] as? String ?? object["message"] as? String ?? "오류"
            return ClientEvent(error: text, isLimit: isLimit(text))
        default: return nil
        }
    }

    static func isLimit(_ text: String) -> Bool {
        text.range(of: #"usage limit|rate limit|limit reached|hit your .*limit|out of (extra )?(usage|credits)|too many requests"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// `/bin/zsh -lc 'npm test'` → `npm test`.
    private static func plain(_ command: String) -> String {
        guard let range = command.range(of: #"^\S*sh -l?c "#, options: .regularExpression) else { return command }
        return command[range.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: "'\""))
    }

    private static func short(_ text: String) -> String {
        let line = text.components(separatedBy: .newlines).first ?? ""
        return line.count > 120 ? line.prefix(119) + "…" : line
    }
}
