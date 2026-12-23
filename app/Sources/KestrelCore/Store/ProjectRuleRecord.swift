import Foundation
import GRDB

/// Something the chat of a project may always do, without a question: the user chose *Altijd toestaan* on its card
/// (Besluiten, *Projectchat werkt met koppelingen*).
public struct ProjectRule: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public var projectId: Int64
    /// As in Claude Code: `mcp__jira__create_issue`, or `WebFetch(domain:example.com)`.
    public var rule: String
    /// The connection of the tool, by its name in the CLI; nil for a web page.
    public var connection: String?
    public var allowedAt: Date

    public static let databaseTableName = "projectRule"

    public var id: String { "\(projectId)-\(rule)" }

    public init(projectId: Int64, rule: String, connection: String? = nil, allowedAt: Date = Date()) {
        self.projectId = projectId
        self.rule = rule
        self.connection = connection
        self.allowedAt = allowedAt
    }

    /// The connection or the site it is about: "jira", "example.com".
    public var place: String {
        connection.map(Connection.displayName) ?? Self.site(of: rule) ?? rule
    }

    /// The tool of the connection, e.g. `create_issue`; nil for a web page.
    public var tool: String? {
        PermissionRequest(requestId: "", toolName: rule, input: [:], server: connection).connectionTool
    }

    /// "example.com" for `WebFetch(domain:example.com)`.
    static func site(of rule: String) -> String? {
        let start = "WebFetch(domain:"
        return rule.hasPrefix(start) && rule.hasSuffix(")") ? String(rule.dropFirst(start.count).dropLast()) : nil
    }
}

extension AppDatabase {
    public func save(_ allowed: ProjectRule) throws {
        try writer.write { db in try allowed.save(db) }
    }

    public func delete(_ allowed: ProjectRule) throws {
        _ = try writer.write { db in try allowed.delete(db) }
    }

    /// What the chats may always do.
    public func projectRules() throws -> [ProjectRule] {
        try writer.read { db in try ProjectRule.order(Column("connection"), Column("rule")).fetchAll(db) }
    }

    public func projectRules(projectId: Int64) throws -> [ProjectRule] {
        try writer.read { db in try ProjectRule.filter(Column("projectId") == projectId).fetchAll(db) }
    }
}
