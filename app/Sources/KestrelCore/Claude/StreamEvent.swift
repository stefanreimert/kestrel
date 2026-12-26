import Foundation

/// Token counts of one API turn (`result.usage`) or one message (`assistant.message.usage`).
public struct TokenUsage: Sendable, Hashable, Codable {
    public var input: Int
    public var output: Int
    public var cacheRead: Int
    public var cacheCreation: Int

    public init(input: Int = 0, output: Int = 0, cacheRead: Int = 0, cacheCreation: Int = 0) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheCreation = cacheCreation
    }

    init?(_ json: JSONValue?) {
        guard let json, json.object != nil else { return nil }
        input = json["input_tokens"]?.int ?? 0
        output = json["output_tokens"]?.int ?? 0
        cacheRead = json["cache_read_input_tokens"]?.int ?? 0
        cacheCreation = json["cache_creation_input_tokens"]?.int ?? 0
    }

    public var total: Int { input + output + cacheRead + cacheCreation }
    /// What the model saw as context for this message.
    public var contextTokens: Int { input + cacheRead + cacheCreation }

    public static func + (a: TokenUsage, b: TokenUsage) -> TokenUsage {
        TokenUsage(input: a.input + b.input, output: a.output + b.output,
                   cacheRead: a.cacheRead + b.cacheRead, cacheCreation: a.cacheCreation + b.cacheCreation)
    }
}

public enum ContentBlock: Sendable, Equatable {
    case text(String)
    case thinking(String)
    case toolUse(id: String, name: String, input: JSONValue)
    /// `images`: what the tool shows, such as a screenshot; `content` says `[image]` for one that cannot be read.
    case toolResult(toolUseId: String, content: String, isError: Bool, images: [PromptImage] = [])
    /// An image the user sent; nil when its data is not base64 or broken.
    case image(PromptImage?)
    case other(String)

    init(_ json: JSONValue) {
        switch json["type"]?.string ?? "" {
        case "text":
            self = .text(json["text"]?.string ?? "")
        case "thinking":
            self = .thinking(json["thinking"]?.string ?? "")
        case "tool_use", "server_tool_use":
            self = .toolUse(id: json["id"]?.string ?? "", name: json["name"]?.string ?? "?", input: json["input"] ?? .null)
        case "tool_result":
            self = .toolResult(toolUseId: json["tool_use_id"]?.string ?? "",
                               content: Self.text(of: json["content"]),
                               isError: json["is_error"]?.bool ?? false,
                               images: (json["content"]?.array ?? []).compactMap(PromptImage.init(block:)))
        case "image":
            self = .image(PromptImage(block: json))
        case let other:
            self = .other(other)
        }
    }

    /// Tool result content is a string or a list of blocks; keep the text parts.
    static func text(of content: JSONValue?) -> String {
        switch content {
        case .string(let s)?: return s
        case .array(let items)?:
            return items.compactMap { item -> String? in
                if let text = item["text"]?.string { return text }
                if let type = item["type"]?.string, type != "text" { return PromptImage(block: item) == nil ? "[\(type)]" : nil }
                return nil
            }.joined(separator: "\n")
        default: return ""
        }
    }

    static func blocks(of content: JSONValue?) -> [ContentBlock] {
        switch content {
        case .string(let s)?: return [.text(s)]
        case .array(let items)?: return items.map(ContentBlock.init)
        default: return []
        }
    }
}

public struct MCPServerStatus: Sendable, Equatable {
    public var name: String
    public var status: String
    public var source: String?
}

public struct SystemInit: Sendable, Equatable {
    public var sessionId: String?
    public var cwd: String?
    public var model: String?
    public var permissionMode: String?
    public var tools: [String]
    public var mcpServers: [MCPServerStatus]
    public var claudeCodeVersion: String?
    public var apiKeySource: String?
    /// What this CLI can do beyond the basics, e.g. `msg_lifecycle_v1` (NOTES, "Berichten tijdens een beurt").
    public var capabilities: [String] = []
    /// The skills the session can run, without `/` (NOTES, "`/code-review` in CLI 2.1.332").
    public var skills: [String] = []
    /// Every slash command, skills included; some review commands (`security-review`) are only here.
    public var slashCommands: [String] = []
}

