import Foundation
import GRDB

/// Where a message for an agent stands (Besluiten, *Projectchat stuurt berichten*).
public enum AgentMessageState: String, Codable, Sendable {
    /// Waits for *Versturen* or *Niet versturen*.
    case open
    /// The user sent it.
    case sent
    /// *Niet versturen*.
    case dismissed
}

/// A message for an agent from the project chat: Claude calls `send_to_agent`, the chat shows it as a card, and only
/// *Versturen* on that card sends it. The tool call's id is the key, so the card finds it in the conversation.
public struct AgentMessage: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    /// The `tool_use` id of the `send_to_agent` call.
    public var toolUseId: String
    /// The project chat it came from.
    public var sessionId: Int64
    /// The agent it is for; nil once its worktree is gone.
    public var worktreeId: Int64?
    /// The agent's name when Claude wrote the message, for the card when the agent is gone.
    public var agentName: String
    /// The message; once sent: as the user sent it.
    public var text: String
    public var state: AgentMessageState
    public var createdAt: Date
    public var decidedAt: Date?

    public static let databaseTableName = "agentMessage"

    public var id: String { toolUseId }

    public init(toolUseId: String, sessionId: Int64, worktreeId: Int64?, agentName: String, text: String,
                state: AgentMessageState = .open, createdAt: Date = Date(), decidedAt: Date? = nil) {
        self.toolUseId = toolUseId
        self.sessionId = sessionId
        self.worktreeId = worktreeId
        self.agentName = agentName
        self.text = text
        self.state = state
        self.createdAt = createdAt
        self.decidedAt = decidedAt
    }
}

extension AppDatabase {
    /// Saves a new message, or replaces the one with the same tool call (a retried call).
    public func save(_ message: AgentMessage) throws {
        try writer.write { db in try message.save(db) }
    }

    public func agentMessage(toolUseId: String) throws -> AgentMessage? {
        try writer.read { db in try AgentMessage.fetchOne(db, key: toolUseId) }
    }

    /// The messages of every project chat, oldest first.
    public func agentMessages() throws -> [AgentMessage] {
        try writer.read { db in try AgentMessage.order(Column("createdAt")).fetchAll(db) }
    }
}
