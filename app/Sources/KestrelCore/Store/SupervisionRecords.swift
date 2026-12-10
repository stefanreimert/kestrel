import Foundation
import GRDB

/// Instellingen › Toezicht (decision X) and Gebruik › Bij het limiet. Stored as JSON in `settings.supervision`.
public struct SupervisionSettings: Codable, Hashable, Sendable {
    /// When the Toezicht session wakes up to explain: at a signal, or also every 10 minutes while agents work.
    public enum Wake: String, Codable, CaseIterable, Sendable, Identifiable {
        case signals, everyTenMinutes
        public var id: String { rawValue }
        public var displayName: String {
            switch self {
            case .signals: localized("Bij signalen")
            case .everyTenMinutes: localized("Elke 10 minuten")
            }
        }
    }

    public var model: ModelChoice = .sonnet
    public var wake: Wake = .signals
    /// Toezicht pauses on a stuck agent and a spent budget; off = it only reports them.
    public var mayPause = true
    /// The same error this many times without a change in between: stuck.
    public var stuckRepeats = 4
    public var budgetWarnPercent = 80
    public var budgetPausePercent = 100
    public var reportOverlap = true
    public var contextPercent = 90
    public var quietMinutes = 15
    public var dailyReport = true
    public var dailyReportHour = 17
    /// Gebruik › Bij het limiet: a notification at this much of the 5-hour limit…
    public var limitWarnPercent = 80
    /// …no new agents from this much on…
    public var limitHoldPercent = 95
    /// …and above this much of the weekly limit only pinned goals go on.
    public var weekHoldPercent = 90

    public init() {}

    public init(from decoder: Decoder) throws {
        // Fields added later keep their default.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SupervisionSettings()
        model = (try? c.decode(ModelChoice.self, forKey: .model)) ?? d.model
        wake = (try? c.decode(Wake.self, forKey: .wake)) ?? d.wake
        mayPause = (try? c.decode(Bool.self, forKey: .mayPause)) ?? d.mayPause
        stuckRepeats = (try? c.decode(Int.self, forKey: .stuckRepeats)) ?? d.stuckRepeats
        budgetWarnPercent = (try? c.decode(Int.self, forKey: .budgetWarnPercent)) ?? d.budgetWarnPercent
        budgetPausePercent = (try? c.decode(Int.self, forKey: .budgetPausePercent)) ?? d.budgetPausePercent
        reportOverlap = (try? c.decode(Bool.self, forKey: .reportOverlap)) ?? d.reportOverlap
        contextPercent = (try? c.decode(Int.self, forKey: .contextPercent)) ?? d.contextPercent
        quietMinutes = (try? c.decode(Int.self, forKey: .quietMinutes)) ?? d.quietMinutes
        dailyReport = (try? c.decode(Bool.self, forKey: .dailyReport)) ?? d.dailyReport
        dailyReportHour = (try? c.decode(Int.self, forKey: .dailyReportHour)) ?? d.dailyReportHour
        limitWarnPercent = (try? c.decode(Int.self, forKey: .limitWarnPercent)) ?? d.limitWarnPercent
        limitHoldPercent = (try? c.decode(Int.self, forKey: .limitHoldPercent)) ?? d.limitHoldPercent
        weekHoldPercent = (try? c.decode(Int.self, forKey: .weekHoldPercent)) ?? d.weekHoldPercent
    }
}

/// Why a session is paused (decision Y).
public struct SessionPause: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// The same error again and again without a change.
        case stuck
        /// The budget of its feature or goal is spent.
        case budget
        /// The user paused it.
        case user
    }

    public var reason: Reason
    /// What Toezicht saw, for the card: "4 keer dezelfde fout zonder wijziging".
    public var text: String
    public var at: Date
    /// What it cost since the last progress (stuck) or in all (budget).
    public var costUsd: Double?

    public init(reason: Reason, text: String, at: Date = Date(), costUsd: Double? = nil) {
        self.reason = reason
        self.text = text
        self.at = at
        self.costUsd = costUsd
    }
}

/// A question of the orchestrator in its plan card, with the answers it suggests.
public struct PlanQuestion: Codable, Hashable, Sendable {
    public var question: String
    public var options: [String]
    /// The suggested answer, if any (an index in `options`).
    public var recommended: Int?

    public init(question: String, options: [String], recommended: Int? = nil) {
        self.question = question
        self.options = options
        self.recommended = recommended
    }
}

