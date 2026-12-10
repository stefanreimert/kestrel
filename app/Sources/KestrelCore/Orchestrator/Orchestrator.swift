import Foundation
import Observation

public enum OrchestratorError: Error, LocalizedError, Equatable {
    case goalMissing
    case emptyGoal
    case folderExists(String)
    /// The area is not one of the repo's project.
    case areaNotInProject

    public var errorDescription: String? {
        switch self {
        case .areaNotInProject: localized("Dit onderdeel hoort niet bij het project van deze repo.")
        case .goalMissing: localized("Dit doel bestaat niet meer.")
        case .emptyGoal: localized("Beschrijf eerst het doel.")
        case .folderExists(let path): localized("\(PathFormatting.abbreviate(path)) bestaat al en is geen worktree van deze repo.")
        }
    }
}

/// Something about the orchestrator the user should hear about.
public enum OrchestratorAttention: Sendable, Equatable {
    /// A plan waits for approval.
    case planReady(goalId: Int64, repoId: Int64)
    /// The orchestrator wants to send a message to a session the user started.
    case messageCard(id: UUID, repoId: Int64)
    case goalDone(goalId: Int64, repoId: Int64, summary: String)
    /// The orchestrator asks for more budget (the *Budget* card).
    case budgetRequested(goalId: Int64, repoId: Int64)
}

/// A message from the orchestrator to a session the user started: it goes only after the user approves it
/// (PLAN, besluit L). Kept in memory: a card that is open when the app quits expires.
public struct MessageCard: Sendable, Equatable, Identifiable {
    public var id = UUID()
    public var goalId: Int64
    public var repoId: Int64
    public var worktreeId: Int64
    public var branch: String
    public var text: String
    public var reason: String?
    public var createdAt = Date()
}

/// The orchestrator (SPEC, "Orchestrator"; PLAN, fase 6): one session per goal that plans subtasks, starts
/// worktrees and sessions for them after the user's approval, and follows them. It reads and decides; the sessions
/// write the code. Its tools reach Kestrel over its own `claude` process (`SessionHost`).
///
/// More goals can run in one repo at the same time (PLAN, besluit U), each with its own orchestrator session. They
/// share the repo's `_orchestrator` checkout: none of them writes there (NOTES, "Orchestrators delen een map").
@MainActor @Observable
public final class Orchestrator: SessionHost {
    public struct Configuration: Sendable {
        /// Events within this time become one message (PLAN, fase 6 task 5).
        public var eventDelay: Duration = .seconds(10)

        public init() {}
    }

    public static let serverName = "kestrel"
    /// Only reading tools; writing is for the sessions (NOTES, "Orchestrator: alleen lezen").
    public static let builtInTools = ["Read", "Grep", "Glob", "Bash", "AskUserQuestion"]
    static let worktreeFolder = "_orchestrator"

    /// The goals that run now, by goal id.
    public internal(set) var goals: [Int64: OrchestratorGoal] = [:]
    /// Done goals whose pull requests wait to be merged in the orchestrator's order (*Doel klaar*).
    public internal(set) var goalsToMerge: [OrchestratorGoal] = []
    /// Subtasks by goal id, by number.
    public internal(set) var tasks: [Int64: [OrchestratorTask]] = [:]
    public internal(set) var cards: [MessageCard] = []
    /// Goals whose worktree or session is being made.
    public internal(set) var startingGoals: Set<Int64> = []
    /// Subtasks whose worktree or pull request is being made.
    public internal(set) var busyTasks: Set<Int64> = []
    public var problem: String?

    @ObservationIgnored public var onAttention: (@MainActor (OrchestratorAttention) -> Void)?
    /// Makes the worktree of a subtask, setup script included. The app sets it so its screens show the setup;
    /// without it the orchestrator uses `WorktreeService` directly.
    @ObservationIgnored public var prepareWorktree: (@MainActor (Repo, String) async throws -> Worktree)?
    /// Something changed that the app's lists should show (a worktree, a session).
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?
    @ObservationIgnored public var pullRequests: PullRequestMonitor?