public struct RateLimitInfo: Sendable, Equatable {
    /// `allowed`, `allowed_warning` or `rejected`.
    public var status: String
    public var resetsAt: Date?
    public var fiveHourUtilization: Double?
    public var fiveHourResetsAt: Date?
    public var sevenDayUtilization: Double?
    public var sevenDayResetsAt: Date?

    public var isRejected: Bool { status == "rejected" }

    /// What still holds at `now`. A window counts until its reset: after it the utilization starts over, and nothing
    /// says what it is until an agent works again. The same goes for the status and its `resetsAt`.
    public func current(at now: Date) -> RateLimitInfo {
        var info = self
        if let reset = resetsAt, reset <= now {
            info.status = "allowed"
            info.resetsAt = nil
        }
        if let reset = fiveHourResetsAt, reset <= now {
            info.fiveHourUtilization = nil
            info.fiveHourResetsAt = nil
        }
        if let reset = sevenDayResetsAt, reset <= now {
            info.sevenDayUtilization = nil
            info.sevenDayResetsAt = nil
        }
        return info
    }
}

/// A task the CLI runs in the background, from `system/background_tasks_changed` (NOTES, "Subagents en modellen").
public struct BackgroundTaskInfo: Sendable, Equatable {
    public var id: String
    /// `local_agent` for a subagent; other kinds (such as commands) exist too.
    public var type: String
    public var description: String?
    public var subagentType: String?

    public init(id: String, type: String, description: String? = nil, subagentType: String? = nil) {
        self.id = id
        self.type = type
        self.description = description
        self.subagentType = subagentType
    }

    /// A subagent: when it finishes, the CLI starts a turn of its own to read its answer.
    public var isAgent: Bool { type.hasSuffix("_agent") }
}

/// A subagent or a background command, from `system/task_started`, `task_progress`, `task_updated` and
/// `task_notification` (NOTES, "Agentboom op 2.1.311"). Fields the CLI leaves out stay nil.
public struct TaskEvent: Sendable, Equatable {
    public enum Kind: String, Sendable {
        case started, progress, updated, notification
    }

    public var kind: Kind
    public var taskId: String
    /// The `tool_use` that started it (an `Agent` call, or a `Bash` call with `run_in_background`).
    public var toolUseId: String?
    /// `local_agent` for a subagent, `local_bash` for a command.
    public var taskType: String?
    /// The task of the agent that started it; nil when the main agent did.
    public var parentTaskId: String?
    /// `spawn_depth`: 1 when the main agent started it, 2 when a subagent did.
    public var depth: Int?
    public var subagentType: String?
    public var description: String?
    public var prompt: String?
    /// `is_backgrounded` of `task_started`, or of `task_updated`'s `patch` when the task moved to the background.
    public var isBackgrounded: Bool?
    /// `patch.status` of `task_updated` (`completed`, `killed`, …) or `status` of `task_notification`
    /// (`completed`, `stopped`, …).
    public var status: String?
    /// The agent's final report: `task_notification.handback_report.text` when it reported with `SubagentHandback`
    /// (then `summary` only points to that call), else `task_notification.summary` (NOTES, "`SubagentHandback`").
    public var summary: String?
    public var lastToolName: String?
    public var totalTokens: Int?
    public var toolUses: Int?
    public var outputFile: String?
    public var endTime: Date?

