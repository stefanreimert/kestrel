import Foundation

/// What the checks see in one worktree (PLAN, fase 5).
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
    public var paths: Set<String> { Set(files.map(\.path)) }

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

/// Two worktrees that change the same files, and the files where their work would conflict.
public struct WorktreeOverlap: Sendable, Equatable {
    /// The lower id first.
    public var first: Int64
    public var second: Int64
    public var files: [String]
    public var conflicts: [String]

    public init(first: Int64, second: Int64, files: [String], conflicts: [String] = []) {
        self.first = min(first, second)
        self.second = max(first, second)
        self.files = files
        self.conflicts = conflicts
    }

    public func other(than id: Int64) -> Int64? {
        id == first ? second : (id == second ? first : nil)
    }
}

/// A conflict that was seen, to notify once per new one (PLAN, besluit H).
public enum ConflictKey: Sendable, Hashable {
    case base(worktreeId: Int64)
    case pair(Int64, Int64)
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
    /// Pairs of worktrees that change the same files.
    public var overlaps: [WorktreeOverlap]

    public init(repoId: Int64, base: String, baseCommit: String? = nil, scannedAt: Date = Date(),
                worktrees: [WorktreeSignals] = [], overlaps: [WorktreeOverlap] = []) {
        self.repoId = repoId
        self.base = base
        self.baseCommit = baseCommit
        self.scannedAt = scannedAt
        self.worktrees = worktrees
        self.overlaps = overlaps
    }

    /// The base branch without the remote, such as `main` for `origin/main`: short enough for a label.
    public var baseName: String {
        base.hasPrefix("origin/") ? String(base.dropFirst("origin/".count)) : base
    }

    public func worktree(_ id: Int64) -> WorktreeSignals? {
        worktrees.first { $0.worktreeId == id }
    }

    /// The pairs `id` is part of.
    public func overlaps(of id: Int64) -> [WorktreeOverlap] {
        overlaps.filter { $0.first == id || $0.second == id }
    }

    /// Every conflict there is now.
    public var conflictKeys: Set<ConflictKey> {
        var keys = Set(worktrees.filter { !$0.baseConflicts.isEmpty }.map { ConflictKey.base(worktreeId: $0.worktreeId) })
        for pair in overlaps where !pair.conflicts.isEmpty { keys.insert(.pair(pair.first, pair.second)) }
        return keys
    }

    /// Whether the worktree conflicts with the base branch or another worktree.
    public func hasConflict(_ id: Int64) -> Bool {
        !(worktree(id)?.baseConflicts.isEmpty ?? true) || overlaps(of: id).contains { !$0.conflicts.isEmpty }
    }

    /// What deserves attention in the sidebar: worktrees with a conflict.
    public var attentionCount: Int {
        worktrees.filter { hasConflict($0.worktreeId) }.count
    }
}
