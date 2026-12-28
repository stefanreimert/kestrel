import AppKit
import Observation
import UniformTypeIdentifiers
import KestrelCore

/// The app's state and the actions the views call. Logic lives in KestrelCore; this only wires it to the UI.
@MainActor @Observable
final class AppModel {
    /// What the focus panel shows.
    enum Selection: Hashable {
        /// The overview of Toezicht.
        case toezicht
        /// Gebruik en limieten.
        case usage
        /// The project chat (Besluiten, *Projectchat*): what a click on a project shows.
        case project(Int64)
        /// The project overview, behind *Project-overzicht*.
        case projectOverview(Int64)
        case repo(Int64)
        case worktree(Int64)
        case session(Int64)
        /// A subagent or background command of a session (Besluiten, *Boom bewaren*).
        case subagent(sessionId: Int64, taskId: String)
        /// A new agent before its first message.
        case draft(UUID)
    }

    // MARK: State

    private(set) var database: AppDatabase?
    /// Set when the app cannot work at all (no database, no git).
    private(set) var startupError: String?
    private(set) var settings = AppSettings()
    private(set) var repos: [Repo] = []
    /// Kestrel's worktrees per repo id, from the database.
    private(set) var worktrees: [Int64: [Worktree]] = [:]
    /// Main checkout plus worktrees with git status, per repo id.
    private(set) var rows: [Int64: [WorktreeRow]] = [:]
    /// What each repo's main checkout brings along.
    private(set) var trustReports: [Int64: TrustReport] = [:]
    /// Per worktree id: whether it still matches what was trusted.
    private(set) var worktreeTrust: [Int64: TrustState] = [:]
    /// Output of setup scripts that are running now.
    private(set) var liveSetupLogs: [Int64: [String]] = [:]
    private(set) var runningSetups: Set<Int64> = []
    /// New agents before their first message, newest last. Only in memory: they hold nothing but a name.
    private(set) var drafts: [AgentDraft] = []
    private(set) var busyWorktrees: Set<Int64> = []
    /// Proposals for agents from the project chats, by tool call id.
    var proposals: [String: AgentProposal] = [:]
    /// Proposals whose agent Kestrel is starting now.
    var startingProposals: Set<String> = []
    /// Messages for agents from the project chats, by tool call id.
    var agentMessages: [String: AgentMessage] = [:]
    /// What the project chats may read (Besluiten, *Projectchat leest GitHub en koppelingen*), by name.
    var projectConnections: [ProjectConnection] = []
    /// What each project's chat may always do.
    var projectRules: [ProjectRule] = []

    var selection: Selection? = .toezicht
    /// The tab of the agent on screen, when it is not *Claude*. It belongs to that agent: another agent, or the same
    /// one after you looked elsewhere, starts at *Claude*.
    private(set) var agentTab: (sessionId: Int64, tab: AgentTab)?
    /// The filter, the search field and the folded rows of the tree (spec, *Het hoofdscherm*).
    var treeOptions = TreeOptions()
    var showNewProject = false
    /// *Ophalen van GitHub…* (patch v0.10.1).
    var fetchFromGitHub: FetchFromGitHubRequest?
    /// *Repo koppelen* adds the repo to this project instead of making a new one.
    var linkRepoProject: Int64?
    private(set) var projects: [Project] = []
    /// The project of each repo id.
    private(set) var projectOfRepo: [Int64: Int64] = [:]
    var showLinkRepo = false
    var showClaudeSetup = false
    /// ⌘K (spec, *Zoeken*).
    var showSearch = false
    /// The folder *Open bestand* (⌘P) looks in; nil while the panel is closed.
    var fileSearch: URL?
    /// *Welkom bij Kestrel*: at the first start and after an update of Claude Code (spec, *Eerste start*).
    var showWelcome = false
    /// git, gh and the GitHub login, for the welcome screen.
    var tools: ToolReport?
    var checkingTools = false
    /// Set by a restart or an update: quitting then needs no question about running agents.
    var quitWithoutAsking = false
    /// Kestrel quits, or asks whether to (`AppDelegate.applicationShouldTerminate`).
    var quitting = false
    var welcomeClosedByQuitting = false
    var newWorktreeRepo: Repo?
    var repoSettings: Repo?
    var trustReview: TrustReviewRequest?
    var errorMessage: String?
    /// The last crashes of Kestrel, newest first (Besluiten, *Crashrapporten*).
    var crashReports: [CrashReport] = []
    /// The crash the strip at the top tells about, until you close it.
    var crashNotice: CrashReport?
    /// The crash on screen in its sheet.
    var crashSheet: CrashReport?
    /// The file you clicked in a conversation or a terminal (Besluiten, *Klikbare bestanden*).
    var filePreview: FilePreview?
    private(set) var notice: String?
    /// The language chosen in Instellingen (`AppleLanguages` of the app); macOS applies it at the next launch.
    private(set) var languageChoice = LanguageChoice.stored(in: .standard, domain: AppModel.defaultsDomain)
    /// The language this run of the app uses.
    let runningLanguage = Localization.language

    // MARK: Services

    let git: GitService?
    let gh: GhService?
    private(set) var repoService: RepoService?
    private(set) var worktreeService: WorktreeService?
    private(set) var sessions: SessionManager?
    /// The role of every agent and the tools of a main agent; the session manager only holds it weakly.
    private(set) var agentHost: AgentHost?
    private(set) var agentEvents: AgentEvents?
    /// Follows open pull requests: CI and merge (nil without gh).
    private(set) var pullRequests: PullRequestMonitor?
    /// Overlap and conflicts per repo, and updating worktrees with the base branch.
    private(set) var signalMonitor: SignalMonitor?
    /// Toezicht: signals, pausing and its own Claude session (Besluiten, *Toezicht*).
    private(set) var supervisor: Supervisor?
    /// What Claude Code is connected to, and logging in to it (Besluiten, *Koppelingen en inloggen*).
    private(set) var connections: Connections?
    /// Estimated costs of everything (Besluiten, *Kosten*), refreshed after each turn and reload.
    private(set) var costs = CostReport(CostData())

    /// "Opus 5.6": an agent's model with the version it runs on, as the CLI reported it now or at its last turn.
    func modelName(of session: Session) -> String {
        guard let id = session.id else { return session.model.shortName }
        return session.model.name(reported: sessions?.runtime(id)?.reportedModel, costs.lastModel(ofSession: id, session.model))
    }
    @ObservationIgnored private var reviewStores: [Int64: ReviewStore] = [:]
    /// *Nalopen*: skills over the branch of a main agent (Besluiten, *Nalopen*).
    private(set) var reviewSkills: ReviewSkills?
    /// *Fris verder met overdracht* (Besluiten, *Schone sessie*).
    private(set) var handoffs: Handoffs?
    /// A file to show in *Wijzigingen*, per worktree, e.g. from a finding of `/code-review`.
    var changesFocus: [Int64: String] = [:]
    /// *Starten* of a dev server that is still looking for its command, or could not; per worktree id.
    var devServerStarts: [Int64: DevServerStart] = [:]
    /// *Project draaien* in the project chat, per repo id (Besluiten, *Project draaien*).
    var projectRuns: [Int64: ProjectRun] = [:]
    @ObservationIgnored var projectRunTasks: [Int64: Task<Void, Never>] = [:]
    /// Repos whose output is open under *Project draaien*.
    var openRunOutputs: Set<Int64> = []
    /// The repo you chose there, per project id.
    var shownRuns: [Int64: Int64] = [:]
    @ObservationIgnored private var watchers: [Int64: [DirectoryWatcher]] = [:]
    @ObservationIgnored private var changeTasks: [Int64: Task<Void, Never>] = [:]
    let claude = ClaudeSetup()
    /// Updating Claude Code with Homebrew (Instellingen › Updates).
    let claudeUpdates = ClaudeCodeUpdates()
    let notifier = Notifier()
    let terminals = TerminalStore()
    /// Updates of Kestrel itself (Instellingen › Updates).
    let updates: UpdateManager
    /// Opens the Settings window; set by the main window (SwiftUI's `openSettings`).
    var openSettingsAction: (() -> Void)?
    /// Opens (or brings back) the main window; set by the menu bar icon (SwiftUI's `openWindow`).
    var openMainWindow: (() -> Void)?
    private let keepAwake = KeepAwake()