    public init(kind: Kind, taskId: String, toolUseId: String? = nil, taskType: String? = nil, parentTaskId: String? = nil,
                depth: Int? = nil, subagentType: String? = nil, description: String? = nil, prompt: String? = nil,
                isBackgrounded: Bool? = nil, status: String? = nil, summary: String? = nil, lastToolName: String? = nil,
                totalTokens: Int? = nil, toolUses: Int? = nil, outputFile: String? = nil, endTime: Date? = nil) {
        self.kind = kind
        self.taskId = taskId
        self.toolUseId = toolUseId
        self.taskType = taskType
        self.parentTaskId = parentTaskId
        self.depth = depth
        self.subagentType = subagentType
        self.description = description
        self.prompt = prompt
        self.isBackgrounded = isBackgrounded
        self.status = status
        self.summary = summary
        self.lastToolName = lastToolName
        self.totalTokens = totalTokens
        self.toolUses = toolUses
        self.outputFile = outputFile
        self.endTime = endTime
    }
}

public struct ResultInfo: Sendable, Equatable {
    public var subtype: String
    public var isError: Bool
    public var terminalReason: String?
    public var sessionId: String?
    /// Tokens of this turn only.
    public var usage: TokenUsage
    public var numTurns: Int?
    public var durationMs: Int?
    /// Cumulative since the process started; not per turn.
    public var totalCostUsd: Double?
    public var permissionDenials: Int
    public var resultText: String?
    /// Largest context window among the models used, from `modelUsage`.
    public var contextWindow: Int?
    /// Per model since the session began, also across `--resume` (NOTES, "Tokens en limieten").
    public var modelUsage: [String: ModelTotals] = [:]

    /// The turn was cut short by an interrupt or SIGINT.
    public var wasInterrupted: Bool {
        terminalReason == "aborted_tools" || terminalReason == "aborted_streaming"
    }
}

/// A tool call auto mode's classifier blocked (NOTES, *Tools van Kestrel in auto mode*).
public struct PermissionDenial: Sendable, Equatable {
    public var toolName: String
    public var toolUseId: String?
    /// `classifier` for auto mode.
    public var reasonType: String?
    /// Why, e.g. `[Undermining Oversight]`.
    public var reason: String?
    /// What Claude got as the tool result.
    public var message: String?
    /// The subagent whose call it was; nil for the agent itself.
    public var agentId: String?

    public init(toolName: String, toolUseId: String? = nil, reasonType: String? = nil, reason: String? = nil,
                message: String? = nil, agentId: String? = nil) {
        self.toolName = toolName
        self.toolUseId = toolUseId
        self.reasonType = reasonType
        self.reason = reason
        self.message = message
        self.agentId = agentId
    }
}

/// A compaction of the conversation: how many tokens the context had before and after (NOTES, "Context en
/// compacteren"). `trigger` is `manual` for `/compact`, `auto` when Claude Code did it by itself.
public struct Compaction: Sendable, Equatable {
    public var trigger: String?
    public var before: Int?
    public var after: Int?

    public init(trigger: String? = nil, before: Int? = nil, after: Int? = nil) {
        self.trigger = trigger
        self.before = before
        self.after = after
    }

    /// From `compact_metadata` in stream-json (snake case) or `compactMetadata` in the transcript (camel case).
    init(metadata: JSONValue?) {
        self.init(trigger: metadata?["trigger"]?.string,
                  before: (metadata?["pre_tokens"] ?? metadata?["preTokens"])?.int,
                  after: (metadata?["post_tokens"] ?? metadata?["postTokens"])?.int)
    }
}