/// The estimated cost of one agent for one model in one turn (decision V). `taskId` nil = the session's main agent.
public struct TurnCostRecord: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var sessionId: Int64
    public var at: Date
    /// The CLI's model name, e.g. `claude-sonnet-5-5`.
    public var model: String
    public var taskId: String?
    public var costUsd: Double
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheCreationTokens: Int

    public static let databaseTableName = "turnCost"

    public init(id: Int64? = nil, sessionId: Int64, at: Date = Date(), share: CostShare) {
        self.id = id
        self.sessionId = sessionId
        self.at = at
        model = share.model
        taskId = share.taskId
        costUsd = share.costUsd
        inputTokens = share.tokens.input
        outputTokens = share.tokens.output
        cacheReadTokens = share.tokens.cacheRead
        cacheCreationTokens = share.tokens.cacheCreation
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var tokens: TokenUsage {
        TokenUsage(input: inputTokens, output: outputTokens, cacheRead: cacheReadTokens, cacheCreation: cacheCreationTokens)
    }

    public var modelChoice: ModelChoice? { ModelChoice(cliModel: model) }
}

/// Something Toezicht saw (decision X): it stays until it is resolved, so it is reported once.
public struct SignalRecord: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case stuck, budgetWarning, budgetSpent, overlap, contextFull, quiet
        /// A subagent went to a heavier model.
        case modelChange
        /// The orchestrator split a feature.
        case split
        /// The user let a paused agent go on.
        case resumed
    }

    /// How it shows: orange needs you, blue is information, grey a note, green is settled.
    public enum Tone: String, Codable, Sendable {
        case warn, info, note, done
    }

    public var id: Int64?
    public var kind: Kind
    public var tone: Tone
    /// What it is about, so the same thing is reported once: "session:12", "goal:3", "worktree:5".
    public var subject: String
    public var title: String
    public var text: String
    public var sessionId: Int64?
    public var goalId: Int64?
    public var worktreeId: Int64?
    public var createdAt: Date
    public var resolvedAt: Date?
    /// Toezicht's explanation, when its session wrote one.
    public var explanation: String?

    public static let databaseTableName = "signal"

    public init(id: Int64? = nil, kind: Kind, tone: Tone, subject: String, title: String, text: String,
                sessionId: Int64? = nil, goalId: Int64? = nil, worktreeId: Int64? = nil, createdAt: Date = Date(),
                resolvedAt: Date? = nil, explanation: String? = nil) {
        self.id = id
        self.kind = kind
        self.tone = tone
        self.subject = subject
        self.title = title
        self.text = text
        self.sessionId = sessionId
        self.goalId = goalId
        self.worktreeId = worktreeId
        self.createdAt = createdAt
        self.resolvedAt = resolvedAt
        self.explanation = explanation
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var isOpen: Bool { resolvedAt == nil }
}

/// A line of the conversation with Toezicht: your question, its answer, or its daily report.
public struct SupervisorMessage: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public enum Role: String, Codable, Sendable {
        case user, supervisor, report
    }

    public var id: Int64?
    public var role: Role
    public var text: String
    public var at: Date
    /// What Toezicht's own turn cost.
    public var costUsd: Double

    public static let databaseTableName = "supervisorMessage"

    public init(id: Int64? = nil, role: Role, text: String, at: Date = Date(), costUsd: Double = 0) {
        self.id = id
        self.role = role
        self.text = text
        self.at = at
        self.costUsd = costUsd
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// The orchestrator asks for more budget (`request_budget`): the *Budget* card.
public struct BudgetRequest: Codable, Hashable, Sendable {
    public var amountUsd: Double
    public var reason: String
    public var at: Date

    public init(amountUsd: Double, reason: String, at: Date = Date()) {
        self.amountUsd = amountUsd
        self.reason = reason
        self.at = at
    }
}

/// How Kestrel merges the pull requests of a goal (*Hoe mergen*).
public enum MergeMethod: String, Codable, CaseIterable, Sendable {
    case squash
    case mergeCommit
    /// The user merges on GitHub; Kestrel cleans up when it sees the merge.
    case github
}

/// *Klaar om te mergen* (PLAN, fase 9 task 7): the order of a goal's pull requests, with a note per feature.
public struct MergePlan: Codable, Hashable, Sendable {
    public enum State: String, Codable, Sendable {
        /// Waits for the user (*Doel klaar*).
        case proposed
        case merging
        /// Every pull request is merged.
        case merged
        /// The user merges on GitHub.
        case byUser
        /// A merge failed; `problem` says why. The rest waits.
        case stopped
    }

    public struct Step: Codable, Hashable, Sendable {
        public var taskId: Int64
        public var note: String?
        public var mergedAt: Date?

        public init(taskId: Int64, note: String? = nil, mergedAt: Date? = nil) {
            self.taskId = taskId
            self.note = note
            self.mergedAt = mergedAt
        }
    }

    /// The orchestrator's explanation of the order.
    public var note: String?
    public var steps: [Step]
    public var state: State = .proposed
    public var method: MergeMethod?
    public var problem: String?

    public init(note: String? = nil, steps: [Step]) {
        self.note = note
        self.steps = steps
    }

    /// Waits for the user: proposed, or stopped by a failing merge.
    public var waitsForUser: Bool { state == .proposed || state == .stopped }
}