    @ObservationIgnored private let paths: AppPaths

    init(paths: AppPaths = .standard) {
        self.paths = paths
        git = ToolLocator.standard.locate("git").map { GitService(git: $0) }
        // KESTREL_GH: another gh, for trying pull requests without GitHub (a fake that answers from files).
        gh = ToolLocator.standard.locate("gh", override: ProcessInfo.processInfo.environment["KESTREL_GH"]).map { GhService(gh: $0) }
        var opened: AppDatabase?
        do {
            let database = try AppDatabase.open(paths: paths)
            opened = database
            self.database = database
            settings = try database.settings()
            // Repos an older version linked (after *Vorige versie terugzetten*) get a project of their own.
            try database.adoptReposWithoutProject()
            if let git {
                let repoService = RepoService(database: database, git: git)
                // Before anything looks at trust: what you approved with an earlier version stays approved.
                try? repoService.adoptEarlierApprovals()
                self.repoService = repoService
                let worktreeService = WorktreeService(database: database, git: git)
                try worktreeService.recoverInterruptedSetups()
                self.worktreeService = worktreeService
                var configuration = SessionManager.Configuration()
                configuration.commandsFile = paths.cacheDirectory.appendingPathComponent("slash-commands.json")
                let sessions = SessionManager(database: database, git: git, configuration: configuration)
                self.sessions = sessions
                let agentHost = AgentHost(database: database, git: git, worktrees: worktreeService, sessions: sessions)
                sessions.host = agentHost
                self.agentHost = agentHost
                agentEvents = AgentEvents(database: database, git: git, sessions: sessions)
                let signalMonitor = SignalMonitor(database: database, git: git, sessions: sessions)
                self.signalMonitor = signalMonitor
                let pullRequests = gh.map { PullRequestMonitor(database: database, service: PullRequestService(git: git, gh: $0)) }
                self.pullRequests = pullRequests
                reviewSkills = ReviewSkills(database: database, git: git, sessions: sessions)
                handoffs = Handoffs(database: database, git: git, sessions: sessions)
                self.supervisor = Supervisor(database: database, sessions: sessions)
            } else {
                startupError = String(localized: "Git is niet gevonden. Installeer de Command Line Tools met `xcode-select --install`.")
            }
        } catch {
            startupError = String(localized: "De database kon niet worden geopend: \(error.localizedDescription)")
        }
        updates = UpdateManager(
            installed: InstalledApp(bundle: .main),
            service: UpdateService(git: git ?? GitService(git: URL(fileURLWithPath: "/usr/bin/git"))),
            paths: paths, database: opened)
        applyTheme()
        reload()
        notifier.model = self
        notifier.start()
        sessions?.onAttention = { [weak self] attention in self?.notifier.post(attention) }
        connections = sessions.map { sessions in
            Connections(sessions: sessions, folder: paths.supportDirectory.appendingPathComponent("koppelingen", isDirectory: true)) {
                [weak self] in ClaudeCLI.locate(override: self?.settings.claudePath)
            }
        }
        connections?.openURL = { NSWorkspace.shared.open($0) }
        supervisor?.runner = supervisorRunner()
        supervisor?.onSignal = { [weak self] signal in self?.notifier.post(signal: signal) }
        supervisor?.onReport = { [weak self] report in self?.notifier.post(report: report) }
        supervisor?.onLimitWarning = { [weak self] percent in
            let heaviest = (try? self?.database?.costData(since: Calendar.current.startOfDay(for: Date())))
                .map { CostReport($0).heaviestAgents(limit: 3).map(\.name) } ?? []
            self?.notifier.post(limitWarning: percent, heaviest: heaviest)
        }
        agentHost?.runSetup = { [weak self] worktree in await self?.runSetup(worktree) }
        agentHost?.onChange = { [weak self] in
            self?.reload()
            self?.closeRemovedWorktrees()
        }
        agentHost?.projectChat.onChange = { [weak self] in self?.reloadProposals() }
        agentHost?.projectChat.workspace = { [weak self] in self?.workspace ?? Workspace(WorkspaceSnapshot()) }
        agentHost?.projectChat.runState = { [weak self] repo in self?.projectRunState(repo) ?? .off }
        reloadProposals()
        // Before `restore`: Toezicht hears every session from its first event, and no session starts without what the
        // user's shell has.
        supervisor?.start()
        sessions?.readShell()
        sessions?.restore()
        // After `restore`: what a main agent was not told yet before the app quit goes now.
        sessions?.onStatusChanged = { [weak self] session, previous in
            self?.agentEvents?.sessionChanged(session, previous: previous)
            // A failed or paused agent waits on you too.
            self?.notifier.updateBadge()
        }
        agentEvents?.start()
        pullRequests?.onMerged = { [weak self] worktree, info in await self?.afterMerge(worktree, info) }
        pullRequests?.onChecksFailed = { [weak self] worktree, checks in
            self?.notifier.post(checksFailed: checks, worktree: worktree)
            self?.agentEvents?.checksFailed(worktree, checks: checks)
        }
        pullRequests?.onBranchRenamed = { [weak self] worktree in
            guard let self, let id = worktree.id else { return }
            self.reload()
            self.signalMonitor?.scheduleScan(worktreeId: id)
            self.worktreeChanged(id)
        }
        pullRequests?.onLinked = { [weak self] _ in self?.reload() }
        pullRequests?.start()
        sessions?.onTurnEnded = { [weak self] worktreeId in
            // The agent may have made or merged a pull request itself in this turn.
            Task { await self?.pullRequests?.discover(worktreeId) }
            self?.signalMonitor?.scheduleScan(worktreeId: worktreeId)
            self?.signalMonitor?.turnEnded(worktreeId: worktreeId)
            self?.reviewSkills?.turnEnded(worktreeId: worktreeId)
            self?.handoffs?.turnEnded(worktreeId: worktreeId)
            self?.refreshCosts()
        }
        supervisor?.onChange = { [weak self] in self?.refreshCosts() }
        signalMonitor?.onNewConflict = { [weak self] repo, worktree in
            self?.notifier.post(conflict: worktree, repo: repo)
        }
        signalMonitor?.onUpdatedAfterTurn = { [weak self] worktree, result in
            self?.report(update: result, of: worktree)
        }
        signalMonitor?.start()
        updates.activeAgents = { [weak self] in self?.sessions?.activeCount ?? 0 }
        updates.quit = { [weak self] in
            self?.quitWithoutAsking = true
            Self.quit()
        }
        updates.onNewUpdate = { [weak self] update in self?.notifier.post(update: update) }
        updates.configure(sourcePath: settings.sourcePath)
        updates.startAutomaticChecks()
        claude.settingsPath = settings.claudePath
        Task {
            await claude.check()
            decideWelcome()
        }
        Task { await lookForCrash() }
    }

    // MARK: Reading