/// One line of `claude --output-format stream-json`, read tolerantly: unknown types and fields are kept as
/// `.unknown` / ignored, never an error.
public enum StreamEvent: Sendable, Equatable {
    case systemInit(SystemInit)
    case systemStatus(permissionMode: String?, status: String?)
    case apiRetry(attempt: Int?, maxRetries: Int?, delayMs: Int?, error: String?)
    /// The full list of tasks that now run in the background (`system/background_tasks_changed`).
    case backgroundTasks([BackgroundTaskInfo])
    /// A subagent or background command started, made progress, changed status or finished.
    case task(TaskEvent)
    /// Auto mode's classifier blocked a tool call (`system/permission_denied`); Claude got `message` as its result.
    case permissionDenied(PermissionDenial)
    /// Claude Code summarized the conversation (`system/compact_boundary`), by `/compact` or by itself.
    case compacted(Compaction)
    /// Any other `system` subtype (hooks, thinking tokens, tasks…).
    case system(subtype: String)
    /// `messageId` is the API message: the CLI sends one event per content block, each with the same usage.
    case assistant(blocks: [ContentBlock], usage: TokenUsage?, parentToolUseId: String?, model: String?, messageId: String?)
    /// `details` is what the CLI tells about a tool result besides its text (`tool_use_result`).
    case user(blocks: [ContentBlock], isReplay: Bool, parentToolUseId: String?, details: ToolDetails? = nil)
    case rateLimit(RateLimitInfo)
    case result(ResultInfo)
    case controlResponse(requestId: String?, success: Bool, error: String?)
    case controlRequest(requestId: String, subtype: String, request: JSONValue)
    /// The CLI withdraws one of its own requests (interrupt or SIGINT while a permission request was open).
    case controlCancel(requestId: String)
    /// Where a message sent with a `uuid` is: `queued`, `started` (a turn took it in), `completed` or `cancelled`
    /// (NOTES, "Berichten tijdens een beurt").
    case commandLifecycle(uuid: String, state: String)
    /// `stream_event` deltas (only with `--include-partial-messages`).
    case partial
    case unknown(type: String)
    case malformed

    public static func decode(_ line: String) -> (event: StreamEvent, json: JSONValue?) {
        guard let json = JSONValue.parse(line), json.object != nil else { return (.malformed, nil) }
        return (decode(json), json)
    }

    public static func decode(_ json: JSONValue) -> StreamEvent {
        let type = json["type"]?.string ?? ""
        switch type {
        case "system":
            return decodeSystem(json)
        case "assistant":
            let message = json["message"]
            return .assistant(blocks: ContentBlock.blocks(of: message?["content"]),
                              usage: TokenUsage(message?["usage"]),
                              parentToolUseId: json["parent_tool_use_id"]?.string,
                              model: message?["model"]?.string, messageId: message?["id"]?.string)
        case "user":
            return .user(blocks: ContentBlock.blocks(of: json["message"]?["content"]),
                         isReplay: json["isReplay"]?.bool ?? false,
                         parentToolUseId: json["parent_tool_use_id"]?.string,
                         details: ToolDetails(json["tool_use_result"]))
        case "rate_limit_event":
            return .rateLimit(decodeRateLimit(json["rate_limit_info"] ?? .null))
        case "result":
            return .result(decodeResult(json))
        case "control_response":
            let response = json["response"]
            return .controlResponse(requestId: response?["request_id"]?.string,
                                    success: response?["subtype"]?.string == "success",
                                    error: response?["error"]?.string)
        case "control_request":
            let request = json["request"] ?? .null
            return .controlRequest(requestId: json["request_id"]?.string ?? "",
                                   subtype: request["subtype"]?.string ?? "", request: request)
        case "control_cancel_request":
            return .controlCancel(requestId: json["request_id"]?.string ?? "")
        case "command_lifecycle":
            guard let uuid = json["command_uuid"]?.string, let state = json["state"]?.string else { return .unknown(type: type) }
            return .commandLifecycle(uuid: uuid, state: state)
        case "stream_event":
            return .partial
        default:
            return .unknown(type: type)
        }
    }

