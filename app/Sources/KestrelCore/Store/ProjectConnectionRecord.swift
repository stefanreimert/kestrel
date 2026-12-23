import Foundation
import GRDB

/// A connection that the chat of a project may read from: the user said so once, at its first use (Besluiten,
/// *Projectchat leest GitHub en koppelingen*).
public struct ProjectConnection: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    public var projectId: Int64
    /// The connection's name in the CLI, e.g. `claude.ai Gmail`.
    public var connection: String
    public var allowedAt: Date

    public static let databaseTableName = "projectConnection"

    public var id: String { "\(projectId)-\(connection)" }
    public var displayName: String { Connection.displayName(connection) }

    public init(projectId: Int64, connection: String, allowedAt: Date = Date()) {
        self.projectId = projectId
        self.connection = connection
        self.allowedAt = allowedAt
    }
}

extension AppDatabase {
    public func save(_ allowed: ProjectConnection) throws {
        try writer.write { db in try allowed.save(db) }
    }

    public func delete(_ allowed: ProjectConnection) throws {
        _ = try writer.write { db in try allowed.delete(db) }
    }

    /// What the chats may read, by name.
    public func projectConnections() throws -> [ProjectConnection] {
        try writer.read { db in try ProjectConnection.order(Column("connection")).fetchAll(db) }
    }

    public func mayRead(_ connection: String, projectId: Int64) throws -> Bool {
        try writer.read { db in
            try ProjectConnection.filter(Column("projectId") == projectId && Column("connection") == connection).fetchCount(db) > 0
        }
    }
}
