import Foundation
import KestrelCore

/// *Project draaien* of one repo: what it is doing until its dev server has a terminal tab, and what it did before.
struct ProjectRun {
    enum Step: Equatable {
        case updating
        case settingUp
        case setupFailed
        /// Ready: the rest is up to the dev server.
        case server
        case failed(String)
    }

    var step: Step = .updating
    /// The repo's own folder; the dev server's tab belongs to it.
    var checkout: Worktree?
    var update: CheckoutUpdate?
    var setupLog: [String] = []
}

/// *Project draaien* in the project chat (Besluiten, *Project draaien*): the newest default branch of a repo in the
/// user's own folder, with the dev server of an agent's worktree (`startDevServer`).
extension AppModel {
    func projectRunState(_ repo: Repo) -> ProjectRunState {
        guard let run = projectRuns[repo.id ?? -1] else { return .off }
        switch run.step {
        case .updating: return .updating
        case .settingUp: return .settingUp
        case .setupFailed: return .setupFailed
        case .failed(let message): return .failed(message)
        case .server: break
        }
        guard let checkout = run.checkout else { return .off }
        if let tab = projectRunTab(repo) {
            switch tab.devServer.state {
            case .starting: return .starting(port: tab.port)
            case .running: return .running(port: tab.port)
            case .stopped: return .stopped
            }
        }
        switch devServerStart(checkout) {
        case .searching: return .searching
        case .confirm(let command): return .confirm(command)
        case .failed(let reason): return .failed(reason)
        case nil: return .off
        }
    }

    /// The terminal the dev server runs in, also after its command ended.
    func projectRunTab(_ repo: Repo) -> TerminalTab? {
        guard let run = projectRuns[repo.id ?? -1], run.step == .server, let id = run.checkout?.id else { return nil }
        return terminals.devServer(for: id)
    }

    /// *Starten*: updates the folder, runs the setup script when needed, then starts the dev server.
    func runProject(_ repo: Repo) {
        guard let worktreeService, let id = repo.id, projectRunTasks[id] == nil, projectRunState(repo).canStart else { return }
        projectRuns[id] = ProjectRun(checkout: projectRuns[id]?.checkout)
        // Started from a card: the bar shows the same repo, also after *Stop*.
        if let projectId = projectOfRepo[id] { shownRuns[projectId] = id }
        projectRunTasks[id] = Task {
            let (events, feed) = AsyncStream<WorktreeService.RunEvent>.makeStream()
            let reader = Task {
                for await event in events {
                    switch event {
                    case .updating: projectRuns[id]?.step = .updating
                    case .settingUp: projectRuns[id]?.step = .settingUp
                    case .line(let line): projectRuns[id]?.setupLog.append(line)
                    }
                }
            }
            let result: Result<PreparedRun, Error>
            do {
                result = .success(try await worktreeService.prepareRun(repo) { feed.yield($0) })
            } catch {
                result = .failure(error)
            }
            feed.finish()
            await reader.value
            projectRunTasks[id] = nil
            // Removed from Kestrel meanwhile.
            guard projectRuns[id] != nil else { return }
            switch result {
            case .success(let prepared):
                projectRuns[id]?.checkout = prepared.checkout
                projectRuns[id]?.update = prepared.update
                // The folder may have moved on: its git status and what it brings along are read again.
                reload()
                if prepared.isReady { startServer(ofRun: id) } else { projectRuns[id]?.step = .setupFailed }
            case .failure(let error):
                projectRuns[id] = nil
                if !(error is CancellationError) {
                    projectRuns[id] = ProjectRun(step: .failed(error.localizedDescription))
                }
            }
        }
    }

    /// *Toch starten*, after a setup script that failed.
    func runProjectAnyway(_ repo: Repo) {
        guard let id = repo.id, projectRuns[id]?.step == .setupFailed else { return }
        startServer(ofRun: id)
    }

    private func startServer(ofRun id: Int64) {
        guard let checkout = projectRuns[id]?.checkout else { return }
        projectRuns[id]?.step = .server
        startDevServer(checkout)
    }

    /// *Stop*: the setup script or the dev server.
    func stopProject(_ repo: Repo) {
        guard let id = repo.id else { return }
        if let task = projectRunTasks[id] {
            task.cancel()
            return
        }
        if let tab = projectRunTab(repo) { terminals.stop(tab) }
        projectRuns[id] = nil
        openRunOutputs.remove(id)
    }

    /// A repo that leaves Kestrel takes its server along.
    func endProjectRun(repoId: Int64) {
        projectRunTasks[repoId]?.cancel()
        if let id = projectRuns[repoId]?.checkout?.id { terminals.closeAll(worktreeId: id) }
        projectRuns[repoId] = nil
        openRunOutputs.remove(repoId)
    }

    /// The repo the bar of the project chat shows: the one you chose, else one that runs, else the first.
    func shownRunRepo(projectId: Int64) -> Repo? {
        let repos = repos(projectId: projectId)
        return repos.first { $0.id == shownRuns[projectId] } ?? repos.first { projectRunState($0) != .off } ?? repos.first
    }

    /// *Toon uitvoer* or *Verberg uitvoer*; a terminal can only be in one place, so it is always in the bar.
    func toggleRunOutput(_ repo: Repo) {
        guard let id = repo.id else { return }
        if openRunOutputs.remove(id) == nil {
            openRunOutputs.insert(id)
            if let projectId = projectOfRepo[id] { shownRuns[projectId] = id }
        }
    }

    /// *Laatste 50 regels naar Claude sturen*: the output goes to the project chat.
    func shareRunOutput(_ repo: Repo) async {
        guard let id = repo.id, let projectId = projectOfRepo[id] else { return }
        let tab = projectRunTab(repo)
        let text = tab?.text ?? projectRuns[id]?.setupLog.joined(separator: "\n") ?? ""
        let title = tab?.title ?? String(localized: "setup-script")
        guard let message = TerminalShare.message(title: title, text: text, inCheckout: true) else {
            show(String(localized: "Er is nog geen output om te delen."))
            return
        }
        let session = projectChatSession(projectId: projectId)
        await sendToProjectChat(UserMessage(text: message), projectId: projectId,
                                model: session?.model ?? settings.preferences.featureModel, effort: session?.effort)
    }
}
