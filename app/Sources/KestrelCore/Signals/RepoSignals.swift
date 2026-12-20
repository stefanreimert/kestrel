import Foundation

/// What the checks see in one worktree (Besluiten, *Overzicht van worktrees*).
public struct WorktreeSignals: Sendable, Equatable, Identifiable {
    public var worktreeId: Int64
    public var branch: String
    /// Changed against the merge base with the base branch, uncommitted work and new files included (the diff).
    public var files: [ChangedFile]
    public var hasUncommittedChanges: Bool
    /// Commits on the base branch that the branch does not have.
    public var behind: Int
    /// Commits on the branch that the base branch does not have: what a rebase rewrites.
    public var ahead: Int
    /// Files of this branch's work that the base branch changed since they parted, sorted: "raakt CHANGELOG.md".
    public var baseTouches: [String]
    /// Files that would conflict when the base branch is merged in (the work as it is now, uncommitted included).
    public var baseConflicts: [String]
    /// The worktree could not be read.
    public var error: String?

    public var id: Int64 { worktreeId }
    public var additions: Int { files.reduce(0) { $0 + $1.additions } }
    public var deletions: Int { files.reduce(0) { $0 + $1.deletions } }

    public init(worktreeId: Int64, branch: String, files: [ChangedFile] = [], hasUncommittedChanges: Bool = false,
                behind: Int = 0, ahead: Int = 0, baseTouches: [String] = [], baseConflicts: [String] = [],
                error: String? = nil) {
        self.worktreeId = worktreeId
        self.branch = branch
        self.files = files
        self.hasUncommittedChanges = hasUncommittedChanges
        self.behind = behind
        self.ahead = ahead
        self.baseTouches = baseTouches
        self.baseConflicts = baseConflicts
        self.error = error
    }
}

/// What the checks see in a repo. Kept in memory, not in the database.
public struct RepoSignals: Sendable, Equatable {
    public var repoId: Int64
    /// The ref everything is compared with, such as `origin/main`.
    public var base: String
    /// The commit `base` pointed at during the scan; nil when it could not be read.
    public var baseCommit: String?
    public var scannedAt: Date
    public var worktrees: [WorktreeSignals]

    public init(repoId: Int64, base: String, baseCommit: String? = nil, scannedAt: Date = Date(),
                worktrees: [WorktreeSignals] = []) {
        self.repoId = repoId
        self.base = base
        self.baseCommit = baseCommit
        self.scannedAt = scannedAt
        self.worktrees = worktrees
    }

    /// The base branch without the remote, such as `main` for `origin/main`: short enough for a label.
    public var baseName: String {
        base.hasPrefix("origin/") ? String(base.dropFirst("origin/".count)) : base
    }

    public func worktree(_ id: Int64) -> WorktreeSignals? {
        worktrees.first { $0.worktreeId == id }
    }

    /// The worktrees that conflict with the base branch now. Conflicts between two branches are not looked at: you see
    /// them when the first one is in main (Besluiten, *Conflicten alleen met main*).
    public var conflicts: Set<Int64> {
        Set(worktrees.filter { !$0.baseConflicts.isEmpty }.map(\.worktreeId))
    }
}