    @ObservationIgnored public let configuration: Configuration
    @ObservationIgnored let database: AppDatabase
    @ObservationIgnored let git: GitService
    @ObservationIgnored let sessions: SessionManager
    @ObservationIgnored let signalMonitor: SignalMonitor
    @ObservationIgnored let worktrees: WorktreeService
    @ObservationIgnored var pendingEvents: [Int64: [String]] = [:]
    @ObservationIgnored var deliveries: [Int64: Task<Void, Never>] = [:]
    /// The `_orchestrator` checkout being made or moved, by repo: two goals that start together wait for one.
    @ObservationIgnored var worktreeJobs: [Int64: Task<Worktree, any Error>] = [:]
    /// The goal whose orchestrator session is being created: it launches before the goal knows its session.
    @ObservationIgnored var launchingGoal: Int64?
    @ObservationIgnored let server = MCPToolServer(name: Orchestrator.serverName, version: "1", tools: OrchestratorText.tools)

    public init(database: AppDatabase, git: GitService, sessions: SessionManager, signalMonitor: SignalMonitor,
                pullRequests: PullRequestMonitor? = nil, configuration: Configuration = Configuration()) {
        self.database = database
        self.git = git
        self.sessions = sessions
        self.signalMonitor = signalMonitor
        self.worktrees = WorktreeService(database: database, git: git)
        self.pullRequests = pullRequests
        self.configuration = configuration
        sessions.host = self
    }

    // MARK: Reading

    /// The goals that run in a repo now, oldest first.
    public func goals(repoId: Int64) -> [OrchestratorGoal] {
        goals.values.filter { $0.repoId == repoId }.sorted { ($0.createdAt, $0.id ?? 0) < ($1.createdAt, $1.id ?? 0) }
    }

    /// All goals that run now, oldest first.
    public var activeGoals: [OrchestratorGoal] {
        goals.values.sorted { ($0.createdAt, $0.id ?? 0) < ($1.createdAt, $1.id ?? 0) }
    }

    public func tasks(goalId: Int64) -> [OrchestratorTask] { tasks[goalId] ?? [] }

    public func cards(repoId: Int64) -> [MessageCard] { cards.filter { $0.repoId == repoId } }

    /// Earlier goals of a repo that are done or stopped, newest first.
    public func history(repoId: Int64) -> [OrchestratorGoal] {
        ((try? database.goals(repoId: repoId)) ?? []).filter { !$0.status.isActive }
    }

    /// The active goal whose orchestrator session this is.
    public func goal(sessionId: Int64) -> OrchestratorGoal? {
        goals.values.first { $0.sessionId == sessionId }
    }

    /// The subtask of an active goal that runs in this worktree.
    public func task(worktreeId: Int64) -> OrchestratorTask? {
        for (goalId, list) in tasks where goals.values.contains(where: { $0.id == goalId }) {
            if let task = list.first(where: { $0.worktreeId == worktreeId }) { return task }
        }
        return nil
    }

    /// Whether the session is an orchestrator (of any goal, also a finished one).
    public func isOrchestrator(sessionId: Int64) -> Bool {
        guard let session = sessions.session(sessionId) else { return false }
        return (try? database.worktree(id: session.worktreeId))?.isOrchestrator ?? false
    }

    /// Tokens of the orchestrator session of a goal (PLAN, fase 6 task 8).
    public func usage(goalId: Int64) -> TokenUsage {
        guard let goal = (try? database.goal(id: goalId)) ?? nil, let sessionId = goal.sessionId else { return TokenUsage() }
        return (try? database.totalUsage(sessionId: sessionId)) ?? TokenUsage()
    }

    // MARK: Loading

