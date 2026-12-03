import Foundation

/// What happens after a pull request is merged (SPEC, "Opruimen na merge"): archive the sessions of its worktree
/// and remove the worktree with its branch, as the worktree asks. Never with uncommitted changes.
@MainActor
public struct MergeCleanup {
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

    /// Returns a note for the user, or nil when there was nothing to do.
    public func run(_ worktree: Worktree, mergedHead: String?) async -> String? {
        guard let id = worktree.id, worktree.archiveAfterMerge || worktree.cleanupAfterMerge else { return nil }

        // Uncommitted work keeps the worktree, and then its sessions too unless the user asked to archive them.
        var dirty: Int?
        if worktree.cleanupAfterMerge, FileManager.default.fileExists(atPath: worktree.path),
           let status = try? await git.status(worktree.url, compareRef: nil), !status.isClean {
            dirty = status.changedFiles
        }
        let archive = worktree.archiveAfterMerge || (worktree.cleanupAfterMerge && dirty == nil)
        let active = sessions.sessions(worktreeId: id).filter { $0.status != .done }.compactMap(\.id)
        if archive {
            for session in active { sessions.archive(session) }
            let deadline = ContinuousClock.now + stopTimeout
            while active.contains(where: { sessions.runtime($0)?.hasProcess == true }), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(100))
            }
        }
        let archived = archive && !active.isEmpty
            ? (active.count == 1 ? localized("Sessie gearchiveerd.") : localized("\(active.count) sessies gearchiveerd.")) : nil
        func note(_ text: String) -> String { [archived, text].compactMap { $0 }.joined(separator: " ") }

        guard worktree.cleanupAfterMerge else { return archived }
        if let dirty {
            return note(dirty == 1
                ? localized("Worktree niet opgeruimd: er is 1 niet-gecommitte wijziging. Kestrel gooit geen werk weg.")
                : localized("Worktree niet opgeruimd: er zijn \(dirty) niet-gecommitte wijzigingen. Kestrel gooit geen werk weg."))
        }
        guard let repo = try? database.repo(id: worktree.repoId), let current = try? database.worktree(id: id) else {
            return note(localized("Opruimen mislukt: de repo is niet gevonden."))
        }
        do {
            let result = try await worktrees.remove(current, repo: repo, mergedHead: mergedHead)
            return note(result.branchDeleted
                ? localized("Worktree en branch \(worktree.branch) opgeruimd.")
                : localized("Worktree opgeruimd; branch \(worktree.branch) bewaard, want git ziet hem niet als gemerged."))
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            return note(localized("Opruimen mislukt: \(message)"))
        }
    }
}
