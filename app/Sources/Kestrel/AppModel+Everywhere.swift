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

    /// The welcome sheet has gone: you closed it, or Kestrel quits. AppKit closes the sheets right before it asks
    /// `applicationShouldTerminate`, so only after this turn of the main thread is it known which. Quitting doesn't
    /// count as having seen the screen: it comes back at the next start.
    func welcomeDismissed() {
        Task {
            if quitting { welcomeClosedByQuitting = true } else { closeWelcome() }
        }
    }

    /// *Annuleer* when Kestrel asked whether to quit: the welcome screen AppKit closed for it opens again.
    func quitCancelled() {
        quitting = false
        if welcomeClosedByQuitting { showWelcome = true }
        welcomeClosedByQuitting = false
    }

    // MARK: ⌘K

    /// ⌘K over what the app knows now.
    func searchIndex(_ workspace: Workspace) -> SearchIndex {
        SearchIndex(workspace)
    }

    /// Opens a result of ⌘K in the tree.
    func open(_ result: SearchResult) {
        showSearch = false
        switch result.target {
        case .node(let id):
            guard let node = workspace.node(id: id) else { return }
            reveal(node)
        case .project(let id):
            showProject(id)
        case .action(let action):
            perform(action)
        }
    }

    func perform(_ action: SearchAction) {
        showSearch = false
        switch action {
        case .newProject: showNewProject = true
        case .fetchFromGitHub: openFetchFromGitHub()
        case .showToezicht: showToezicht()
        case .showInbox: openWaiting()
        case .showUsage: showUsage()
        case .pauseAll: pauseAll()
        case .newAgent(let projectId): newAgent(projectId: projectId)
        }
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
        return MenuBarSummary(workspace, cost: { node in node.worktreeId.map(costs.worktree) ?? 0 },
                              subagents: subagents)
    }

    /// A safe command that may be allowed without opening Kestrel, as from a notification.
    func canAllowFromMenuBar(_ item: WaitingItem) -> PendingRequest? {
        guard case .request(let id) = item.reference, let sessions, let record = sessions.request(id),
              record.kind == .tool, sessions.safety(of: record).isSafe else { return nil }
        return record
    }

    /// Opens the agent a waiting item belongs to, from the menu bar.
    func openWaiting(_ item: WaitingItem) {
        openWaiting(itemId: item.id)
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
