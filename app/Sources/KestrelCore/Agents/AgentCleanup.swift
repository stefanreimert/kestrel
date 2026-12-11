import Foundation

/// Removes a delegated agent once its work is in its main agent's branch (spec, *Hoofdagent en uitbestede agents*,
/// steps 4 and 5): after `finish_agent`, and after the main agent's pull request was merged. Only when its branch
/// is in `target` and its worktree is clean; otherwise it stays, and nothing is touched.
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

    public let database: AppDatabase
    public let sessions: SessionManager
    public let worktrees: WorktreeService
    public let git: GitService
    /// How long to wait for Claude processes to stop before removing the folder.
    public var stopTimeout: Duration = .seconds(20)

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
        if FileManager.default.fileExists(atPath: agent.path) {
            let status = try await git.status(agent.url, compareRef: nil)
            guard status.isClean else { return .uncommitted(status.changedFiles) }
        }
        let open = sessions.sessions(worktreeId: id).filter { $0.status != .done }.compactMap(\.id)
        for session in open { sessions.archive(session) }
        let deadline = ContinuousClock.now + stopTimeout
        while open.contains(where: { sessions.runtime($0)?.hasProcess == true }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(100))
        }
        var finished = (try? database.worktree(id: id)) ?? agent
        finished.mergedIntoParentAt = finished.mergedIntoParentAt ?? Date()
        try database.update(finished)
        // The branch is in the target, not necessarily in main: it may go at the commit that was checked.
        try await worktrees.remove(finished, repo: repo, mergedHead: head)
        return .removed
    }
}
