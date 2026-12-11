import Foundation

/// Where the work of a main agent's delegated agents stands, for *Commit en PR…* (spec, *Hoofdagent en uitbestede
/// agents*, step 5): what is already merged into his branch, and a warning for agents that still run or are not
/// merged.
public struct DelegatedWork: Sendable, Equatable, Identifiable {
    public enum State: Sendable, Equatable {
        /// Merged and reported finished: worktree and branch are gone.
        case finished
        /// In his branch, but not reported finished yet.
        case merged
        /// A turn runs, or it waits for the user or in the queue.
        case running
        /// Its branch has commits that are not in his.
        case notMerged

        /// Needs a look before the pull request.
        public var isWarning: Bool { self == .running || self == .notMerged }
    }

    public var worktreeId: Int64
    public var name: String
    public var branch: String
    public var state: State

    public var id: Int64 { worktreeId }

    public init(worktreeId: Int64, name: String, branch: String, state: State) {
        self.worktreeId = worktreeId
        self.name = name
        self.branch = branch
        self.state = state
    }

    /// The delegated agents of `main`, oldest first. Removed ones only when they were reported finished.
    @MainActor
    public static func of(_ main: Worktree, database: AppDatabase, sessions: SessionManager?, git: GitService) async -> [DelegatedWork] {
        guard let mainId = main.id, let repo = try? database.repo(id: main.repoId) else { return [] }
        let agents = ((try? database.delegatedAgents(of: mainId)) ?? [])
            .filter { $0.status != .removed || $0.mergedIntoParentAt != nil }
        var result: [DelegatedWork] = []
        for agent in agents {
            guard let id = agent.id else { continue }
            let state: State
            if agent.status == .removed {
                state = .finished
            } else if sessions?.sessions(worktreeId: id).contains(where: { $0.status == .running || $0.status == .waiting || $0.status == .queued }) == true
                        || sessions?.isWorking(worktreeId: id) == true {
                state = .running
            } else if (try? await git.isAncestor(agent.branch, of: main.branch, in: repo.url)) == true {
                state = .merged
            } else {
                state = .notMerged
            }
            result.append(DelegatedWork(worktreeId: id, name: agent.name, branch: agent.branch, state: state))
        }
        return result
    }
}