    func repo(id: Int64?) -> Repo? {
        guard let id else { return nil }
        return repos.first { $0.id == id }
    }

    func worktree(id: Int64) -> Worktree? {
        for list in worktrees.values {
            if let match = list.first(where: { $0.id == id }) { return match }
        }
        return nil
    }

    func row(for worktree: Worktree) -> WorktreeRow? {
        rows[worktree.repoId]?.first { $0.worktree?.id == worktree.id }
    }

    func project(id: Int64?) -> Project? {
        projects.first { $0.id == id }
    }

    /// The repos of a project, by name.
    func repos(projectId: Int64) -> [Repo] {
        repos.filter { projectOfRepo[$0.id ?? -1] == projectId }
    }

    /// The left column: the tree with its filters and the helpers of every session.
    func mainTree(_ workspace: Workspace) -> MainTree {
        var helpers: [Int64: AgentTree] = [:]
        if let sessions {
            for node in workspace.allNodes {
                guard let id = node.sessionId else { continue }
                let tree = sessions.agentTree(id)
                if !tree.isEmpty { helpers[id] = tree }
            }
        }
        return MainTree(workspace: workspace, helpers: helpers, options: treeOptions)
    }

    /// The whole tree, without the filter or folds of the left column: what is under an agent, for its side column.
    func fullTree(_ workspace: Workspace) -> MainTree {
        var options = TreeOptions()
        options.collapsed = []
        var helpers: [Int64: AgentTree] = [:]
        if let sessions {
            for node in workspace.allNodes {
                guard let id = node.sessionId else { continue }
                let tree = sessions.agentTree(id)
                if !tree.isEmpty { helpers[id] = tree }
            }
        }
        return MainTree(workspace: workspace, helpers: helpers, options: options)
    }

    /// Signals of Toezicht and conflicts in repos that ask for attention: a dot on the eye in the toolbar.
    var toezichtAttention: Int {
        (supervisor?.attentionCount ?? 0)
            + repos.compactMap { $0.id.flatMap { signalMonitor?.signals[$0]?.conflicts.count } }.reduce(0, +)
    }

    /// The tree and *Voor jou*, from what the app knows now.
    var workspace: Workspace {
        var snapshot = WorkspaceSnapshot()
        snapshot.projects = projects
        snapshot.repos = repos
        snapshot.projectOfRepo = projectOfRepo
        snapshot.worktrees = worktrees.values.flatMap { $0 }
        snapshot.drafts = drafts
        snapshot.settingUp = runningSetups
        if let sessions {
            // The project chat is no agent: not in the tree, *Voor jou* or the menu bar (Besluiten, *Projectchat*).
            let agents = sessions.sessions.filter { !$0.isProjectChat }
            // Its messages for agents do wait for you (Besluiten, *Projectchat stuurt berichten*), and so does the chat
            // itself when it wants to read from a connection or needs a login.
            snapshot.messages = projectChat?.openMessages(agentMessages.values) ?? []
            snapshot.chats = sessions.sessions.filter(\.isProjectChat)
            let ids = Set(sessions.sessions.compactMap(\.id))
            snapshot.sessions = agents
            snapshot.requests = sessions.openRequests.filter { ids.contains($0.sessionId) }
            for session in agents where session.status == .queued {
                guard let id = session.id, let reason = sessions.queueReason(id) else { continue }
                snapshot.queueReasons[id] = reason
            }
            for session in agents where session.status != .done {
                guard let id = session.id, let runtime = sessions.runtime(id) else { continue }
                snapshot.progress[id] = runtime.conversation.tasks.progress
                guard session.status.isActive else { continue }
                if runtime.isWorking { snapshot.working.insert(id) }
                snapshot.activity[id] = runtime.backgroundActivity ?? runtime.conversation.currentActivity
                if runtime.turnActive { snapshot.turnStarted[id] = runtime.turnStartedAt }
            }
        }
        snapshot.marks = AgentMarks.marks(signals: signalMonitor.map { Array($0.signals.values) } ?? [],
                                          supervision: supervisor?.openSignals ?? [],
                                          sessions: snapshot.sessions)
        return Workspace(snapshot)
    }

    // MARK: Moving around

    func showToezicht() { selection = .toezicht }

    func showUsage() { selection = .usage }

    func showProject(_ id: Int64) { selection = .project(id) }

    func showProjectOverview(_ id: Int64) { selection = .projectOverview(id) }

    /// What the focus panel shows for a row of the tree.
    func selection(for node: AgentNode) -> Selection {
        switch node.kind {
        case .feature(let worktreeId): node.sessionId.map(Selection.session) ?? .worktree(worktreeId)
        case .draft(let id): .draft(id)
        }
    }

    /// Opens a node in the tree, with the rows above it unfolded.
    func reveal(_ node: AgentNode) {
        unfold(node)
        selection = selection(for: node)
    }

    /// A helper of a session in the tree, with the rows above it unfolded.
    func reveal(sessionId: Int64, taskId: String) {
        if let node = workspace.node(sessionId: sessionId) { unfold(node) }
        var parent = sessions?.agentTree(sessionId).node(taskId)?.parentId
        while let id = parent {
            treeOptions.collapsed.remove(MainTree.helperRowId(sessionId: sessionId, taskId: id))
            parent = sessions?.agentTree(sessionId).node(id)?.parentId
        }
        selection = .subagent(sessionId: sessionId, taskId: taskId)
    }

    /// Unfolds the agents above a node, up to its main agent.
    private func unfold(_ node: AgentNode) {
        let workspace = workspace
        var parent = node.parentWorktreeId
        treeOptions.collapsed.remove(node.id)
        while let id = parent, let above = workspace.node(worktreeId: id) {
            treeOptions.collapsed.remove(above.id)
            parent = above.parentWorktreeId
        }
    }

    /// *Voor jou*: the agent it waits for, or the project chat with the card, in the conversation; nil = the oldest that
    /// waits.
    func openWaiting(itemId: String? = nil) {
        let workspace = workspace
        guard let item = workspace.waiting.first(where: { $0.id == itemId }) ?? workspace.waiting.first else {
            show(String(localized: "Niets wacht op jou."))
            return
        }
        if item.isInProjectChat {
            showProject(item.projectId)
        } else if case .request(let id) = item.reference, let agentId = sessions?.request(id)?.agentId, let sessionId = item.sessionId {
            reveal(sessionId: sessionId, taskId: agentId)
        } else if let node = workspace.node(id: item.nodeId) {
            reveal(node)
        }
    }

    var selectedSessionId: Int64? {
        if case .session(let id) = selection { return id }
        return nil
    }

    func agentTab(of sessionId: Int64) -> AgentTab {
        agentTab?.sessionId == sessionId ? agentTab?.tab ?? .claude : .claude
    }

    /// Shows a tab of an agent; without an id, of the agent on screen (⌘4, ⌘5 and ⌘6).
    func showAgentTab(_ tab: AgentTab, sessionId: Int64? = nil) {
        guard let id = sessionId ?? selectedSessionId else { return }
        agentTab = tab == .claude ? nil : (id, tab)
    }

    /// The agent left the screen: next time it starts at *Claude* again.
    func leaveAgent(_ sessionId: Int64) {
        if agentTab?.sessionId == sessionId { agentTab = nil }
    }

    func session(id: Int64) -> Session? {
        sessions?.session(id)
    }

