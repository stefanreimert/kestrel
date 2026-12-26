import Foundation

/// A `can_use_tool` request from the CLI (`--permission-prompt-tool stdio`, NOTES "Alternatief: approvals via
/// stdin/stdout"), or the question of an MCP server (`ServerQuestion`). Claude waits until Kestrel answers it with a
/// `control_response`.
public struct PermissionRequest: Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// A tool call that needs permission (Bash, Write, …).
        case tool
        /// `AskUserQuestion`: Claude asks the user something. Or an MCP server does (`serverQuestion`).
        case question
        /// `ExitPlanMode`: a plan waiting for approval.
        case plan
    }

    public var requestId: String
    public var toolName: String
    public var displayName: String?
    public var input: JSONValue
    /// Short description from the CLI, e.g. what a Bash command does.
    public var description: String?
    /// `id` of the `tool_use` block this request belongs to.
    public var toolUseId: String?
    public var blockedPath: String?
    /// `permission_suggestions` as the CLI sent them.
    public var suggestions: [JSONValue]
    /// The subagent that asks (`agent_id`, its `task_id`); nil = the main agent (NOTES, "Agentboom op 2.1.311").
    public var agentId: String?
    /// `decision_reason_type`: `classifier` when auto mode asks after blocking it 3 times in a row.
    public var decisionReasonType: String?
    /// `decision_reason`: why auto mode asks.
    public var decisionReason: String?
    /// The connection a tool belongs to (`mcp_server.name`), e.g. `claude.ai Gmail`; nil for a built-in tool.
    public var server: String?
    /// `decision_reason_rule_source`: whose rule made the CLI ask, e.g. `userSettings` or `kestrelsRule`.
    public var ruleSource: String?
    /// The `ruleSource` of a rule that Kestrel gave the CLI at its start.
    static let kestrelsRule = "flagSettings"

    public init(requestId: String, toolName: String, displayName: String? = nil, input: JSONValue,
                description: String? = nil, toolUseId: String? = nil, blockedPath: String? = nil,
                suggestions: [JSONValue] = [], agentId: String? = nil, decisionReasonType: String? = nil,
                decisionReason: String? = nil, server: String? = nil, ruleSource: String? = nil) {
        self.requestId = requestId
        self.toolName = toolName
        self.displayName = displayName
        self.input = input
        self.description = description
        self.toolUseId = toolUseId
        self.blockedPath = blockedPath
        self.suggestions = suggestions
        self.agentId = agentId
        self.decisionReasonType = decisionReasonType
        self.decisionReason = decisionReason
        self.server = server
        self.ruleSource = ruleSource
    }

    /// Reads the `request` object of a `can_use_tool` control request; nil for other subtypes.
    public init?(requestId: String, request: JSONValue) {
        guard request["subtype"]?.string == "can_use_tool", let tool = request["tool_name"]?.string else { return nil }
        self.init(requestId: requestId, toolName: tool, displayName: request["display_name"]?.string,
                  input: request["input"] ?? .object([:]), description: request["description"]?.string,
                  toolUseId: request["tool_use_id"]?.string, blockedPath: request["blocked_path"]?.string,
                  suggestions: request["permission_suggestions"]?.array ?? [], agentId: request["agent_id"]?.string,
                  decisionReasonType: request["decision_reason_type"]?.string,
                  decisionReason: request["decision_reason"]?.string, server: request["mcp_server"]?["name"]?.string,
                  ruleSource: request["decision_reason_rule_source"]?.string)
    }

    /// Reads the `request` object of an `elicitation` control request; nil for other subtypes.
    init?(requestId: String, elicitation request: JSONValue) {
        guard ServerQuestion(request) != nil else { return nil }
        self.init(requestId: requestId, toolName: ServerQuestion.tool, input: request, agentId: request["agent_id"]?.string,
                  server: request["mcp_server_name"]?.string)
    }

    /// The question of an MCP server; nil for a request of Claude.
    public var serverQuestion: ServerQuestion? {
        toolName == ServerQuestion.tool ? ServerQuestion(input) : nil
    }

    /// Auto mode blocked this call 3 times in a row and now asks the user (spec, *Blokkades van de classifier*).
    public var isClassifierBlock: Bool {
        decisionReasonType == "classifier"
    }

    public var kind: Kind {
        switch toolName {
        case "AskUserQuestion", ServerQuestion.tool: .question
        case "ExitPlanMode": .plan
        default: .tool
        }
    }

    /// The Bash command, if this is one.
    public var command: String? {
        toolName == "Bash" ? input["command"]?.string : nil
    }

    /// What it changes on GitHub, if it is a `gh` command that Kestrel knows as such.
    public var gitHubWriting: GitHubWriting? { command.flatMap { GitHubWriting($0) } }

    /// File a file tool wants to change.
    public var filePath: String? {
        input["file_path"]?.string ?? input["notebook_path"]?.string
    }

    /// One line for cards, notifications and logs: the command, the file or the description.
    public var summary: String {
        if let command { return command }
        if let serverQuestion { return serverQuestion.message }
        if let tool = connectionTool { return connectionName.map { "\(Connection.displayName($0)) · \(tool)" } ?? tool }
        if let filePath { return filePath }
        if let url = input["url"]?.string { return url }
        if let pattern = input["pattern"]?.string { return pattern }
        return description ?? displayName ?? toolName
    }

    /// What Claude wants, after the session title: "wil een commando uitvoeren".
    public var wantsTo: String {
        switch toolName {
        case "Bash": return gitHubWriting?.action.wantsTo ?? localized("wil een commando uitvoeren")
        case "Write": return localized("wil een bestand schrijven")
        case "Edit", "MultiEdit", "NotebookEdit": return localized("wil een bestand bewerken")
        case "WebFetch": return localized("wil een webpagina ophalen")
        case "WebSearch": return localized("wil op het web zoeken")
        case "AskUserQuestion": return localized("heeft een vraag")
        case "ExitPlanMode": return localized("heeft een plan klaar")
        case ServerQuestion.tool: return localized("heeft een vraag van \(place)")
        case let tool where Self.resourceTools.contains(tool):
            return connectionName.map { localized("wil iets lezen uit \(Connection.displayName($0))") }
                ?? localized("wil \(displayName ?? toolName) gebruiken")
        default:
            if let tool = connectionTool, let name = connectionName {
                return localized("wil \(tool) van \(Connection.displayName(name)) gebruiken")
            }
            return localized("wil \(displayName ?? toolName) gebruiken")
        }
    }

    // MARK: Connections

    /// The built-in tools that read what a connection offers besides its tools. They name it in their input.
    static let resourceTools: Set<String> = ["ListMcpResourcesTool", "ReadMcpResourceTool", "ReadMcpResourceDirTool"]

    /// Goes to a connection of the user: a tool of it, or something it offers to read.
    public var isConnectionCall: Bool {
        toolName.hasPrefix("mcp__") || Self.resourceTools.contains(toolName)
    }

    /// The connection it goes to, by its name in the CLI, or as the call has it when the CLI did not name it.
    public var connectionName: String? {
        if let server { return server }
        if Self.resourceTools.contains(toolName) { return input["server"]?.string }
        guard toolName.hasPrefix("mcp__"), let end = toolName.dropFirst(5).range(of: "__") else { return nil }
        return String(toolName.dropFirst(5)[..<end.lowerBound])
    }

    /// The tool as its connection calls it: `create_issue` for `mcp__jira__create_issue`.
    public var connectionTool: String? {
        guard toolName.hasPrefix("mcp__") else { return nil }
        return connectionCall.map { String($0.tool.drop { $0 == "_" }) } ?? String(toolName.dropFirst(5))
    }

    /// The call split after its connection, as the CLI spells both: `mcp__jira` and `create_issue`.
    var connectionCall: (connection: String, tool: String)? {
        guard toolName.hasPrefix("mcp__"), let name = connectionName.map(Connection.callName) else { return nil }
        let call = toolName.dropFirst(5)
        // The name of a connection can hold `__` itself.
        let end = call.ranges(of: "__").first { Connection.callName(String(call[..<$0.lowerBound])) == name }
        return end.map { (String(toolName[..<$0.lowerBound]), String(call[$0.upperBound...])) }
    }

    /// The file on this Mac that a call of a connection names to save to, over what is in it; nil when it names none.
    public var savedFile: String? { connectionTool == nil ? nil : SavedFile.name(in: input) }

    /// Where it goes, in a word or two: the connection ("Jira"), the site, or what it wants to use.
    public var place: String {
        if let connectionName { return Connection.displayName(connectionName) }
        if let gitHubWriting { return gitHubWriting.repo ?? "GitHub" }
        let sites = suggestedRules.compactMap(ProjectRule.site)
        return sites.first ?? input["url"]?.string.flatMap { URLComponents(string: $0)?.host } ?? displayName ?? toolName
    }

    /// A rule of the user, or of a repo, says to ask about this every time: then no earlier answer counts.
    public var isAlwaysAsked: Bool { ruleSource != nil && ruleSource != Self.kestrelsRule }

    /// The request with the rule for *Altijd toestaan* that the CLI left out: it gives none for what an ask rule made it
    /// ask (NOTES, *MCP-servers zoals in de terminal*). When that rule is the user's own there is nothing to add: always
    /// asking is what it says.
    func withRuleForAlways() -> PermissionRequest {
        guard isConnectionCall, suggestedRules.isEmpty, !isClassifierBlock, !isAlwaysAsked,
              let rule = toolName.hasPrefix("mcp__") ? toolName : connectionName.map({ "\(toolName)(server:\($0))" }) else { return self }
        var copy = self
        copy.suggestions.append(PermissionUpdate.addRules([rule]).json)
        return copy
    }

    /// As the project chat asks for a command: *Altijd toestaan* keeps the rule Kestrel has for it, not what the CLI
    /// suggests, and there is none when the user's own rule is to always ask.
    func withGitHubRule() -> PermissionRequest {
        guard toolName == "Bash" else { return self }
        var copy = self
        let rule = isAlwaysAsked ? nil : gitHubWriting?.rule
        copy.suggestions = rule.map { [PermissionUpdate.addRules([$0]).json] } ?? []
        return copy
    }

    /// Rules the CLI suggests for "always allow", as `--allowedTools` strings such as `Bash(echo hallo *)`.
    public var suggestedRules: [String] {
        suggestions.flatMap { suggestion -> [String] in
            guard suggestion["type"]?.string == "addRules", (suggestion["behavior"]?.string ?? "allow") == "allow" else {
                return []
            }
            return (suggestion["rules"]?.array ?? []).compactMap(PermissionRule.string(from:))
        }
    }

    // MARK: Questions and plans

    public var questions: [Question] {
        (input["questions"]?.array ?? []).compactMap(Question.init)
    }

    /// What it asks, for one line: Claude's first question, or that of a server.
    public var question: String? {
        serverQuestion?.message ?? questions.first?.question
    }

    /// The plan text of an `ExitPlanMode` request (markdown).
    public var plan: String? {
        input["plan"]?.string
    }

    // MARK: Answers

    /// Answers an `AskUserQuestion`: `answers` maps each question text to the chosen label(s) or free text.
    public func answering(_ answers: [String: String]) -> Decision {
        var updated = input.object ?? [:]
        updated["answers"] = .object(answers.mapValues { .string($0) })
        return .allow(updatedInput: .object(updated))
    }

    /// Approves a plan. The CLI goes back to auto mode by itself; Kestrel sends no mode along (spec, *Plan-akkoord in
    /// auto mode*).
    public func approvingPlan() -> Decision {
        .allow(updatedInput: input)
    }
}

