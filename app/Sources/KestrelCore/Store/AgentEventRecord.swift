import Foundation
import GRDB

/// Something that happened to the agents of a main agent, kept until Kestrel has told him in a message (spec,
/// *Hoofdagent en uitbestede agents*, step 3). Stored, so nothing is lost when the app restarts. Once told it stays,
/// for *Wat er gebeurde* beside the agent. A `notice` is a line Kestrel wrote in a worktree's conversation: it is
/// never sent to the agent and only kept, so the line is still there after a restart.
public struct AgentEventRecord: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        /// A turn of one of his agents ended, or it stands still: interrupted or paused.
        case turnDone
        /// One of his agents stopped with an error.
        case failed
        /// Kestrel brought the branch up to date with the base branch because you chose it. Stored as told
        /// (`deliveredAt` set): only *Wat er gebeurde* shows it. Before `v0.23.0`: the base branch moved on, told to
        /// the main agent.
        case mainChanged
        /// Up to `v0.27.0`: his branch or one of his agents' branches collides with another. No longer told or shown.
        case conflict
        /// The CI of his pull request changed.
        case ci
        /// His pull request was merged or closed.
        case pullRequest
        /// A line of Kestrel in the conversation of this worktree's agent ("Kestrel heeft main gemerged"). Stored as
        /// told (`deliveredAt` set), so it never goes out in a message.
        case notice
    }

    public var id: Int64?
    /// The worktree of the main agent the event is for.
    public var worktreeId: Int64
    public var kind: Kind
    public var text: String
    public var createdAt: Date
    /// When it went out in a message to the main agent; nil = still to tell.
    public var deliveredAt: Date?

    public static let databaseTableName = "agentEvent"

    public init(id: Int64? = nil, worktreeId: Int64, kind: Kind, text: String, createdAt: Date = Date(),
                deliveredAt: Date? = nil) {
        self.id = id
        self.worktreeId = worktreeId
        self.kind = kind
        self.text = text
        self.createdAt = createdAt
        self.deliveredAt = deliveredAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

extension AppDatabase {
    @discardableResult
    public func insert(_ event: AgentEventRecord) throws -> AgentEventRecord {
        var copy = event
        try writer.write { db in try copy.insert(db) }
        return copy
    }

    /// Events for the main agent of `worktreeId` that he has not been told about, oldest first.
    public func undeliveredAgentEvents(worktreeId: Int64) throws -> [AgentEventRecord] {
        try writer.read { db in
            try AgentEventRecord
                .filter(Column("worktreeId") == worktreeId && Column("deliveredAt") == nil)
                .order(Column("createdAt"), Column("id"))
                .fetchAll(db)
        }
    }

    /// Everything that happened at a worktree, told or not, with Kestrel's notices, oldest first.
    public func agentEvents(worktreeId: Int64) throws -> [AgentEventRecord] {
        try writer.read { db in
            try AgentEventRecord
                .filter(Column("worktreeId") == worktreeId)
                .order(Column("createdAt"), Column("id"))
                .fetchAll(db)
        }
    }

    /// Every event not yet told, oldest first: what was waiting when the app quit.
    public func undeliveredAgentEvents() throws -> [AgentEventRecord] {
        try writer.read { db in
            try AgentEventRecord
                .filter(Column("deliveredAt") == nil)
                .order(Column("createdAt"), Column("id"))
                .fetchAll(db)
        }
    }

    /// Marks events as told to their main agent.
    public func markAgentEventsDelivered(ids: [Int64], at date: Date = Date()) throws {
        guard !ids.isEmpty else { return }
        _ = try writer.write { db in
            try AgentEventRecord.filter(ids.contains(Column("id"))).updateAll(db, Column("deliveredAt").set(to: date))
        }
    }
}
