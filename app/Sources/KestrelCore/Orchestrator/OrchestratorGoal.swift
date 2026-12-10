import Foundation
import GRDB

/// Where a goal of the orchestrator stands (SPEC, "Datamodel": plannen, wacht op akkoord, bezig, klaar, gestopt).
public enum GoalStatus: String, Codable, CaseIterable, Sendable {
    /// The orchestrator reads the repo and makes a plan.
    case planning
    /// The plan waits for the user's approval.
    case awaitingApproval
    /// The plan is approved; the orchestrator starts and follows subtasks.
    case running
    case done
    case stopped

    public var displayName: String {
        switch self {
        case .planning: localized("Plant")
        case .awaitingApproval: localized("Wacht op akkoord")
        case .running: localized("Bezig")
        case .done: localized("Klaar")
        case .stopped: localized("Gestopt")
        }
    }

    public var isActive: Bool { self != .done && self != .stopped }
}

/// A goal you gave the orchestrator of a repo: one orchestrator session plans it and spreads it over sessions.
public struct OrchestratorGoal: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var repoId: Int64
    public var text: String
    /// The orchestrator session.
    public var sessionId: Int64?
    public var status: GoalStatus
    /// The summary of the plan the orchestrator proposed last.
    public var planSummary: String?
    /// What the orchestrator wrote when the goal was done.
    public var summary: String?
    public var createdAt: Date
    public var endedAt: Date?
    /// The area the goal was started in (PLAN, fase 7); nil = *Meerdere onderdelen* of the repo's project.
    public var areaId: Int64?
    /// Budget of the whole goal in estimated dollars (decision W); set when the goal starts.
    public var budgetUsd: Double?
    /// *Waarom deze modellen*: the orchestrator's reason for the models in its plan.
    public var modelReason: String?
    /// A question of the orchestrator in its plan card, answered with the decision.
    public var planQuestion: PlanQuestion?
    /// The orchestrator asks for more budget (the *Budget* card), until the user answers.
    public var budgetRequest: BudgetRequest?
    /// *Klaar om te mergen*: the order the orchestrator proposed when the goal was done, and how merging went.
    public var mergePlan: MergePlan?
    /// Keeps running when the weekly limit is almost used up (Gebruik › Bij het limiet).
    public var pinned: Bool = false

    public static let databaseTableName = "orchestratorGoal"

    public init(id: Int64? = nil, repoId: Int64, areaId: Int64? = nil, text: String, sessionId: Int64? = nil,
                status: GoalStatus = .planning, planSummary: String? = nil, summary: String? = nil,
                createdAt: Date = Date(), endedAt: Date? = nil) {
        self.id = id
        self.repoId = repoId
        self.areaId = areaId
        self.text = text
        self.sessionId = sessionId
        self.status = status
        self.planSummary = planSummary
        self.summary = summary
        self.createdAt = createdAt
        self.endedAt = endedAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// A short title from the first line of the goal.
    public var title: String { Session.title(for: text) }
}

/// Where a subtask stands. *In wachtrij* and *Bezig* come from its session (`OrchestratorTask.displayStatus`).
public enum TaskStatus: String, Codable, CaseIterable, Sendable {
    /// In the plan, not started.
    case planned
    /// Worktree and session were started.
    case started
    /// The orchestrator reviewed the work (and Kestrel made the pull request) or found it needs nothing.
    case done
    case stopped

    public var isOpen: Bool { self == .planned || self == .started }
}

/// One line in a subtask's log: what the orchestrator (or Kestrel for it) did and why.
public struct TaskLogEntry: Codable, Hashable, Sendable {
    public var at: Date
    /// What happened, e.g. "Gestart in feat/x".
    public var action: String
    /// The orchestrator's reason, if it gave one.
    public var reason: String?

    public init(at: Date = Date(), action: String, reason: String? = nil) {
        self.at = at
        self.action = action
        self.reason = reason
    }
}

/// A subtask of a goal: a worktree and a session with one prompt.
public struct OrchestratorTask: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var goalId: Int64
    /// Number in the plan, from 1; the orchestrator's tools use it.
    public var number: Int
    public var title: String
    public var prompt: String
    /// Tasks with the same step can run at the same time; a higher step comes after the lower ones.
    public var step: Int
    public var worktreeId: Int64?
    public var sessionId: Int64?
    public var status: TaskStatus
    public var log: [TaskLogEntry]
    public var createdAt: Date
    /// The model the orchestrator chose for this feature; nil = the repo's default.
    public var model: ModelChoice?
    /// This feature's part of the goal's budget, in estimated dollars.
    public var budgetUsd: Double?
    /// "a" or "b" after a split (1 → 1a and 1b).
    public var part: String?

    public static let databaseTableName = "orchestratorTask"

    public init(id: Int64? = nil, goalId: Int64, number: Int, title: String, prompt: String, step: Int = 1,
                worktreeId: Int64? = nil, sessionId: Int64? = nil, status: TaskStatus = .planned,
                log: [TaskLogEntry] = [], createdAt: Date = Date()) {
        self.id = id
        self.goalId = goalId
        self.number = number
        self.title = title
        self.prompt = prompt
        self.step = step
        self.worktreeId = worktreeId
        self.sessionId = sessionId
        self.status = status
        self.log = log
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public mutating func record(_ action: String, reason: String? = nil, at time: Date = Date()) {
        let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        log.append(TaskLogEntry(at: time, action: action, reason: reason?.isEmpty == true ? nil : reason))
    }

    /// The status for the screen: a started task shows its session's status.
    public func displayStatus(session: Session?) -> String {
        switch status {
        case .planned: localized("Gepland")
        case .done: localized("Klaar")
        case .stopped: localized("Gestopt")
        case .started: session?.status.displayName ?? localized("Wordt gestart")
        }
    }
}