    /// What *Wat er gebeurde* needs beside an agent: the agents it delegated to (removed ones included), what
    /// happened at its worktree, and whose move it is when it is done.
    func story(of worktree: Worktree?) -> (agents: [Worktree], records: [AgentEventRecord], handover: Handover) {
        guard let worktree, let id = worktree.id else { return ([], [], .main) }
        let agents = (try? database?.delegatedAgents(of: id)) ?? []
        let records = (try? database?.agentEvents(worktreeId: id)) ?? []
        return (agents, records, Handovers(worktrees.values.flatMap { $0 }).of(worktree))
    }

    /// Open sessions of a worktree, oldest first.
    func openSessions(worktreeId: Int64) -> [Session] {
        sessions?.sessions(worktreeId: worktreeId).filter { $0.status != .done } ?? []
    }

    /// Reloads repos and worktrees from the database, then git status in the background.
    /// Reads the costs again: after a turn or a reload.
    func refreshCosts() {
        guard let data = try? database?.costData() else { return }
        costs = CostReport(data)
    }

    func reload() {
        guard let database else { return }
        refreshCosts()
        do {
            settings = try database.settings()
            repos = try database.repos()
            projects = try database.projects()
            var owners: [Int64: Int64] = [:]
            for project in projects {
                guard let id = project.id else { continue }
                for repo in try database.repos(projectId: id) {
                    if let repoId = repo.id { owners[repoId] = id }
                }
            }
            projectOfRepo = owners
            var map: [Int64: [Worktree]] = [:]
            for repo in repos {
                guard let id = repo.id else { continue }
                map[id] = try database.worktrees(repoId: id)
                trustReports[id] = TrustScanner().scan(repo.url)
            }
            worktrees = map
            for list in map.values {
                for worktree in list {
                    guard let wid = worktree.id, let repo = repo(id: worktree.repoId) else { continue }
                    worktreeTrust[wid] = TrustScanner().trustState(of: repo, at: worktree.url)
                }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
        if case .worktree(let id) = selection, worktree(id: id) == nil { selection = nil }
        if case .session(let id) = selection, session(id: id) == nil { selection = nil }
        if case .repo(let id) = selection, repo(id: id) == nil { selection = nil }
        if case .project(let id) = selection, project(id: id) == nil { selection = .toezicht }
        if case .projectOverview(let id) = selection, project(id: id) == nil { selection = .toezicht }
        drafts.removeAll { draft in projectOfRepo[draft.repoId] != draft.projectId }
        if case .draft(let id) = selection, draft(id: id) == nil { selection = nil }
        updateWatchers()
        Task { await refreshStatus() }
    }

    /// Reads git status for every repo.
    func refreshStatus() async {
        guard let worktreeService else { return }
        for repo in repos {
            guard let id = repo.id else { continue }
            if let fresh = try? await worktreeService.rows(for: repo) { rows[id] = fresh }
        }
    }

    // MARK: Live updates

    /// One watcher per worktree that still exists: its files, and its git folder for commits and checkouts.
    private func updateWatchers() {
        let live = worktrees.values.flatMap { $0 }.filter {
            $0.status != .removed && FileManager.default.fileExists(atPath: $0.path)
        }
        let liveIds = Set(live.compactMap(\.id))
        for id in watchers.keys where !liveIds.contains(id) {
            watchers[id]?.forEach { $0.stop() }
            watchers[id] = nil
        }
        for worktree in live {
            guard let id = worktree.id, watchers[id] == nil else { continue }
            let changed: @Sendable ([String]) -> Void = { [weak self] _ in
                Task { @MainActor in self?.worktreeChanged(id) }
            }
            // A commit, merge or checkout: the checks of phase 5 look again.
            let committed: @Sendable ([String]) -> Void = { [weak self] _ in
                Task { @MainActor in
                    self?.worktreeChanged(id)
                    self?.signalMonitor?.scheduleScan(worktreeId: id)
                }
            }
            watchers[id] = [DirectoryWatcher(paths: [worktree.path], ignoring: ["node_modules", ".build", "DerivedData", ".git"], handler: changed)]
            Task {
                // The index changes when git only looks (git status refreshes it): HEAD and its log say more.
                guard let gitDir = try? await git?.gitDirectory(worktree.url), watchers[id] != nil else { return }
                watchers[id]?.append(DirectoryWatcher(paths: [gitDir.path], latency: 1, ignoring: ["index", "index.lock", "objects"], handler: committed))
            }
        }
    }

    /// Something changed in a worktree: status, diff and review state again, at most about once a second.
    func worktreeChanged(_ id: Int64) {
        guard changeTasks[id] == nil else { return }
        changeTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self else { return }
            defer { self.changeTasks[id] = nil }
            if let worktree = self.worktree(id: id), let repo = self.repo(id: worktree.repoId), let repoId = repo.id,
               let fresh = try? await self.worktreeService?.rows(for: repo) {
                self.rows[repoId] = fresh
            }
            await self.reviewStores[id]?.refresh()
            await self.reviewSkills?.refreshStaleness(worktreeId: id)
            for session in self.openSessions(worktreeId: id) {
                if let sid = session.id { await self.sessions?.refreshReview(sid) }
            }
        }
    }

    // MARK: Review and pull requests

    /// Opens *Wijzigingen* of the agent at `path`.
    func showInChanges(_ path: String, sessionId: Int64, worktreeId: Int64) {
        changesFocus[worktreeId] = path
        showAgentTab(.changes, sessionId: sessionId)
    }

    /// The review of a worktree, made the first time it is needed.
    func reviewStore(for worktreeId: Int64) -> ReviewStore? {
        if let store = reviewStores[worktreeId] { return store }
        guard let database, let git else { return nil }
        let store = ReviewStore(worktreeId: worktreeId, database: database, service: ReviewService(git: git))
        reviewStores[worktreeId] = store
        return store
    }

    /// Terminals and review of worktrees that are gone, e.g. a delegated agent after `finish_agent`.
    private func closeRemovedWorktrees() {
        guard let database else { return }
        for id in Array(terminals.tabs.keys) + Array(reviewStores.keys)
        where (try? database.worktree(id: id))?.status ?? .removed == .removed {
            terminals.closeAll(worktreeId: id)
            reviewStores[id] = nil
            if selection == .worktree(id), let repoId = try? database.worktree(id: id)?.repoId { selection = .repo(repoId) }
        }
    }

    /// After GitHub merged the PR: archive and clean up as the worktree asks, then tell the user.
    private func afterMerge(_ worktree: Worktree, _ info: PullRequestInfo) async -> String? {
        guard let database, let sessions, let worktreeService, let git, let id = worktree.id else { return nil }
        let latest = sessions.sessions(worktreeId: id).last?.id
        // Before the cleanup: a main agent whose worktree stays (uncommitted work) hears it; one whose sessions
        // are archived is not told.
        agentEvents?.merged(worktree, info: info)
        // His delegated agents may go too.
        let agents = ((try? database.worktrees(repoId: worktree.repoId)) ?? []).filter { $0.parentWorktreeId == id }.compactMap(\.id)
        var cleanup = MergeCleanup(database: database, sessions: sessions, worktrees: worktreeService, git: git)
        cleanup.onRemoving = { [terminals] in terminals.closeAll(worktreeId: $0) }
        let note = await cleanup.run(worktree, mergedHead: info.headRefOid)
        for removed in [id] + agents where (try? database.worktree(id: removed))?.status == .removed {
            terminals.closeAll(worktreeId: removed)
            reviewStores[removed] = nil
            if selection == .worktree(removed) { selection = .repo(worktree.repoId) }
        }
        reload()
        notifier.post(merged: info, worktree: worktree, note: note, sessionId: latest)
        Task { await signalMonitor?.afterMerge(repoId: worktree.repoId) }
        return note
    }

    // MARK: Repos

    /// Links a repo: into the project *Repo toevoegen…* was chosen in, or into a new project of its own. `shown` is
    /// what the user approved of it; nil when they do not trust it.
    func link(_ draft: Repo, approving shown: TrustReport?) throws {
        guard let repoService else { return }
        let projectId = linkRepoProject.flatMap { project(id: $0)?.id }
        let repo = try repoService.link(draft, approving: shown, projectId: projectId)
        reload()
        if let id = repo.id { Task { await signalMonitor?.refresh(repoId: id) } }
        if let id = repo.id { selection = .repo(id) }
        show(String(localized: "\(repo.name) is gekoppeld."))
    }

    func update(_ project: Project) {
        guard let database else { return }
        do {
            try database.update(project)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Worktrees that are still there in the repos of a project; while there are any, the project cannot go.
    func openWorktreeCount(projectId: Int64) -> Int {
        repos(projectId: projectId).reduce(0) { $0 + (worktrees[$1.id ?? -1]?.count ?? 0) }
    }

    /// What *Project verwijderen…* would mean.
    func projectRemovalCheck(_ project: Project) -> ProjectRemovalCheck? {
        try? repoService?.removalCheck(project: project)
    }

    /// *Project verwijderen…*, after the user confirmed: the project and its repos leave Kestrel; the folders stay.
    func removeProject(_ project: Project) {
        guard let repoService, let id = project.id else { return }
        if drafts.contains(where: { $0.projectId == id && $0.isStarting }) {
            errorMessage = String(localized: "Er start net een agent in \(project.name). Probeer het zo nog eens.")
            return
        }
        let repoIds = repos(projectId: id).compactMap(\.id)
        do {
            try repoService.remove(project: project)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        for repoId in repoIds {
            endProjectRun(repoId: repoId)
            rows[repoId] = nil
            trustReports[repoId] = nil
        }
        drafts.removeAll { $0.projectId == id }
        sessions?.reload()
        showToezicht()
        reload()
        for repoId in repoIds { signalMonitor?.scheduleScan(repoId: repoId) }
        show(String(localized: "Project \(project.name) is uit Kestrel verwijderd. De mappen staan er nog."))
    }

    /// Makes the project of *Nieuw project* and shows it.
    func createProject(_ setup: ProjectSetup) throws {
        guard let repoService else { return }
        let project = try repoService.createProject(setup)
        reload()
        for repo in repos where projectOfRepo[repo.id ?? -1] == project.id {
            if let id = repo.id { Task { await signalMonitor?.refresh(repoId: id) } }
        }
        if let id = project.id { showProject(id) }
        show(String(localized: "Project \(project.name) is gemaakt."))
    }

    /// Saves a repo's options and looks at its worktrees again (*Worktrees automatisch bijwerken* may have changed).
    func save(_ repo: Repo) {
        guard let database else { return }
        do {
            try database.update(repo)
            if let id = repo.id { signalMonitor?.scheduleScan(repoId: id) }
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// What *Uit Kestrel verwijderen…* would mean for a repo.
    func removalCheck(_ repo: Repo) -> RepoRemovalCheck? {
        try? repoService?.removalCheck(repo)
    }

    /// *Uit Kestrel verwijderen…*, after the user confirmed: Kestrel forgets the repo, its folder stays. A new agent
    /// that has not started yet moves to another repo of the project; without one it goes with the project.
    func removeFromKestrel(_ repo: Repo) {
        guard let repoService, let id = repo.id else { return }
        if drafts.contains(where: { $0.repoId == id && $0.isStarting }) {
            errorMessage = String(localized: "Er start net een agent in \(repo.name). Probeer het zo nog eens.")
            return
        }
        let other = repos(projectId: projectOfRepo[id] ?? -1).first { $0.id != id }?.id
        do {
            try repoService.remove(repo)
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        endProjectRun(repoId: id)
        if let other {
            for index in drafts.indices where drafts[index].repoId == id {
                drafts[index].repoId = other
                drafts[index].base = nil
            }
        }
        rows[id] = nil
        trustReports[id] = nil
        sessions?.reload()
        reload()
        signalMonitor?.scheduleScan(repoId: id)
        show(String(localized: "\(repo.name) is uit Kestrel verwijderd. De map staat er nog."))
    }

    /// Trusts what a window showed of `folder`. Returns the change when the folder is no longer as shown: then nothing
    /// is approved, and the window shows what is there now.
    func approve(_ repo: Repo, shown: TrustReport, in folder: URL) -> TrustChangedError? {
        guard let repoService else { return nil }
        do {
            try repoService.approve(repo, shown: shown, in: folder)
            trustChanged(repo)
            show(String(localized: "\(repo.name) is vertrouwd."))
        } catch let change as TrustChangedError {
            return change
        } catch {
            errorMessage = error.localizedDescription
        }
        return nil
    }

    func withdrawTrust(_ repo: Repo) {
        guard let repoService else { return }
        do {
            try repoService.withdrawTrust(repo)
            trustChanged(repo)
            show(String(localized: "Vertrouwen ingetrokken: sessies draaien zonder de hooks en MCP-servers van de repo."))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func trustChanged(_ repo: Repo) {
        reload()
        if let id = repo.id { sessions?.trustChanged(repoId: id) }
    }

    /// Looks again whether what the repo brings along in a worktree is still what you trusted.
    func updateTrust(of worktree: Worktree) {
        guard let id = worktree.id, let repo = repo(id: worktree.repoId) else { return }
        let state = TrustScanner().trustState(of: repo, at: worktree.url)
        if worktreeTrust[id] != state { worktreeTrust[id] = state }
    }

    // MARK: Worktrees

    /// Creates the worktree and selects it; the setup script then runs in the background.
    func createWorktree(repo: Repo, branch: String) async throws {
        guard let worktreeService else { return }
        let created = try await worktreeService.create(repo: repo, branch: branch)
        reload()
        signalMonitor?.scheduleScan(repoId: created.worktree.repoId)
        if let id = created.worktree.id { selection = .worktree(id) }
        if let warning = created.fetchWarning { show(warning) }
        if created.worktree.setupState == .pending {
            Task { await runSetup(created.worktree) }
        }
    }

    func runSetup(_ worktree: Worktree) async {
        guard let worktreeService, let id = worktree.id, let repo = repo(id: worktree.repoId),
              !runningSetups.contains(id) else { return }
        runningSetups.insert(id)
        liveSetupLogs[id] = []
        let (stream, continuation) = AsyncStream<String>.makeStream()
        let consumer = Task { @MainActor [weak self] in
            for await line in stream { self?.liveSetupLogs[id, default: []].append(line) }
        }
        do {
            _ = try await worktreeService.runSetup(worktree, repo: repo) { continuation.yield($0) }
        } catch {
            errorMessage = error.localizedDescription
        }
        continuation.finish()
        await consumer.value
        runningSetups.remove(id)
        liveSetupLogs[id] = nil
        reload()
    }

    /// *Opruimen*: archives the sessions of a worktree and removes it with its branch when that is merged; refuses
    /// (with a message) when it has uncommitted changes or a session that is still at work.
    func remove(_ worktree: Worktree) async {
        guard let agentCleanup, let id = worktree.id, let repo = repo(id: worktree.repoId) else { return }
        if openSessions(worktreeId: id).contains(where: { $0.status.isActive || $0.status == .queued }) {
            errorMessage = String(localized: "Er loopt nog een sessie in deze worktree. Stop of archiveer die eerst.")
            return
        }
        busyWorktrees.insert(id)
        defer { busyWorktrees.remove(id) }
        do {
            let mergedHead = await pullRequests?.mergedHead(of: worktree)
            let result = try await agentCleanup.cleanUp(worktree, repo: repo, mergedHead: mergedHead)
            signalMonitor?.scheduleScan(repoId: worktree.repoId)
            terminals.closeAll(worktreeId: id)
            reviewStores[id] = nil
            if selection == .worktree(id) { selection = .repo(worktree.repoId) }
            reload()
            show(result.branchDeleted
                ? String(localized: "Worktree en branch \(worktree.branch) zijn opgeruimd.")
                : String(localized: "Worktree verwijderd. Branch \(worktree.branch) blijft bestaan, want die is nog niet gemerged."))
        } catch {
            errorMessage = error.localizedDescription
            await refreshStatus()
        }
    }

    // MARK: Removing an agent

    private var agentCleanup: AgentCleanup? {
        guard let database, let sessions, let worktreeService, let git else { return nil }
        var cleanup = AgentCleanup(database: database, sessions: sessions, worktrees: worktreeService, git: git)
        // A dev server in a terminal tab would write into the folder while git deletes it.
        cleanup.onRemoving = { [terminals] in terminals.closeAll(worktreeId: $0) }
        return cleanup
    }

    /// Whether *Verwijderen…* can be chosen for the agent of a worktree: not while it is in a turn or waits for you.
    func canRemoveAgent(worktreeId: Int64) -> Bool {
        !busyWorktrees.contains(worktreeId) && !openSessions(worktreeId: worktreeId).contains { $0.status.isActive }
    }

    /// *Verwijderen…*: what its confirmation says, read fresh from git.
    func removalRequest(_ worktree: Worktree) async -> AgentRemovalRequest? {
        guard let agentCleanup, let repo = repo(id: worktree.repoId) else { return nil }
        let removal = await agentCleanup.removal(of: worktree, repo: repo)
        let hasAgent = worktree.id.map { sessions?.sessions(worktreeId: $0).isEmpty == false } ?? false
        return AgentRemovalRequest(worktree: worktree, title: agentTitle(worktree), hasAgent: hasAgent, removal: removal)
    }

    /// *Verwijderen…* of an agent after the user confirmed (Besluiten, *Agent verwijderen*): its sessions are
    /// archived, its worktree and branch go, and with `discardingChanges` (second confirmation) its uncommitted
    /// changes too.
    func removeAgent(_ worktree: Worktree, discardingChanges: Bool = false) async {
        guard let agentCleanup, let id = worktree.id, let repo = repo(id: worktree.repoId) else { return }
        let title = agentTitle(worktree)
        busyWorktrees.insert(id)
        defer { busyWorktrees.remove(id) }
        do {
            let result = try await agentCleanup.remove(worktree, repo: repo, discardingChanges: discardingChanges)
            signalMonitor?.scheduleScan(repoId: worktree.repoId)
            terminals.closeAll(worktreeId: id)
            reviewStores[id] = nil
            if shows(worktreeId: id) {
                selection = projectOfRepo[worktree.repoId].map(Selection.projectOverview) ?? .repo(worktree.repoId)
            }
            reload()
            if let reason = result.branchError {
                show(String(localized: "\(title) is verwijderd. Branch \(worktree.branch) blijft staan, want git kon hem niet verwijderen: \(reason)"))
            } else if !result.branchDeleted {
                show(String(localized: "\(title) is verwijderd. Branch \(worktree.branch) is de standaardbranch en blijft staan."))
            } else if discardingChanges {
                show(String(localized: "\(title) is weggegooid, met zijn wijzigingen, worktree en branch \(worktree.branch)."))
            } else {
                show(String(localized: "\(title) is verwijderd, met worktree en branch \(worktree.branch)."))
            }
        } catch {
            errorMessage = error.localizedDescription
            reload()
            await refreshStatus()
        }
    }

    /// The agent's name as the tree shows it.
    private func agentTitle(_ worktree: Worktree) -> String {
        worktree.id.flatMap { workspace.node(worktreeId: $0)?.title } ?? (worktree.name.isEmpty ? worktree.branch : worktree.name)
    }

    /// Whether the selection is this worktree or one of its sessions.
    private func shows(worktreeId: Int64) -> Bool {
        switch selection {
        case .worktree(let id): id == worktreeId
        case .session(let id), .subagent(sessionId: let id, taskId: _): session(id: id)?.worktreeId == worktreeId
        default: false
        }
    }

    /// *Toch weggooien* in Opruimen, after the user confirmed: the uncommitted changes go with the worktree.
    func removeDiscardingChanges(_ worktree: Worktree) async {
        guard let agentCleanup, let id = worktree.id, let repo = repo(id: worktree.repoId) else { return }
        if openSessions(worktreeId: id).contains(where: { $0.status.isActive || $0.status == .queued }) {
            errorMessage = String(localized: "Er loopt nog een sessie in deze worktree. Stop of archiveer die eerst.")
            return
        }
        busyWorktrees.insert(id)
        defer { busyWorktrees.remove(id) }
        do {
            let mergedHead = await pullRequests?.mergedHead(of: worktree)
            try await agentCleanup.cleanUp(worktree, repo: repo, mergedHead: mergedHead, discardingChanges: true)
            signalMonitor?.scheduleScan(repoId: worktree.repoId)
            terminals.closeAll(worktreeId: id)
            reviewStores[id] = nil
            if selection == .worktree(id) { selection = .repo(worktree.repoId) }
            reload()
            await refreshStatus()
            show(String(localized: "\(worktree.branch) is weggegooid, met zijn wijzigingen."))
        } catch {
            errorMessage = error.localizedDescription
            await refreshStatus()
        }
    }

    /// *Stash maken* in Opruimen: the changes go to the repo's stash, then the worktree is cleaned up.
    func stashAndRemove(_ worktree: Worktree) async {
        guard let git else { return }
        do {
            try await git.stash(worktree.url, message: "Kestrel: \(worktree.branch)")
        } catch {
            errorMessage = error.localizedDescription
            return
        }
        await remove(worktree)
        await refreshStatus()
    }

    /// The chosen editor from the settings, else the app macOS opens the file with. A script then goes to the text
    /// editor: its own app would run it.
    func openInEditor(_ url: URL) {
        let app: URL?
        if let editor = settings.defaultEditor?.trimmingCharacters(in: .whitespaces), !editor.isEmpty {
            app = URL(fileURLWithPath: PathFormatting.expand(editor))
        } else {
            app = FileContents.mayRun(url) ? NSWorkspace.shared.urlForApplication(toOpen: .plainText) : nil
        }
        if let app {
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Shows a file you clicked; its name is relative to `folder` when it is in there.
    func showFile(_ file: FileLink, folder: String) {
        let path = file.url.path
        let title = path.hasPrefix(folder + "/") ? String(path.dropFirst(folder.count + 1)) : file.url.lastPathComponent
        filePreview = FilePreview(url: file.url, title: title, line: file.line, folder: folder)
    }

    /// The folder of what is on screen: the agent's worktree, or the repo's main checkout on its own page.
    var folderOnScreen: URL? {
        let path: String? = switch selection {
        case .session(let id), .subagent(let id, _): session(id: id).flatMap { worktree(id: $0.worktreeId) }?.path
        case .worktree(let id): worktree(id: id)?.path
        case .repo(let id): repo(id: id)?.path
        default: nil
        }
        guard let path, FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    /// *Open bestand*: also from the reading window, to go on to the next file.
    func openFileSearch() {
        guard let folder = folderOnScreen else { return }
        showSearch = false
        filePreview = nil
        fileSearch = folder
    }

    func openInFinder(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    // MARK: New agents

    func draft(id: UUID) -> AgentDraft? {
        drafts.first { $0.id == id }
    }

    /// The project ⌘N makes a new agent in: the one in view, else the one of what is selected, else the first.
    var projectForNewAgent: Int64? {
        let workspace = workspace
        let selected: Int64? = switch selection {
        case .session(let id), .subagent(let id, _): workspace.node(sessionId: id)?.projectId
        case .worktree(let id): workspace.node(worktreeId: id)?.projectId
        case .draft(let id): draft(id: id)?.projectId
        case .project(let id), .projectOverview(let id): id
        case .repo(let id): projectOfRepo[id]
        default: nil
        }
        return selected ?? workspace.projects.first?.id
    }

    /// The repo of what is selected, for ⌘N and the plus behind a project (Besluiten, *Repo's in de boom*).
    private func repoOfSelection(_ workspace: Workspace) -> Int64? {
        switch selection {
        case .session(let id), .subagent(let id, _): workspace.node(sessionId: id)?.repoId
        case .worktree(let id): worktree(id: id)?.repoId
        case .draft(let id): draft(id: id)?.repoId
        case .repo(let id): id
        default: nil
        }
    }

    /// The plus behind a project or a repo, and ⌘N: an empty chat in the project (spec, *Hoofdagent en uitbestede
    /// agents*). Without a repo it takes the one of what is selected, else the first (Besluiten, *Repo's in de boom*).
    /// An empty one of that repo that is already there is reused.
    func newAgent(projectId: Int64, repoId asked: Int64? = nil) {
        let workspace = workspace
        let repos = workspace.project(projectId).map { workspace.repos(of: $0).compactMap(\.id) } ?? []
        guard let repoId = AgentDraft.repo(asked: asked, selected: repoOfSelection(workspace), in: repos) else {
            errorMessage = String(localized: "Dit project heeft nog geen repo. Voeg er eerst een toe.")
            return
        }
        if let unused = AgentDraft.reusable(in: drafts, projectId: projectId, repoId: repoId) {
            selection = .draft(unused.id)
            return
        }
        let draft = AgentDraft(projectId: projectId, repoId: repoId, model: settings.preferences.featureModel)
        drafts.append(draft)
        selection = .draft(draft.id)
    }

    /// A draft made elsewhere, e.g. from a proposal of the project chat.
    func addDraft(_ draft: AgentDraft) {
        drafts.append(draft)
    }

    func update(_ draft: AgentDraft) {
        guard let index = drafts.firstIndex(where: { $0.id == draft.id }) else { return }
        drafts[index] = draft
    }

    func discard(_ draft: AgentDraft) {
        drafts.removeAll { $0.id == draft.id }
        if selection == .draft(draft.id) { selection = .project(draft.projectId) }
    }

    /// The first message: worktree, branch and port, then the setup script, then the session in auto mode. Nil
    /// when it did not work; the draft stays, with the message still in its field.
    @discardableResult
    func start(_ draft: AgentDraft, message: UserMessage) async -> AgentLauncher.Prepared? {
        guard let worktreeService, let sessions, let repo = repo(id: draft.repoId),
              var current = self.draft(id: draft.id), !current.isStarting else { return nil }
        current = draft
        current.isStarting = true
        update(current)
        do {
            let prepared = try await AgentLauncher(worktrees: worktreeService, sessions: sessions)
                .prepare(current, message: message, repo: repo)
            let shown = selection == .draft(draft.id)
            drafts.removeAll { $0.id == draft.id }
            if shown, let id = prepared.session.id { selection = .session(id) }
            reload()
            signalMonitor?.scheduleScan(repoId: repo.id!)
            if let warning = prepared.fetchWarning { show(warning) }
            Task {
                if prepared.worktree.setupState == .pending { await runSetup(prepared.worktree) }
                if let id = prepared.session.id { sessions.release(id) }
                updateKeepAwake()
            }
            return prepared
        } catch {
            current.isStarting = false
            update(current)
            errorMessage = error.localizedDescription
            return nil
        }
    }

    // MARK: Sessions

    /// *Leeg beginnen* (Besluiten, *Schone sessie*): the agent gets a new session without a first message in its
    /// worktree. The old session is archived; the changes stay.
    func startEmpty(_ session: Session) {
        guard let id = session.id else { return }
        do {
            if let fresh = try sessions?.startAfresh(id), let freshId = fresh.id {
                reload()
                selection = .session(freshId)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// *Starten* in *Fris verder met overdracht*: the new session with the handover. False when it did not start.
    func startFromHandoff(worktreeId: Int64, handover: String, next: String) async -> Bool {
        do {
            guard let fresh = try await handoffs?.start(worktreeId: worktreeId, handover: handover, next: next),
                  let id = fresh.id else { return false }
            reload()
            selection = .session(id)
            updateKeepAwake()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    /// Starts a session in an existing worktree and shows it.
    @discardableResult
    func startSession(
        worktree: Worktree, prompt: String, images: [PromptImage] = [], model: ModelChoice, waitForSlot: Bool = true
    ) -> Session? {
        guard let sessions, let id = worktree.id else { return nil }
        do {
            let session = try sessions.startSession(
                worktreeId: id, prompt: prompt, images: images, model: model, waitForSlot: waitForSlot)
            if let sid = session.id { selection = .session(sid) }
            if session.status == .queued {
                show(sessions.pausedUntil != nil ? String(localized: "Je abonnementslimiet is bereikt; de sessie wacht in de wachtrij.") : String(localized: "Alle plekken zijn bezet; de sessie staat in de wachtrij."))
            }
            updateKeepAwake()
            return session
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Keeps the Mac awake while an agent is at work (Instellingen).
    func updateKeepAwake() {
        keepAwake.set(settings.keepAwake && (sessions?.isBusy ?? false), reason: String(localized: "Kestrel: Claude-sessies zijn bezig"))
    }

    /// Stops every session process before the app quits; busy turns continue at the next launch.
    func shutdown() async {
        pullRequests?.stop()
        signalMonitor?.stop()
        for task in projectRunTasks.values { task.cancel() }
        terminals.closeEverything()
        connections?.shutdown()
        await sessions?.shutdown()
        keepAwake.set(false, reason: "")
    }

    // MARK: Updating with main

    /// *Merge main* or *Rebase op main*: Kestrel brings the branch up to date itself; the line goes into *Wat er
    /// gebeurde* (Besluiten, *Bijwerken met main*).
    func updateWithBase(_ worktree: Worktree, method: UpdateMethod) {
        guard let signalMonitor, let id = worktree.id else { return }
        Task {
            do {
                report(update: .success(try await signalMonitor.update(worktreeId: id, method: method)), of: worktree)
            } catch {
                report(update: .failure(error), of: worktree)
            }
        }
    }

    /// *Na deze beurt*: the update runs once Claude's turn in the worktree is over.
    func updateAfterTurn(_ worktree: Worktree, method: UpdateMethod) {
        guard let id = worktree.id else { return }
        signalMonitor?.updateAfterTurn(worktreeId: id, method: method)
    }

    func cancelUpdateAfterTurn(_ worktree: Worktree) {
        guard let id = worktree.id else { return }
        signalMonitor?.cancelUpdateAfterTurn(worktreeId: id)
    }

    private func report(update result: Result<UpdateResult, Error>, of worktree: Worktree) {
        switch result {
        case .success(let update):
            if case .conflicted = update.outcome {
                errorMessage = "\(worktree.branch): \(update.notice)"
            } else {
                show("\(worktree.branch): \(update.notice)")
            }
        case .failure(let error):
            errorMessage = "\(worktree.branch): \(error.localizedDescription)"
        }
        if let id = worktree.id { worktreeChanged(id) }
    }

    /// *Alles bijwerken*: every worktree of the repo that Kestrel can update itself.
    func updateAll(repoId: Int64) {
        guard let signalMonitor else { return }
        Task {
            let results = await signalMonitor.updateAll(repoId: repoId)
            let merged = results.values.filter { if case .success(let r) = $0, r.outcome == .merged { true } else { false } }.count
            let failed = results.filter { if case .success(let r) = $1, case .conflicted = r.outcome { true } else if case .failure = $1 { true } else { false } }
            for id in results.keys { worktreeChanged(id) }
            if failed.isEmpty {
                show(merged == 1 ? String(localized: "1 worktree bijgewerkt.") : String(localized: "\(merged) worktrees bijgewerkt."))
            } else {
                let branches = failed.keys.compactMap { worktree(id: $0)?.branch }.sorted().joined(separator: ", ")
                errorMessage = String(localized: "\(merged) bijgewerkt; niet gelukt: \(branches).")
            }
        }
    }

    /// *Laat Claude oplossen* or *Laat Claude bijwerken*: a message to the worktree's session, or a new session. The
    /// way of the repo unless `method` says otherwise.
    func askClaudeToUpdate(_ worktree: Worktree, method: UpdateMethod? = nil) {
        guard let signalMonitor, let id = worktree.id else { return }
        do {
            let hadWriter = sessions?.writer(worktreeId: id) != nil
            guard let session = try signalMonitor.askClaudeToUpdate(worktreeId: id, method: method) else { return }
            updateKeepAwake()
            show(hadWriter
                ? String(localized: "Gestuurd naar \(session.title).")
                : String(localized: "Nieuwe sessie in \(worktree.branch) werkt de branch bij."))
        } catch {
            errorMessage = error.localizedDescription
        }
    }


    // MARK: Requests (approvals, questions, plans)

    /// Answers a request from a card or a notification.
    func answer(_ record: PendingRequest, _ decision: Decision, summary: String) {
        guard let sessions, let id = record.id else { return }
        if !sessions.answer(id, decision, summary: summary) {
            show(String(localized: "Deze vraag is al beantwoord of vervallen."))
        }
        notifier.updateBadge()
    }

    /// The answer to a question of an MCP server.
    func answer(_ record: PendingRequest, _ reply: ServerQuestion.Reply) {
        guard let sessions, let id = record.id else { return }
        if !sessions.answer(id, reply) { show(String(localized: "Deze vraag is al beantwoord of vervallen.")) }
        notifier.updateBadge()
    }

    /// *Altijd toestaan in deze repo*, or *in dit project* on a card of the project chat.
    func allowAlways(_ record: PendingRequest) {
        guard let sessions, let id = record.id else { return }
        if sessions.session(record.sessionId)?.isProjectChat == true {
            allowAlwaysInChat(record)
            return
        }
        if sessions.allowAlways(id) {
            reload()
            let rules = record.request.suggestedRules.joined(separator: ", ")
            show(String(localized: "Altijd toegestaan in deze repo: \(rules)"))
        } else {
            show(String(localized: "Deze vraag is al beantwoord of vervallen."))
        }
        notifier.updateBadge()
    }

    /// *Aanpassen…*: Claude stays in plan mode and revises the plan with this feedback.
    func revisePlan(_ record: PendingRequest, feedback: String) {
        let text = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        answer(record, .deny(message: String(localized: "Pas het plan aan: \(text)")), summary: String(localized: "Aanpassen: \(text)"))
    }

    /// For notifications and cards: paths inside the session's worktree relative to it.
    func displayPath(_ text: String, sessionId: Int64) -> String {
        guard let session = session(id: sessionId), let worktree = worktree(id: session.worktreeId) else { return text }
        let prefix = worktree.path.hasSuffix("/") ? worktree.path : worktree.path + "/"
        return text.replacingOccurrences(of: prefix, with: "")
    }

    func revealTranscript(_ session: Session) {
        guard let url = sessions?.transcriptURL(for: session) else {
            show(String(localized: "Claude Code heeft voor deze sessie nog geen transcript."))
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    // MARK: Settings

    func update(_ change: (inout AppSettings) -> Void) {
        guard let database else { return }
        var copy = settings
        change(&copy)
        do {
            try database.save(copy)
            settings = copy
            applyTheme()
            updateKeepAwake()
            updates.configure(sourcePath: copy.sourcePath)
            if claude.settingsPath != copy.claudePath {
                claude.settingsPath = copy.claudePath
                supervisor?.runner = supervisorRunner()
                Task { await claude.check() }
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Toezicht's own `claude`, in a folder of its own in the data folder; nil without a `claude`.
    func supervisorRunner() -> (any SupervisorRunning)? {
        ClaudeCLI.locate(override: settings.claudePath).map {
            ClaudeSupervisorRunner(claude: $0, folder: paths.supportDirectory.appendingPathComponent("toezicht", isDirectory: true))
        }
    }

    func applyTheme() {
        switch settings.theme {
        case .system: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }

    // MARK: Language

    private static var defaultsDomain: String { Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName }

    func setLanguage(_ choice: LanguageChoice) {
        choice.store(in: .standard)
        languageChoice = choice
    }

    /// The chosen language differs from the one this run uses, so it needs a restart.
    var languageNeedsRestart: Bool {
        languageChoice.language(system: LanguageChoice.systemLanguage()) != runningLanguage
    }

    /// A restart is only possible from the app bundle, not from `swift run`.
    var canRelaunch: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// Quits the normal way (sessions stop with SIGINT and resume) and opens the app again.
    func relaunch() {
        do {
            try AppRelaunch(pid: ProcessInfo.processInfo.processIdentifier, app: Bundle.main.bundleURL,
                            supportDirectory: paths.supportOverride).launch()
            quitWithoutAsking = true
            Self.quit()
        } catch {
            errorMessage = String(localized: "Herstarten lukte niet: \(error.localizedDescription)")
        }
    }

    /// Quits from the run loop, not from the caller. `terminate` waits in a nested run loop for the reply to
    /// `applicationShouldTerminate`, and that reply comes from a task on the main actor (after `shutdown()`).
    /// Called from inside another task on the main actor, as the updater does, that task never got its turn:
    /// Kestrel hung while quitting, and every button whose work runs in a task did nothing.
    static func quit() {
        NSApp.perform(#selector(NSApplication.terminate(_:)), with: nil, afterDelay: 0)
    }

    /// Opens Instellingen › Updates.
    func showUpdates() {
        UserDefaults.standard.set(SettingsTab.updates.rawValue, forKey: SettingsTab.storageKey)
        NSApp.activate()
        openSettingsAction?()
    }

    // MARK: Notices

    private var noticeTask: Task<Void, Never>?

    func show(_ text: String) {
        notice = text
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            self?.notice = nil
        }
    }
}

/// *Ophalen van GitHub…* for a project.
struct FetchFromGitHubRequest: Identifiable {
    var projectId: Int64?
    let id = UUID()
}

/// A folder of a repo to look at before trusting it (`TrustReviewSheet`).
struct TrustReviewRequest: Identifiable {
    let repo: Repo
    let folder: URL
    /// What the window shows, and the only version it can approve.
    let report: TrustReport
    var id: String { folder.path }

    init(repo: Repo, folder: URL) {
        self.repo = repo
        self.folder = folder
        report = TrustScanner().scan(folder)
    }
}
