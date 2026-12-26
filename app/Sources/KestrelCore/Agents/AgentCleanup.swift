import Foundation

/// Removes an agent: a delegated agent once its work is in its main agent's branch (spec, *Hoofdagent en
/// uitbestede agents*, steps 4 and 5), after `finish_agent` and after the main agent's pull request was merged; and
/// any agent the user removes with *Verwijderen…* (Besluiten, *Agent verwijderen*).
@MainActor
public struct AgentCleanup {
    public enum Outcome: Sendable, Equatable {
        /// Sessions archived, worktree and branch removed.
        case removed
        /// The branch has commits that are not in the target.
        case notMerged
        /// The worktree has this many uncommitted changes.
        case uncommitted(Int)
    }

    /// What *Verwijderen…* of an agent throws away, for its confirmation.
    public struct Removal: Sendable, Equatable {
        /// Commits that only its branch has; nil when git cannot tell.
        public var lostCommits: Int?
        /// Uncommitted changes in its worktree. With any, they go only after a second confirmation.
        public var uncommitted: Int
        /// Its folder is no worktree any more (a removal that failed halfway): `uncommitted` counts the files in it.
        public var isLeftover: Bool

        public init(lostCommits: Int?, uncommitted: Int, isLeftover: Bool = false) {
            self.lostCommits = lostCommits
            self.uncommitted = uncommitted
            self.isLeftover = isLeftover
        }
    }

    public enum RemovalError: Error, LocalizedError, Equatable {
        /// A session of the agent is in a turn or waits for you.
        case busy

        public var errorDescription: String? {
            switch self {
            case .busy: localized("De agent is nog bezig. Onderbreek of stop hem eerst.")
            }
        }
    }

    public let database: AppDatabase
    public let sessions: SessionManager
    public let worktrees: WorktreeService
    public let git: GitService
    /// How long to wait for Claude processes, and what they left running, to stop before removing the folder.
    public var stopTimeout: Duration = .seconds(20)
    /// Called with the worktree's id right before its sessions stop and its folder goes, once nothing holds the
    /// removal back: the moment to close what else runs in the folder (its terminal tabs), so nothing writes into it
    /// while git deletes it.
    public var onRemoving: (@MainActor (Int64) -> Void)?

    public init(database: AppDatabase, sessions: SessionManager, worktrees: WorktreeService, git: GitService) {
        self.database = database
        self.sessions = sessions
        self.worktrees = worktrees
        self.git = git
    }

    /// Checks that `agent`'s branch is in `target` (a branch or commit) and its worktree is clean, then archives its
    /// sessions and removes worktree and branch. Throws when git fails.
    public func retire(_ agent: Worktree, into target: String, repo: Repo) async throws -> Outcome {
        // The commit that is checked; the branch only goes while it is still there, so a commit the agent makes
        // after this check is never lost.
        guard let id = agent.id, let head = try await git.commit(agent.branch, in: repo.url),
              try await git.isAncestor(head, of: target, in: repo.url) else { return .notMerged }
        do {
            try await worktrees.requireNothingToLose(agent, repo: repo)
        } catch WorktreeError.uncommittedChanges(let count) {
            return .uncommitted(count)
        } catch WorktreeError.leftoverFiles(let count, _) {
            return .uncommitted(count)
        }
        await archiveSessions(worktreeId: id)
        var finished = (try? database.worktree(id: id)) ?? agent
        finished.mergedIntoParentAt = finished.mergedIntoParentAt ?? Date()
        try database.update(finished)
        // The branch is in the target, not necessarily in main: it may go at the commit that was checked.
        try await worktrees.remove(finished, repo: repo, mergedHead: head)
        return .removed
    }

    /// For the confirmation of *Verwijderen…*: the commits only `agent`'s branch has, and its uncommitted changes.
    public func removal(of agent: Worktree, repo: Repo) async -> Removal {
        let lost = try? await git.commitsOnlyOn(agent.branch, in: repo.url)
        switch try? await worktrees.folder(of: agent, repo: repo) {
        case .worktree:
            let status = try? await git.status(agent.url, compareRef: nil)
            return Removal(lostCommits: lost, uncommitted: status?.changedFiles ?? 0)
        case .leftover(let files):
            return Removal(lostCommits: lost, uncommitted: files, isLeftover: true)
        case .missing, nil:
            return Removal(lostCommits: lost, uncommitted: 0)
        }
    }

    /// *Verwijderen…* of an agent, after the user confirmed (Besluiten, *Agent verwijderen*): archives its sessions,
    /// then removes its worktree and its branch, merged or not, except the repo's default branch. Uncommitted changes
    /// stop it before anything is touched, unless `discardingChanges`: the user confirmed a second time that they go
    /// too. Refuses while a session of the agent is in a turn or waits for you.
    @discardableResult
    public func remove(_ agent: Worktree, repo: Repo, discardingChanges: Bool = false) async throws -> RemovalResult {
        try await take(agent, repo: repo, discardingChanges: discardingChanges, mergedHead: nil, evenIfUnmerged: true)
    }

    /// *Opruimen* of merged work (and its *Toch weggooien*, with `discardingChanges`): as `remove`, but the branch
    /// only goes when it is merged, or when its tip is `mergedHead`, the head of the pull request GitHub merged.
    @discardableResult
    public func cleanUp(
        _ worktree: Worktree, repo: Repo, mergedHead: String? = nil, discardingChanges: Bool = false
    ) async throws -> RemovalResult {
        try await take(worktree, repo: repo, discardingChanges: discardingChanges, mergedHead: mergedHead, evenIfUnmerged: false)
    }

    private func take(
        _ agent: Worktree, repo: Repo, discardingChanges: Bool, mergedHead: String?, evenIfUnmerged: Bool
    ) async throws -> RemovalResult {
        guard let id = agent.id else { return RemovalResult(branchDeleted: false) }
        // Already gone, by a click before this one: its path may by now be another agent's.
        if let record = try? database.worktree(id: id), record.status == .removed {
            let branchStays = (try? await git.branchExists(record.branch, in: repo.url)) ?? true
            return RemovalResult(branchDeleted: !branchStays)
        }
        if sessions.sessions(worktreeId: id).contains(where: { $0.status.isActive }) { throw RemovalError.busy }
        if !discardingChanges { try await worktrees.requireNothingToLose(agent, repo: repo) }
        await archiveSessions(worktreeId: id)
        let current = (try? database.worktree(id: id)) ?? agent
        return discardingChanges
            ? try await worktrees.removeDiscardingChanges(current, repo: repo, mergedHead: mergedHead, evenIfUnmerged: evenIfUnmerged)
            : try await worktrees.remove(current, repo: repo, mergedHead: mergedHead, evenIfUnmerged: evenIfUnmerged)
    }

    /// Archives the sessions of a worktree that are not done, and waits up to `stopTimeout` for their processes
    /// and what those left running.
    private func archiveSessions(worktreeId: Int64) async {
        onRemoving?(worktreeId)
        let open = sessions.sessions(worktreeId: worktreeId).filter { $0.status != .done }.compactMap(\.id)
        for session in open { sessions.archive(session) }
        let deadline = ContinuousClock.now + stopTimeout
        while open.contains(where: sessions.isStopping), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }
}
