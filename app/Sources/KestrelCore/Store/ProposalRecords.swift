import Foundation
import GRDB

/// Where a proposal for an agent stands (Besluiten, *Projectchat*).
public enum ProposalState: String, Codable, Sendable {
    /// Waits for *Starten* or *Niet nu*.
    case open
    /// The user started it; `worktreeId` is the agent.
    case started
    /// *Niet nu*.
    case dismissed
}

/// A proposal for an agent from the project chat: Claude calls `propose_agent`, the chat shows it as a card, and only
/// *Starten* on that card starts the agent. The tool call's id is the key, so the card finds it in the conversation.
public struct AgentProposal: Codable, Hashable, Sendable, Identifiable, FetchableRecord, PersistableRecord {
    /// The `tool_use` id of the `propose_agent` call.
    public var toolUseId: String
    /// The project chat it came from.
    public var sessionId: Int64
    public var name: String
    /// The assignment: the new agent's first message, and all it knows.
    public var prompt: String
    /// The repo the worktree will be in; nil = the project's first repo.
    public var repoId: Int64?
    /// What the branch starts from, e.g. `origin/feat/x`; nil = the repo's default start point.
    public var base: String?
    /// The model Claude advises for this work; nil = the standard one for new agents. Once started: what it started on.
    public var model: ModelChoice?
    /// Nil = the default of Claude Code.
    public var effort: EffortLevel?
    /// Why this model, in one sentence, for the card.
    public var modelReason: String?
    public var state: ProposalState
    /// The agent that started with it.
    public var worktreeId: Int64?
    public var createdAt: Date
    public var decidedAt: Date?

    public static let databaseTableName = "agentProposal"

    public var id: String { toolUseId }

    public init(toolUseId: String, sessionId: Int64, name: String, prompt: String, repoId: Int64? = nil,
                base: String? = nil, model: ModelChoice? = nil, effort: EffortLevel? = nil, modelReason: String? = nil,
                state: ProposalState = .open, worktreeId: Int64? = nil, createdAt: Date = Date(),
                decidedAt: Date? = nil) {
        self.toolUseId = toolUseId
        self.sessionId = sessionId
        self.name = name
        self.prompt = prompt
        self.repoId = repoId
        self.base = base
        self.model = model
        self.effort = effort
        self.modelReason = modelReason
        self.state = state
        self.worktreeId = worktreeId
        self.createdAt = createdAt
        self.decidedAt = decidedAt
    }
}

extension AppDatabase {
    /// Saves a new proposal, or replaces the one with the same tool call (a retried call).
    public func save(_ proposal: AgentProposal) throws {
        try writer.write { db in try proposal.save(db) }
    }

    public func proposal(toolUseId: String) throws -> AgentProposal? {
        try writer.read { db in try AgentProposal.fetchOne(db, key: toolUseId) }
    }

    public func proposals() throws -> [AgentProposal] {
        try writer.read { db in try AgentProposal.fetchAll(db) }
    }

    /// The proposals of a project chat, oldest first.
    public func proposals(sessionId: Int64) throws -> [AgentProposal] {
        try writer.read { db in
            try AgentProposal.filter(Column("sessionId") == sessionId).order(Column("createdAt")).fetchAll(db)
        }
    }

    /// The checkout of a repo: its own folder, where the project chat runs.
    public func checkout(repoId: Int64) throws -> Worktree? {
        try writer.read { db in
            try Worktree.filter(Column("repoId") == repoId && Column("status") == WorktreeState.checkout.rawValue)
                .fetchOne(db)
        }
    }
}
