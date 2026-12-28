import Foundation

/// How a session that Kestrel drives with its own tools starts (spec, *Hoofdagent en uitbestede agents*).
public struct HostedLaunch: Sendable, Equatable {
    /// The role, with `--append-system-prompt`; the same text at every start (NOTES, "Systeemprompt aanvullen").
    public var systemPrompt: String
    /// The built-in tools (`--tools`); nil = the CLI's default set.
    public var tools: [String]?
    /// Rules that need no permission request (`--allowedTools`), e.g. `mcp__kestrel`; added to the repo's rules.
    public var allowedTools: [String]
    /// Rules for which the CLI asks Kestrel first, whatever other settings allow; `decide` answers.
    public var askRules: [String]
    /// Folders the session may read besides its worktree (`--add-dir`).
    public var additionalDirectories: [URL]
    /// Kestrel's MCP servers, announced with `initialize` (NOTES, "Tools van Kestrel in een sessie").
    public var mcpServers: [String]
    /// Whether the repo's *altijd toestaan* rules apply too; not in the project chat, which only reads.
    public var usesRepoRules: Bool
    /// The helper agents the session's role names (Besluiten, *Vaste hulpagents*); none for a session without them.
    public var helpers: [HelperAgent]

    public init(systemPrompt: String, tools: [String]?, allowedTools: [String], askRules: [String] = [],
                additionalDirectories: [URL], mcpServers: [String], usesRepoRules: Bool = true,
                helpers: [HelperAgent] = []) {
        self.systemPrompt = systemPrompt
        self.tools = tools
        self.allowedTools = allowedTools
        self.askRules = askRules
        self.additionalDirectories = additionalDirectories
        self.mcpServers = mcpServers
        self.usesRepoRules = usesRepoRules
        self.helpers = helpers
    }
}

/// What the host does with a permission request of its session.
public enum HostDecision: Sendable, Equatable {
    /// Show it to the user like any other request (a question, for instance).
    case ask
    /// Answer it right away; `summary` goes into the log.
    case answer(Decision, summary: String)
    /// Kestrel first has to ask the CLI something: `resolve` gives the decision.
    case lookUp
    /// Ask the user whether this project's chat may read from a connection.
    case askToRead(connection: String)
}

/// Drives the sessions it hosts: their launch, their tools and their permission requests. Everything else about the
/// session (queue, statuses, resuming) is as for any session.
@MainActor
public protocol SessionHost: AnyObject {
    /// Launch options for a session the host drives; nil = not one of its sessions, so it starts as any other.
    func launch(for session: Session, worktree: Worktree, repo: Repo) -> HostedLaunch?
    /// One MCP JSON-RPC message for one of the host's servers. Returns the reply; nil for a notification.
    func handleMCP(server: String, message: JSONValue, sessionId: Int64) async -> JSONValue?
    /// A permission request of a hosted session.
    func decide(_ request: PermissionRequest, sessionId: Int64) -> HostDecision
    /// The decision on a request for which `decide` said `lookUp`.
    func resolve(_ request: PermissionRequest, sessionId: Int64) async -> HostDecision
}

/// A minimal MCP server over `mcp_message` requests: the handshake and `tools/list`, with `tools/call` left to a
/// closure. Unknown methods get "method not found" (JSON-RPC -32601).
public struct MCPToolServer: Sendable {
    public struct Tool: Sendable {
        public var name: String
        public var description: String
        public var inputSchema: JSONValue

        public init(name: String, description: String, inputSchema: JSONValue) {
            self.name = name
            self.description = description
            self.inputSchema = inputSchema
        }
    }

    /// What a tool call gives back: text for Claude, and whether it is an error.
    public struct ToolResult: Sendable, Equatable {
        public var text: String
        public var isError: Bool

        public init(_ text: String, isError: Bool = false) {
            self.text = text
            self.isError = isError
        }

        public static func error(_ text: String) -> ToolResult { ToolResult(text, isError: true) }
    }

    public var name: String
    public var version: String
    public var tools: [Tool]

    public init(name: String, version: String, tools: [Tool]) {
        self.name = name
        self.version = version
        self.tools = tools
    }

    /// Whether the request is for one of its own tools.
    func isCalled(by request: PermissionRequest) -> Bool {
        tools.contains { request.toolName == "mcp__\(name)__\($0.name)" }
    }

    /// The reply to `message`, calling `call` for `tools/call`.
    @MainActor
    public func reply(to message: JSONValue,
                      call: @MainActor (_ name: String, _ arguments: JSONValue) async -> ToolResult) async -> JSONValue? {
        let method = message["method"]?.string ?? ""
        guard let id = message["id"], id != .null else { return nil }
        switch method {
        case "initialize":
            let version = message["params"]?["protocolVersion"]?.string ?? "2025-11-25"
            return Self.result(id, [
                "protocolVersion": .string(version),
                "capabilities": ["tools": [:]],
                "serverInfo": ["name": .string(name), "version": .string(self.version)],
            ])
        case "tools/list":
            return Self.result(id, ["tools": .array(tools.map { tool in
                [
                    "name": .string(tool.name), "description": .string(tool.description), "inputSchema": tool.inputSchema,
                    // Always in the prompt, not behind tool search (NOTES).
                    "_meta": ["anthropic/alwaysLoad": true],
                ]
            })])
        case "tools/call":
            let name = message["params"]?["name"]?.string ?? ""
            let arguments = message["params"]?["arguments"] ?? [:]
            guard tools.contains(where: { $0.name == name }) else {
                return Self.result(id, Self.content(.error(localized("Onbekende tool: \(name)"))))
            }
            return Self.result(id, Self.content(await call(name, arguments)))
        case "ping":
            return Self.result(id, [:])
        default:
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": .string("Method not found: \(method)")]]
        }
    }

    static func result(_ id: JSONValue, _ result: JSONValue) -> JSONValue {
        ["jsonrpc": "2.0", "id": id, "result": result]
    }

    static func content(_ result: ToolResult) -> JSONValue {
        ["content": [["type": "text", "text": .string(result.text)]], "isError": .bool(result.isError)]
    }
}
