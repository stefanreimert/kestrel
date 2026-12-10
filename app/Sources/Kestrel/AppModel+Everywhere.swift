import AppKit
import KestrelCore

/// What works from everywhere (PLAN, fase 10): the welcome screen, ⌘K, the menu bar and pausing every agent.
extension AppModel {
    // MARK: First start

    /// After checking Claude Code at launch: the welcome screen at the first start, after an update of Claude Code,
    /// or when Claude Code needs you.
    func decideWelcome() {
        let version = claude.version?.description
        let preferences = settings.preferences
        if claude.needsAttention {
            showWelcome = true
            return
        }
        guard preferences.needsWelcome(claudeVersion: version) else { return }
        if preferences.welcomedClaudeVersion == nil, !projects.isEmpty {
            // Kestrel was in use before this screen existed, and Claude Code works: nothing new to show.
            update { $0.preferences.welcomedClaudeVersion = version }
            return
        }
        showWelcome = true
    }

    /// Checks git, gh and the GitHub login (again).
    func checkTools() async {
        guard !checkingTools else { return }
        checkingTools = true
        defer { checkingTools = false }
        tools = await ToolCheck.run(ghOverride: ProcessInfo.processInfo.environment["KESTREL_GH"])
    }

    /// Closes the welcome screen; it comes back with the next version of Claude Code.
    func closeWelcome() {
        showWelcome = false
        if let version = claude.version?.description, settings.preferences.welcomedClaudeVersion != version {
            update { $0.preferences.welcomedClaudeVersion = version }
        }
    }

    // MARK: ⌘K

    /// ⌘K over what the app knows now, with the budget of each running goal.
    func searchIndex(_ workspace: Workspace) -> SearchIndex {
        var percents: [Int64: Int] = [:]
        for goal in orchestrator?.activeGoals ?? [] {
            if let id = goal.id { percents[id] = costs.budgetStatus(goal: goal).percent }
        }
        return SearchIndex(workspace, budgetPercent: percents)
    }

    /// Opens a result of ⌘K: in the tree, or with ⌘↩ on the board.
    func open(_ result: SearchResult, onBoard: Bool = false) {
        showSearch = false
        switch result.target {
        case .node(let id):
            guard let node = workspace.node(id: id) else { return }
            if onBoard {
                scope = .area(node.areaId)
                layout = .board
                selection = selection(for: node)
            } else {
                reveal(node)
            }
        case .area(let id):
            show(.area(id))
            layout = onBoard ? .board : .tree
        case .project(let id):
            show(.project(id))
            layout = onBoard ? .board : .tree
        case .action(let action):
            perform(action)
        }
    }

    func perform(_ action: SearchAction) {
        showSearch = false
        switch action {
        case .newGoal(let areaId):
            if !projects.isEmpty { newWork = NewWorkRequest(areaId: areaId) }
        case .updateArea(let areaId): updateArea(areaId)
        case .askSupervisor(let goalId): askSupervisorAboutCost(goalId: goalId)
        case .newProject: showNewProject = true
        case .fetchFromGitHub: openFetchFromGitHub()
        case .showToezicht: show(.toezicht)
        case .showInbox: openInbox()
        case .showUsage: show(.usage)
        case .pauseAll: pauseAll()
        }
    }

    /// *Ritten bijwerken vanaf main*: every worktree of the area's goals and features that is not done merges its
    /// base branch, as *Alles bijwerken* does; a conflict stays for you or Claude.
    func updateArea(_ areaId: Int64) {
        guard let signalMonitor, let branch = workspace.area(areaId) else { return }
        let finished: Set<AgentState> = [.done, .merged]
        let ids = Array(Set(branch.nodes.flatMap(\.flattened).filter { !finished.contains($0.state) }.compactMap(\.worktreeId)))
        let name = branch.area.displayName
        guard !ids.isEmpty else {
            show(String(localized: "\(name) heeft geen worktrees om bij te werken."))
            return
        }
        Task {
            var merged = 0
            var failed: [String] = []
            for id in ids {
                do {
                    let result = try await signalMonitor.update(worktreeId: id)
                    switch result.outcome {
                    case .merged: merged += 1
                    case .conflicted: failed.append(worktree(id: id)?.branch ?? "?")
                    default: break
                    }
                } catch {
                    failed.append(worktree(id: id)?.branch ?? "?")
                }
                worktreeChanged(id)
            }
            if failed.isEmpty {
                show(merged == 1 ? String(localized: "\(name): 1 worktree bijgewerkt.") : String(localized: "\(name): \(merged) worktrees bijgewerkt."))
            } else {
                errorMessage = String(localized: "\(merged) bijgewerkt; niet gelukt: \(failed.sorted().joined(separator: ", ")). Bekijk ze in de orchestrator.")
            }
        }
    }

