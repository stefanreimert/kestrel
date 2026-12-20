import Foundation
import GRDB

/// One subagent or background command of a session, kept so the tree is still there after a restart (Besluiten,
/// *Boom bewaren*). Rows are never deleted with their run; they go when their session goes. The main agent is the
/// session itself and has no row.
public struct AgentRunRecord: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var sessionId: Int64
    /// The CLI's `task_id`, unique within the session.
    public var taskId: String
    public var parentTaskId: String?
    public var toolUseId: String?
    public var kind: SubagentNode.Kind
    public var depth: Int
    public var name: String
    public var subject: String
    public var prompt: String?
    public var model: String?
    public var report: String?
    public var status: SubagentNode.Status
    public var isBackground: Bool
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheCreationTokens: Int
    public var toolUses: Int
    /// Estimated dollars; filled from phase 9 on.
    public var estimatedCostUsd: Double?
    public var startedAt: Date
    public var endedAt: Date?
    public var outputFile: String?

    public static let databaseTableName = "agentRun"

    public init(sessionId: Int64, node: SubagentNode, id: Int64? = nil) {
        self.id = id
        self.sessionId = sessionId
        taskId = node.id
        parentTaskId = node.parentId
        toolUseId = node.toolUseId
        kind = node.kind
        depth = node.depth
        name = node.name
        subject = node.subject
        prompt = node.prompt
        model = node.model
        report = node.report
        status = node.status
        isBackground = node.isBackground
        inputTokens = node.usage.input
        outputTokens = node.usage.output
        cacheReadTokens = node.usage.cacheRead
        cacheCreationTokens = node.usage.cacheCreation
        toolUses = node.toolUses
        startedAt = node.startedAt
        endedAt = node.endedAt
        outputFile = node.outputFile
        estimatedCostUsd = node.costUsd
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var node: SubagentNode {
        var node = SubagentNode(id: taskId, kind: kind, toolUseId: toolUseId, parentId: parentTaskId, depth: depth, name: name,
                     subject: subject, prompt: prompt, model: model, report: report, status: status,
                     isBackground: isBackground,
                     usage: TokenUsage(input: inputTokens, output: outputTokens, cacheRead: cacheReadTokens,
                                       cacheCreation: cacheCreationTokens),
                     toolUses: toolUses, startedAt: startedAt, endedAt: endedAt, outputFile: outputFile)
        node.costUsd = estimatedCostUsd ?? 0
        return node
    }
}

extension AppDatabase {
    /// Adds the run, or updates the row of the same task in the session.
    public func save(agentRun node: SubagentNode, sessionId: Int64) throws {
        try writer.write { db in
            let existing = try AgentRunRecord
                .filter(Column("sessionId") == sessionId && Column("taskId") == node.id)
                .fetchOne(db)
            var record = AgentRunRecord(sessionId: sessionId, node: node, id: existing?.id)
            if existing == nil {
                try record.insert(db)
            } else {
                try record.update(db)
            }
        }
    }

    /// The runs of a session in the order they started.
    public func agentRuns(sessionId: Int64) throws -> [AgentRunRecord] {
        try writer.read { db in
            try AgentRunRecord.filter(Column("sessionId") == sessionId).order(Column("startedAt"), Column("id")).fetchAll(db)
        }
    }

    /// The runs of every session, in the order they started.
    public func agentRunsBySession() throws -> [Int64: [AgentRunRecord]] {
        let rows = try writer.read { db in
            try AgentRunRecord.order(Column("startedAt"), Column("id")).fetchAll(db)
        }
        return Dictionary(grouping: rows, by: \.sessionId)
    }

    /// At launch: what was still running belonged to processes that are gone.
    public func stopOpenAgentRuns(at now: Date = Date()) throws {
        try writer.write { db in
            try db.execute(sql: "UPDATE agentRun SET status = ?, endedAt = COALESCE(endedAt, ?) WHERE status = ?",
                           arguments: [SubagentNode.Status.stopped.rawValue, now, SubagentNode.Status.running.rawValue])
        }
    }
}