/// One question of an `AskUserQuestion` call.
public struct Question: Sendable, Equatable, Identifiable {
    public struct Option: Sendable, Equatable, Identifiable {
        public var label: String
        public var description: String?
        public var id: String { label }
    }

    public var question: String
    public var header: String?
    public var options: [Option]
    public var multiSelect: Bool
    public var id: String { question }

    init?(_ json: JSONValue) {
        guard let question = json["question"]?.string else { return nil }
        self.question = question
        header = json["header"]?.string
        options = (json["options"]?.array ?? []).compactMap { option in
            option["label"]?.string.map { Option(label: $0, description: option["description"]?.string) }
        }
        multiSelect = json["multiSelect"]?.bool ?? false
    }

    public init(question: String, header: String? = nil, options: [Option], multiSelect: Bool = false) {
        self.question = question
        self.header = header
        self.options = options
        self.multiSelect = multiSelect
    }

    /// Several choices go to Claude as one string, joined with ", " (NOTES, "Vragen").
    public static func join(_ choices: [String]) -> String {
        choices.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

/// What Kestrel answers to a `can_use_tool` request.
public enum Decision: Sendable, Equatable {
    /// Run the tool, optionally with changed input and permission updates for the rest of the session.
    case allow(updatedInput: JSONValue? = nil, updates: [PermissionUpdate] = [])
    /// Do not run it; Claude gets `message` as the tool result.
    case deny(message: String)

    public var isAllow: Bool {
        if case .allow = self { return true }
        return false
    }

    /// The `response` object of the `control_response`.
    public var json: JSONValue {
        switch self {
        case .allow(let updatedInput, let updates):
            var object: [String: JSONValue] = ["behavior": "allow"]
            if let updatedInput { object["updatedInput"] = updatedInput }
            if !updates.isEmpty { object["updatedPermissions"] = .array(updates.map(\.json)) }
            return .object(object)
        case .deny(let message):
            return ["behavior": "deny", "message": .string(message)]
        }
    }
}

/// A change to the session's permissions, sent along with an allow (`updatedPermissions`).
public enum PermissionUpdate: Sendable, Equatable {
    /// Allow these rules for the rest of this process (`destination: session`).
    case addRules([String])

    public var json: JSONValue {
        switch self {
        case .addRules(let rules):
            return ["type": "addRules", "rules": .array(rules.map(PermissionRule.json(from:))),
                    "behavior": "allow", "destination": "session"]
        }
    }
}

/// Converts between `--allowedTools` strings (`Bash(npm test *)`, `Write`) and the CLI's rule objects
/// (`{"toolName":"Bash","ruleContent":"npm test *"}`).
public enum PermissionRule {
    public static func string(from json: JSONValue) -> String? {
        guard let tool = json["toolName"]?.string, !tool.isEmpty else { return nil }
        guard let content = json["ruleContent"]?.string, !content.isEmpty else { return tool }
        return "\(tool)(\(content))"
    }

    public static func json(from rule: String) -> JSONValue {
        guard let open = rule.firstIndex(of: "("), rule.hasSuffix(")") else { return ["toolName": .string(rule)] }
        let tool = String(rule[..<open])
        let content = String(rule[rule.index(after: open)..<rule.index(before: rule.endIndex)])
        return ["toolName": .string(tool), "ruleContent": .string(content)]
    }
}

extension StdinMessage {
    /// Answers a `can_use_tool` request.
    public static func permission(_ requestId: String, _ decision: Decision) -> String {
        line(["type": "control_response",
              "response": ["subtype": "success", "request_id": .string(requestId), "response": decision.json]])
    }
}
