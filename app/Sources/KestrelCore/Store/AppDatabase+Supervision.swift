import Foundation
import GRDB

extension AppDatabase {
    /// The open signal about `subject`, if any.
    public func openSignal(subject: String) throws -> SignalRecord? {
        try writer.read { db in
            try SignalRecord.filter(Column("subject") == subject && Column("resolvedAt") == nil).fetchOne(db)
        }
    }

    public func insert(_ signal: SignalRecord) throws -> SignalRecord {
        var copy = signal
        try writer.write { db in try copy.insert(db) }
        return copy
    }

    public func update(_ signal: SignalRecord) throws {
        try writer.write { db in try signal.update(db) }
    }

    /// Open signals, and those resolved after `since`; newest first.
    public func signals(resolvedSince since: Date) throws -> [SignalRecord] {
        try writer.read { db in
            try SignalRecord.filter(Column("resolvedAt") == nil || Column("resolvedAt") >= since)
                .order(Column("createdAt").desc).fetchAll(db)
        }
    }

    /// Resolves the open signals whose subject starts with `prefix`; returns them.
    @discardableResult
    public func resolveSignals(subjectPrefix prefix: String, at date: Date = Date()) throws -> [SignalRecord] {
        try writer.write { db in
            let open = try SignalRecord.filter(Column("resolvedAt") == nil).fetchAll(db).filter { $0.subject.hasPrefix(prefix) }
            for var signal in open {
                signal.resolvedAt = date
                try signal.update(db)
            }
            return open
        }
    }

    public func insert(_ message: SupervisorMessage) throws -> SupervisorMessage {
        var copy = message
        try writer.write { db in try copy.insert(db) }
        return copy
    }

    /// Toezicht's conversation since `date`, oldest first.
    public func supervisorMessages(since date: Date) throws -> [SupervisorMessage] {
        try writer.read { db in
            try SupervisorMessage.filter(Column("at") >= date).order(Column("at")).fetchAll(db)
        }
    }

    /// What a session (with its subagents) has cost so far.
    public func cost(sessionId: Int64) throws -> Double {
        try writer.read { db in
            try Double.fetchOne(db, sql: "SELECT COALESCE(SUM(costUsd), 0) FROM turnCost WHERE sessionId = ?", arguments: [sessionId]) ?? 0
        }
    }

    /// Done goals whose pull requests wait to be merged, or are being merged (*Klaar om te mergen*).
    public func goalsToMerge() throws -> [OrchestratorGoal] {
        try writer.read { db in
            try OrchestratorGoal.filter(Column("status") == GoalStatus.done.rawValue && Column("mergePlan") != nil)
                .order(Column("endedAt")).fetchAll(db)
        }.filter { $0.mergePlan.map { $0.waitsForUser || $0.state == .merging } ?? false }
    }

    public func allTasks() throws -> [OrchestratorTask] {
        try writer.read { db in try OrchestratorTask.fetchAll(db) }
    }

    public func tasks(sessionId: Int64) throws -> [OrchestratorTask] {
        try writer.read { db in try OrchestratorTask.filter(Column("sessionId") == sessionId).fetchAll(db) }
    }
}
