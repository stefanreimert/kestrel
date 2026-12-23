import Foundation

/// A connection of Claude Code: a claude.ai connector or an MCP server (Besluiten, *Connectors van de gebruiker*), as
/// `mcp_status` reports it (NOTES, "Koppelingen: stand en inloggen").
public struct Connection: Identifiable, Hashable, Sendable {
    public enum Status: Hashable, Sendable {
        case connected
        case needsLogin
        /// The CLI is still connecting.
        case pending
        case disabled
        case failed(String?)

        init(cli: String, error: String? = nil) {
            switch cli {
            case "connected": self = .connected
            case "needs-auth": self = .needsLogin
            case "pending": self = .pending
            case "disabled": self = .disabled
            default: self = .failed(error)
            }
        }

        var isBroken: Bool {
            if case .failed = self { return true }
            return false
        }

        public var displayName: String {
            switch self {
            case .connected: localized("Verbonden")
            case .needsLogin: localized("Inloggen nodig")
            case .pending: localized("Verbinden…")
            case .disabled: localized("Uitgezet")
            case .failed: localized("Werkt niet")
            }
        }
    }

    /// The name the CLI knows it by, e.g. `claude.ai Gmail`.
    public var name: String
    public var status: Status
    /// `user`, `project`, `local` or `claudeai`; nil when the CLI does not say.
    public var scope: String?
    /// `http`, `sse`, `stdio`; nil when the CLI does not say.
    public var transport: String?
    public var tools: [Tool]

    /// A tool of the connection, as the CLI names it.
    public struct Tool: Hashable, Sendable {
        public var name: String
        /// The server says that it only reads (`readOnlyHint`). Without that it may change something.
        public var isReading: Bool

        public init(name: String, isReading: Bool) {
            self.name = name
            self.isReading = isReading
        }
    }

    public var toolCount: Int { tools.count }
    public var id: String { name }

    public init(name: String, status: Status, scope: String? = nil, transport: String? = nil, tools: [Tool] = []) {
        self.name = name
        self.status = status
        self.scope = scope
        self.transport = transport
        self.tools = tools
    }

    static let claudeAIPrefix = "claude.ai "

    /// A connector of the user's claude.ai account; it is managed there.
    public var isClaudeAI: Bool { name.hasPrefix(Self.claudeAIPrefix) }

    /// "Gmail" for `claude.ai Gmail`.
    public var displayName: String { Self.displayName(name) }

    public static func displayName(_ name: String) -> String {
        name.hasPrefix(claudeAIPrefix) ? String(name.dropFirst(claudeAIPrefix.count)) : name
    }

    /// Whether Claude Code keeps a login for it that *Uitloggen* can remove. A program on this Mac (`stdio`) has none,
    /// and the login of a claude.ai connector belongs to that account.
    public var canLogOut: Bool { status == .connected && !isClaudeAI && ["http", "sse"].contains(transport ?? "") }

    /// Whether Kestrel can take it out of Claude Code: a server the user added, for all projects or for one. A connector
    /// belongs to the claude.ai account, and a server of the repo itself to its `.mcp.json`.
    public var canRemove: Bool { !isClaudeAI && ["user", "local"].contains(scope ?? "") }

    /// The connections in the `response` of `mcp_status`, without Kestrel's own server; unknown fields are skipped.
    static func list(_ response: JSONValue?) -> [Connection] {
        (response?["mcpServers"]?.array ?? []).compactMap { server in
            guard let name = server["name"]?.string, name != AgentHost.serverName else { return nil }
            return Connection(
                name: name, status: Status(cli: server["status"]?.string ?? "", error: server["error"]?.string),
                scope: server["scope"]?.string, transport: server["transport"]?.string ?? server["config"]?["type"]?.string,
                tools: (server["tools"]?.array ?? []).map { tool in
                    Tool(name: tool["name"]?.string ?? "", isReading: tool["annotations"]?["readOnly"]?.bool == true)
                })
        }
    }

    /// The connection a tool call goes to, and whether that tool only reads; nil when no connection in `list` has it, or more
    /// than one could.
    /// `server`: the connection's name in the permission request. A call has the names with `_` for most signs, so two
    /// tools can look the same there; then it only counts as reading when all of them are.
    static func owner(of toolName: String, server: String?, in list: [Connection]) -> (connection: Connection, isReading: Bool)? {
        let wanted = callName(toolName)
        let owners = list.filter { server == nil || $0.name == server }.compactMap { connection in
            let found = connection.tools.filter { !$0.name.isEmpty && callName("mcp__\(connection.name)__\($0.name)") == wanted }
            return found.isEmpty ? nil : (connection: connection, isReading: found.allSatisfy(\.isReading))
        }
        return owners.count == 1 ? owners[0] : nil
    }

    /// `mcp__claude_ai_Example_Mail__search` for the tool `search` of `claude.ai Example Mail`; without double `_`, as
    /// the CLI leaves those out for some servers only (NOTES, "Koppelingen: stand en inloggen").
    static func callName(_ name: String) -> String {
        let plain = String(name.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") ? $0 : "_" })
        return plain.split(separator: "_").joined(separator: "_")
    }

    /// The name in `names` that Claude means with `wanted`: exact, or without `claude.ai`, in any case.
    static func match(_ wanted: String, in names: [String]) -> String? {
        let wanted = wanted.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return nil }
        func same(_ a: String, _ b: String) -> Bool { a.compare(b, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
        return names.first { same($0, wanted) } ?? names.first { same(displayName($0), displayName(wanted)) }
    }
}

/// An agent asked for a login it needs (tool `connect`); it goes on once the user is logged in, or without it.
public struct LoginRequest: Codable, Hashable, Sendable {
    /// The connection's name in the CLI.
    public var connection: String
    public var at: Date
    /// The turn in which it asked is over; until then it still works, or waits for something else.
    public var turnEnded = false

    public init(connection: String, at: Date = Date()) {
        self.connection = connection
        self.at = at
    }

    public var displayName: String { Connection.displayName(connection) }
}
