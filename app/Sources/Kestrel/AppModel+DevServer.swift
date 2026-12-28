import Foundation
import KestrelCore

/// Where *Starten* of a dev server is, while it is not running yet.
enum DevServerStart: Equatable {
    /// Claude reads the project for the command.
    case searching
    /// Claude found this command in a worktree that is not trusted: the user looks at it first.
    case confirm(String)
    /// No command: the project has no dev server, or Claude could not answer.
    case failed(String)
}

extension AppModel {
    /// *Starten* of the dev server of a worktree (Besluiten, *Dev-server per worktree*): the repo's dev command, or
    /// without one the command a short Claude run on Haiku finds in the worktree, which the repo then keeps. It runs
    /// in a terminal tab of the worktree, on its own port when that is free and else on another free one. In a
    /// worktree that is not trusted, the found command waits for `confirmDevServer`.
    func startDevServer(_ worktree: Worktree) {
        guard let id = worktree.id, !devServerWaits(worktree) else { return }
        if let tab = terminals.devServer(for: id) {
            guard tab.devServer.state == .stopped else {
                terminals.selected[id] = tab.id
                return
            }
            // Its command ended: begin anew, with the command and the port as they are now.
            terminals.close(tab)
        }
        devServerStarts[id] = nil
        guard let repo = repo(id: worktree.repoId), let repoId = repo.id else { return }
        if repo.hasDevCommand {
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
                guard let current = self.repo(id: repoId) else {
                    devServerStarts[id] = nil
                    return
                }
                // Filled in while Claude looked, e.g. in the repo settings: that one goes first.
                if current.hasDevCommand {
                    devServerStarts[id] = nil
                    openDevServer(worktreeId: id, repo: current, changed: false)
                    return
                }
                switch answer.next(trust: TrustScanner().trustState(of: current, at: worktree.url)) {
                case .start(let command):
                    keepAndStart(command, worktreeId: id, repo: current)
                    show(String(localized: "Startcommando gevonden: \(command)"))
                case .confirm(let command):
                    devServerStarts[id] = .confirm(command)
                case .noDevServer(let reason):
                    devServerStarts[id] = .failed(
                        reason.isEmpty ? String(localized: "Claude vond geen dev-server in dit project.") : reason)
                }
            } catch {
                devServerStarts[id] = .failed(error.localizedDescription)
            }
        }
    }

    /// What *Starten* waits for or ran into. A command to confirm is out of date once the repo has one.
    func devServerStart(_ worktree: Worktree) -> DevServerStart? {
        guard let start = devServerStarts[worktree.id ?? -1] else { return nil }
        if case .confirm = start, repo(id: worktree.repoId)?.hasDevCommand == true { return nil }
        return start
    }

    /// Claude still looks, or its command waits for the user: no second *Starten*.
    func devServerWaits(_ worktree: Worktree) -> Bool {
        switch devServerStart(worktree) {
        case .searching, .confirm: true
        case .failed, nil: false
        }
    }

    /// *Starten* under the command the user looked at.
    func confirmDevServer(_ worktree: Worktree, command: String) {
        guard let id = worktree.id, devServerStart(worktree) == .confirm(command),
              let repo = repo(id: worktree.repoId) else { return }
        keepAndStart(command, worktreeId: id, repo: repo)
    }

    /// *Annuleren*: nothing runs and nothing is kept.
    func cancelDevServer(_ worktree: Worktree) {
        guard let id = worktree.id else { return }
        devServerStarts[id] = nil
    }

    private func keepAndStart(_ command: String, worktreeId id: Int64, repo: Repo) {
        var repo = repo
        repo.devCommand = command
        do {
            try database?.update(repo)
            devServerStarts[id] = nil
            openDevServer(worktreeId: id, repo: repo, changed: true)
        } catch {
            devServerStarts[id] = .failed(error.localizedDescription)
        }
    }

    /// Opens the dev-server tab with the repo's command, on a free port that the worktree then keeps.
    private func openDevServer(worktreeId id: Int64, repo: Repo, changed: Bool) {
        // The repo's own folder (*Project draaien*) is not among the worktrees.
        guard var worktree = worktree(id: id) ?? (try? database?.worktree(id: id)) else { return }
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

    /// What the search cost goes to the agent of the worktree, like its own turns (Besluiten, *Kosten*).
    private func keepCost(of answer: DevCommandFinder.Answer, worktreeId: Int64) {
        guard !answer.costs.isEmpty, let session = openSessions(worktreeId: worktreeId).first ?? sessions?.sessions(worktreeId: worktreeId).last,
              let sessionId = session.id else { return }
        try? database?.insert(answer.costs.map { TurnCostRecord(sessionId: sessionId, share: $0) })
        refreshCosts()
    }
}
