import Foundation

/// What the user set in Claude Code for calls to a connection. When a rule of Kestrel made the CLI ask, Kestrel goes by
/// this itself: such a rule goes before everything the user allows (NOTES, *MCP-servers zoals in de terminal*).
struct ConnectionRules: Sendable {
    enum Answer: Sendable {
        case allow
        /// Always ask, so there is no *Altijd toestaan* either.
        case ask
    }

    var allow: [String] = []
    var ask: [String] = []

    init(allow: [String] = [], ask: [String] = []) {
        self.allow = allow
        self.ask = ask
    }

    /// The rules in these settings files, with `ask` of the repo. A file that is not there or cannot be read has none.
    init(files: (allow: [URL], ask: [URL]), ask: [String]) {
        allow = files.allow.flatMap { Self.rules("allow", in: $0) }
        self.ask = ask + files.ask.flatMap { Self.rules("ask", in: $0) }
    }

    private static func rules(_ key: String, in file: URL) -> [String] {
        let permissions = (try? String(contentsOf: file, encoding: .utf8)).flatMap(JSONValue.parse)?["permissions"]
        return (permissions?[key]?.array ?? []).compactMap(\.string)
    }

    /// Nil when no rule is about this call.
    func answer(to request: PermissionRequest) -> Answer? {
        if ask.contains(where: { Self.asks($0, request) }) { return .ask }
        return allow.contains { Self.allows($0, request) } ? .allow : nil
    }

    /// Rather once too often: a rule for some input counts for all of it.
    private static func asks(_ rule: String, _ request: PermissionRequest) -> Bool {
        let name = String(rule.prefix { $0 != "(" })
        return matches(name, request.toolName) || request.toolName.hasPrefix(name + "__")
    }

    /// As the CLI reads them: one tool, a whole connection, or a pattern after the name of one connection. A pattern in
    /// that name, or a rule for some input, allows nothing.
    private static func allows(_ rule: String, _ request: PermissionRequest) -> Bool {
        if rule == request.toolName { return true }
        guard request.server != nil, let (connection, tool) = request.connectionCall else { return false }
        if rule == connection { return true }
        return rule.hasPrefix(connection + "__") && matches(String(rule.dropFirst(connection.count + 2)), tool)
    }

    /// `*` stands for anything, also for nothing.
    private static func matches(_ pattern: String, _ text: String) -> Bool {
        let parts = pattern.split(separator: "*", omittingEmptySubsequences: false)
        guard parts.count > 1 else { return pattern == text }
        guard text.hasPrefix(parts[0]) else { return false }
        var rest = text.dropFirst(parts[0].count)
        for part in parts.dropFirst().dropLast() where !part.isEmpty {
            guard let found = rest.range(of: part) else { return false }
            rest = rest[found.upperBound...]
        }
        return rest.hasSuffix(parts[parts.count - 1])
    }
}
