import AppKit
import Observation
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
        /// The project overview.
        case project(Int64)
        case area(Int64)
        /// A goal: its plan, subtasks and log.
        case goal(Int64)
        /// A subtask that has not started: what the orchestrator will ask.
        case task(Int64)
        case repo(Int64)
        /// The signals of a repo: overlap, conflicts, merge order (fase 5).
        case orchestrator(Int64)
        case worktree(Int64)
        case session(Int64)
        /// A subagent or background command of a session (PLAN, fase 8).
        case subagent(sessionId: Int64, taskId: String)
    }

    /// What the middle column shows (PLAN, fase 7): Toezicht, *Voor jou*, a project or an area.
    enum Scope: Hashable {
        case toezicht
        case inbox
        /// Gebruik en limieten (PLAN, fase 9 task 8).
        case usage
        case project(Int64)
        case area(Int64)
    }

    enum Layout: Hashable {
        case tree
        case board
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
    private(set) var busyWorktrees: Set<Int64> = []
    /// Worktrees whose session starts once their setup script is done, with the prompt.
    private(set) var pendingStarts: [Int64: String] = [:]

    var selection: Selection? = .toezicht
    var scope: Scope = .toezicht
    var layout: Layout = .tree
    /// *Alleen wat loopt*: the tree hides what is done or quiet.
    var onlyRunning = false
    /// Goals whose subtasks are folded away, by node id.
    var collapsed: Set<String> = []
    /// The item *Voor jou* shows big.
    var inboxSelection: String?
    /// What left *Voor jou* while it was open, newest first.
    private(set) var recentlyHandled: [HandledItem] = []
    /// The *+ Nieuw* sheet.
    var newWork: NewWorkRequest?
    var showNewProject = false
    /// *Ophalen van GitHub…* (patch v0.10.1).
    var fetchFromGitHub: FetchFromGitHubRequest?
    var editingArea: AreaEditRequest?
    /// *Repo koppelen* adds the repo to this project instead of making a new one.
    var linkRepoProject: Int64?
    private(set) var projects: [Project] = []
    private(set) var areas: [Area] = []
    /// Paths per area id.
    private(set) var areaPaths: [Int64: [AreaPath]] = [:]
    /// The project of each repo id.
    private(set) var projectOfRepo: [Int64: Int64] = [:]
    var showLinkRepo = false
    var newSession: NewSessionRequest?
    var showClaudeSetup = false
    /// ⌘K (PLAN, fase 10 task 2).
    var showSearch = false
    /// *Welkom bij Kestrel*: at the first start and after an update of Claude Code (PLAN, fase 10 task 3).
    var showWelcome = false
    /// git, gh and the GitHub login, for the welcome screen.
    var tools: ToolReport?
    var checkingTools = false
    /// Set by a restart or an update: quitting then needs no question about running agents.
    var quitWithoutAsking = false
    var newWorktreeRepo: Repo?
    var repoSettings: Repo?
    var trustReview: TrustReviewRequest?
    var errorMessage: String?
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
    /// Follows open pull requests: CI and merge (nil without gh).
    private(set) var pullRequests: PullRequestMonitor?
    /// Overlap, conflicts and numbers per repo, and updating worktrees with the base branch.
    private(set) var signalMonitor: SignalMonitor?
    /// The orchestrator: a goal per repo, spread over subtasks (PLAN, fase 6).
    private(set) var orchestrator: Orchestrator?
    /// Toezicht: signals, pausing and its own Claude session (PLAN, fase 9).
    private(set) var supervisor: Supervisor?
    /// Estimated costs and budgets of everything (decision V), refreshed after each turn and reload.
    private(set) var costs = CostReport(CostData())
    /// The orchestrator's own worktree per repo id; not in `worktrees`, but its session needs it.
    private(set) var orchestratorWorktrees: [Int64: Worktree] = [:]
    @ObservationIgnored private var reviewStores: [Int64: ReviewStore] = [:]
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
    /// Plans whose own worktree is being made, so a second click does nothing.
    private(set) var buildingPlans: Set<Int64> = []

    @ObservationIgnored private let paths: AppPaths

    init(paths: AppPaths = .standard) {
        self.paths = paths
        git = ToolLocator.standard.locate("git").map { GitService(git: $0) }
        // KESTREL_GH: another gh, for trying pull requests without GitHub (a fake that answers from files).
        gh = ToolLocator.standard.locate("gh", override: ProcessInfo.processInfo.environment["KESTREL_GH"]).map { GhService(gh: $0) }
        var opened: AppDatabase?
        do {
            try StartUnderNewName.moveData(paths)
            let database = try AppDatabase.open(paths: paths)
            opened = database
            self.database = database
            settings = try database.settings()
            // Repos an older version linked (after *Vorige versie terugzetten*) get a project of their own.
            try database.adoptReposWithoutProject()
            if let git {
                repoService = RepoService(database: database, git: git)
                let worktreeService = WorktreeService(database: database, git: git)
                try worktreeService.recoverInterruptedSetups()
                self.worktreeService = worktreeService
                let sessions = SessionManager(database: database, git: git)
                self.sessions = sessions
                let signalMonitor = SignalMonitor(database: database, git: git, sessions: sessions)
                self.signalMonitor = signalMonitor
                let pullRequests = gh.map { PullRequestMonitor(database: database, service: PullRequestService(git: git, gh: $0)) }
                self.pullRequests = pullRequests
                // Before `restore`: a resumed orchestrator needs its host for its launch and tools.
                let orchestrator = Orchestrator(database: database, git: git, sessions: sessions, signalMonitor: signalMonitor,
                                                pullRequests: pullRequests)
                orchestrator.load()
                self.orchestrator = orchestrator
                let supervisor = Supervisor(database: database, sessions: sessions, signalMonitor: signalMonitor)
                supervisor.orchestrator = orchestrator
                self.supervisor = supervisor
            } else {
                startupError = String(localized: "Git is niet gevonden. Installeer de Command Line Tools met `xcode-select --install`.")
            }
        } catch let problem as StartUnderNewName.Problem {
            startupError = problem.message
        } catch {
            startupError = String(localized: "De database kon niet worden geopend: \(error.localizedDescription)")
        }
        updates = UpdateManager(
            installed: InstalledApp(bundle: .main),
            service: UpdateService(git: git ?? GitService(git: URL(fileURLWithPath: "/usr/bin/git"))),
            paths: paths, database: opened)
        applyTheme()
        reload()
        // *Boom of bord bij openen* (Instellingen › Algemeen).
        layout = settings.preferences.startLayout == .board ? .board : .tree
        notifier.model = self
        notifier.start()
        sessions?.onAttention = { [weak self] attention in self?.notifier.post(attention) }
        sessions?.onStatusChanged = { [weak self] session, previous in
            self?.orchestrator?.sessionChanged(session, previous: previous)
        }
        orchestrator?.onAttention = { [weak self] attention in self?.notifier.post(orchestrator: attention) }
        orchestrator?.onChange = { [weak self] in self?.reload() }
        orchestrator?.prepareWorktree = { [weak self] repo, branch in
            guard let self else { throw CancellationError() }
            return try await self.prepareSubtaskWorktree(repo: repo, branch: branch)
        }
        supervisor?.runner = supervisorRunner()
        supervisor?.onSignal = { [weak self] signal in self?.notifier.post(signal: signal) }
        supervisor?.onReport = { [weak self] report in self?.notifier.post(report: report) }
        supervisor?.onLimitWarning = { [weak self] percent in
            let heaviest = (try? self?.database?.costData(since: Calendar.current.startOfDay(for: Date())))
                .map { CostReport($0).heaviestAgents(limit: 3).map(\.name) } ?? []
            self?.notifier.post(limitWarning: percent, heaviest: heaviest)
        }
        // Before `restore`: Toezicht hears every session from its first event.
        supervisor?.start()
        sessions?.restore()
        pullRequests?.onMerged = { [weak self] worktree, info in
            self?.orchestrator?.merged(worktree, info: info)
            return await self?.afterMerge(worktree, info)
        }
        pullRequests?.onChecksFailed = { [weak self] worktree, checks in
            self?.notifier.post(checksFailed: checks, worktree: worktree)
            self?.orchestrator?.checksFailed(worktree, checks: checks)
        }
        pullRequests?.start()
        sessions?.onTurnEnded = { [weak self] worktreeId in
            self?.signalMonitor?.scheduleScan(worktreeId: worktreeId)
            self?.refreshCosts()
        }
        supervisor?.onChange = { [weak self] in self?.refreshCosts() }
        signalMonitor?.onNewConflict = { [weak self] repo, key, signals in
            self?.notifier.post(conflict: key, repo: repo, signals: signals)
            self?.orchestrator?.conflict(key, signals: signals)
        }
        signalMonitor?.onFetched = { [weak self] repoId in self?.orchestrator?.fetched(repoId: repoId) }
        signalMonitor?.onAutoUpdated = { [weak self] worktree, result in
            self?.show(String(localized: "\(worktree.branch) is bijgewerkt met \(result.base)."))
        }
        signalMonitor?.start()
        updates.activeAgents = { [weak self] in self?.sessions?.activeCount ?? 0 }
        updates.quit = { [weak self] in
            self?.quitWithoutAsking = true
            NSApp.terminate(nil)
        }
        updates.onNewUpdate = { [weak self] update in self?.notifier.post(update: update) }
        updates.configure(sourcePath: settings.sourcePath, channel: settings.channel)
        updates.startAutomaticChecks()
        claude.settingsPath = settings.claudePath
        Task {
            await claude.check()
            decideWelcome()
        }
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
        return orchestratorWorktrees.values.first { $0.id == id }
    }

    func row(for worktree: Worktree) -> WorktreeRow? {
        rows[worktree.repoId]?.first { $0.worktree?.id == worktree.id }
    }

    var selectedRepoId: Int64? {
        switch selection {
        case .repo(let id), .orchestrator(let id): id
        case .worktree(let id): worktree(id: id)?.repoId
        case .session(let id), .subagent(let id, _): session(id: id).flatMap { worktree(id: $0.worktreeId) }?.repoId
        case .goal(let id): orchestrator?.goals[id]?.repoId
        case .project(let id): repos(projectId: id).first?.id
        case .area(let id): areas.first { $0.id == id }.flatMap { repos(projectId: $0.projectId).first?.id }
        case .task, .toezicht, .usage, nil: nil
        }
    }

    func project(id: Int64?) -> Project? {
        projects.first { $0.id == id }
    }

    func area(id: Int64?) -> Area? {
        areas.first { $0.id == id }
    }

    /// The repos of a project, by name.
    func repos(projectId: Int64) -> [Repo] {
        repos.filter { projectOfRepo[$0.id ?? -1] == projectId }
    }

    /// The tree, the board and *Voor jou*, from what the app knows now.
    var workspace: Workspace {
        var snapshot = WorkspaceSnapshot()
        snapshot.projects = projects
        snapshot.areas = areas
        snapshot.paths = areaPaths
        snapshot.repos = repos
        snapshot.projectOfRepo = projectOfRepo
        snapshot.worktrees = worktrees.values.flatMap { $0 }
        if let sessions {
            snapshot.sessions = sessions.sessions
            snapshot.requests = sessions.openRequests
            for session in sessions.sessions where session.status.isActive {
                guard let id = session.id, let runtime = sessions.runtime(id) else { continue }
                if runtime.isWorking { snapshot.working.insert(id) }
                snapshot.activity[id] = runtime.conversation.currentActivity
            }
        }
        if let orchestrator {
            snapshot.goals = orchestrator.activeGoals
            snapshot.goalsToMerge = orchestrator.goalsToMerge
            snapshot.tasks = orchestrator.tasks
            snapshot.cards = orchestrator.cards
        }
        return Workspace(snapshot)
    }

    /// The area in view, for *+ Nieuw in …*.
    var contextAreaId: Int64? {
        if case .area(let id) = scope { return id }
        switch selection {
        case .area(let id): return id
        case .goal(let id): return orchestrator?.goals[id].flatMap(areaId(of:))
        default: return nil
        }
    }

    /// The running goal in view, for *Taak in …*: the goal itself, or the goal of a subtask.
    var contextGoalId: Int64? {
        switch selection {
        case .goal(let id): return orchestrator?.goals[id] != nil ? id : nil
        case .task(let id): return workspace.node(id: "task-\(id)")?.goalId
        case .session(let id), .subagent(let id, _): return workspace.node(sessionId: id)?.goalId
        case .worktree(let id): return workspace.node(worktreeId: id)?.goalId
        default: return nil
        }
    }

    /// The area of a goal: its own, or *Meerdere onderdelen* of its repo's project.
    func areaId(of goal: OrchestratorGoal) -> Int64? {
        if let id = goal.areaId, area(id: id) != nil { return id }
        guard let project = projectOfRepo[goal.repoId] else { return nil }
        return areas.first { $0.projectId == project && $0.isCross }?.id
    }

    // MARK: Moving around

    /// A row of the sidebar: the middle column shows it, and the focus its overview.
    func show(_ scope: Scope) {
        self.scope = scope
        switch scope {
        case .toezicht: selection = .toezicht
        case .usage: selection = .usage
        case .inbox:
            let waiting = workspace.waiting
            if !waiting.contains(where: { $0.id == inboxSelection }) { inboxSelection = waiting.first?.id }
        case .project(let id): selection = .project(id)
        case .area(let id): selection = .area(id)
        }
    }

    /// What the focus panel shows for a row of the tree.
    func selection(for node: AgentNode) -> Selection {
        switch node.kind {
        case .goal(let id): .goal(id)
        case .task(_, let taskId): node.sessionId.map(Selection.session) ?? node.worktreeId.map(Selection.worktree) ?? .task(taskId)
        case .feature(let worktreeId): node.sessionId.map(Selection.session) ?? .worktree(worktreeId)
        }
    }

    /// Opens a node in the tree, e.g. from the board: in its project or area, with its goal unfolded.
    func reveal(_ node: AgentNode) {
        showInTree(areaId: node.areaId, projectId: node.projectId)
        if let goalId = node.goalId, !node.isGoal { collapsed.remove("goal-\(goalId)") }
        selection = selection(for: node)
    }

    /// The tree with this area in view; the scope stays when it already shows the area.
    func showInTree(areaId: Int64, projectId: Int64) {
        layout = .tree
        switch scope {
        case .project(let id) where id == projectId: break
        case .area(let id) where id == areaId: break
        default: scope = .area(areaId)
        }
    }

    /// *+ Nieuw* in the area and goal in view.
    func openNewWork() {
        guard !projects.isEmpty else { return }
        newWork = NewWorkRequest(areaId: contextAreaId, goalId: contextGoalId)
    }

    /// Items left *Voor jou*: they go to *Net afgehandeld*, and the one shown makes way for the next.
    func waitingChanged(from old: [WaitingItem], to new: [WaitingItem]) {
        let remaining = Set(new.map(\.id))
        let gone = old.filter { !remaining.contains($0.id) }
        guard !gone.isEmpty else { return }
        recentlyHandled.insert(contentsOf: gone.reversed().map {
            HandledItem(id: $0.id, kind: $0.kind, title: $0.title, nodeId: $0.nodeId)
        }, at: 0)
        recentlyHandled = Array(recentlyHandled.prefix(20))
        if let selected = inboxSelection, !remaining.contains(selected) {
            // The one that took its place: the next oldest that is still there.
            let index = old.firstIndex { $0.id == selected } ?? 0
            inboxSelection = old[index...].first { remaining.contains($0.id) }?.id ?? new.last?.id
        }
    }

    /// *Voor jou* with this item big.
    func openInbox(_ itemId: String? = nil) {
        layout = .tree
        scope = .inbox
        inboxSelection = itemId ?? workspace.waiting.first?.id
    }

    var selectedSessionId: Int64? {
        if case .session(let id) = selection { return id }
        return nil
    }

    func session(id: Int64) -> Session? {
        sessions?.session(id)
    }

    /// Open sessions of a worktree, oldest first.
    func openSessions(worktreeId: Int64) -> [Session] {
        sessions?.sessions(worktreeId: worktreeId).filter { $0.status != .done } ?? []
    }

    /// Reloads repos and worktrees from the database, then git status in the background.
    /// Reads the costs again: after a turn, a new budget or a reload.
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
            var projectAreas: [Area] = []
            var paths: [Int64: [AreaPath]] = [:]
            var owners: [Int64: Int64] = [:]
            for project in projects {
                guard let id = project.id else { continue }
                projectAreas += try database.areas(projectId: id)
                paths.merge(try database.paths(projectId: id)) { a, _ in a }
                for repo in try database.repos(projectId: id) {
                    if let repoId = repo.id { owners[repoId] = id }
                }
            }
            areas = projectAreas
            areaPaths = paths
            projectOfRepo = owners
            var map: [Int64: [Worktree]] = [:]
            var own: [Int64: Worktree] = [:]
            for repo in repos {
                guard let id = repo.id else { continue }
                map[id] = try database.worktrees(repoId: id)
                own[id] = try database.orchestratorWorktree(repoId: id)
                trustReports[id] = TrustScanner().scan(repo.url)
            }
            worktrees = map
            orchestratorWorktrees = own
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
        if case .orchestrator(let id) = selection, repo(id: id) == nil { selection = nil }
        if case .project(let id) = selection, project(id: id) == nil { selection = .toezicht }
        if case .area(let id) = selection, area(id: id) == nil { selection = .toezicht }
        switch scope {
        case .project(let id) where project(id: id) == nil: show(.toezicht)
        case .area(let id) where area(id: id) == nil: show(.toezicht)
        default: break
        }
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
            // A commit, merge or checkout: the orchestrator looks again (SPEC, "Orchestrator": "Wanneer").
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
            for session in self.openSessions(worktreeId: id) {
                if let sid = session.id { await self.sessions?.refreshReview(sid) }
            }
        }
    }

    // MARK: Review and pull requests

    /// The review of a worktree, made the first time it is needed.
    func reviewStore(for worktreeId: Int64) -> ReviewStore? {
        if let store = reviewStores[worktreeId] { return store }
        guard let database, let git else { return nil }
        let store = ReviewStore(worktreeId: worktreeId, database: database, service: ReviewService(git: git))
        reviewStores[worktreeId] = store
        return store
    }

    /// After GitHub merged the PR: archive and clean up as the worktree asks, then tell the user.
    private func afterMerge(_ worktree: Worktree, _ info: PullRequestInfo) async -> String? {
        guard let database, let sessions, let worktreeService, let git, let id = worktree.id else { return nil }
        let latest = sessions.sessions(worktreeId: id).last?.id
        let note = await MergeCleanup(database: database, sessions: sessions, worktrees: worktreeService, git: git)
            .run(worktree, mergedHead: info.headRefOid)
        if (try? database.worktree(id: id))?.status == .removed {
            terminals.closeAll(worktreeId: id)
            reviewStores[id] = nil
            if selection == .worktree(id) { selection = .repo(worktree.repoId) }
        }
        reload()
        notifier.post(merged: info, worktree: worktree, note: note, sessionId: latest)
        Task { await signalMonitor?.afterMerge(repoId: worktree.repoId) }
        return note
    }

    // MARK: Repos

    /// Links a repo: into the project *Repo toevoegen…* was chosen in, or into a new project of its own.
    func link(_ draft: Repo, trusted: Bool) throws {
        guard let repoService else { return }
        let projectId = linkRepoProject.flatMap { project(id: $0)?.id }
        let repo = try repoService.link(draft, trusted: trusted, projectId: projectId)
        reload()
        if let id = repo.id { Task { await signalMonitor?.refresh(repoId: id) } }
        if let id = repo.id { selection = .repo(id) }
        show(String(localized: "\(repo.name) is gekoppeld."))
    }

    /// Saves an area from *Onderdeel bewerken* with its paths (repo and folder); a new one is added at the end.
    func saveArea(_ area: Area, paths: [(repoId: Int64, path: String)]) throws {
        guard let database else { return }
        var saved = area
        if area.id == nil { saved = try database.insert(area) } else { try database.update(area) }
        guard let id = saved.id else { return }
        if !saved.isCross {
            var seen = Set<AreaPath>()
            let rows = paths.map { AreaPath(areaId: id, repoId: $0.repoId, path: $0.path) }.filter { seen.insert($0).inserted }
            try database.setPaths(rows, areaId: id)
        }
        reload()
        for repoId in Set(paths.map(\.repoId)) { Task { await signalMonitor?.refresh(repoId: repoId) } }
        if area.id == nil {
            layout = .tree
            show(.area(id))
        }
    }

    /// Removes an area; its goals and own features go to *Meerdere onderdelen*.
    func deleteArea(id: Int64) {
        guard let database else { return }
        do {
            let name = area(id: id)?.displayName ?? ""
            try database.deleteArea(id: id)
            reload()
            show(String(localized: "\(name) is verwijderd."))
        } catch {
            errorMessage = error.localizedDescription
        }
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

    /// Removes a project without repos, with its areas.
    func deleteProject(id: Int64) {
        guard let database else { return }
        do {
            try database.deleteProject(id: id)
            show(.toezicht)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Makes the project of *Nieuw project* and shows it.
    func createProject(_ setup: ProjectSetup) throws {
        guard let repoService else { return }
        let project = try repoService.createProject(setup)
        reload()
        for repo in repos where projectOfRepo[repo.id ?? -1] == project.id {
            if let id = repo.id { Task { await signalMonitor?.refresh(repoId: id) } }
        }
        if let id = project.id {
            layout = .tree
            show(.project(id))
        }
        show(String(localized: "Project \(project.name) is gemaakt."))
    }

    func save(_ repo: Repo) {
        guard let database else { return }
        do {
            try database.update(repo)
            reload()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Trusts the repo as it is in `folder` (main checkout by default), or revokes trust.
    func setTrusted(_ repo: Repo, _ trusted: Bool, folder: URL? = nil) {
        guard let repoService else { return }
        do {
            try repoService.setTrusted(repo, trusted, folder: folder)
            reload()
            show(trusted ? String(localized: "\(repo.name) is vertrouwd.") : String(localized: "Vertrouwen ingetrokken: sessies draaien zonder hooks en MCP-servers."))
        } catch {
            errorMessage = error.localizedDescription
        }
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

    /// Removes a worktree; refuses (with a message) when it has uncommitted changes.
    func remove(_ worktree: Worktree) async {
        guard let worktreeService, let id = worktree.id, let repo = repo(id: worktree.repoId) else { return }
        if openSessions(worktreeId: id).contains(where: { $0.status.isActive || $0.status == .queued }) {
            errorMessage = String(localized: "Er loopt nog een sessie in deze worktree. Stop of archiveer die eerst.")
            return
        }
        busyWorktrees.insert(id)
        defer { busyWorktrees.remove(id) }
        do {
            let result = try await worktreeService.remove(worktree, repo: repo)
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

    /// *Toch weggooien* in Opruimen, after the user confirmed: the uncommitted changes go with the worktree.
    func removeDiscardingChanges(_ worktree: Worktree) async {
        guard let worktreeService, let id = worktree.id, let repo = repo(id: worktree.repoId) else { return }
        if openSessions(worktreeId: id).contains(where: { $0.status.isActive || $0.status == .queued }) {
            errorMessage = String(localized: "Er loopt nog een sessie in deze worktree. Stop of archiveer die eerst.")
            return
        }
        busyWorktrees.insert(id)
        defer { busyWorktrees.remove(id) }
        do {
            try await worktreeService.removeDiscardingChanges(worktree, repo: repo)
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

    /// The chosen editor from the settings, else the app macOS opens the file with.
    func openInEditor(_ url: URL) {
        if let editor = settings.defaultEditor?.trimmingCharacters(in: .whitespaces), !editor.isEmpty {
            let app = URL(fileURLWithPath: PathFormatting.expand(editor))
            NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    func openInFinder(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    // MARK: Sessions

    /// Starts a session in an existing worktree and shows it.
    @discardableResult
    func startSession(
        worktree: Worktree, prompt: String, images: [PromptImage] = [], model: ModelChoice, mode: PermissionMode, waitForSlot: Bool = true
    ) -> Session? {
        guard let sessions, let id = worktree.id else { return nil }
        do {
            let session = try sessions.startSession(
                worktreeId: id, prompt: prompt, images: images, model: model, mode: mode, waitForSlot: waitForSlot)
            if let sid = session.id { selection = .session(sid) }
            if session.planOnly {
                show(String(localized: "Deze worktree heeft al een schrijvende sessie; deze sessie mag alleen plannen."))
            } else if session.status == .queued {
                show(sessions.pausedUntil != nil ? String(localized: "Je abonnementslimiet is bereikt; de sessie wacht in de wachtrij.") : String(localized: "Alle plekken zijn bezet; de sessie staat in de wachtrij."))
            }
            updateKeepAwake()
            return session
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Creates a worktree and shows it; once its setup script is done, the session starts there.
    func startSessionInNewWorktree(
        repo: Repo, branch: String, prompt: String, images: [PromptImage] = [], model: ModelChoice, mode: PermissionMode,
        waitForSlot: Bool, areaId: Int64? = nil
    ) async throws {
        guard let worktreeService else { return }
        let created = try await worktreeService.create(repo: repo, branch: branch, areaId: areaId)
        reload()
        guard let id = created.worktree.id else { return }
        selection = .worktree(id)
        if let warning = created.fetchWarning { show(warning) }
        pendingStarts[id] = prompt
        Task {
            var worktree = created.worktree
            if worktree.setupState == .pending {
                await runSetup(worktree)
                if let fresh = try? database?.worktree(id: id) { worktree = fresh }
            }
            pendingStarts[id] = nil
            guard worktree.setupState != .failed else {
                errorMessage = String(localized: "Het setup-script van \(worktree.branch) is mislukt, dus de sessie is niet gestart. Bekijk de log en start de sessie in de worktree.")
                return
            }
            // Only jump to the session when the user is still looking at this worktree.
            let follow = selection == .worktree(id)
            let previous = selection
            startSession(worktree: worktree, prompt: prompt, images: images, model: model, mode: mode, waitForSlot: waitForSlot)
            if !follow { selection = previous }
        }
    }

    /// A worktree for a subtask of the orchestrator, with its setup script shown live like any other.
    private func prepareSubtaskWorktree(repo: Repo, branch: String) async throws -> Worktree {
        guard let worktreeService, let database else { throw CancellationError() }
        let created = try await worktreeService.create(repo: repo, branch: branch)
        reload()
        signalMonitor?.scheduleScan(repoId: created.worktree.repoId)
        var worktree = created.worktree
        if worktree.setupState == .pending, let id = worktree.id {
            await runSetup(worktree)
            if let fresh = try? database.worktree(id: id) { worktree = fresh }
        }
        return worktree
    }

    /// Keeps the Mac awake while an agent is at work (Instellingen).
    func updateKeepAwake() {
        keepAwake.set(settings.keepAwake && (sessions?.isBusy ?? false), reason: String(localized: "Kestrel: Claude-sessies zijn bezig"))
    }

    /// Stops every session process before the app quits; busy turns continue at the next launch.
    func shutdown() async {
        pullRequests?.stop()
        signalMonitor?.stop()
        terminals.closeEverything()
        await sessions?.shutdown()
        keepAwake.set(false, reason: "")
    }

    var hasLiveProcesses: Bool {
        sessions?.runtimes.values.contains { $0.hasProcess } ?? false
    }

    // MARK: Updating with main

    /// *Bijwerken met main*: Kestrel merges the base branch in itself; a line goes into the conversation.
    func updateWithBase(_ worktree: Worktree) {
        guard let signalMonitor, let id = worktree.id else { return }
        Task {
            do {
                let result = try await signalMonitor.update(worktreeId: id)
                if case .conflicted = result.outcome {
                    errorMessage = result.notice
                } else {
                    show("\(worktree.branch): \(result.notice)")
                }
                worktreeChanged(id)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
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
                errorMessage = String(localized: "\(merged) bijgewerkt; niet gelukt: \(branches). Bekijk ze in de orchestrator.")
            }
        }
    }

    /// *Laat Claude oplossen* or *Laat Claude bijwerken*: a message to the worktree's session, or a new session.
    func askClaudeToUpdate(_ worktree: Worktree) {
        guard let signalMonitor, let id = worktree.id else { return }
        do {
            let hadWriter = sessions?.writer(worktreeId: id) != nil
            guard let session = try signalMonitor.askClaudeToUpdate(worktreeId: id) else { return }
            updateKeepAwake()
            show(hadWriter
                ? String(localized: "Gestuurd naar \(session.title).")
                : String(localized: "Nieuwe sessie in \(worktree.branch) werkt de branch bij."))
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func orchestratorSettings(repoId: Int64) -> OrchestratorSettings {
        (try? database?.orchestratorSettings(repoId: repoId)) ?? OrchestratorSettings(repoId: repoId)
    }

    /// Saves the orchestrator options and looks again.
    func save(_ settings: OrchestratorSettings) {
        guard let database else { return }
        do {
            try database.save(settings)
            orchestratorSettingsRevision += 1
            signalMonitor?.scheduleScan(repoId: settings.repoId)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Gives the orchestrator of a repo a goal, in an area (PLAN, fase 6 and 7). Nil when it could not start.
    @discardableResult
    func giveGoal(repoId: Int64, areaId: Int64? = nil, text: String, images: [PromptImage] = []) async -> OrchestratorGoal? {
        guard let orchestrator else { return nil }
        do {
            let goal = try await orchestrator.startGoal(repoId: repoId, areaId: areaId, text: text, images: images)
            reload()
            updateKeepAwake()
            return goal
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    /// Gives a running goal one more task; its orchestrator puts it in the plan.
    func addTask(goalId: Int64, text: String, images: [PromptImage] = []) {
        orchestrator?.addTask(goalId: goalId, text: text, images: images)
    }

    /// Changes when orchestrator options are saved, so views that read them from the database redraw.
    private(set) var orchestratorSettingsRevision = 0

    // MARK: Requests (approvals, questions, plans)

    /// Answers a request from a card or a notification.
    func answer(_ record: PendingRequest, _ decision: Decision, summary: String) {
        guard let sessions, let id = record.id else { return }
        if !sessions.answer(id, decision, summary: summary) {
            show(String(localized: "Deze vraag is al beantwoord of vervallen."))
        }
        notifier.updateBadge()
    }

    /// *Altijd toestaan in deze repo*.
    func allowAlways(_ record: PendingRequest) {
        guard let sessions, let id = record.id else { return }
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

    /// The plan of a plan-only session (SPEC, Besluiten "Plan van een tweede sessie"): a new worktree with its
    /// own branch and a new session that builds the plan; the planning session is archived.
    func buildPlanInOwnWorktree(_ record: PendingRequest, mode: PermissionMode) {
        guard let sessions, let id = record.id, !buildingPlans.contains(id),
              let session = session(id: record.sessionId), let sessionId = session.id,
              let worktree = worktree(id: session.worktreeId), let repo = repo(id: worktree.repoId),
              let plan = record.request.plan else { return }
        buildingPlans.insert(id)
        Task {
            defer { buildingPlans.remove(id) }
            do {
                let branch = try await freeBranch(for: session.title, in: repo)
                // The first line becomes the new session's title.
                let prompt = "\(session.title)\n\n" + String(localized: "Voer dit plan uit; het is in een andere sessie goedgekeurd:") + "\n\n\(plan)"
                try await startSessionInNewWorktree(repo: repo, branch: branch, prompt: prompt, model: session.model,
                                                    mode: mode, waitForSlot: true, areaId: worktree.areaId)
                sessions.answer(id, .deny(message: String(localized: "Het plan is goedgekeurd en wordt in een eigen worktree uitgevoerd door een nieuwe sessie. Je hoeft hier niets meer te doen.")),
                                summary: String(localized: "Plan akkoord · bouwt in \(branch)"))
                sessions.archive(sessionId)
                notifier.updateBadge()
                show(String(localized: "Het plan wordt gebouwd in \(branch)."))
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// A new branch for a plan: the suggestion from the title, with -2, -3, … when that one is taken.
    func freeBranch(for title: String, in repo: Repo) async throws -> String {
        guard let worktreeService else { throw WorktreeError.invalidBranchName("") }
        let suggested = BranchName.suggest(from: title)
        let base = suggested.isEmpty ? "feat/plan" : suggested
        for attempt in 1...20 {
            let branch = attempt == 1 ? base : "\(base)-\(attempt)"
            do {
                if case .newBranch = try await worktreeService.plan(repo: repo, branch: branch).source { return branch }
            } catch WorktreeError.folderExists, WorktreeError.branchCheckedOut {
                continue
            }
        }
        throw WorktreeError.folderExists(repo.worktreeRootURL.appendingPathComponent(base).path)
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
            updates.configure(sourcePath: copy.sourcePath, channel: copy.channel)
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
            NSApp.terminate(nil)
        } catch {
            errorMessage = String(localized: "Herstarten lukte niet: \(error.localizedDescription)")
        }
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

/// What the Nieuwe sessie sheet starts with.
struct NewSessionRequest: Identifiable {
    var repoId: Int64?
    var worktreeId: Int64?
    var prompt = ""
    var images: [PromptImage] = []
    let id = UUID()
}

/// What the *+ Nieuw* sheet starts with: where, and a goal, an own feature or a task for a goal that runs.
struct NewWorkRequest: Identifiable {
    enum Kind: Hashable {
        case goal
        case feature
        case task
    }

    var areaId: Int64?
    /// The goal a task goes to.
    var goalId: Int64?
    var kind: Kind = .goal
    let id = UUID()
}

/// *Ophalen van GitHub…* for a project, with the area the worktrees go to.
struct FetchFromGitHubRequest: Identifiable {
    var projectId: Int64?
    var areaId: Int64?
    let id = UUID()
}

/// Something that left *Voor jou*, for *Net afgehandeld*.
struct HandledItem: Identifiable {
    var id: String
    var kind: WaitingItem.Kind
    var title: String
    var nodeId: String
}

/// *Onderdeel bewerken*: an area that exists, or a new one (no id yet).
struct AreaEditRequest: Identifiable {
    var area: Area
    var id: String { area.id.map { "area-\($0)" } ?? "new-\(area.projectId)" }
}

/// A request to look at what a folder brings along and decide on trust.
struct TrustReviewRequest: Identifiable {
    var repo: Repo
    var folder: URL
    var id: String { folder.path }
}