    /// Reads the goals that were active when the app quit. Subtasks whose start was cut off go back to planned.
    public func load() {
        do {
            for goal in try database.activeGoals() {
                guard let goalId = goal.id else { continue }
                goals[goalId] = goal
                var list = try database.tasks(goalId: goalId)
                for index in list.indices where list[index].status == .started && list[index].sessionId == nil
                    && list[index].worktreeId == nil {
                    list[index].status = .planned
                    list[index].record(localized("Starten onderbroken: Kestrel werd afgesloten"))
                    try database.update(list[index])
                }
                tasks[goalId] = list
            }
            goalsToMerge = try database.goalsToMerge()
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: Goals

    /// Starts a goal in an area of the repo's project (nil: *Meerdere onderdelen*): makes or refreshes the repo's
    /// `_orchestrator` checkout and starts a new orchestrator session with the goal, its area and the overview. Other
    /// goals in the repo keep running (PLAN, besluit U).
    @discardableResult
    public func startGoal(repoId: Int64, areaId: Int64? = nil, text: String,
                          images: [PromptImage] = []) async throws -> OrchestratorGoal {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw OrchestratorError.emptyGoal }
        guard let repo = try database.repo(id: repoId) else { throw OrchestratorError.goalMissing }
        let projectId = try database.project(repoId: repoId)?.id
        var area: Area?
        if let areaId {
            area = try database.area(id: areaId)
            guard let found = area, found.projectId == projectId else { throw OrchestratorError.areaNotInProject }
        } else if let projectId {
            area = try database.crossArea(projectId: projectId)
        }
        var goal = OrchestratorGoal(repoId: repoId, areaId: area?.id, text: text)
        // The budget is fixed when the goal starts (decision W): a later change to the defaults does not move it.
        let defaultBudget = try database.settings().goalBudgetUsd
        goal.budgetUsd = area?.goalBudgetUsd ?? defaultBudget
        goal = try database.insert(goal)
        guard let goalId = goal.id else { throw OrchestratorError.goalMissing }
        goals[goalId] = goal
        tasks[goalId] = []
        startingGoals.insert(goalId)
        defer { startingGoals.remove(goalId) }
        do {
            let worktree = try await ensureWorktree(repo)
            let settings = try database.orchestratorSettings(repoId: repoId)
            let message = OrchestratorText.firstMessage(goal: text, area: try database.areaSummary(for: goal),
                                                        budget: goal.budgetUsd, digest: digest(goalId: goalId), images: images.count)
            launchingGoal = goalId
            defer { launchingGoal = nil }
            let session = try sessions.startSession(worktreeId: worktree.id ?? -1, prompt: message, images: images,
                                                    model: area?.orchestratorModel ?? settings.orchestratorModel,
                                                    mode: .default)
            goal.sessionId = session.id
            try database.update(goal)
            goals[goalId] = goal
            onChange?()
            return goal
        } catch {
            goal.status = .stopped
            goal.endedAt = Date()
            try? database.update(goal)
            goals[goalId] = nil
            tasks[goalId] = nil
            throw error
        }
    }

    /// *Akkoord* on the plan card: the orchestrator may start its subtasks.
    public func approvePlan(goalId: Int64) {
        guard var goal = activeGoal(goalId), goal.status == .awaitingApproval else { return }
        goal.status = .running
        save(goal)
        send(OrchestratorText.planApproved, to: goal)
    }

    /// *Aanpassen…*: the orchestrator revises the plan with this feedback.
    public func revisePlan(goalId: Int64, feedback: String, images: [PromptImage] = []) {
        let feedback = feedback.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !feedback.isEmpty, var goal = activeGoal(goalId), goal.status == .awaitingApproval else { return }
        goal.status = .planning
        save(goal)
        send(UserMessage(text: OrchestratorText.planRevision(feedback, images: images.count), images: images), to: goal)
    }

    /// *+ Nieuw › Taak in …*: more work for a goal. While its plan waits for approval, the task is feedback on the
    /// plan; otherwise the orchestrator hears it and proposes its plan again.
    public func addTask(goalId: Int64, text: String, images: [PromptImage] = []) {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let goal = activeGoal(goalId) else { return }
        if goal.status == .awaitingApproval {
            revisePlan(goalId: goalId, feedback: localized("Voeg deze taak toe:") + " " + text, images: images)
        } else {
            send(UserMessage(text: OrchestratorText.newTask(text, images: images.count), images: images), to: goal)
        }
    }

    /// *Afwijzen*: the plan is not wanted; the goal stops.
    public func rejectPlan(goalId: Int64) {
        stopGoal(goalId: goalId)
    }

    /// *Doel stoppen*: the orchestrator stops; the sessions of its subtasks stay and are ordinary sessions now.
    public func stopGoal(goalId: Int64) {
        guard var goal = activeGoal(goalId) else { return }
        goal.status = .stopped
        goal.endedAt = Date()
        end(goal, note: localized("Doel gestopt; de sessie blijft als gewone sessie"))
        if let sessionId = goal.sessionId { sessions.archive(sessionId) }
    }

    /// Ends a goal: open subtasks stop, cards and queued events go.
    func end(_ goal: OrchestratorGoal, note: String) {
        guard let goalId = goal.id else { return }
        for var task in tasks(goalId: goalId) where task.status.isOpen {
            task.status = .stopped
            task.record(task.sessionId == nil ? localized("Doel beëindigd") : note)
            saveTask(task)
        }
        cards.removeAll { $0.goalId == goalId }
        pendingEvents[goalId] = nil
        deliveries.removeValue(forKey: goalId)?.cancel()
        do { try database.update(goal) } catch { problem = error.localizedDescription }
        goals[goalId] = nil
        tasks[goalId] = nil
        goalsToMerge = (try? database.goalsToMerge()) ?? goalsToMerge
        onChange?()
    }

    // MARK: Message cards

    /// The user approves a message to one of their own sessions: it goes to the worktree's writing session, or a
    /// new session starts with it.
    public func approveCard(_ id: UUID) {
        guard let card = cards.first(where: { $0.id == id }) else { return }
        cards.removeAll { $0.id == id }
        do {
            if let writer = sessions.writer(worktreeId: card.worktreeId), let sessionId = writer.id {
                sessions.send(card.text, to: sessionId)
            } else if let repo = try database.repo(id: card.repoId) {
                try sessions.startSession(worktreeId: card.worktreeId, prompt: card.text, model: repo.defaultModel,
                                          mode: try database.settings().defaultPermissionMode)
            }
            queueEvent(localized("De gebruiker heeft je bericht aan \(card.branch) doorgestuurd."), goalId: card.goalId)
        } catch {
            problem = error.localizedDescription
        }
    }

    public func dismissCard(_ id: UUID) {
        guard let card = cards.first(where: { $0.id == id }) else { return }
        cards.removeAll { $0.id == id }
        queueEvent(localized("De gebruiker heeft je bericht aan \(card.branch) niet doorgestuurd."), goalId: card.goalId)
    }

    // MARK: The orchestrator's worktree

    /// `_orchestrator` in the repo's worktree folder: a checkout of the base branch without a branch of its own, shared
    /// by the repo's goals. Made when missing, moved to the newest base when it exists and no orchestrator is at work.
    func ensureWorktree(_ repo: Repo) async throws -> Worktree {
        guard let repoId = repo.id else { throw OrchestratorError.goalMissing }
        if let job = worktreeJobs[repoId] { return try await job.value }
        let job = Task { try await self.makeWorktree(repo, repoId: repoId) }
        worktreeJobs[repoId] = job
        defer { worktreeJobs[repoId] = nil }
        return try await job.value
    }

    private func makeWorktree(_ repo: Repo, repoId: Int64) async throws -> Worktree {
        let base = await worktrees.defaultStartPoint(for: repo)
        let path = repo.worktreeRootURL.appendingPathComponent(Self.worktreeFolder, isDirectory: true)
        let exists = FileManager.default.fileExists(atPath: path.path)
        if var record = try database.orchestratorWorktree(repoId: repoId) {
            if exists {
                await moveToBase(record, base: base)
                return record
            }
            // The folder went away: forget it and make it again.
            try? await git.pruneWorktrees(repo.url)
            record.status = .removed
            try database.update(record)
        }
        if exists {
            let listed = (try? await git.listWorktrees(repo.url)) ?? []
            let standard = path.standardizedFileURL.path
            guard listed.contains(where: { URL(fileURLWithPath: $0.path).standardizedFileURL.path == standard }) else {
                throw OrchestratorError.folderExists(path.path)
            }
        } else {
            try FileManager.default.createDirectory(at: repo.worktreeRootURL, withIntermediateDirectories: true)
            try await git.addDetachedWorktree(repo: repo.url, path: path, at: base)
        }
        var worktree = Worktree(repoId: repoId, path: path.path, branch: Self.worktreeFolder, baseBranch: base,
                                baseCommit: try? await git.headCommit(path), port: nil, setupState: .skipped)
        worktree.isOrchestrator = true
        worktree.cleanupAfterMerge = false
        worktree.archiveAfterMerge = false
        let record = try database.insert(worktree)
        if exists { await moveToBase(record, base: base) }
        return record
    }

    /// After a fetch: the orchestrator reads the newest base branch. Never during his turn or with local changes.
    public func fetched(repoId: Int64) {
        guard let record = try? database.orchestratorWorktree(repoId: repoId),
              FileManager.default.fileExists(atPath: record.path),
              let repo = try? database.repo(id: repoId) else { return }
        Task {
            let base = await worktrees.defaultStartPoint(for: repo)
            await moveToBase(record, base: base)
        }
    }

    private func moveToBase(_ worktree: Worktree, base: String) async {
        guard let id = worktree.id, !sessions.isWorking(worktreeId: id),
              (try? await git.hasUncommittedChanges(worktree.url)) == false else { return }
        try? await git.checkoutDetached(base, in: worktree.url)
    }

    // MARK: SessionHost

    public func launch(for session: Session, worktree: Worktree, repo: Repo) -> HostedLaunch? {
        // The goal's area notes. Only the first start counts; a resume keeps that prompt (NOTES).
        let goal = session.id.flatMap { self.goal(sessionId: $0) ?? (try? database.goal(sessionId: $0)) }
            ?? launchingGoal.flatMap { goals[$0] }
        let notes = goal.flatMap { try? database.agentNotes(for: $0) }
        return HostedLaunch(
            systemPrompt: OrchestratorText.systemPrompt(notes: notes), tools: Self.builtInTools,
            allowedTools: ["mcp__\(Self.serverName)"],
            additionalDirectories: readableFolders(repo), mcpServers: [Self.serverName])
    }

    public func handleMCP(server name: String, message: JSONValue, sessionId: Int64) async -> JSONValue? {
        guard name == Self.serverName else {
            guard let id = message["id"], id != .null else { return nil }
            return ["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": .string("Unknown server: \(name)")]]
        }
        return await server.reply(to: message) { tool, arguments in
            await self.call(tool, arguments, sessionId: sessionId)
        }
    }