    private static func decodeSystem(_ json: JSONValue) -> StreamEvent {
        let subtype = json["subtype"]?.string ?? ""
        switch subtype {
        case "init":
            let servers = (json["mcp_servers"]?.array ?? []).map {
                MCPServerStatus(name: $0["name"]?.string ?? "?", status: $0["status"]?.string ?? "?", source: $0["source"]?.string)
            }
            return .systemInit(SystemInit(
                sessionId: json["session_id"]?.string, cwd: json["cwd"]?.string, model: json["model"]?.string,
                permissionMode: json["permissionMode"]?.string,
                tools: (json["tools"]?.array ?? []).compactMap(\.string), mcpServers: servers,
                claudeCodeVersion: json["claude_code_version"]?.string, apiKeySource: json["apiKeySource"]?.string,
                capabilities: (json["capabilities"]?.array ?? []).compactMap(\.string),
                skills: (json["skills"]?.array ?? []).compactMap(\.string),
                slashCommands: (json["slash_commands"]?.array ?? []).compactMap(\.string)))
        case "status":
            return .systemStatus(permissionMode: json["permissionMode"]?.string, status: json["status"]?.string)
        case "compact_boundary":
            return .compacted(Compaction(metadata: json["compact_metadata"]))
        case "api_retry":
            let error = json["error"]?.string ?? json["error"]?["type"]?.string ?? json["error_status"].map { $0.compactText }
            return .apiRetry(attempt: json["attempt"]?.int, maxRetries: json["max_retries"]?.int,
                             delayMs: json["retry_delay_ms"]?.int, error: error)
        case "background_tasks_changed":
            return .backgroundTasks((json["tasks"]?.array ?? []).compactMap { task in
                guard let id = task["task_id"]?.string else { return nil }
                return BackgroundTaskInfo(id: id, type: task["task_type"]?.string ?? "",
                                      description: task["description"]?.string,
                                      subagentType: task["subagent_type"]?.string)
            })
        case "permission_denied":
            return .permissionDenied(PermissionDenial(
                toolName: json["tool_name"]?.string ?? "?", toolUseId: json["tool_use_id"]?.string,
                reasonType: json["decision_reason_type"]?.string, reason: json["decision_reason"]?.string,
                message: json["message"]?.string, agentId: json["agent_id"]?.string))
        case "task_started", "task_progress", "task_updated", "task_notification":
            guard let task = decodeTask(json, subtype: subtype) else { return .system(subtype: subtype) }
            return .task(task)
        default:
            return .system(subtype: subtype)
        }
    }

    private static func decodeTask(_ json: JSONValue, subtype: String) -> TaskEvent? {
        guard let taskId = json["task_id"]?.string,
              let kind = TaskEvent.Kind(rawValue: String(subtype.dropFirst("task_".count))) else { return nil }
        let patch = json["patch"]
        let usage = json["usage"]
        let end = (patch?["end_time"] ?? json["end_time"])?.double.map { Date(timeIntervalSince1970: $0 > 1e12 ? $0 / 1000 : $0) }
        // After `SubagentHandback` the summary only points to that call; the report itself is here.
        let handback = json["handback_report"]?["text"]?.string.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
        return TaskEvent(
            kind: kind, taskId: taskId, toolUseId: json["tool_use_id"]?.string, taskType: json["task_type"]?.string,
            parentTaskId: json["parent_task_id"]?.string, depth: json["spawn_depth"]?.int,
            subagentType: json["subagent_type"]?.string, description: json["description"]?.string,
            prompt: json["prompt"]?.string, isBackgrounded: (json["is_backgrounded"] ?? patch?["is_backgrounded"])?.bool,
            status: patch?["status"]?.string ?? json["status"]?.string, summary: handback ?? json["summary"]?.string,
            lastToolName: json["last_tool_name"]?.string, totalTokens: usage?["total_tokens"]?.int,
            toolUses: usage?["tool_uses"]?.int, outputFile: json["output_file"]?.string, endTime: end)
    }

