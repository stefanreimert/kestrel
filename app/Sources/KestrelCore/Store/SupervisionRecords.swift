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

    /// Instellingen › Agents, *Limiet bereikt*: wait for the reset and go on by itself, or pause every agent until
    /// you resume them.
    public enum LimitAction: String, Codable, CaseIterable, Sendable, Identifiable {
        case waitForReset, pauseAll
        public var id: String { rawValue }
        public var displayName: String {
            switch self {
            case .waitForReset: localized("Wachten tot de reset, dan vanzelf verder")
            case .pauseAll: localized("Alle agents pauzeren tot jij ze hervat")
            }
        }
    }

    public var model: ModelChoice = .sonnet
    public var wake: Wake = .signals
    /// Toezicht pauses on a stuck agent; off = it only reports it.
    public var mayPause = true
    /// The same error this many times without a change in between: stuck.
    public var stuckRepeats = 4
    public var reportStuck = true
    /// *Botsing tussen hoofdagents*.
    public var reportOverlap = true
    public var contextPercent = 90
    public var reportContext = true
    public var quietMinutes = 15
    public var reportQuiet = true
    public var dailyReport = true
    public var dailyReportHour = 17
    /// Instellingen › Agents, *Bij het 5-uurslimiet*: a notification at this much of the 5-hour limit…
    public var limitWarnPercent = 80
    public var limitWarn = true
    /// …no new agents from this much on…
    public var limitHoldPercent = 95
    public var limitHold = true
    /// …and above this much of the weekly limit no new agents either.
    public var weekHoldPercent = 90
    public var atLimit: LimitAction = .waitForReset

    public init() {}

    public init(from decoder: Decoder) throws {
        // Fields added later keep their default.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = SupervisionSettings()
        model = (try? c.decode(ModelChoice.self, forKey: .model)) ?? d.model
        wake = (try? c.decode(Wake.self, forKey: .wake)) ?? d.wake
        mayPause = (try? c.decode(Bool.self, forKey: .mayPause)) ?? d.mayPause
        stuckRepeats = (try? c.decode(Int.self, forKey: .stuckRepeats)) ?? d.stuckRepeats
        reportStuck = (try? c.decode(Bool.self, forKey: .reportStuck)) ?? d.reportStuck
        reportOverlap = (try? c.decode(Bool.self, forKey: .reportOverlap)) ?? d.reportOverlap
        reportContext = (try? c.decode(Bool.self, forKey: .reportContext)) ?? d.reportContext
        reportQuiet = (try? c.decode(Bool.self, forKey: .reportQuiet)) ?? d.reportQuiet
        limitWarn = (try? c.decode(Bool.self, forKey: .limitWarn)) ?? d.limitWarn
        limitHold = (try? c.decode(Bool.self, forKey: .limitHold)) ?? d.limitHold
        contextPercent = (try? c.decode(Int.self, forKey: .contextPercent)) ?? d.contextPercent
        quietMinutes = (try? c.decode(Int.self, forKey: .quietMinutes)) ?? d.quietMinutes
        dailyReport = (try? c.decode(Bool.self, forKey: .dailyReport)) ?? d.dailyReport
        dailyReportHour = (try? c.decode(Int.self, forKey: .dailyReportHour)) ?? d.dailyReportHour
        limitWarnPercent = (try? c.decode(Int.self, forKey: .limitWarnPercent)) ?? d.limitWarnPercent
        limitHoldPercent = (try? c.decode(Int.self, forKey: .limitHoldPercent)) ?? d.limitHoldPercent
        weekHoldPercent = (try? c.decode(Int.self, forKey: .weekHoldPercent)) ?? d.weekHoldPercent
        atLimit = (try? c.decode(LimitAction.self, forKey: .atLimit)) ?? d.atLimit
    }
}

/// Why a session is paused (decision Y).
public struct SessionPause: Codable, Hashable, Sendable {
    public enum Reason: String, Codable, Sendable {
        /// The same error again and again without a change.
        case stuck
        /// The user paused it.
        case user
    }

    public var reason: Reason
    /// What Toezicht saw, for the card: "4 keer dezelfde fout zonder wijziging".
    public var text: String
    public var at: Date
    /// What it cost since the last progress.
    public var costUsd: Double?

    public init(reason: Reason, text: String, at: Date = Date(), costUsd: Double? = nil) {
        self.reason = reason
        self.text = text
        self.at = at
        self.costUsd = costUsd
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
        case stuck, overlap, contextFull, quiet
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
    /// What it is about, so the same thing is reported once: "session:12", "worktree:5".
    public var subject: String
    public var title: String
    public var text: String
    public var sessionId: Int64?
    public var worktreeId: Int64?
    public var createdAt: Date
    public var resolvedAt: Date?
    /// Toezicht's explanation, when its session wrote one.
    public var explanation: String?

    public static let databaseTableName = "signal"

    public init(id: Int64? = nil, kind: Kind, tone: Tone, subject: String, title: String, text: String,
                sessionId: Int64? = nil, worktreeId: Int64? = nil, createdAt: Date = Date(),
                resolvedAt: Date? = nil, explanation: String? = nil) {
        self.id = id
        self.kind = kind
        self.tone = tone
        self.subject = subject
        self.title = title
        self.text = text
        self.sessionId = sessionId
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