    public func decide(_ request: PermissionRequest, sessionId: Int64) -> HostDecision {
        switch request.toolName {
        case "AskUserQuestion":
            return .ask
        case let name where name.hasPrefix("mcp__\(Self.serverName)__"):
            return .answer(.allow(), summary: localized("toegestaan (tool van Kestrel)"))
        case "Bash":
            if let session = sessions.session(sessionId), let worktree = try? database.worktree(id: session.worktreeId),
               let repo = try? database.repo(id: worktree.repoId),
               OrchestratorPolicy.allowsBash(request.command ?? "", folders: readableFolders(repo) + [worktree.url]) {
                return .answer(.allow(), summary: localized("toegestaan (alleen lezen)"))
            }
            fallthrough
        default:
            return .answer(.deny(message: localized("De orchestrator schrijft niet zelf en draait alleen lezende commando's. Lees met Read, Grep en Glob, gebruik voor git één `git -C <map> diff`, `log` of `show` per commando, en laat het werk doen door een deeltaak.")),
                           summary: localized("geweigerd (de orchestrator leest alleen)"))
        }
    }

    /// The repo's checkout and its worktree folder, where the orchestrator may read.
    func readableFolders(_ repo: Repo) -> [URL] {
        [repo.worktreeRootURL, repo.url]
    }

    // MARK: Helpers

    func activeGoal(_ goalId: Int64) -> OrchestratorGoal? {
        goals[goalId]
    }

    func save(_ goal: OrchestratorGoal) {
        do {
            try database.update(goal)
            if goal.status.isActive, let goalId = goal.id { goals[goalId] = goal }
        } catch {
            problem = error.localizedDescription
        }
    }

    func saveTask(_ task: OrchestratorTask) {
        do {
            try database.update(task)
            if var list = tasks[task.goalId], let index = list.firstIndex(where: { $0.id == task.id }) {
                list[index] = task
                tasks[task.goalId] = list
            }
        } catch {
            problem = error.localizedDescription
        }
    }

    /// A message to the orchestrator session; it waits for the end of a running turn, or resumes the session.
    func send(_ text: String, to goal: OrchestratorGoal) {
        send(UserMessage(text: text), to: goal)
    }

    func send(_ message: UserMessage, to goal: OrchestratorGoal) {
        guard let sessionId = goal.sessionId else { return }
        sessions.send(message, to: sessionId)
    }
}
