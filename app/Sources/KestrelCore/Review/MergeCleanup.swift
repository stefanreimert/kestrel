import Foundation

/// What happens after a pull request is merged (SPEC, "Opruimen na merge"): archive the sessions of its worktree
/// and remove the worktree with its branch, as the worktree asks, and the worktrees of a main agent's delegated
/// agents that are in it. Never with uncommitted changes.
@MainActor
public struct MergeCleanup {
    public let database: AppDatabase
    public let sessions: SessionManager
    public let worktrees: WorktreeService
    public let git: GitService
    /// How long to wait for Claude processes, and what they left running, to stop before removing the folder.
    public var stopTimeout: Duration = .seconds(20)
    /// Called with a worktree's id right before its folder goes: the moment to close what else runs in it (its
    /// terminal tabs), so nothing writes into it while git deletes it.
    public var onRemoving: (@MainActor (Int64) -> Void)?

    public init(database: AppDatabase, sessions: SessionManager, worktrees: WorktreeService, git: GitService) {
        self.database = database
        self.sessions = sessions
        self.worktrees = worktrees
        self.git = git
    }

    /// Returns a note for the user, or nil when there was nothing to do.
    public func run(_ worktree: Worktree, mergedHead: String?) async -> String? {
        // His agents first, while his branch is still there to compare with.
        let agents = worktree.cleanupAfterMerge ? await retireAgents(of: worktree, mergedHead: mergedHead) : nil
        let own = await cleanUp(worktree, mergedHead: mergedHead)
        let note = [own, agents].compactMap { $0 }.joined(separator: " ")
        return note.isEmpty ? nil : note
    }

    /// The delegated agents of a main agent whose pull request was merged (spec, *Hoofdagent en uitbestede agents*,
    /// step 5): those whose branch is in the merged pull request and whose worktree is clean go; the others stay.
    func retireAgents(of main: Worktree, mergedHead: String?) async -> String? {
        guard let id = main.id, main.parentWorktreeId == nil,
              let repo = try? database.repo(id: main.repoId) else { return nil }
        let agents = ((try? database.worktrees(repoId: main.repoId)) ?? [])
            .filter { $0.parentWorktreeId == id && $0.status != .removed }
            .sorted { $0.createdAt < $1.createdAt }
        guard !agents.isEmpty else { return nil }
        var cleanup = AgentCleanup(database: database, sessions: sessions, worktrees: worktrees, git: git)
        cleanup.stopTimeout = stopTimeout
        cleanup.onRemoving = onRemoving
        var removed: [String] = []
        var kept: [String] = []
        for agent in agents {
            do {
                switch try await cleanup.retire(agent, into: mergedHead ?? main.branch, repo: repo) {
                case .removed: removed.append(agent.name)
                case .notMerged: kept.append(localized("\(agent.name) (niet samengevoegd)"))
                case .uncommitted(let count):
                    kept.append(count == 1
                        ? localized("\(agent.name) (1 niet-gecommitte wijziging)")
                        : localized("\(agent.name) (\(count) niet-gecommitte wijzigingen)"))
                }
            } catch {
                kept.append("\(agent.name) (\((error as? LocalizedError)?.errorDescription ?? String(describing: error)))")
            }
        }
        var parts: [String] = []
        if !removed.isEmpty { parts.append(localized("Agents opgeruimd: \(removed.joined(separator: ", ")).")) }
        if !kept.isEmpty { parts.append(localized("Agents die blijven staan: \(kept.joined(separator: ", ")).")) }
        return parts.joined(separator: " ")
    }

    private func cleanUp(_ worktree: Worktree, mergedHead: String?) async -> String? {
        guard let id = worktree.id, worktree.archiveAfterMerge || worktree.cleanupAfterMerge else { return nil }

        // Uncommitted work keeps the worktree, and then its sessions too unless the user asked to archive them. So do
        // files in a folder that is no worktree any more: git cannot say what they are.
        let repo = try? database.repo(id: worktree.repoId)
        var dirty: Int?
        var leftover: String?
        if worktree.cleanupAfterMerge, let repo {
            do {
                try await worktrees.requireNothingToLose(worktree, repo: repo)
            } catch WorktreeError.uncommittedChanges(let count) {
                dirty = count
            } catch let error as WorktreeError {
                leftover = error.errorDescription
            } catch {
                // Git cannot read the folder; the removal below says why.
            }
        }
        let keeps = dirty != nil || leftover != nil
        let archive = worktree.archiveAfterMerge || (worktree.cleanupAfterMerge && !keeps)
        let active = sessions.sessions(worktreeId: id).filter { $0.status != .done }.compactMap(\.id)
        if archive {
            if worktree.cleanupAfterMerge, !keeps { onRemoving?(id) }
            for session in active { sessions.archive(session) }
            let deadline = ContinuousClock.now + stopTimeout
            while active.contains(where: sessions.isStopping), ContinuousClock.now < deadline {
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
        if let leftover { return note(localized("Worktree niet opgeruimd: \(leftover)")) }
        guard let repo, let current = try? database.worktree(id: id) else {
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