    private static func decodeRateLimit(_ info: JSONValue) -> RateLimitInfo {
        func date(_ value: JSONValue?) -> Date? {
            guard let seconds = value?.double, seconds > 0 else { return nil }
            return Date(timeIntervalSince1970: seconds > 1e12 ? seconds / 1000 : seconds)
        }
        let windows = info["unifiedWindows"]
        return RateLimitInfo(
            status: info["status"]?.string ?? "allowed", resetsAt: date(info["resetsAt"]),
            fiveHourUtilization: windows?["five_hour"]?["utilization"]?.double,
            fiveHourResetsAt: date(windows?["five_hour"]?["resetsAt"]),
            sevenDayUtilization: windows?["seven_day"]?["utilization"]?.double,
            sevenDayResetsAt: date(windows?["seven_day"]?["resetsAt"]))
    }

    private static func decodeResult(_ json: JSONValue) -> ResultInfo {
        let windows = (json["modelUsage"]?.object ?? [:]).values.compactMap { $0["contextWindow"]?.int }
        return ResultInfo(
            subtype: json["subtype"]?.string ?? "",
            isError: json["is_error"]?.bool ?? false,
            terminalReason: json["terminal_reason"]?.string,
            sessionId: json["session_id"]?.string,
            usage: TokenUsage(json["usage"]) ?? TokenUsage(),
            numTurns: json["num_turns"]?.int,
            durationMs: json["duration_ms"]?.int,
            totalCostUsd: json["total_cost_usd"]?.double,
            permissionDenials: json["permission_denials"]?.array?.count ?? 0,
            resultText: json["result"]?.string,
            contextWindow: windows.max(),
            modelUsage: (json["modelUsage"]?.object ?? [:]).compactMapValues(ModelTotals.init(modelUsage:)))
    }
}

/// Messages Kestrel writes to the CLI's stdin, one JSON object per line.
public enum StdinMessage {
    public static func user(_ text: String) -> String {
        user(UserMessage(text: text))
    }

    /// A user message: its images as `image` blocks first, then the text (NOTES, "Afbeeldingen en bestanden in een
    /// bericht"). An image-only message has no text block. With `uuid` it is a message during a turn: the CLI takes
    /// it in at its next step (`priority` `next`) and reports where it is with `command_lifecycle` (NOTES,
    /// "Berichten tijdens een beurt").
    public static func user(_ message: UserMessage, uuid: String? = nil) -> String {
        line(userJSON(message, includeData: true, uuid: uuid))
    }

    /// The JSON of a user message; without the image data for the logs.
    public static func userJSON(_ message: UserMessage, includeData: Bool, uuid: String? = nil) -> JSONValue {
        var content: [JSONValue] = message.images.map { $0.block(includeData: includeData) }
        if !message.text.isEmpty || content.isEmpty {
            content.append(["type": "text", "text": .string(message.text)])
        }
        var json: [String: JSONValue] = ["type": "user", "message": ["role": "user", "content": .array(content)]]
        if let uuid {
            json["uuid"] = .string(uuid)
            json["priority"] = "next"
        }
        return .object(json)
    }

    /// *Nu sturen*: Claude takes the waiting message in at once. The CLI stops the turn, or moves what the turn waits on
    /// to the background (NOTES, "Berichten tijdens een beurt").
    public static func sendNow(_ requestId: String, messageUUID: String) -> String {
        control(requestId, ["subtype": "interrupt", "send_now": true, "message_uuid": .string(messageUUID)])
    }

    /// Moves the task of one call (`Agent`, `Bash`) to the background, as Ctrl+B in the terminal does; its call then
    /// returns, so the turn goes on (NOTES, "Als de beurt op een subagent of commando wacht").
    public static func backgroundTask(_ requestId: String, toolUseId: String) -> String {
        control(requestId, ["subtype": "background_tasks", "tool_use_id": .string(toolUseId)])
    }

    /// *Intrekken*: takes a waiting message back before a turn has taken it in.
    public static func withdraw(_ requestId: String, messageUUID: String) -> String {
        control(requestId, ["subtype": "cancel_async_message", "message_uuid": .string(messageUUID)])
    }

    public static func control(_ requestId: String, _ request: JSONValue) -> String {
        line(["type": "control_request", "request_id": .string(requestId), "request": request])
    }

