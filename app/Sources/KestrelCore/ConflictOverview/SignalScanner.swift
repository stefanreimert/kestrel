import Foundation

/// Reads what git can see about a repo's worktrees, without tokens (SPEC, "Conflictoverzicht"; PLAN, fase 5 task 2):
/// changed files and overlap, conflicts with the base branch and between worktrees, how far behind each one is, the
/// merge order and numbers that clash.
///
/// Uncommitted work counts: each worktree is read through a snapshot commit of its working tree
/// (`GitService.snapshot`), so the prediction is about the work as it is, not only what was committed. Nothing in
/// a worktree changes.
public struct SignalScanner: Sendable {
    public let git: GitService

    public init(git: GitService) {
        self.git = git
    }

    /// The worktrees the conflict overview looks at: not merged or removed, and still on disk.
    public static func watched(_ worktrees: [Worktree]) -> [Worktree] {
        worktrees.filter {
            ($0.status == .active || $0.status == .prOpen) && $0.id != nil && FileManager.default.fileExists(atPath: $0.path)
        }
    }

    /// `origin/<default>` when it exists, else the local default branch.
    public func baseRef(for repo: Repo) async -> String {
        let remote = "origin/\(repo.defaultBranch)"
        if (try? await git.refExists(remote, in: repo.url)) == true { return remote }
        return repo.defaultBranch
    }

    public func scan(repo: Repo, worktrees: [Worktree], series: [NumberSeries] = [], now: Date = Date()) async -> RepoSignals {
        let base = await baseRef(for: repo)
        var signals = RepoSignals(repoId: repo.id ?? -1, base: base, scannedAt: now)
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

        let candidates = watched.compactMap { w -> (id: Int64, pr: Int)? in
            guard w.status == .prOpen, let id = w.id, let pr = w.prNumber else { return nil }
            return (id, pr)
        }
        signals.mergeOrder = RepoSignals.mergeOrder(of: candidates, worktrees: signals.worktrees, overlaps: signals.overlaps)

        for item in series {
            await scanNumbers(item, base: base, repo: repo.url, snapshots: snapshots, into: &signals)
        }
        return signals
    }

    /// One worktree: its snapshot, changed files, how far behind it is and whether merging the base would conflict.
    private func read(_ worktree: Worktree, base: String, repo: URL) async throws -> (WorktreeSignals, String) {
        guard let head = try await git.commit("HEAD", in: worktree.url),
              let snapshot = try await git.snapshot(worktree.url) else {
            throw GitError(command: "rev-parse HEAD", message: localized("De worktree heeft nog geen commits."))
        }
        let files = try await git.changedFiles(base: base, commit: snapshot, in: worktree.url)
        let behind = try await git.behind(branch: head, base: base, in: worktree.url)
        // Not behind: the base is already in the branch, so merging it cannot conflict.
        let conflicts = behind > 0 ? try await git.mergeTree(base: base, branch: snapshot, in: repo).conflictedFiles : []
        let result = WorktreeSignals(
            worktreeId: worktree.id ?? -1, branch: worktree.branch, files: files,
            hasUncommittedChanges: snapshot != head, behind: behind, baseConflicts: conflicts)
        return (result, snapshot)
    }

    // MARK: Numbers

    /// A number that a worktree added (it is not in its merge base) and that the base branch or another worktree
    /// uses with another title.
    private func scanNumbers(_ series: NumberSeries, base: String, repo: URL, snapshots: [Int64: String],
                             into signals: inout RepoSignals) async {
        guard let pattern = try? NSRegularExpression(pattern: series.pattern) else {
            signals.seriesProblems[series.name] = localized("Het patroon is geen geldige reguliere expressie.")
            return
        }
        let baseItems = await items(series, at: base, pattern: pattern, repo: repo)
        var added: [(id: Int64, items: [String: String])] = []
        var labels = baseItems.labels
        for worktree in signals.worktrees {
            guard let snapshot = snapshots[worktree.worktreeId] else { continue }
            let mine = await items(series, at: snapshot, pattern: pattern, repo: repo)
            var before = NumberedItems()
            if let mergeBase = try? await git.mergeBase(base, snapshot, in: repo) {
                before = await items(series, at: mergeBase, pattern: pattern, repo: repo)
            }
            let new = mine.titles.filter { before.titles[$0.key] == nil }
            guard !new.isEmpty else { continue }
            labels.merge(mine.labels) { old, _ in old }
            added.append((worktree.worktreeId, new))
            for (number, title) in new.sorted(by: { $0.key.localizedStandardCompare($1.key) == .orderedAscending }) {
                if let other = baseItems.titles[number], !NumberedItems.sameTitle(title, other) {
                    signals.numbers.append(NumberClash(series: series.name, number: number, label: labels[number],
                                                       worktreeId: worktree.worktreeId, title: title, other: .base,
                                                       otherTitle: other))
                }
            }
        }
        for (index, a) in added.enumerated() {
            for b in added.dropFirst(index + 1) {
                for (number, title) in a.items.sorted(by: { $0.key.localizedStandardCompare($1.key) == .orderedAscending }) {
                    guard let other = b.items[number], !NumberedItems.sameTitle(title, other) else { continue }
                    signals.numbers.append(NumberClash(series: series.name, number: number, label: labels[number],
                                                       worktreeId: a.id, title: title, other: .worktree(b.id),
                                                       otherTitle: other))
                }
            }
        }
    }

    private func items(_ series: NumberSeries, at ref: String, pattern: NSRegularExpression, repo: URL) async -> NumberedItems {
        if series.isFolder {
            let names = (try? await git.fileNames(in: series.path, at: ref, in: repo)) ?? []
            return NumberedItems.parse(fileNames: names, pattern: pattern)
        }
        guard let text = try? await git.show(series.path, at: ref, in: repo) else { return NumberedItems() }
        return NumberedItems.parse(lines: text, pattern: pattern)
    }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