    /// *Toezicht: wat kost Vertraging live tonen?*: the question goes to Toezicht's conversation, which opens.
    func askSupervisorAboutCost(goalId: Int64) {
        guard let supervisor, let goal = orchestrator?.goals[goalId] else { return }
        show(.toezicht)
        layout = .tree
        Task { await supervisor.ask(String(localized: "Wat kost \(goal.title) tot nu toe, en waar gaat het geld heen?")) }
    }

    // MARK: Pausing

    /// *Alle agents pauzeren*: what runs or waits in the queue stops at once; *Alles hervatten* lets it go on.
    func pauseAll() {
        guard let supervisor else { return }
        let count = supervisor.pauseAll()
        updateKeepAwake()
        show(count == 0 ? String(localized: "Er liep geen agent.")
             : count == 1 ? String(localized: "1 agent gepauzeerd.") : String(localized: "\(count) agents gepauzeerd."))
    }

    /// *Alles hervatten*: what you paused goes on; what Toezicht paused still waits for your choice.
    func resumeAll() {
        guard let supervisor else { return }
        let count = supervisor.resumeAllPausedByUser()
        updateKeepAwake()
        show(count == 1 ? String(localized: "1 agent gaat verder.") : String(localized: "\(count) agents gaan verder."))
    }

    /// How many agents you paused.
    var pausedByUser: Int { supervisor?.pausedByUserCount ?? 0 }

    // MARK: Menu bar

    /// What the menu bar panel shows.
    func menuBarSummary(_ workspace: Workspace) -> MenuBarSummary {
        var subagents: [Int64: Int] = [:]
        if let sessions {
            for (id, runtime) in sessions.runtimes {
                let running = runtime.agentTree.running.count
                if running > 0 { subagents[id] = running }
            }
        }
        let costs = costs
        return MenuBarSummary(workspace, cost: { node in
            switch node.kind {
            case .goal(let id): costs.goal(id)
            case .task, .feature: node.worktreeId.map(costs.worktree) ?? 0
            }
        }, subagents: subagents)
    }

    /// A safe command that may be allowed without opening Kestrel, as from a notification.
    func canAllowFromMenuBar(_ item: WaitingItem) -> PendingRequest? {
        guard case .request(let id) = item.reference, let sessions, let record = sessions.request(id),
              record.kind == .tool, sessions.safety(of: record).isSafe else { return nil }
        return record
    }

    /// Opens a waiting item in *Voor jou*.
    func openWaiting(_ item: WaitingItem) {
        openInbox(item.id)
        bringMainWindowForward()
    }

    /// Kestrel's main window in front; SwiftUI makes it again when it was closed (`openWindow`).
    func bringMainWindowForward() {
        NSApp.activate()
        if let openMainWindow {
            openMainWindow()
        } else if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("main") == true }) {
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Agents whose turn runs now, for the question when you quit.
    var activeTurns: Int {
        sessions?.runtimes.values.filter(\.turnActive).count ?? 0
    }

    /// The 5-hour limit: how much is used and when it resets.
    var fiveHourLimit: (fraction: Double, resetsAt: Date?)? {
        guard let limit = sessions?.rateLimit, let used = limit.fiveHourUtilization else { return nil }
        return (used, limit.fiveHourResetsAt)
    }
}
