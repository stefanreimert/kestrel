import Foundation

/// What the conflict overview sees in one worktree (SPEC, "Conflictoverzicht": "Wat het ziet").
public struct WorktreeSignals: Sendable, Equatable, Identifiable {
    public var worktreeId: Int64
    public var branch: String
    /// Changed against the merge base with the base branch, uncommitted work and new files included (the diff).
    public var files: [ChangedFile]
    public var hasUncommittedChanges: Bool
    /// Commits on the base branch that the branch does not have.
    public var behind: Int
    /// Files that would conflict when the base branch is merged in (the work as it is now, uncommitted included).
    public var baseConflicts: [String]
    /// The worktree could not be read.
    public var error: String?

    public var id: Int64 { worktreeId }
    public var additions: Int { files.reduce(0) { $0 + $1.additions } }
    public var deletions: Int { files.reduce(0) { $0 + $1.deletions } }
    public var paths: Set<String> { Set(files.map(\.path)) }

    public init(worktreeId: Int64, branch: String, files: [ChangedFile] = [], hasUncommittedChanges: Bool = false,
                behind: Int = 0, baseConflicts: [String] = [], error: String? = nil) {
        self.worktreeId = worktreeId
        self.branch = branch
        self.files = files
        self.hasUncommittedChanges = hasUncommittedChanges
        self.behind = behind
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

/// A number that a branch uses for something else than the base branch or another branch does.
public struct NumberClash: Sendable, Equatable {
    public enum Other: Sendable, Equatable, Hashable {
        case base
        case worktree(Int64)
    }

    public var series: String
    public var number: String
    /// How the number is written, such as `B-14`.
    public var label: String
    public var worktreeId: Int64
    public var title: String
    public var other: Other
    public var otherTitle: String

    public init(series: String, number: String, label: String? = nil, worktreeId: Int64, title: String, other: Other,
                otherTitle: String) {
        self.series = series
        self.number = number
        self.label = label ?? number
        self.worktreeId = worktreeId
        self.title = title
        self.other = other
        self.otherTitle = otherTitle
    }

    /// Whether `id` is one of the two sides.
    public func involves(_ id: Int64) -> Bool {
        worktreeId == id || other == .worktree(id)
    }
}

/// A conflict the conflict overview has seen, to notify once per new one (PLAN, besluit H).
public enum ConflictKey: Sendable, Hashable {
    case base(worktreeId: Int64)
    case pair(Int64, Int64)
}

/// The conflict overview's view of a repo. Kept in memory, not in the database.
public struct RepoSignals: Sendable, Equatable {
    public var repoId: Int64
    /// The ref everything is compared with, such as `origin/main`.
    public var base: String
    public var scannedAt: Date
    public var worktrees: [WorktreeSignals]
    /// Pairs of worktrees that change the same files.
    public var overlaps: [WorktreeOverlap]
    public var numbers: [NumberClash]
    /// Series whose file or pattern could not be read, with the reason.
    public var seriesProblems: [String: String]
    /// Worktrees with an open pull request, in the suggested merge order.
    public var mergeOrder: [Int64]

    public init(repoId: Int64, base: String, scannedAt: Date = Date(), worktrees: [WorktreeSignals] = [],
                overlaps: [WorktreeOverlap] = [], numbers: [NumberClash] = [], seriesProblems: [String: String] = [:],
                mergeOrder: [Int64] = []) {
        self.repoId = repoId
        self.base = base
        self.scannedAt = scannedAt
        self.worktrees = worktrees
        self.overlaps = overlaps
        self.numbers = numbers
        self.seriesProblems = seriesProblems
        self.mergeOrder = mergeOrder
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

    public func numbers(of id: Int64) -> [NumberClash] {
        numbers.filter { $0.involves(id) }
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

    /// What deserves attention in the sidebar: worktrees with a conflict plus numbers that clash.
    public var attentionCount: Int {
        worktrees.filter { hasConflict($0.worktreeId) }.count + numbers.count
    }

    /// Merge order (SPEC: "de PR die met de minste andere worktrees botst eerst"): first the ones that do not
    /// conflict with the base branch, then by how many other worktrees they conflict with, then how far behind, then
    /// the pull request number.
    static func mergeOrder(of candidates: [(id: Int64, pr: Int)], worktrees: [WorktreeSignals], overlaps: [WorktreeOverlap]) -> [Int64] {
        func key(_ c: (id: Int64, pr: Int)) -> (Int, Int, Int, Int) {
            let signals = worktrees.first { $0.worktreeId == c.id }
            let pairConflicts = overlaps.filter { ($0.first == c.id || $0.second == c.id) && !$0.conflicts.isEmpty }.count
            return ((signals?.baseConflicts.isEmpty ?? true) ? 0 : 1, pairConflicts, signals?.behind ?? 0, c.pr)
        }
        return candidates.sorted { key($0) < key($1) }.map(\.id)
    }
}
