import Foundation
import KestrelCore

/// Where *Starten* of a dev server is, while it is not running yet.
enum DevServerStart: Equatable {
    /// Claude reads the project for the command.
    case searching
    /// No command: the project has no dev server, or Claude could not answer.
    case failed(String)
}

extension AppModel {
    /// *Starten* of the dev server of a worktree (Besluiten, *Dev-server per worktree*): the repo's dev command, or
    /// without one the command a short Claude run on Haiku finds in the worktree, which the repo then keeps. It runs
    /// in a terminal tab of the worktree, on its own port when that is free and else on another free one.
    func startDevServer(_ worktree: Worktree) {
        guard let id = worktree.id, devServerStarts[id] != .searching else { return }
        if let running = terminals.tabs(for: id).first(where: { $0.kind == .devServer && !$0.exited }) {
            terminals.selected[id] = running.id
            return
        }
        devServerStarts[id] = nil
        guard let repo = repo(id: worktree.repoId), let repoId = repo.id else { return }
        if !repo.devCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            openDevServer(worktreeId: id, repo: repo, changed: false)
            return
        }
        guard let claudeURL = ClaudeCLI.locate(override: settings.claudePath) else {
            devServerStarts[id] = .failed(String(localized: "Kestrel vindt de claude-CLI niet."))
            return
        }
        devServerStarts[id] = .searching
        Task {
            do {
                let answer = try await DevCommandFinder(claude: claudeURL).find(in: worktree.url)
                keepCost(of: answer, worktreeId: id)
                guard let command = answer.command else {
                    devServerStarts[id] = .failed(answer.reason.isEmpty
                        ? String(localized: "Claude vond geen dev-server in dit project.") : answer.reason)
                    return
                }
                // The repo may have changed while Claude looked; only its command is new.
                guard var current = self.repo(id: repoId) else { return }
                current.devCommand = command
                try database?.update(current)
                devServerStarts[id] = nil
                openDevServer(worktreeId: id, repo: current, changed: true)
                show(String(localized: "Startcommando gevonden: \(command)"))
            } catch {
                devServerStarts[id] = .failed(error.localizedDescription)
            }
        }
    }

    /// Opens the dev-server tab with the repo's command, on a free port that the worktree then keeps.
    private func openDevServer(worktreeId id: Int64, repo: Repo, changed: Bool) {
        guard var worktree = worktree(id: id) else { return }
        var changed = changed
        let taken = (try? database?.takenPorts()) ?? []
        if let port = PortAllocator().portToStart(current: worktree.port, in: repo.portRange, taken: taken),
           port != worktree.port {
            worktree.port = port
            do {
                try database?.update(worktree)
                changed = true
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        if changed { reload() }
        terminals.open(.devServer, worktree: worktree, repo: repo)
    }

    /// What the search cost goes to the agent of the worktree, like its own turns (decision V).
    private func keepCost(of answer: DevCommandFinder.Answer, worktreeId: Int64) {
        guard !answer.costs.isEmpty, let session = openSessions(worktreeId: worktreeId).first ?? sessions?.sessions(worktreeId: worktreeId).last,
              let sessionId = session.id else { return }
        try? database?.insert(answer.costs.map { TurnCostRecord(sessionId: sessionId, share: $0) })
        refreshCosts()
    }
}
