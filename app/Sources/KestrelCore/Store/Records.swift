import Foundation
import GRDB

/// The Claude model a session starts with, as the CLI alias.
public enum ModelChoice: String, Codable, CaseIterable, Sendable, Identifiable {
    case opus, sonnet, haiku

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .opus: "Opus 5.5"
        case .sonnet: "Sonnet 5.5"
        case .haiku: "Haiku 5.5"
        }
    }

    /// The short name, as in the plan: "Opus".
    public var shortName: String {
        switch self {
        case .opus: "Opus"
        case .sonnet: "Sonnet"
        case .haiku: "Haiku"
        }
    }

    /// `claude-haiku-5-5`, `haiku` and `claude-haiku-5-5[1m]` are all Haiku.
    public init?(cliModel: String?) {
        guard let model = cliModel?.lowercased() else { return nil }
        guard let choice = ModelChoice.allCases.first(where: { model.contains($0.rawValue) }) else { return nil }
        self = choice
    }

    /// Opus costs most, Haiku least.
    public var weight: Int {
        switch self {
        case .opus: 3
        case .sonnet: 2
        case .haiku: 1
        }
    }
}

public enum ThemeChoice: String, Codable, CaseIterable, Sendable, Identifiable {
    case system, light, dark

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: localized("Systeem")
        case .light: localized("Licht")
        case .dark: localized("Donker")
        }
    }
}

/// A linked git repository.
public struct Repo: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var name: String
    /// Absolute path of the main checkout.
    public var path: String
    public var remote: String?
    public var defaultBranch: String
    /// Folder that holds this repo's worktrees; may start with `~`.
    public var worktreeRoot: String
    /// Shell script the user wrote; runs in every new worktree.
    public var setupScript: String
    public var portRangeStart: Int
    public var portRangeEnd: Int
    public var defaultModel: ModelChoice
    /// "Always allow in this repo" rules, passed to sessions with `--allowedTools`.
    public var allowRules: [String]
    /// Nil means not trusted: sessions run without the repo's hooks and MCP servers.
    public var trustedAt: Date?
    /// Fingerprint of what the repo brings along at the moment it was trusted.
    public var trustFingerprint: String?
    public var createdAt: Date
    /// Command for the dev server tab in the terminal, e.g. `npm run dev`; gets `PORT`. Empty: no such tab.
    public var devCommand: String = ""

    public static let databaseTableName = "repo"

    public init(
        id: Int64? = nil, name: String, path: String, remote: String?, defaultBranch: String,
        worktreeRoot: String, setupScript: String = "", portRangeStart: Int, portRangeEnd: Int,
        defaultModel: ModelChoice = .opus, allowRules: [String] = [], trustedAt: Date? = nil,
        trustFingerprint: String? = nil, createdAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.remote = remote
        self.defaultBranch = defaultBranch
        self.worktreeRoot = worktreeRoot
        self.setupScript = setupScript
        self.portRangeStart = portRangeStart
        self.portRangeEnd = portRangeEnd
        self.defaultModel = defaultModel
        self.allowRules = allowRules
        self.trustedAt = trustedAt
        self.trustFingerprint = trustFingerprint
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var isTrusted: Bool { trustedAt != nil }
    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    public var worktreeRootURL: URL { PathFormatting.url(worktreeRoot) }
    public var portRange: ClosedRange<Int> { portRangeStart...max(portRangeStart, portRangeEnd) }
}

public enum WorktreeState: String, Codable, Sendable {
    case active, prOpen, merged, removed
}

public enum SetupState: String, Codable, Sendable {
    case pending, running, succeeded, failed, skipped
}

/// A git worktree that Kestrel created for a repo.
public struct Worktree: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var repoId: Int64
    public var path: String
    public var branch: String
    /// The ref the branch started from and is compared with, e.g. `origin/main`.
    public var baseBranch: String
    /// HEAD right after the worktree was created; tells a merged branch from an untouched one.
    public var baseCommit: String?
    public var port: Int?
    public var createdAt: Date
    public var prNumber: Int?
    public var status: WorktreeState
    public var setupState: SetupState
    public var setupExitCode: Int?
    public var setupLog: String
    public var setupDuration: Double?
    public var prUrl: String?
    /// After the PR is merged: remove the worktree and its local branch (only when nothing is uncommitted).
    public var cleanupAfterMerge: Bool = true
    /// After the PR is merged: archive its sessions.
    public var archiveAfterMerge: Bool = true
    /// The orchestrator's own checkout of the base branch (`_orchestrator`, no branch of its own). Not listed
    /// with the other worktrees.
    public var isOrchestrator: Bool = false
    /// The area of an own feature or a goal's subtask (PLAN, fase 7); nil = *Meerdere onderdelen* of the repo's
    /// project. The orchestrator's checkout has none.
    public var areaId: Int64?
    /// Budget of an own feature in estimated dollars (decision W); nil = the area's or the default. A goal's subtask
    /// has its budget on the task.
    public var budgetUsd: Double?

    public static let databaseTableName = "worktree"

    public init(
        id: Int64? = nil, repoId: Int64, path: String, branch: String, baseBranch: String, baseCommit: String? = nil,
        port: Int?, createdAt: Date = Date(), prNumber: Int? = nil, status: WorktreeState = .active,
        setupState: SetupState = .pending, setupExitCode: Int? = nil, setupLog: String = "",
        setupDuration: Double? = nil, areaId: Int64? = nil
    ) {
        self.id = id
        self.repoId = repoId
        self.path = path
        self.branch = branch
        self.baseBranch = baseBranch
        self.baseCommit = baseCommit
        self.port = port
        self.createdAt = createdAt
        self.prNumber = prNumber
        self.status = status
        self.setupState = setupState
        self.setupExitCode = setupExitCode
        self.setupLog = setupLog
        self.setupDuration = setupDuration
        self.areaId = areaId
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
}

/// App-wide settings; always exactly one row with id 1.
public struct AppSettings: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var id: Int64 = 1
    public var maxParallel: Int = 3
    public var claudePath: String?
    public var theme: ThemeChoice = .system
    public var keepAwake: Bool = true
    public var updateChannel: String = "releases"
    public var sourcePath: String?
    public var notificationsEnabled: Bool = true
    public var defaultEditor: String?
    /// Default parent folder for new repos' worktree folders.
    public var worktreeBaseDir: String = "~/.worktrees"
    /// Permission mode a new session starts with.
    public var defaultPermissionMode: PermissionMode = .acceptEdits
    /// Model of subagents whose call names none (decision Z, `CLAUDE_CODE_SUBAGENT_MODEL`).
    public var subagentModel: ModelChoice = .haiku
    /// *Hulpagents diep*: how many layers of subagents a session may have; deeper `Agent` calls are refused
    /// (decision AA). 2 = a subagent may start one more layer.
    public var maxSubagentDepth: Int = 2
    /// Budget of a new goal and of a new own feature, in estimated dollars (decision W); an area can set its own.
    public var goalBudgetUsd: Double = 25
    public var featureBudgetUsd: Double = 10
    /// Instellingen › Toezicht (decision X).
    public var supervision = SupervisionSettings()
    /// Instellingen › Algemeen, Agents and Meldingen, and the first start (fase 10).
    public var preferences = AppPreferences()

    public static let databaseTableName = "settings"

    public init() {}
}
