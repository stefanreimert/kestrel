import Foundation

/// Token counts of one API turn (`result.usage`) or one message (`assistant.message.usage`).
public struct TokenUsage: Sendable, Equatable, Codable {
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
    case toolResult(toolUseId: String, content: String, isError: Bool)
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
                               isError: json["is_error"]?.bool ?? false)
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
                if let type = item["type"]?.string, type != "text" { return "[\(type)]" }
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

    /// The turn was cut short by an interrupt or SIGINT.
    public var wasInterrupted: Bool {
        terminalReason == "aborted_tools" || terminalReason == "aborted_streaming"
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
    /// Any other `system` subtype (hooks, thinking tokens, tasks, compaction…).
    case system(subtype: String)
    case assistant(blocks: [ContentBlock], usage: TokenUsage?, parentToolUseId: String?, model: String?)
    case user(blocks: [ContentBlock], isReplay: Bool, parentToolUseId: String?)
    case rateLimit(RateLimitInfo)
    case result(ResultInfo)
    case controlResponse(requestId: String?, success: Bool, error: String?)
    case controlRequest(requestId: String, subtype: String, request: JSONValue)
    /// The CLI withdraws one of its own requests (interrupt or SIGINT while a permission request was open).
    case controlCancel(requestId: String)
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
                              model: message?["model"]?.string)
        case "user":
            return .user(blocks: ContentBlock.blocks(of: json["message"]?["content"]),
                         isReplay: json["isReplay"]?.bool ?? false,
                         parentToolUseId: json["parent_tool_use_id"]?.string)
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
                claudeCodeVersion: json["claude_code_version"]?.string, apiKeySource: json["apiKeySource"]?.string))
        case "status":
            return .systemStatus(permissionMode: json["permissionMode"]?.string, status: json["status"]?.string)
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
        default:
            return .system(subtype: subtype)
        }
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
            contextWindow: windows.max())
    }
}

/// Messages Kestrel writes to the CLI's stdin, one JSON object per line.
public enum StdinMessage {
    public static func user(_ text: String) -> String {
        user(UserMessage(text: text))
    }

    /// A user message: its images as `image` blocks first, then the text (NOTES, "Afbeeldingen en bestanden in een
    /// bericht"). An image-only message has no text block.
    public static func user(_ message: UserMessage) -> String {
        line(userJSON(message, includeData: true))
    }

    /// The JSON of a user message; without the image data for the logs.
    public static func userJSON(_ message: UserMessage, includeData: Bool) -> JSONValue {
        var content: [JSONValue] = message.images.map { $0.block(includeData: includeData) }
        if !message.text.isEmpty || content.isEmpty {
            content.append(["type": "text", "text": .string(message.text)])
        }
        return ["type": "user", "message": ["role": "user", "content": .array(content)]]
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

    public static func setPermissionMode(_ requestId: String, _ mode: PermissionMode) -> String {
        control(requestId, ["subtype": "set_permission_mode", "mode": .string(mode.rawValue)])
    }

    public static func setModel(_ requestId: String, _ model: ModelChoice) -> String {
        control(requestId, ["subtype": "set_model", "model": .string(model.rawValue)])
    }

    /// Announces Kestrel's own MCP servers before the first message; the CLI then reaches them with
    /// `mcp_message` requests (NOTES, "Tools van Kestrel in een sessie").
    public static func initialize(_ requestId: String, sdkMcpServers: [String]) -> String {
        control(requestId, ["subtype": "initialize", "sdkMcpServers": .array(sdkMcpServers.map { .string($0) })])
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
