import Foundation

/// Reads what git can see about a repo's worktrees, without tokens (PLAN, fase 5 task 2): changed files and overlap,
/// conflicts with the base branch and between worktrees, and how far behind each one is.
///
/// Uncommitted work counts: each worktree is read through a snapshot commit of its working tree
/// (`GitService.snapshot`), so the prediction is about the work as it is, not only what was committed. Nothing in
/// a worktree changes.
public struct SignalScanner: Sendable {
    public let git: GitService

    public init(git: GitService) {
        self.git = git
    }

    /// The worktrees that are checked: not merged or removed, and still on disk.
    public static func watched(_ worktrees: [Worktree]) -> [Worktree] {
        worktrees.filter {
            ($0.status == .active || $0.status == .prOpen) && $0.id != nil
                && FileManager.default.fileExists(atPath: $0.path)
        }
    }

    /// `origin/<default>` when it exists, else the local default branch.
    public func baseRef(for repo: Repo) async -> String {
        let remote = "origin/\(repo.defaultBranch)"
        if (try? await git.refExists(remote, in: repo.url)) == true { return remote }
        return repo.defaultBranch
    }

    public func scan(repo: Repo, worktrees: [Worktree], now: Date = Date()) async -> RepoSignals {
        let base = await baseRef(for: repo)
        let baseCommit = try? await git.commit(base, in: repo.url)
        var signals = RepoSignals(repoId: repo.id ?? -1, base: base, baseCommit: baseCommit, scannedAt: now)
        var snapshots: [Int64: String] = [:]
        let watched = Self.watched(worktrees)

        for worktree in watched {
            guard let id = worktree.id else { continue }
            do {
                let (result, snapshot) = try await read(worktree, base: base, repo: repo.url)
                signals.worktrees.append(result)
                snapshots[id] = snapshot
            } catch {
                signals.worktrees.append(WorktreeSignals(worktreeId: id, branch: worktree.branch, error: Self.message(error)))
            }
        }

        // Pairs that change the same files, and whether their work conflicts there.
        let readable = signals.worktrees.filter { snapshots[$0.worktreeId] != nil }
        for (index, a) in readable.enumerated() {
            for b in readable.dropFirst(index + 1) {
                let shared = a.paths.intersection(b.paths)
                guard !shared.isEmpty, let snapA = snapshots[a.worktreeId], let snapB = snapshots[b.worktreeId] else { continue }
                // Conflicts elsewhere come from the base branch; those are reported per worktree.
                let conflicts = (try? await git.mergeTree(base: snapA, branch: snapB, in: repo.url).conflictedFiles)?
                    .filter(shared.contains) ?? []
                signals.overlaps.append(WorktreeOverlap(first: a.worktreeId, second: b.worktreeId,
                                                        files: shared.sorted(), conflicts: conflicts))
            }
        }
        return signals
    }

    /// One worktree: its snapshot, changed files, how far behind and ahead it is, which of its files the base changed
    /// since, and whether merging the base would conflict.
    private func read(_ worktree: Worktree, base: String, repo: URL) async throws -> (WorktreeSignals, String) {
        guard let head = try await git.commit("HEAD", in: worktree.url),
              let snapshot = try await git.snapshot(worktree.url) else {
            throw GitError(command: "rev-parse HEAD", message: localized("De worktree heeft nog geen commits."))
        }
        let files = try await git.changedFiles(base: base, commit: snapshot, in: worktree.url)
        let behind = try await git.behind(branch: head, base: base, in: worktree.url)
        let ahead = try await git.ahead(branch: head, base: base, in: worktree.url)
        var touches: [String] = []
        var conflicts: [String] = []
        // Not behind: the base is already in the branch, so it touches nothing new and merging it cannot conflict.
        if behind > 0 {
            let paths = Set(files.map(\.path))
            touches = try await git.changedFiles(base: head, commit: base, in: worktree.url).map(\.path)
                .filter(paths.contains).sorted()
            conflicts = try await git.mergeTree(base: base, branch: snapshot, in: repo).conflictedFiles
        }
        let result = WorktreeSignals(
            worktreeId: worktree.id ?? -1, branch: worktree.branch, files: files, hasUncommittedChanges: snapshot != head,
            behind: behind, ahead: ahead, baseTouches: Array(Set(touches)).sorted(), baseConflicts: conflicts)
        return (result, snapshot)
    }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
