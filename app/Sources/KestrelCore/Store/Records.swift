import Foundation
import GRDB

/// The Claude model a session starts with, as the CLI alias (NOTES, *Standaardmodel van Claude Code*). Heaviest first.
public enum ModelChoice: String, Codable, CaseIterable, Sendable, Identifiable {
    case fable, opus, sonnet, haiku

    public var id: String { rawValue }

    /// "Opus", without a version: which version an alias gives is up to the CLI (Besluiten, *Modelversies*).
    public var shortName: String {
        switch self {
        case .fable: "Fable"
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

    /// The name with the version the CLI reported: `claude-opus-5-6[1m]` is "Opus 5.6", and `opus` just "Opus". Nil
    /// for a model that is none of the choices.
    public static func versionedName(cliModel: String?) -> String? {
        guard let model = cliModel?.lowercased(), let choice = ModelChoice(cliModel: model),
              let family = model.range(of: choice.rawValue) else { return nil }
        // "-5-6[1m]" or "-4-5-20251001": the numbers right after the name, without the date.
        let numbers = model[family.upperBound...].prefix { $0 == "-" || $0.isNumber }.split(separator: "-")
            .prefix { $0.count <= 2 }.prefix(2)
        let version = numbers.map { String($0) }.joined(separator: ".")
        return version.isEmpty ? choice.shortName : "\(choice.shortName) \(version)"
    }

    /// This choice with the version of the first reported model that belongs to it, or without one when none does:
    /// a new agent, or one that just switched to this model.
    public func name(reported: String?...) -> String {
        reported.first { ModelChoice(cliModel: $0) == self }.flatMap { Self.versionedName(cliModel: $0) } ?? shortName
    }

    /// Fable costs most, Haiku least.
    public var weight: Int {
        switch self {
        case .fable: 4
        case .opus: 3
        case .sonnet: 2
        case .haiku: 1
        }
    }
}

/// How hard an agent thinks (`--effort`; spec, Besluiten *Effort*). Nil on a session = the default of Claude Code.
public enum EffortLevel: String, Codable, CaseIterable, Sendable, Identifiable {
    case low, medium, high, xhigh, max

    public var id: String { rawValue }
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

/// How a branch takes in the base branch (Besluiten, *Bijwerken met main* and *Rebase*).
public enum UpdateMethod: String, Codable, Sendable, CaseIterable {
    /// `git merge`: a merge commit, the branch's own commits stay as they are.
    case merge
    /// `git rebase`: the branch's commits on top of the base, rewritten.
    case rebase

    public var label: String {
        switch self {
        case .merge: localized("Merge")
        case .rebase: localized("Rebase")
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
    /// No longer used: every new agent gets the model of Instellingen › Agents (Besluiten, *Geen model per repo*). The
    /// column stays, so an older Kestrel can still open the database.
    public var defaultModel: ModelChoice
    /// "Always allow in this repo" rules, passed to sessions with `--allowedTools`.
    public var allowRules: [String]
    /// Nil means not trusted: sessions run without the repo's hooks and MCP servers.
    public var trustedAt: Date?
    /// Fingerprint of what the repo brings along, as the user last approved it. An older Kestrel knows only this one.
    public var trustFingerprint: String?
    public var createdAt: Date
    /// Command for the dev server tab in the terminal, e.g. `npm run dev`; gets `PORT`. Empty: no such tab.
    public var devCommand: String = ""
    /// How *Bijwerken met main* brings a branch up to date, unless you pick the other way (Besluiten, *Bijwerken met
    /// main*). The column `autoUpdate` of the time Kestrel did it by itself stays unused, so an older Kestrel can
    /// still open the database.
    public var updateMethod: UpdateMethod = .merge
    /// The skills *Nalopen* shows, separated by commas; empty for `/code-review` (Besluiten, *Nalopen*).
    public var reviewSkills: String = ""
    /// The fingerprint of every version the user approved since trusting the repo, so approving what one worktree
    /// changed leaves the others trusted (Besluiten, *Vertrouwen opnieuw vragen*). Those of what local settings run are
    /// in it too, starting with `local:`.
    public private(set) var approvedFingerprints: [String] = []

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

    /// Trusts the repo with this version of what it brings along, next to the versions approved before. After trust
    /// was withdrawn it starts from nothing. `local`: what the user's local settings run there.
    public mutating func approve(_ fingerprint: String, local: [String], at date: Date) {
        // `trustFingerprint` too: an older Kestrel approves without adding to the list.
        var approved = isTrusted ? approvedFingerprints + [trustFingerprint].compactMap { $0 } : []
        approved += [fingerprint] + local
        var seen: Set<String> = []
        approvedFingerprints = approved.filter { seen.insert($0).inserted }
        trustFingerprint = fingerprint
        trustedAt = date
    }

    /// Adds a version the user approved under an earlier fingerprint, without changing when they trusted the repo or
    /// what they approved last.
    public mutating func adopt(_ fingerprint: String) {
        guard isTrusted, !approvedFingerprints.contains(fingerprint) else { return }
        approvedFingerprints.append(fingerprint)
    }

    /// Forgets every version the user approved.
    public mutating func withdrawTrust() {
        trustedAt = nil
        trustFingerprint = nil
        approvedFingerprints = []
    }

    /// Whether the user approved this version of what the repo brings along, and everything the local settings run.
    public func hasApproved(_ fingerprint: String, local: [String]) -> Bool {
        isTrusted && (fingerprint == trustFingerprint || approvedFingerprints.contains(fingerprint))
            && local.allSatisfy(approvedFingerprints.contains)
    }

    public var hasDevCommand: Bool { !devCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    public var worktreeRootURL: URL { PathFormatting.url(worktreeRoot) }
    public var portRange: ClosedRange<Int> { portRangeStart...max(portRangeStart, portRangeEnd) }
}

public enum WorktreeState: String, Codable, Sendable {
    case active, prOpen, merged, removed
    /// The repo's own folder, where the project chat runs (Besluiten, *Projectchat*): no agent, never shown as a
    /// worktree, never removed.
    case checkout
}

public enum SetupState: String, Codable, Sendable {
    case pending, running, succeeded, failed, skipped
}

/// A git worktree that Kestrel created for a repo: the worktree of a main agent, or of an agent it delegated to.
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
    /// The main agent's worktree this one split off from; nil = the worktree of a main agent.
    public var parentWorktreeId: Int64?
    /// Name of the agent; empty until it has one (then the branch names it).
    public var name: String = ""
    /// When the main agent merged this branch into its own and reported it done (`finish_agent`).
    public var mergedIntoParentAt: Date?
    /// Of the repo's own folder: the commit and the script its setup last succeeded with (Besluiten, *Project draaien*).
    public var setupStamp: String?

    public static let databaseTableName = "worktree"

    public init(
        id: Int64? = nil, repoId: Int64, path: String, branch: String, baseBranch: String, baseCommit: String? = nil,
        port: Int?, createdAt: Date = Date(), prNumber: Int? = nil, status: WorktreeState = .active,
        setupState: SetupState = .pending, setupExitCode: Int? = nil, setupLog: String = "",
        setupDuration: Double? = nil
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
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }

    /// The repo's own folder for the project chat, not a worktree of an agent.
    public var isCheckout: Bool { status == .checkout }
}

/// App-wide settings; always exactly one row with id 1.
public struct AppSettings: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var id: Int64 = 1
    /// Agents at once (Besluiten, *Grenzen agents*): main and delegated agents, not subagents.
    public var maxParallel: Int = 6
    public var claudePath: String?
    public var theme: ThemeChoice = .system
    public var keepAwake: Bool = true
    /// No longer used: updates only come from releases (Besluiten, *Alleen releases*). The column stays, so an
    /// older version still opens the database.
    public var updateChannel: String = "releases"
    public var sourcePath: String?
    public var notificationsEnabled: Bool = true
    public var defaultEditor: String?
    /// Default parent folder for new repos' worktree folders.
    public var worktreeBaseDir: String = "~/.worktrees"
    /// Instellingen › Toezicht (Besluiten, *Toezicht*).
    public var supervision = SupervisionSettings()
    /// Instellingen › Algemeen, Agents and Meldingen, and the first start (fase 10).
    public var preferences = AppPreferences()

    public static let databaseTableName = "settings"

    public init() {}
}
