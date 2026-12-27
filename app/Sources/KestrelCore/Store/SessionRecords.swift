import Foundation
import GRDB

/// Status of a session, as shown in the sidebar (spec, *Sessies*).
public enum SessionStatus: String, Codable, CaseIterable, Sendable {
    case queued, running, waiting, review, idle, failed, done

    public var displayName: String {
        switch self {
        case .queued: localized("In wachtrij")
        case .running: localized("Bezig")
        case .waiting: localized("Wacht op jou")
        case .review: localized("Review")
        case .idle: localized("In rust")
        case .failed: localized("Fout")
        case .done: localized("Klaar")
        }
    }

    /// Takes one of the parallel slots.
    public var isActive: Bool { self == .running || self == .waiting }
}

/// A Claude Code session in one worktree.
public struct Session: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var worktreeId: Int64
    /// Set for the project chat of this project (Besluiten, *Projectchat*): it runs in the `checkout` of a repo, only
    /// reads, and is no agent. Nil for an agent.
    public var projectId: Int64?
    /// The ID Claude Code knows the session by (`--session-id`, `--resume`).
    public var claudeSessionId: String
    public var title: String
    public var model: ModelChoice
    /// `--effort` at every start and resume; nil = the default of Claude Code.
    public var effort: EffortLevel?
    /// The mode the process runs in.
    public var permissionMode: PermissionMode
    public var status: SessionStatus
    public var startedAt: Date
    public var endedAt: Date?
    public var lastActivityAt: Date
    /// Claude Code has created the session, so the next process uses `--resume`.
    public var cliStarted: Bool
    /// Text to send as soon as a process runs (a new or queued message).
    public var pendingMessage: String?
    /// The last turn was cut off (app quit, limit reached): first in the queue, as it had a slot, and continued when the
    /// process starts again. A session Claude Code had not confirmed yet starts again with its first message.
    public var resumeTurn: Bool
    public var lastError: String?
    /// Context of the last assistant message, and the window of the model.
    public var contextTokens: Int?
    public var contextWindow: Int?
    /// Order in the queue.
    public var queuedAt: Date?
    /// The CLI's totals per model at the last turn Kestrel counted; the next turn costs the difference (NOTES).
    public var costBaseline: [String: ModelTotals]?
    /// Paused by Toezicht or by the user: no new turn until the user chooses (Besluiten, *Pauzeren*).
    public var pause: SessionPause?
    /// Who cut its last turn of work short; nil when that ran to its end, or a new one runs. Its work is not done then
    /// (Besluiten, *Onderbroken is niet klaar*).
    public var cutShort: CutShort?
    /// A connection it needs a login for: it waits for the user (Besluiten, *Koppelingen en inloggen*).
    public var loginRequest: LoginRequest?
    /// Whether this conversation began with the helper agents and the line about them in its role; nil until its first
    /// start says. It keeps that to its end: Claude Code holds on to the role a conversation began with (Besluiten,
    /// *Vaste hulpagents*).
    public var usesHelpers: Bool?

    public enum CutShort: String, Codable, Sendable {
        /// *Onderbreken* or *Stop*.
        case user
        /// Its main agent, with `stop_agent`.
        case mainAgent
    }

    public static let databaseTableName = "session"

    public init(
        id: Int64? = nil, worktreeId: Int64, claudeSessionId: String = UUID().uuidString.lowercased(), title: String,
        model: ModelChoice, effort: EffortLevel? = nil, permissionMode: PermissionMode, status: SessionStatus = .queued,
        startedAt: Date = Date(), endedAt: Date? = nil, lastActivityAt: Date? = nil, cliStarted: Bool = false,
        pendingMessage: String? = nil, resumeTurn: Bool = false, lastError: String? = nil,
        contextTokens: Int? = nil, contextWindow: Int? = nil, queuedAt: Date? = nil
    ) {
        self.id = id
        self.worktreeId = worktreeId
        self.claudeSessionId = claudeSessionId
        self.title = title
        self.model = model
        self.effort = effort
        self.permissionMode = permissionMode
        self.status = status
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.lastActivityAt = lastActivityAt ?? startedAt
        self.cliStarted = cliStarted
        self.pendingMessage = pendingMessage
        self.resumeTurn = resumeTurn
        self.lastError = lastError
        self.contextTokens = contextTokens
        self.contextWindow = contextWindow
        self.queuedAt = queuedAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    /// The project chat, not an agent: it takes no slot and stays out of the tree and Toezicht. In *Voor jou* is only what
    /// it asks you.
    public var isProjectChat: Bool { projectId != nil }

    /// Its turn is over and it waits for a login; like a paused session it takes no slot.
    public var waitsForLogin: Bool { status == .waiting && loginRequest?.turnEnded == true }

    /// A short title from the first line of the prompt.
    public static func title(for prompt: String, limit: Int = 60) -> String {
        let line = prompt.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        guard !line.isEmpty else { return localized("Nieuwe sessie") }
        guard line.count > limit else { return line }
        let cut = line.prefix(limit)
        let word = cut.lastIndex(of: " ").map { cut[..<$0] } ?? cut
        return word.trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// Tokens of one turn (one `result` event).
public struct UsageRecord: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var sessionId: Int64
    public var at: Date
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheReadTokens: Int
    public var cacheCreationTokens: Int
    /// What the turn would have cost at API prices; only for information.
    public var estimatedCostUsd: Double
    /// The subscription limit was hit during this turn.
    public var rateLimited: Bool
    public var durationMs: Int?

    public static let databaseTableName = "usage"

    public init(
        id: Int64? = nil, sessionId: Int64, at: Date = Date(), tokens: TokenUsage, estimatedCostUsd: Double,
        rateLimited: Bool = false, durationMs: Int? = nil
    ) {
        self.id = id
        self.sessionId = sessionId
        self.at = at
        inputTokens = tokens.input
        outputTokens = tokens.output
        cacheReadTokens = tokens.cacheRead
        cacheCreationTokens = tokens.cacheCreation
        self.estimatedCostUsd = estimatedCostUsd
        self.rateLimited = rateLimited
        self.durationMs = durationMs
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var tokens: TokenUsage {
        TokenUsage(input: inputTokens, output: outputTokens, cacheRead: cacheReadTokens, cacheCreation: cacheCreationTokens)
    }
}

/// The subscription limits Claude Code reported last, how long the queue waits at the limit and which window Toezicht
/// warned about, so a restart keeps them (Besluiten, *Geen instellingen voor het 5-uurslimiet*). One row; `status` is
/// nil before any `rate_limit_event`.
public struct LimitState: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var id: Int64 = 1
    public var status: String?
    public var resetsAt: Date?
    public var fiveHourUtilization: Double?
    public var fiveHourResetsAt: Date?
    public var sevenDayUtilization: Double?
    public var sevenDayResetsAt: Date?
    public var pausedUntil: Date?
    /// The reset of the 5-hour window Toezicht warned about (`Supervisor.checkLimits`).
    public var limitWarnedFor: Date?

    public static let databaseTableName = "limitState"

    public init(rateLimit: RateLimitInfo?, pausedUntil: Date?, limitWarnedFor: Date? = nil) {
        status = rateLimit?.status
        resetsAt = rateLimit?.resetsAt
        fiveHourUtilization = rateLimit?.fiveHourUtilization
        fiveHourResetsAt = rateLimit?.fiveHourResetsAt
        sevenDayUtilization = rateLimit?.sevenDayUtilization
        sevenDayResetsAt = rateLimit?.sevenDayResetsAt
        self.pausedUntil = pausedUntil
        self.limitWarnedFor = limitWarnedFor
    }

    /// The limits as saved. A window without its reset is left out: nothing would say when it stops counting, and
    /// Claude Code always sends one.
    public var rateLimit: RateLimitInfo? {
        guard let status else { return nil }
        return RateLimitInfo(
            status: status, resetsAt: resetsAt,
            fiveHourUtilization: fiveHourResetsAt == nil ? nil : fiveHourUtilization, fiveHourResetsAt: fiveHourResetsAt,
            sevenDayUtilization: sevenDayResetsAt == nil ? nil : sevenDayUtilization, sevenDayResetsAt: sevenDayResetsAt)
    }
}

/// An image of the message that waits in `Session.pendingMessage` (table `pendingImage`).
struct PendingImageRecord: Codable, FetchableRecord, MutablePersistableRecord {
    var id: Int64?
    var sessionId: Int64
    var mediaType: String
    var data: Data
    var pixelWidth: Int
    var pixelHeight: Int

    static let databaseTableName = "pendingImage"

    init(sessionId: Int64, image: PromptImage) {
        self.sessionId = sessionId
        mediaType = image.mediaType
        data = image.data
        pixelWidth = image.pixelWidth
        pixelHeight = image.pixelHeight
    }

    var image: PromptImage {
        PromptImage(mediaType: mediaType, data: data, pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    }

    mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}
