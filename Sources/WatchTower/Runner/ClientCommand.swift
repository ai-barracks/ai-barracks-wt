import Foundation

/// The command line for each client and permission. "맡기기" leaves the
/// network, everything outside the folder and git's own data to the OS
/// sandbox of the client; connectors (MCP, apps) are off, because they send
/// without a shell command the user could see.
struct ClientCommand: Equatable, Sendable {
    let arguments: [String]
    let input: String

    struct Setup: Sendable {
        /// Files the clients need by path.
        let schema: URL
        let reply: URL
        /// This app, for `--guard`.
        let program: String
        /// The user's Codex MCP servers, each turned off by name.
        var codexServers: [String] = []
    }

    static func work(_ spec: TaskSpec, session: String?, prompt: String, hasSnapshot: Bool, setup: Setup) -> ClientCommand {
        let rules = Prompts.rules(spec, hasSnapshot: hasSnapshot)
        switch spec.client {
        case .claude:
            return ClientCommand(arguments: claudeWork(spec, session: session, rules: rules, setup: setup), input: prompt)
        case .codex:
            // Codex has no per-run system prompt: the rules lead every turn.
            return ClientCommand(arguments: codexWork(spec, session: session, setup: setup), input: rules + "\n\n" + prompt)
        }
    }

    static func grade(by client: Client, prompt: String, setup: Setup) -> ClientCommand {
        ClientCommand(arguments: client == .claude ? claudeGrade() : codexGrade(setup), input: prompt)
    }

    // MARK: Claude

    private static func claudeWork(_ spec: TaskSpec, session: String?, rules: String, setup: Setup) -> [String] {
        var arguments = ["claude", "-p", "--output-format", "stream-json", "--verbose",
                         "--json-schema", AgentReply.schema, "--append-system-prompt", rules]
        if let session { arguments += ["--resume", session] }
        let helpers = spec.parallel ? ["Agent"] : []
        switch spec.permission {
        case .entrust:
            let free = ["Bash", "Read", "Glob", "Grep", "WebFetch", "WebSearch", "Skill"] + helpers
            arguments += ["--permission-mode", "acceptEdits", "--strict-mcp-config",
                          "--tools", (free + ["Edit", "Write", "NotebookEdit"]).joined(separator: ","),
                          "--allowedTools", free.joined(separator: ","),
                          "--disallowedTools", "Bash(git push:*),Bash(git commit:*)",
                          "--settings", claudeSettings(guarding: spec.folder, program: setup.program)]
        case .readOnly:
            let free = (["Read", "Glob", "Grep", "WebFetch", "WebSearch"] + helpers).joined(separator: ",")
            arguments += ["--permission-mode", "dontAsk", "--strict-mcp-config", "--tools", free, "--allowedTools", free]
        case .full:
            arguments += ["--dangerously-skip-permissions"]
        }
        return arguments
    }

    private static func claudeGrade() -> [String] {
        ["claude", "-p", "--safe-mode", "--no-session-persistence", "--output-format", "stream-json", "--verbose",
         "--json-schema", GradeReply.schema, "--permission-mode", "acceptEdits", "--strict-mcp-config",
         "--tools", "Bash,Read,Glob,Grep", "--allowedTools", "Bash,Read,Glob,Grep", "--settings", claudeSettings(guarding: nil, program: "")]
    }

    /// Strict sandbox: no fallback to an unsandboxed shell, no host allowed.
    private static func claudeSettings(guarding folder: String?, program: String) -> String {
        var settings: [String: Any] = ["sandbox": ["enabled": true, "failIfUnavailable": true, "allowUnsandboxedCommands": false,
                                                   "network": ["allowedDomains": [String]()]] as [String: Any]]
        if let folder {
            // Only exit 2 blocks: a guard that cannot run (the app was moved) must not let the edit through.
            let command = [program, "--guard", folder].map(ShellQuote.quote).joined(separator: " ") + " || exit 2"
            settings["hooks"] = ["PreToolUse": [["matcher": "Edit|Write|NotebookEdit",
                                                 "hooks": [["type": "command", "command": command]]] as [String: Any]]]
        }
        let data = (try? JSONSerialization.data(withJSONObject: settings, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    // MARK: Codex

    private static func codexWork(_ spec: TaskSpec, session: String?, setup: Setup) -> [String] {
        var arguments = ["codex", "exec"] + (session == nil ? [] : ["resume"])
        arguments += ["--json", "--skip-git-repo-check", "--output-schema", setup.schema.path, "-o", setup.reply.path]
        // `resume` keeps the thread's own choice and has no flag for it.
        if session == nil { arguments.append(spec.parallel ? "--subagents" : "--no-subagents") }
        switch spec.permission {
        case .entrust: arguments += codexSandbox("workspace-write") + codexConnectorsOff(setup.codexServers)
        case .readOnly: arguments += codexSandbox("read-only") + codexConnectorsOff(setup.codexServers)
        case .full: arguments.append("--dangerously-bypass-approvals-and-sandbox")
        }
        if let session { arguments.append(session) }
        return arguments + ["-"]
    }

    private static func codexGrade(_ setup: Setup) -> [String] {
        let off = ["hooks", "plugins", "apps", "browser_use", "computer_use", "image_generation", "memories", "multi_agent"]
        return ["codex", "exec", "--json", "--ephemeral", "--skip-git-repo-check", "--ignore-user-config", "--ignore-rules"]
            + off.flatMap { ["--disable", $0] } + codexSandbox("workspace-write")
            + ["--output-schema", setup.schema.path, "-o", setup.reply.path, "-"]
    }

    /// Said again on every resume: a thread does not keep its sandbox.
    private static func codexSandbox(_ mode: String) -> [String] {
        ["-c", "sandbox_mode=\"\(mode)\"", "-c", "approval_policy=\"never\"",
         "-c", "sandbox_workspace_write.network_access=false", "-c", "sandbox_workspace_write.writable_roots=[]"]
    }

    private static func codexConnectorsOff(_ servers: [String]) -> [String] {
        ["plugins", "apps", "browser_use", "computer_use"].flatMap { ["--disable", $0] }
            // `-c` cannot name a server with a dot: then the whole config is left out.
            + (servers.contains { $0.contains(".") } ? ["--ignore-user-config"] : servers.flatMap { ["-c", "mcp_servers.\($0).enabled=false"] })
    }
}