    public static func interrupt(_ requestId: String) -> String {
        control(requestId, ["subtype": "interrupt"])
    }

    /// How full the context is (NOTES, "Context en compacteren"); costs no tokens.
    public static func contextUsage(_ requestId: String) -> String {
        control(requestId, ["subtype": "get_context_usage"])
    }

    /// Stops one subagent or background command without interrupting the turn (NOTES, "Agentboom").
    public static func stopTask(_ requestId: String, taskId: String) -> String {
        control(requestId, ["subtype": "stop_task", "task_id": .string(taskId)])
    }

    public static func setModel(_ requestId: String, _ model: ModelChoice) -> String {
        control(requestId, ["subtype": "set_model", "model": .string(model.rawValue)])
    }

    /// Changes the effort of a running session without a restart; nil goes back to the default (NOTES, "Effort").
    public static func setEffort(_ requestId: String, _ effort: EffortLevel?) -> String {
        control(requestId, ["subtype": "apply_flag_settings",
                            "settings": ["effortLevel": effort.map { .string($0.rawValue) } ?? .null]])
    }

    /// Goes before the first message. It announces Kestrel's own MCP servers, if any; the CLI then reaches them with
    /// `mcp_message` requests (NOTES, "Tools van Kestrel in een sessie"). Its answer names the slash commands (NOTES,
    /// "Slash-commando's opvragen met `initialize`").
    public static func initialize(_ requestId: String, sdkMcpServers: [String] = []) -> String {
        guard !sdkMcpServers.isEmpty else { return control(requestId, ["subtype": "initialize"]) }
        return control(requestId, ["subtype": "initialize", "sdkMcpServers": .array(sdkMcpServers.map { .string($0) })])
    }

    /// Lets a running session connect to an MCP server again, e.g. after a login (NOTES, "Koppelingen: stand en
    /// inloggen"). The answer comes when it is connected, or with an error.
    public static func reconnect(_ requestId: String, server: String) -> String {
        control(requestId, ["subtype": "mcp_reconnect", "serverName": .string(server)])
    }

    /// Asks a running session for its connections with their tools; also during a turn (NOTES, "Lezen via `gh` en
    /// koppelingen").
    public static func connectionStatus(_ requestId: String) -> String {
        control(requestId, ["subtype": "mcp_status"])
    }

    /// Answers an `mcp_message` request with the server's JSON-RPC reply.
    public static func mcpResponse(_ requestId: String, _ reply: JSONValue) -> String {
        line(["type": "control_response",
              "response": ["subtype": "success", "request_id": .string(requestId), "response": ["mcp_response": reply]]])
    }

    /// Refuses a request from the CLI that Kestrel does not handle (yet).
    public static func controlError(_ requestId: String, _ message: String) -> String {
        line(["type": "control_response",
              "response": ["subtype": "error", "request_id": .string(requestId), "error": .string(message)]])
    }

    static func line(_ value: JSONValue) -> String {
        value.compactText + "\n"
    }
}

/// The answer to `get_context_usage` (NOTES, "Context en compacteren"): the tokens in the context and the limit
/// Claude Code compacts against (`maxTokens`; with `--autocompact` the configured value).
public struct ContextUsage: Sendable, Equatable {
    public var totalTokens: Int
    public var maxTokens: Int

    public init(totalTokens: Int, maxTokens: Int) {
        self.totalTokens = totalTokens
        self.maxTokens = maxTokens
    }

    /// From the `response` object of the `control_response`; nil without both numbers.
    public init?(_ response: JSONValue?) {
        guard let total = response?["totalTokens"]?.int, let max = response?["maxTokens"]?.int, max > 0 else { return nil }
        self.init(totalTokens: total, maxTokens: max)
    }

    /// 0–100.
    public var percentage: Int { Int((Double(totalTokens) / Double(maxTokens) * 100).rounded()) }
}
