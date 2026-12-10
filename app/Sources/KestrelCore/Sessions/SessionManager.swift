import Foundation
import Observation
import os

/// Live state of one session in this run of the app: its `claude` process (if any), conversation and log.
@MainActor @Observable
public final class SessionRuntime {
    public let sessionId: Int64
    public internal(set) var conversation = Conversation()
    public internal(set) var log = SessionLog()
    /// A turn is in progress: a message was sent and its `result` has not arrived.
    public internal(set) var turnActive = false
    public internal(set) var turnStartedAt: Date?
    /// Messages typed during a turn; sent one by one after each `result`.
    public internal(set) var outbox: [UserMessage] = []
    /// Model the CLI reports (`system/init`), e.g. `claude-opus-5-5`.
    public internal(set) var reportedModel: String?
    /// Context of the latest assistant message.
    public internal(set) var contextTokens: Int?
    /// What `get_context_usage` reported after the latest turn; only asked for hosted sessions (the orchestrator).
    public internal(set) var contextUsage: ContextUsage?
    /// Tokens of all turns of the session together.
    public internal(set) var totalUsage = TokenUsage()
    /// When the process last wrote something; Toezicht's *Lang stil* (decision X).
    public internal(set) var lastEventAt: Date?
    /// Permission requests, questions and plans that wait for the user, oldest first.
    public internal(set) var pending: [PendingRequest] = []
    /// Tasks the CLI runs in the background (`background_tasks_changed`); they can outlast the turn.
    public internal(set) var backgroundTasks: [BackgroundTaskInfo] = []
    /// The subagents and background commands under the main agent (PLAN, fase 8).
    public internal(set) var agentTree = AgentTree()

    /// Subagents in the background. When they finish, the CLI starts a turn of its own (NOTES).
    public var backgroundAgents: [BackgroundTaskInfo] { backgroundTasks.filter(\.isAgent) }
    /// Claude is at work: a turn runs, or subagents do after it.
    public var isWorking: Bool { turnActive || !backgroundAgents.isEmpty }

    /// A `claude` process is running for this session (observed, unlike `process`).
    public private(set) var hasProcess = false

    @ObservationIgnored var process: ClaudeProcess? {
        didSet { if hasProcess != (process != nil) { hasProcess = process != nil } }
    }
    @ObservationIgnored var stopReason: StopReason?
    @ObservationIgnored var idleTask: Task<Void, Never>?
    /// Turns the CLI's running totals into the cost per turn and agent (decision V).
    @ObservationIgnored var ledger = CostLedger()
    @ObservationIgnored var rateLimitedThisTurn = false
    @ObservationIgnored var stderrTail: [String] = []
    @ObservationIgnored var turnNumber = 0
    @ObservationIgnored var loaded = false
    /// The process runs for a `SessionHost` (the orchestrator).
    @ObservationIgnored var hosted = false

    init(sessionId: Int64) {
        self.sessionId = sessionId
    }

    enum StopReason {
        /// The user pressed Stop or archived the session.
        case user
        /// No activity for the idle timeout.
        case idle
        /// The app is quitting; the session continues at the next launch.
        case shutdown
        /// The subscription limit was hit; the session waits in the queue.
        case rateLimit
        /// Logging in failed; nothing to continue.
        case failed
    }
}

/// Something the user should hear about, for notifications (SPEC, "Meldingen").
public enum Attention: Sendable, Equatable {
    /// A permission request, question or plan waits (`PendingRequest.id`).
    case request(sessionId: Int64, requestId: Int64)
    /// That request was answered or expired; its notification can go.
    case requestClosed(requestId: Int64)
    /// A turn ended with changes in the worktree.
    case review(sessionId: Int64)
    case failed(sessionId: Int64, message: String)
    /// The subscription limit was reached; the queue waits until `until`.
    case limitReached(until: Date?)
    /// Toezicht or the user paused the session; it waits for the user (decision Y).
    case paused(sessionId: Int64)
}

/// Starts, feeds and stops the `claude` processes, keeps the queue and the statuses (SPEC, "Sessiestatussen").
///
/// One process per session, kept open between turns and stopped with SIGINT after `idleTimeout`. Quitting the app
/// stops everything with SIGINT and marks busy turns, which continue with `--resume` at the next launch.
@MainActor @Observable
public final class SessionManager {
    public struct Configuration: Sendable {
        public var idleTimeout: Duration = .seconds(15 * 60)
        /// How long a SIGINT gets before SIGKILL.
        public var stopGrace: Duration = .seconds(8)
        public var shutdownTimeout: Duration = .seconds(12)
        /// How long to wait for the turn the CLI starts itself after its background subagents finished.
        public var backgroundSettleDelay: Duration = .seconds(2)
        /// Added to every process environment (tests use it for the fake `claude`).
        public var extraEnvironment: [String: String] = [:]
        /// Home folder whose `.claude/projects` holds the transcripts.
        public var home: URL = FileManager.default.homeDirectoryForCurrentUser

        public init() {}
    }

    /// All sessions, oldest first.
    public private(set) var sessions: [Session] = []
    public private(set) var runtimes: [Int64: SessionRuntime] = [:]
    /// Agent trees as saved, for sessions whose runtime has not loaded (after a restart); see `agentTree(_:)`.
    public private(set) var savedAgentTrees: [Int64: AgentTree] = [:]
    /// Latest subscription limits from `rate_limit_event`.
    public internal(set) var rateLimit: RateLimitInfo?
    /// Every event of every session, for Toezicht (decision X).
    public var onEvent: ((Int64, StreamEvent) -> Void)?
    /// A turn's cost was saved; Toezicht checks the budgets.
    public var onCostRecorded: ((Int64) -> Void)?
    /// `get_context_usage` answered after a turn.
    public var onContextUsage: ((Int64, ContextUsage) -> Void)?
    /// Whether a queued session may start now; Toezicht holds new agents back near the limit.
    public var mayLaunch: ((Session) -> Bool)?
    /// The queue waits until this moment because the limit was reached.
    public private(set) var pausedUntil: Date?
    /// Last error that did not belong to one session (e.g. the database).
    public var problem: String?
    /// Called for notifications: waiting requests, review, errors and the subscription limit.
    @ObservationIgnored public var onAttention: (@MainActor (Attention) -> Void)?
    /// A turn ended, with the worktree it ran in (the orchestrator looks again).
    @ObservationIgnored public var onTurnEnded: (@MainActor (_ worktreeId: Int64) -> Void)?
    /// A session's status changed: the session as it is now, and the status before.
    @ObservationIgnored public var onStatusChanged: (@MainActor (Session, _ previous: SessionStatus) -> Void)?
    /// Drives sessions in orchestrator worktrees: their launch, tools and permission requests.
    @ObservationIgnored public weak var host: (any SessionHost)?
    /// Callers of `ask` waiting for the end of a turn, by session.
    @ObservationIgnored private var turnWaiters: [Int64: [UUID: CheckedContinuation<String?, Never>]] = [:]

    @ObservationIgnored public let database: AppDatabase
    @ObservationIgnored let git: GitService
    @ObservationIgnored public let configuration: Configuration
    @ObservationIgnored private let scanner = TrustScanner()
    @ObservationIgnored private var resumeTask: Task<Void, Never>?
    @ObservationIgnored private let logger = Logger(subsystem: "local.kestrel.Kestrel", category: "sessions")

    public init(database: AppDatabase, git: GitService, configuration: Configuration = Configuration()) {
        self.database = database
        self.git = git
        self.configuration = configuration
    }

    // MARK: Reading

    public func session(_ id: Int64) -> Session? {
        sessions.first { $0.id == id }
    }

    public func sessions(worktreeId: Int64) -> [Session] {
        sessions.filter { $0.worktreeId == worktreeId }
    }

    /// Sessions waiting for a slot, in order.
    public var queue: [Session] {
        sessions.filter { $0.status == .queued }.sorted { ($0.queuedAt ?? $0.startedAt) < ($1.queuedAt ?? $1.startedAt) }
    }

    /// A paused session waits for the user, but takes no slot.
    public var activeCount: Int { sessions.filter { $0.status.isActive && $0.pause == nil }.count }

    /// Some agent is at work: keep the Mac awake.
    public var isBusy: Bool { sessions.contains { $0.status.isActive } }

    /// Whether a turn runs in the worktree (or a subagent of one in the background).
    public func isWorking(worktreeId: Int64) -> Bool {
        sessions(worktreeId: worktreeId).contains { session in
            session.status.isActive || (session.id.flatMap { runtimes[$0]?.isWorking } ?? false)
        }
    }

    /// The session that may write in this worktree, if any.
    public func writer(worktreeId: Int64) -> Session? {
        sessions.first { $0.worktreeId == worktreeId && $0.status != .done && !$0.planOnly }
    }

    public func runtime(_ id: Int64) -> SessionRuntime? {
        runtimes[id]
    }

    /// Loads conversation and token totals for a session that is shown; cheap when already done.
    public func prepare(_ id: Int64) {
        let runtime = runtimeFor(id)
        guard !runtime.loaded, let session = session(id) else { return }
        runtime.loaded = true
        runtime.totalUsage = (try? database.totalUsage(sessionId: id)) ?? TokenUsage()
        runtime.contextTokens = session.contextTokens
        runtime.agentTree = AgentTree(restoring: ((try? database.agentRuns(sessionId: id)) ?? []).map(\.node))
        savedAgentTrees[id] = nil
        guard session.cliStarted, let url = transcriptURL(for: session) else { return }
        runtime.conversation = Conversation.from(transcript: TranscriptReader.read(url))
    }

    /// The subagents and background commands of a session: live once its runtime has loaded, otherwise as saved.
    public func agentTree(_ id: Int64) -> AgentTree {
        if let runtime = runtimes[id], runtime.loaded { return runtime.agentTree }
        return savedAgentTrees[id] ?? AgentTree()
    }

    /// What a subagent did (from its transcript) or what a background command printed (from its output file).
    public func output(of taskId: String, in id: Int64) -> [OutputLine] {
        guard let node = agentTree(id).node(taskId) else { return [] }
        if node.kind == .command {
            guard let file = node.outputFile, let text = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
            return SubagentOutput.lines(commandOutput: text)
        }
        guard let session = session(id), let main = transcriptURL(for: session) else { return [] }
        let url = TranscriptReader.subagentTranscript(main: main, taskId: taskId)
        return SubagentOutput.lines(TranscriptReader.read(url, sidechain: true))
    }

    public func transcriptURL(for session: Session) -> URL? {
        let cwd = (try? database.worktree(id: session.worktreeId))?.path
        return TranscriptReader.locate(sessionId: session.claudeSessionId, cwd: cwd, home: configuration.home)
    }

    // MARK: Lifecycle of the app

    /// Reads the sessions and continues what the last run left: busy turns go back into the queue with
    /// `resumeTurn`, so they continue with `--resume` (NOTES, "Hervatten").
    public func restore() {
        // Requests and subagents from the last run belonged to processes that are gone.
        do {
            try database.expireOpenRequests()
            try database.stopOpenAgentRuns()
            savedAgentTrees = try database.agentRunsBySession().mapValues { AgentTree(restoring: $0.map(\.node)) }
        } catch { report(error) }
        reload()
        // A paused session stays paused until the user chooses (decision Y).
        for session in sessions where session.status.isActive && session.pause == nil {
            update(session.id!) { s in
                s.status = .queued
                s.queuedAt = s.queuedAt ?? Date()
                if s.cliStarted { s.resumeTurn = true }
            }
        }
        pump()
    }

    public func reload() {
        do {
            sessions = try database.sessions()
        } catch {
            report(error)
        }
    }

    /// Stops every process with SIGINT and waits for them. Busy turns are marked to continue at the next launch.
    public func shutdown() async {
        resumeTask?.cancel()
        for runtime in runtimes.values where runtime.process != nil {
            let id = runtime.sessionId
            runtime.idleTask?.cancel()
            // Subagents in the background stop with the process; their turn continues after the restart.
            let busy = runtime.isWorking
            let leftover = runtime.outbox
            runtime.outbox = []
            runtime.stopReason = .shutdown
            update(id) { s in
                if busy { s.resumeTurn = true }
                if !leftover.isEmpty {
                    requeue(leftover, into: &s)
                    if !busy, s.pause == nil {
                        s.status = .queued
                        s.queuedAt = Date()
                    }
                }
            }
            runtime.process?.stop(grace: configuration.stopGrace)
        }
        let deadline = ContinuousClock.now + configuration.shutdownTimeout
        while runtimes.values.contains(where: { $0.process != nil }), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    // MARK: Actions

    /// Creates a session with `prompt` as its first message. It starts at once when a slot is free (or
    /// `waitForSlot` is false), otherwise it waits in the queue. In a worktree that already has a writing
    /// session, the new one may only plan.
    @discardableResult
    public func startSession(
        worktreeId: Int64, prompt: String, images: [PromptImage] = [], model: ModelChoice, mode: PermissionMode,
        waitForSlot: Bool = true
    ) throws -> Session {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        // Orchestrators share their checkout and never write there, so none of them is limited to planning.
        let shared = (try? database.worktree(id: worktreeId))?.isOrchestrator ?? false
        var session = Session(
            worktreeId: worktreeId, title: Session.title(for: text), model: model, permissionMode: mode,
            status: .queued, planOnly: !shared && writer(worktreeId: worktreeId) != nil, startedAt: now,
            pendingMessage: text.isEmpty ? nil : text, queuedAt: now)
        session = try database.insert(session)
        // The images wait with the first message until Claude Code has the session.
        try database.appendPendingImages(images, sessionId: session.id!)
        sessions.append(session)
        let runtime = runtimeFor(session.id!)
        runtime.loaded = true
        if !waitForSlot, pausedUntil == nil {
            launch(session.id!)
        } else {
            pump()
        }
        return self.session(session.id!) ?? session
    }

    /// Sends a follow-up. During a turn it waits for the `result`; without a process the session is resumed.
    public func send(_ text: String, to id: Int64) {
        send(UserMessage(text: text), to: id)
    }

    /// A message to a subagent: it goes to the main agent, with who it is about (PLAN, fase 8 task 5).
    public func send(_ message: UserMessage, to id: Int64, about taskId: String) {
        var message = message
        if let node = runtimes[id]?.agentTree.node(taskId), !message.isEmpty {
            message.text = node.messageAbout(message.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        send(message, to: id)
    }

    /// Sends a follow-up with images; they wait with the text in the queue, also across a restart of the app.
    public func send(_ message: UserMessage, to id: Int64) {
        let message = message.trimmed
        guard !message.isEmpty, let session = session(id), session.status != .done else { return }
        let runtime = runtimeFor(id)
        if session.pause != nil {
            // It waits until the user lets the session go on.
            if runtime.process != nil, runtime.stopReason == nil {
                runtime.outbox.append(message)
            } else {
                update(id) { requeue([message], into: &$0) }
            }
            return
        }
        if runtime.process != nil, runtime.stopReason == nil {
            runtime.outbox.append(message)
            if !runtime.turnActive { sendNext(runtime) }
            return
        }
        update(id) { s in
            requeue([message], into: &s)
            s.lastError = nil
            if s.status != .queued {
                s.status = .queued
                s.queuedAt = Date()
            }
        }
        pump()
    }

    /// Sends `text` and waits for the answer of that turn (its `result` text), e.g. for the commit and PR proposal.
    /// Nil when a turn is already running, the session is archived, the turn fails or it takes longer than `timeout`.
    public func ask(_ text: String, sessionId id: Int64, timeout: Duration = .seconds(300)) async -> String? {
        guard let session = session(id), session.status != .done, runtimes[id]?.isWorking != true,
              runtimes[id]?.outbox.isEmpty ?? true else { return nil }
        let key = UUID()
        return await withCheckedContinuation { continuation in
            turnWaiters[id, default: [:]][key] = continuation
            send(text, to: id)
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.resumeWaiter(id, key: key, with: nil)
            }
        }
    }

    private func resumeWaiter(_ id: Int64, key: UUID, with text: String?) {
        guard let continuation = turnWaiters[id]?.removeValue(forKey: key) else { return }
        continuation.resume(returning: text)
    }

    private func resumeWaiters(_ id: Int64, with text: String?) {
        guard let waiters = turnWaiters.removeValue(forKey: id) else { return }
        for continuation in waiters.values { continuation.resume(returning: text) }
    }

    /// A line in the conversation of the worktree's open sessions, e.g. that Kestrel merged the base branch in.
    /// Only for this run of the app: the conversation is rebuilt from Claude Code's transcript.
    public func addNotice(_ text: String, worktreeId: Int64) {
        for session in sessions(worktreeId: worktreeId) where session.status != .done {
            guard let id = session.id else { continue }
            prepare(id)
            runtimeFor(id).conversation.appendNotice(.info(text))
        }
    }

    /// Ends the current turn; the process stays, so you can type on (⌘.).
    public func interrupt(_ id: Int64) {
        guard let runtime = runtimes[id], runtime.turnActive, let process = runtime.process else { return }
        let line = StdinMessage.interrupt("interrupt-\(UUID().uuidString.prefix(8))")
        do {
            try process.write(line)
            runtime.log.add(.control, localized("onderbreken"), json: JSONValue.parse(line))
        } catch {
            runtime.log.add(.error, localized("onderbreken mislukt: \(error.localizedDescription)"), isError: true)
        }
    }

    // MARK: Pause (decision Y)

    /// Pauses a session: the turn is interrupted and no new turn starts, also after a restart, until the user lets it
    /// go on (`resumeSession`) or starts afresh. Messages that come in wait. Toezicht never stops an agent.
    public func pauseSession(_ id: Int64, _ pause: SessionPause, notify: Bool = true) {
        guard let session = session(id), session.pause == nil, session.status != .done else { return }
        update(id) { s in
            s.pause = pause
            s.status = .waiting
        }
        if let runtime = runtimes[id] {
            runtime.conversation.appendNotice(.info(localized("Gepauzeerd: \(pause.text)")))
            runtime.log.add(.system, localized("gepauzeerd: \(pause.text)"))
            if runtime.turnActive { interrupt(id) }
        }
        if notify { onAttention?(.paused(sessionId: id)) }
    }

    /// Lets a paused session go on (*Hervatten*): with `message` (*Bijsturen*), else with what waited, else with a
    /// short request to continue.
    public func resumeSession(_ id: Int64, with message: UserMessage? = nil) {
        guard let session = session(id), session.pause != nil else { return }
        let runtime = runtimeFor(id)
        let waited = !runtime.outbox.isEmpty || session.pendingMessage != nil
        update(id) { s in
            s.pause = nil
            if runtime.pending.isEmpty { s.status = .idle }
        }
        runtime.conversation.appendNotice(.info(localized("Hervat.")))
        runtime.log.add(.system, localized("hervat"))
        if let message, !message.trimmed.isEmpty {
            send(message, to: id)
        } else if waited {
            if runtime.process != nil, runtime.stopReason == nil {
                if !runtime.turnActive { sendNext(runtime) }
            } else {
                update(id) { s in
                    s.status = .queued
                    s.queuedAt = Date()
                }
                pump()
            }
        } else {
            send(UserMessage(text: localized("Je was gepauzeerd. Ga verder waar je gebleven was.")), to: id)
        }
    }

    /// The first thing the user (or the orchestrator) asked of a session: for a fresh start with the same work.
    public func firstPrompt(of id: Int64) -> String? {
        guard let session = session(id) else { return nil }
        for item in runtimes[id]?.conversation.items ?? [] {
            if case .user(let text, _) = item.kind, !text.isEmpty { return text }
        }
        let entries = transcriptURL(for: session).map { TranscriptReader.read($0) } ?? []
        for entry in entries where entry.role == .user && !entry.isMeta && !entry.isSynthetic {
            let text = entry.blocks.compactMap { block -> String? in
                if case .text(let text) = block { return text }
                return nil
            }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return text }
        }
        return session.pendingMessage
    }

    /// Changes the agent tree and saves the nodes that changed.
    private func applyToAgentTree(_ runtime: SessionRuntime, _ change: (inout AgentTree) -> Void) {
        let before = runtime.agentTree
        change(&runtime.agentTree)
        guard runtime.agentTree != before else { return }
        for node in runtime.agentTree.nodes where AgentTree.isSaved(node) && before.node(node.id) != node {
            do {
                try database.save(agentRun: node, sessionId: runtime.sessionId)
            } catch {
                report(error)
            }
        }
    }

    /// Stops one subagent or background command; the main agent and the rest go on (*Stop deze subagent*). Its
    /// subagents and commands stop with it (NOTES, "Agentboom").
    public func stopSubagent(_ id: Int64, taskId: String) {
        guard let runtime = runtimes[id], let process = runtime.process,
              runtime.agentTree.node(taskId)?.isRunning == true else { return }
        let line = StdinMessage.stopTask("stop-\(UUID().uuidString.prefix(8))", taskId: taskId)
        do {
            try process.write(line)
            applyToAgentTree(runtime) { $0.markStopRequested(taskId) }
            runtime.log.add(.control, "stop_task · \(runtime.agentTree.node(taskId)?.name ?? taskId)", json: JSONValue.parse(line),
                            isSubagent: true)
        } catch {
            runtime.log.add(.error, localized("stoppen mislukt: \(error.localizedDescription)"), isError: true)
        }
    }

    /// Stops the process with SIGINT. A queued session leaves the queue.
    public func stop(_ id: Int64) {
        guard let session = session(id) else { return }
        if let runtime = runtimes[id], let process = runtime.process {
            runtime.stopReason = .user
            runtime.outbox = []
            runtime.idleTask?.cancel()
            process.stop(grace: configuration.stopGrace)
            return
        }
        guard session.status == .queued else { return }
        discardPendingImages(id)
        update(id) { s in
            s.pendingMessage = nil
            s.resumeTurn = false
            s.queuedAt = nil
            if s.cliStarted {
                s.status = .idle
            } else {
                s.status = .done
                s.endedAt = Date()
            }
        }
        Task { await refreshReview(id) }
    }

    /// Marks the session as done (*Klaar*); stops its process first.
    public func archive(_ id: Int64) {
        if let runtime = runtimes[id], let process = runtime.process {
            runtime.stopReason = .user
            runtime.outbox = []
            runtime.idleTask?.cancel()
            process.stop(grace: configuration.stopGrace)
        }
        discardPendingImages(id)
        update(id) { s in
            s.status = .done
            s.endedAt = Date()
            s.pendingMessage = nil
            s.resumeTurn = false
            s.queuedAt = nil
        }
        pump()
    }

    public func setModel(_ model: ModelChoice, for id: Int64) {
        update(id) { $0.model = model }
        guard let runtime = runtimes[id], let process = runtime.process else { return }
        let line = StdinMessage.setModel("model-\(UUID().uuidString.prefix(8))", model)
        if (try? process.write(line)) != nil {
            runtime.log.add(.control, "model → \(model.rawValue)", json: JSONValue.parse(line))
        }
    }

    /// Changes the permission mode. A plan-only session can leave plan mode only once the worktree has no
    /// other writing session.
    @discardableResult
    public func setMode(_ mode: PermissionMode, for id: Int64) -> Bool {
        guard let session = session(id) else { return false }
        var planOnly = session.planOnly
        if planOnly, mode != .plan {
            let other = sessions.first {
                $0.id != id && $0.worktreeId == session.worktreeId && $0.status != .done && !$0.planOnly
            }
            guard other == nil else { return false }
            planOnly = false
        }
        update(id) { s in
            s.permissionMode = mode
            s.planOnly = planOnly
        }
        guard let runtime = runtimes[id], let process = runtime.process, let updated = self.session(id) else { return true }
        let line = StdinMessage.setPermissionMode("mode-\(UUID().uuidString.prefix(8))", updated.effectiveMode)
        if (try? process.write(line)) != nil {
            runtime.log.add(.control, localized("modus → \(updated.effectiveMode.rawValue)"), json: JSONValue.parse(line))
        }
        return true
    }

    /// Re-reads the worktree after a turn or outside changes: *Review* with changes, otherwise *Gereed*.
    public func refreshReview(_ id: Int64) async {
        guard let session = session(id), session.status == .idle || session.status == .review,
              let worktree = try? database.worktree(id: session.worktreeId) else { return }
        let status = await reviewStatus(worktree)
        guard let current = self.session(id), current.status == .idle || current.status == .review,
              current.status != status else { return }
        update(id) { $0.status = status }
    }

    // MARK: Requests (approvals, questions, plans)

    /// All requests that wait for the user, oldest first.
    public var openRequests: [PendingRequest] {
        runtimes.values.flatMap(\.pending).sorted { $0.createdAt < $1.createdAt }
    }

    public func request(_ requestId: Int64) -> PendingRequest? {
        runtimes.values.lazy.flatMap(\.pending).first { $0.id == requestId }
    }

    /// Whether a request may be approved from a notification (SafeCommandClassifier).
    public func safety(of request: PendingRequest) -> CommandSafety {
        guard let session = session(request.sessionId),
              let worktree = try? database.worktree(id: session.worktreeId) else { return .unsafe(SafeCommandClassifier.unknown) }
        return SafeCommandClassifier.classify(request.request, worktree: worktree.path)
    }

    /// Answers a waiting request. `summary` is what the conversation and the logs show; false when the request is
    /// no longer open (answered elsewhere, or its process stopped).
    @discardableResult
    public func answer(_ requestId: Int64, _ decision: Decision, summary: String? = nil) -> Bool {
        guard let runtime = runtimes.values.first(where: { $0.pending.contains { $0.id == requestId } }),
              let record = runtime.pending.first(where: { $0.id == requestId }) else { return false }
        guard let process = runtime.process else {
            close(record, runtime: runtime, state: .expired, answer: localized("Vervallen"))
            return false
        }
        let line = StdinMessage.permission(record.requestId, decision)
        do {
            try process.write(line)
        } catch {
            runtime.log.add(.error, localized("antwoord versturen mislukt: \(error.localizedDescription)"), isError: true)
            close(record, runtime: runtime, state: .expired, answer: localized("Vervallen"))
            return false
        }
        let state: PendingRequest.State = record.kind == .tool ? (decision.isAllow ? .allowed : .denied) : .answered
        let text = summary ?? Self.describe(decision)
        runtime.log.add(.permission, "\(record.tool) · \(text)", json: JSONValue.parse(line), isSubagent: record.agentId != nil)
        close(record, runtime: runtime, state: state, answer: text)
        // A plan approved with a mode, or "Edits automatisch" for the rest of the session.
        if case .allow(_, let updates) = decision {
            for case .setMode(let mode) in updates where session(record.sessionId)?.planOnly == false {
                update(record.sessionId) { $0.permissionMode = mode }
            }
        }
        return true
    }

    /// *Altijd toestaan in deze repo*: stores the rules the CLI suggested in the repo, so new sessions get them
    /// with `--allowedTools`, allows this request with the rules for the rest of the process, and answers other
    /// open requests in the same repo that the rules now cover.
    @discardableResult
    public func allowAlways(_ requestId: Int64) -> Bool {
        guard let record = request(requestId), let session = session(record.sessionId),
              let worktree = try? database.worktree(id: session.worktreeId),
              var repo = try? database.repo(id: worktree.repoId) else { return false }
        let rules = record.request.suggestedRules
        guard !rules.isEmpty else { return false }
        repo.allowRules += rules.filter { !repo.allowRules.contains($0) }
        do {
            try database.update(repo)
        } catch {
            report(error)
            return false
        }
        guard answer(requestId, .allow(updates: [.addRules(rules)]), summary: localized("Altijd toegestaan in deze repo")) else { return false }
        for other in openRequests where covered(other.request, by: repo) && repoId(of: other.sessionId) == repo.id {
            answer(other.id!, .allow(), summary: localized("Altijd toegestaan in deze repo"))
        }
        return true
    }

    private func receive(_ permission: PermissionRequest, runtime: SessionRuntime, process: ClaudeProcess) {
        let id = runtime.sessionId
        if permission.startsSubagent {
            answerAgentCall(permission, runtime: runtime, process: process)
            return
        }
        if runtime.hosted, let host, case .answer(let decision, let summary) = host.decide(permission, sessionId: id) {
            let line = StdinMessage.permission(permission.requestId, decision)
            try? process.write(line)
            runtime.log.add(.permission, "\(permission.toolName) · \(summary)", json: JSONValue.parse(line))
            return
        }
        if !runtime.hosted, let repo = repo(of: id), covered(permission, by: repo) {
            // The CLI still asks for some commands it was given with --allowedTools, e.g. with `>` (NOTES).
            let line = StdinMessage.permission(permission.requestId, .allow())
            try? process.write(line)
            runtime.log.add(.permission, "\(permission.toolName) · " + localized("automatisch toegestaan (altijd toestaan in deze repo)"),
                            json: JSONValue.parse(line))
            return
        }
        if isSafeCommandToAllow(permission, sessionId: id) {
            // *Veilige commando's vanzelf toestaan* (Instellingen › Agents): ls, cat, git status, tests and the like.
            let line = StdinMessage.permission(permission.requestId, .allow())
            try? process.write(line)
            runtime.log.add(.permission, "\(permission.toolName) · " + localized("automatisch toegestaan (veilig commando)"),
                            json: JSONValue.parse(line), isSubagent: permission.agentId != nil)
            return
        }
        do {
            let record = try database.insert(PendingRequest(sessionId: id, request: permission))
            runtime.pending.append(record)
            update(id) { s in
                s.status = .waiting
                s.lastActivityAt = Date()
            }
            onAttention?(.request(sessionId: id, requestId: record.id!))
        } catch {
            report(error)
            try? process.write(StdinMessage.permission(permission.requestId, .deny(message: localized("Kestrel kon de vraag niet bewaren."))))
        }
    }

    /// A Bash command SafeCommandClassifier calls safe, while *Veilige commando's vanzelf toestaan* is on. *Handmatig*
    /// keeps asking for everything, as you chose; plan mode runs nothing.
    private func isSafeCommandToAllow(_ permission: PermissionRequest, sessionId: Int64) -> Bool {
        guard permission.toolName == "Bash", let settings = try? database.settings(), settings.preferences.autoAllowSafe,
              let session = session(sessionId), session.permissionMode != .default, session.permissionMode != .plan,
              let worktree = try? database.worktree(id: session.worktreeId) else { return false }
        return SafeCommandClassifier.classify(permission, worktree: worktree.path).isSafe
    }

    /// An `Agent` call that asks a heavier model than the agent that makes it, while the tightest budget of the work is
    /// at or above the warning level, or always with *Altijd aan jou vragen* (Instellingen › Agents).
    private func heavierModel(_ permission: PermissionRequest, runtime: SessionRuntime)
        -> (requested: ModelChoice, current: ModelChoice, percent: Int?, note: String)? {
        guard let requested = ModelChoice(cliModel: permission.input["model"]?.string),
              let session = session(runtime.sessionId) else { return nil }
        let current = permission.agentId.flatMap { runtime.agentTree.node($0)?.modelChoice } ?? session.model
        guard requested.weight > current.weight else { return nil }
        let data = try? database.costData()
        let settings = data?.settings ?? (try? database.settings()) ?? AppSettings()
        let budget = data.flatMap { CostReport($0).tightestBudget(ofSession: runtime.sessionId) }
        let percent = budget?.status.percent
        let nearBudget = percent.map { $0 >= settings.supervision.budgetWarnPercent } ?? false
        guard nearBudget || settings.preferences.escalation == .alwaysAsk else { return nil }
        let note = budget.map {
            localized("Budget \($0.status.percent)%: \(Money.format($0.status.spentUsd)) van \(Money.format($0.status.budgetUsd)) (geschat)")
        } ?? localized("Je kiest zelf als een hulpagent zwaarder wil (Instellingen › Agents).")
        return (requested, current, percent, note)
    }

    /// Every `Agent` call comes here through the ask rule (decision AA). Kestrel answers it without a card:
    /// allowed up to *Hulpagents diep*, refused deeper with a reason Claude reads.

    /// The models the *Ander model* card offers: from the one asked for down to the agent's own.
    public func modelOptions(_ record: PendingRequest) -> (requested: ModelChoice, current: ModelChoice, options: [ModelChoice])? {
        guard record.kind == .model, let requested = ModelChoice(cliModel: record.request.input["model"]?.string),
              let session = session(record.sessionId) else { return nil }
        let current = record.agentId.flatMap { runtimes[record.sessionId]?.agentTree.node($0)?.modelChoice } ?? session.model
        let options = ModelChoice.allCases.filter { $0.weight <= requested.weight && $0.weight >= current.weight }
            .sorted { $0.weight > $1.weight }
        return (requested, current, options)
    }

    /// *Naar Opus*, *Naar Sonnet*, *Bij Haiku houden*: the subagent starts with this model.
    @discardableResult
    public func chooseModel(_ requestId: Int64, _ model: ModelChoice) -> Bool {
        guard let record = request(requestId), record.kind == .model else { return false }
        guard case .object(var fields) = record.request.input else { return false }
        fields["model"] = .string(model.rawValue)
        return answer(requestId, .allow(updatedInput: .object(fields)), summary: localized("hulpagent op \(model.shortName)"))
    }

    private func answerAgentCall(_ permission: PermissionRequest, runtime: SessionRuntime, process: ClaudeProcess) {
        let limit = max(1, ((try? database.settings()) ?? AppSettings()).maxSubagentDepth)
        let depth = runtime.agentTree.depthOfNewAgent(startedBy: permission.agentId)
        let decision: Decision
        let summary: String
        if depth > limit {
            decision = .deny(message: localized("Kestrel staat hier maar \(limit) lagen hulpagents toe; deze zou laag \(depth) worden. Doe dit werk zelf of meld het aan wie jou de opdracht gaf."))
            summary = localized("geweigerd: laag \(depth), het maximum is \(limit)")
        } else if let heavier = heavierModel(permission, runtime: runtime) {
            // *Ander model*: the user picks the model (PLAN, fase 9 task 9).
            do {
                var record = PendingRequest(sessionId: runtime.sessionId, request: permission)
                record.kind = .model
                record.details = heavier.note
                record = try database.insert(record)
                runtime.pending.append(record)
                update(runtime.sessionId) { s in
                    s.status = .waiting
                    s.lastActivityAt = Date()
                }
                let wants = heavier.percent.map { localized("wil \(heavier.requested.shortName); budget \($0)%") }
                    ?? localized("wil \(heavier.requested.shortName)")
                runtime.log.add(.permission, "\(permission.toolName) · " + wants, isSubagent: true)
                onAttention?(.request(sessionId: runtime.sessionId, requestId: record.id!))
                return
            } catch {
                report(error)
            }
            decision = .allow()
            summary = localized("toegestaan: laag \(depth)")
        } else {
            decision = .allow()
            summary = localized("toegestaan: laag \(depth)")
        }
        let line = StdinMessage.permission(permission.requestId, decision)
        do {
            try process.write(line)
            runtime.log.add(.permission, "\(permission.toolName) · \(summary)", json: JSONValue.parse(line), isSubagent: true)
        } catch {
            runtime.log.add(.error, localized("antwoord versturen mislukt: \(error.localizedDescription)"), isError: true)
        }
    }

    /// Every rule the CLI suggests for this request is already allowed in the repo. The CLI splits compound
    /// commands itself, so a `; rm …` part brings its own rule, which is not in the list.
    private func covered(_ request: PermissionRequest, by repo: Repo) -> Bool {
        let rules = request.suggestedRules
        return !rules.isEmpty && rules.allSatisfy(repo.allowRules.contains)
    }

    private func repo(of sessionId: Int64) -> Repo? {
        guard let session = session(sessionId), let worktree = try? database.worktree(id: session.worktreeId) else { return nil }
        return try? database.repo(id: worktree.repoId)
    }

    private func repoId(of sessionId: Int64) -> Int64? {
        guard let session = session(sessionId) else { return nil }
        return (try? database.worktree(id: session.worktreeId))?.repoId
    }

    private func close(_ record: PendingRequest, runtime: SessionRuntime, state: PendingRequest.State, answer: String) {
        runtime.pending.removeAll { $0.id == record.id }
        var closed = record
        closed.state = state
        closed.answeredAt = Date()
        closed.answer = answer
        do { try database.update(closed) } catch { report(error) }
        if state == .expired { runtime.log.add(.permission, "\(record.tool) · " + localized("vervallen")) }
        if runtime.pending.isEmpty, session(runtime.sessionId)?.status == .waiting {
            update(runtime.sessionId) { $0.status = runtime.isWorking ? .running : .idle }
        }
        if let id = record.id { onAttention?(.requestClosed(requestId: id)) }
    }

    /// Requests of a process that is gone, or of a turn that ended, can no longer be answered.
    private func expirePending(_ runtime: SessionRuntime) {
        for record in runtime.pending {
            close(record, runtime: runtime, state: .expired, answer: localized("Vervallen"))
        }
    }

    static func describe(_ decision: Decision) -> String {
        switch decision {
        case .allow: localized("Toegestaan")
        case .deny(let message): localized("Geweigerd: \(message)")
        }
    }

    // MARK: Queue

    /// Starts queued sessions while slots are free and the limit is not reached.
    public func pump() {
        if let until = pausedUntil {
            if until > Date() {
                scheduleResume(at: until)
                return
            }
            pausedUntil = nil
        }
        let limit = max(1, ((try? database.settings()) ?? AppSettings()).maxParallel)
        var active = activeCount
        for session in queue {
            guard active < limit else { break }
            guard let id = session.id, runtimes[id]?.process == nil else { continue }
            // Near the subscription limit Toezicht holds new agents back (Gebruik › Bij het limiet).
            if let mayLaunch, !mayLaunch(session) { continue }
            launch(id)
            active += 1
        }
    }

    private func pause(until date: Date?) {
        let until = max(pausedUntil ?? .distantPast, date ?? Date().addingTimeInterval(5 * 60))
        let wasPaused = pausedUntil != nil
        pausedUntil = until
        scheduleResume(at: until)
        if !wasPaused { onAttention?(.limitReached(until: until)) }
    }

    private func scheduleResume(at date: Date) {
        resumeTask?.cancel()
        resumeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, date.timeIntervalSinceNow) + 1))
            guard !Task.isCancelled else { return }
            self?.pump()
        }
    }

    // MARK: Process

    private func launch(_ id: Int64) {
        guard let session = session(id) else { return }
        guard let worktree = try? database.worktree(id: session.worktreeId), worktree.status != .removed,
              let repo = try? database.repo(id: worktree.repoId) else {
            fail(id, localized("De worktree van deze sessie bestaat niet meer."))
            return
        }
        guard FileManager.default.fileExists(atPath: worktree.path) else {
            fail(id, localized("De map van de worktree ontbreekt: \(worktree.path)"))
            return
        }
        let settings = (try? database.settings()) ?? AppSettings()
        guard let claude = ClaudeCLI.locate(override: settings.claudePath) else {
            fail(id, localized("Claude Code is niet gevonden. Installeer het met Homebrew of stel het pad in bij Instellingen."))
            return
        }
        let trusted = scanner.trustState(of: repo, at: worktree.url) == .trusted
        var hosted: HostedLaunch?
        if worktree.isOrchestrator {
            hosted = host?.launch(for: session, worktree: worktree, repo: repo)
            guard hosted != nil else {
                fail(id, localized("De orchestrator kan deze sessie nu niet starten."))
                return
            }
        }
        var options = LaunchConfig.Options(
            sessionId: session.claudeSessionId, resume: session.cliStarted, model: session.model,
            mode: session.effectiveMode, trusted: trusted, allowRules: repo.allowRules, port: worktree.port,
            repoRoot: repo.url, subagentModel: settings.subagentModel)
        if let hosted {
            options.allowRules = hosted.allowedTools
            options.appendSystemPrompt = hosted.systemPrompt
            options.tools = hosted.tools
            options.additionalDirectories = hosted.additionalDirectories
        } else {
            // The notes of the worktree's area (PLAN, fase 7 task 3). They count from the conversation's first
            // request; a resume keeps what that one had (NOTES, "Systeemprompt aanvullen").
            options.appendSystemPrompt = try? database.agentNotes(for: worktree)
        }
        var config = LaunchConfig.make(claude: claude, worktree: worktree.url, options: options)
        config.environment.merge(configuration.extraEnvironment) { _, new in new }

        prepare(id)
        let runtime = runtimeFor(id)
        let process = ClaudeProcess(config: config)
        do {
            try process.start()
        } catch {
            fail(id, localized("Claude Code kon niet starten: \(error.localizedDescription)"))
            return
        }
        runtime.process = process
        runtime.stopReason = nil
        runtime.ledger = costLedger(for: session)
        runtime.stderrTail = []
        runtime.hosted = hosted != nil
        runtime.log.add(.system, [
            localized("proces gestart"), session.cliStarted ? localized("hervat") : localized("nieuw"), session.model.rawValue,
            session.effectiveMode.rawValue, trusted ? localized("vertrouwd") : localized("beperkt (repo niet vertrouwd)"),
        ].joined(separator: " · "), json: .object(["arguments": .array(config.arguments.map { .string($0) })]))
        consume(process, id)
        // Kestrel's own tools: announced before the first message, at every start and resume (NOTES).
        if let servers = hosted?.mcpServers, !servers.isEmpty {
            let line = StdinMessage.initialize(Self.initializePrefix + UUID().uuidString.prefix(8), sdkMcpServers: servers)
            do {
                try process.write(line)
                runtime.log.add(.control, "initialize · " + servers.joined(separator: ", "), json: JSONValue.parse(line))
            } catch {
                runtime.log.add(.error, localized("initialize versturen mislukt: \(error.localizedDescription)"), isError: true)
            }
        }

        var first: [UserMessage] = []
        if session.resumeTurn { first.append(UserMessage(text: Conversation.continuationMessage)) }
        let pending = UserMessage(text: session.pendingMessage ?? "", images: pendingImages(id))
        if !pending.isEmpty { first.append(pending) }
        runtime.outbox = first + runtime.outbox
        if session.cliStarted { discardPendingImages(id) }
        update(id) { s in
            s.status = .running
            s.resumeTurn = false
            s.queuedAt = nil
            s.lastError = nil
            s.endedAt = nil
            // Until Claude Code has the session, a restart must send the first message again.
            if s.cliStarted { s.pendingMessage = nil }
        }
        if !sendNext(runtime) {
            update(id) { $0.status = .idle }
            scheduleIdleStop(runtime)
            Task { await refreshReview(id) }
        }
    }

    private func consume(_ process: ClaudeProcess, _ id: Int64) {
        Task { [weak self] in
            for await output in process.output {
                guard let self else { return }
                self.handle(output, from: process, id: id)
            }
        }
    }

    /// Writes the next message from the outbox; false when there was none.
    @discardableResult
    private func sendNext(_ runtime: SessionRuntime) -> Bool {
        guard !runtime.outbox.isEmpty, let process = runtime.process, session(runtime.sessionId)?.pause == nil else { return false }
        let message = runtime.outbox.removeFirst()
        let line = StdinMessage.user(message)
        do {
            try process.write(line)
        } catch {
            runtime.outbox.insert(message, at: 0)
            runtime.log.add(.error, localized("bericht versturen mislukt: \(error.localizedDescription)"), isError: true)
            return false
        }
        runtime.conversation.appendUser(message)
        // The log keeps the JSON without the image data.
        runtime.log.add(.user, SessionLog.short(message), json: StdinMessage.userJSON(message, includeData: false))
        turnStarted(runtime)
        return true
    }

    private func turnStarted(_ runtime: SessionRuntime) {
        runtime.idleTask?.cancel()
        runtime.turnActive = true
        runtime.turnStartedAt = Date()
        runtime.turnNumber += 1
        runtime.rateLimitedThisTurn = false
        update(runtime.sessionId) { s in
            s.status = .running
            s.lastActivityAt = Date()
        }
    }

    private func handle(_ output: ClaudeProcess.Output, from process: ClaudeProcess, id: Int64) {
        guard let runtime = runtimes[id], runtime.process === process else { return }
        switch output {
        case .stdout(let line):
            let (event, json) = StreamEvent.decode(line)
            runtime.lastEventAt = Date()
            // The answer to `initialize` names the account (e-mail, organisation): keep it out of the logs (NOTES).
            if case .controlResponse(let requestId?, let success, let error) = event, requestId.hasPrefix(Self.initializePrefix) {
                runtime.log.add(.control, success ? "initialize · ok" : "initialize · \(error ?? "error")", isError: !success)
                return
            }
            if case .controlResponse(let requestId?, _, _) = event, requestId.hasPrefix(Self.contextPrefix) {
                if let usage = ContextUsage(json?["response"]?["response"]) {
                    runtime.contextUsage = usage
                    runtime.log.add(.control, "get_context_usage · \(usage.totalTokens)/\(usage.maxTokens)")
                    onContextUsage?(id, usage)
                }
                return
            }
            runtime.log.add(event, json: json)
            handle(event, runtime: runtime, process: process)
        case .stderr(let line):
            runtime.stderrTail = Array((runtime.stderrTail + [line]).suffix(20))
            runtime.log.add(.error, line, isError: true)
        case .exited(let code):
            exited(code, runtime: runtime)
        }
    }

    private func handle(_ event: StreamEvent, runtime: SessionRuntime, process: ClaudeProcess) {
        let id = runtime.sessionId
        applyToAgentTree(runtime) { $0.apply(event) }
        onEvent?(id, event)
        switch event {
        case .systemInit(let info):
            runtime.reportedModel = info.model
            if session(id)?.cliStarted == false {
                discardPendingImages(id)
                update(id) { s in
                    s.cliStarted = true
                    s.pendingMessage = nil
                }
            }
            // Every turn starts with `init`. Without a message from us, the CLI started it itself, e.g. to read
            // the answer of a subagent that ran in the background (NOTES, "Subagents en modellen").
            if !runtime.turnActive, runtime.stopReason == nil {
                runtime.log.add(.system, localized("Claude Code begint zelf een beurt (achtergrondtaak klaar)"))
                runtime.conversation.appendNotice(.info(localized("Een taak op de achtergrond is klaar; Claude gaat verder.")))
                turnStarted(runtime)
                // Paused: that turn stops too.
                if session(id)?.pause != nil { interrupt(id) }
            }
        case .backgroundTasks(let tasks):
            let hadAgents = !runtime.backgroundAgents.isEmpty
            runtime.backgroundTasks = tasks
            // The CLI normally starts its own turn right away; settle in case it does not.
            if hadAgents, runtime.backgroundAgents.isEmpty, !runtime.turnActive, runtime.stopReason == nil {
                settleAfterTurn(runtime, after: configuration.backgroundSettleDelay)
                scheduleIdleStop(runtime)
            }
        case .assistant(_, let usage, let parent, _, _):
            runtime.ledger.record(event)
            runtime.conversation.apply(event)
            if parent == nil, let usage, usage.contextTokens > 0 { runtime.contextTokens = usage.contextTokens }
        case .user:
            runtime.conversation.apply(event)
        case .rateLimit(let info):
            rateLimit = info
            if info.isRejected {
                runtime.rateLimitedThisTurn = true
                pause(until: info.resetsAt)
            } else if pausedUntil != nil {
                pausedUntil = nil
                pump()
            }
        case .result(let info):
            runtime.conversation.apply(event)
            turnEnded(info, runtime: runtime)
        case .systemStatus(let mode, _):
            // After a plan approval with another mode, or a mode switch the CLI made itself.
            if let mode = PermissionMode(cli: mode), let session = session(id), !session.planOnly,
               session.permissionMode != mode {
                update(id) { $0.permissionMode = mode }
            }
        case .controlRequest(let requestId, "mcp_message", let request) where runtime.hosted && host != nil:
            answerMCP(requestId, request, runtime: runtime, process: process)
        case .controlRequest(let requestId, let subtype, let request):
            if let permission = PermissionRequest(requestId: requestId, request: request) {
                receive(permission, runtime: runtime, process: process)
            } else {
                // Refuse what Kestrel does not handle, so the CLI does not wait for ever.
                try? process.write(StdinMessage.controlError(requestId, localized("Kestrel ondersteunt '\(subtype)' niet.")))
            }
        case .controlCancel(let requestId):
            if let record = runtime.pending.first(where: { $0.requestId == requestId }) {
                close(record, runtime: runtime, state: .expired, answer: localized("Vervallen"))
            }
        default:
            break
        }
    }

    /// One message for the host's MCP server; the reply goes back on stdin when the host has it.
    private func answerMCP(_ requestId: String, _ request: JSONValue, runtime: SessionRuntime, process: ClaudeProcess) {
        guard let host else { return }
        let id = runtime.sessionId
        let server = request["server_name"]?.string ?? ""
        let message = request["message"] ?? .null
        let method = message["method"]?.string ?? "?"
        Task { [weak self] in
            let reply = await host.handleMCP(server: server, message: message, sessionId: id)
                ?? ["jsonrpc": "2.0", "result": [:]]
            guard let self, let runtime = self.runtimes[id], runtime.process === process else { return }
            let line = StdinMessage.mcpResponse(requestId, reply)
            do {
                try process.write(line)
                var summary = "\(server) · \(method)"
                if method == "tools/call", let name = message["params"]?["name"]?.string { summary += " · \(name)" }
                runtime.log.add(.control, summary, json: JSONValue.parse(line))
            } catch {
                runtime.log.add(.error, localized("antwoord versturen mislukt: \(error.localizedDescription)"), isError: true)
            }
        }
    }

    private func turnEnded(_ info: ResultInfo, runtime: SessionRuntime) {
        let id = runtime.sessionId
        resumeWaiters(id, with: info.isError ? nil : info.resultText)
        // Requests end with their turn (the CLI cancels them first); the status goes back to Bezig here.
        // Subagents in the background can still ask, so their requests stay open.
        if runtime.backgroundAgents.isEmpty { expirePending(runtime) }
        runtime.turnActive = false
        runtime.turnStartedAt = nil
        if let worktreeId = session(id)?.worktreeId { onTurnEnded?(worktreeId) }

        // `total_cost_usd` and `modelUsage` add up over the whole session, also after `--resume`; the usage itself
        // is per turn (NOTES, "Tokens en limieten").
        let tree = runtime.agentTree
        let shares = runtime.ledger.settle(info) { tree.node(toolUseId: $0)?.id }
        let cost = shares.reduce(0) { $0 + $1.costUsd }
        let rateLimited = runtime.rateLimitedThisTurn || (info.isError && Self.looksRateLimited(info.resultText))
        let now = Date()
        do {
            try database.insert(UsageRecord(sessionId: id, at: now, tokens: info.usage, estimatedCostUsd: cost,
                                            rateLimited: rateLimited, durationMs: info.durationMs))
            try database.insert(shares.map { TurnCostRecord(sessionId: id, at: now, share: $0) })
            runtime.totalUsage = runtime.totalUsage + info.usage
        } catch {
            report(error)
        }
        applyToAgentTree(runtime) { tree in
            for share in shares { if let task = share.taskId { tree.addCost(share.costUsd, to: task) } }
        }
        let baseline = runtime.ledger.baseline
        update(id) { s in
            s.costBaseline = baseline
            s.lastActivityAt = Date()
            if let tokens = runtime.contextTokens { s.contextTokens = tokens }
            if let window = info.contextWindow { s.contextWindow = window }
        }
        // Toezicht checks the budgets; it may pause the session right here.
        onCostRecorded?(id)

        switch runtime.stopReason {
        case .shutdown, .rateLimit, .failed, .idle:
            return
        case .user:
            settleAfterTurn(runtime)
            return
        case nil:
            break
        }
        if rateLimited, info.isError {
            // Wait in the queue until the limit resets, then continue this turn.
            if !runtime.rateLimitedThisTurn { pause(until: rateLimit?.resetsAt) }
            runtime.stopReason = .rateLimit
            let leftover = runtime.outbox
            runtime.outbox = []
            update(id) { s in
                s.status = .queued
                s.queuedAt = Date()
                s.resumeTurn = true
                if !leftover.isEmpty { requeue(leftover, into: &s) }
            }
            runtime.conversation.appendNotice(.info(localized("Abonnementslimiet bereikt; de sessie gaat verder zodra de limiet vrij is.")))
            runtime.process?.stop(grace: configuration.stopGrace)
            return
        }
        if info.isAuthError {
            runtime.stopReason = .failed
            runtime.outbox = []
            update(id) { s in
                s.status = .failed
                s.lastError = info.resultText ?? localized("Inloggen bij Claude is mislukt.")
            }
            onAttention?(.failed(sessionId: id, message: info.resultText ?? localized("Inloggen bij Claude is mislukt.")))
            runtime.process?.stop(grace: configuration.stopGrace)
            pump()
            return
        }
        // How full the context is: the orchestrator keeps one conversation for a whole goal (PLAN, fase 6 task 8),
        // and Toezicht watches every agent (decision X). Before the next message, so the answer never lands inside a
        // turn. It costs no tokens.
        if runtime.hosted || onContextUsage != nil, let process = runtime.process {
            try? process.write(StdinMessage.contextUsage(Self.contextPrefix + UUID().uuidString.prefix(8)))
        }
        if sendNext(runtime) { return }
        // Subagents still work: the session stays Bezig until the turn the CLI starts for their answers ends.
        guard runtime.backgroundAgents.isEmpty else { return }
        settleAfterTurn(runtime)
        scheduleIdleStop(runtime)
    }

    /// After a turn: *Review* or *Gereed*, depending on the worktree. Only applies while no new turn started and
    /// no subagent works in the background.
    private func settleAfterTurn(_ runtime: SessionRuntime, after delay: Duration = .zero) {
        let id = runtime.sessionId
        let turn = runtime.turnNumber
        Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let session = session(id), let worktree = try? database.worktree(id: session.worktreeId) else { return }
            let status = await reviewStatus(worktree)
            guard runtime.turnNumber == turn, !runtime.isWorking,
                  let current = self.session(id), current.status == .running else { return }
            update(id) { $0.status = status }
            if status == .review { onAttention?(.review(sessionId: id)) }
            pump()
        }
    }

    private func reviewStatus(_ worktree: Worktree) async -> SessionStatus {
        guard let status = try? await git.status(worktree.url, compareRef: worktree.baseCommit ?? worktree.baseBranch) else {
            return .idle
        }
        return status.changedFiles > 0 || status.ahead > 0 ? .review : .idle
    }

    private func scheduleIdleStop(_ runtime: SessionRuntime) {
        runtime.idleTask?.cancel()
        let timeout = configuration.idleTimeout
        let grace = configuration.stopGrace
        runtime.idleTask = Task { [weak runtime] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let runtime, !runtime.isWorking, runtime.stopReason == nil,
                  let process = runtime.process else { return }
            runtime.stopReason = .idle
            runtime.log.add(.system, localized("geen activiteit: proces gestopt; het volgende bericht hervat de sessie"))
            process.stop(grace: grace)
        }
    }

    private func exited(_ code: Int32, runtime: SessionRuntime) {
        let id = runtime.sessionId
        resumeWaiters(id, with: nil)
        let wasTurnActive = runtime.isWorking
        let reason = runtime.stopReason
        let leftover = runtime.outbox
        runtime.backgroundTasks = []
        // Subagents and background commands end with the process.
        applyToAgentTree(runtime) { $0.stopRunning() }
        expirePending(runtime)
        runtime.process = nil
        runtime.stopReason = nil
        runtime.turnActive = false
        runtime.turnStartedAt = nil
        runtime.outbox = []
        runtime.idleTask?.cancel()
        runtime.idleTask = nil
        runtime.log.add(.system, localized("proces gestopt · exitcode \(code)"), isError: reason == nil && code != 0)

        switch reason {
        case .shutdown, .rateLimit, .failed:
            break
        case .user, .idle:
            if session(id)?.status == .running { settleAfterTurn(runtime) }
        case nil:
            if wasTurnActive || code != 0 {
                let message = runtime.stderrTail.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    ?? localized("Het claude-proces stopte onverwacht (exitcode \(code)).")
                runtime.conversation.appendNotice(.error(message))
                update(id) { s in
                    s.status = .failed
                    s.lastError = message
                    if !leftover.isEmpty { requeue(leftover, into: &s) }
                }
                onAttention?(.failed(sessionId: id, message: message))
            } else if !leftover.isEmpty {
                update(id) { s in
                    requeue(leftover, into: &s)
                    s.status = .queued
                    s.queuedAt = Date()
                }
            }
        }
        pump()
    }

    // MARK: Helpers

    private func runtimeFor(_ id: Int64) -> SessionRuntime {
        if let runtime = runtimes[id] { return runtime }
        let runtime = SessionRuntime(sessionId: id)
        runtimes[id] = runtime
        return runtime
    }

    private func fail(_ id: Int64, _ message: String) {
        runtimeFor(id).conversation.appendNotice(.error(message))
        update(id) { s in
            s.status = .failed
            s.lastError = message
        }
        onAttention?(.failed(sessionId: id, message: message))
    }

    /// Changes a session in memory and in the database.
    private func update(_ id: Int64, _ change: (inout Session) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        var session = sessions[index]
        change(&session)
        guard session != sessions[index] else { return }
        let previous = sessions[index].status
        do {
            try database.update(session)
            sessions[index] = session
        } catch {
            report(error)
            return
        }
        if previous != session.status { onStatusChanged?(session, previous) }
    }

    private func report(_ error: any Error) {
        logger.error("session store: \(error.localizedDescription, privacy: .public)")
        problem = error.localizedDescription
    }

    /// Request ids of `initialize` start with this, so its answer can be kept out of the logs.
    /// The ledger of a session's next process: it goes on from the totals of the last turn Kestrel counted. A session
    /// from before 0.9.0 has none; then what Kestrel counted before is the starting point.
    func costLedger(for session: Session) -> CostLedger {
        if let baseline = session.costBaseline { return CostLedger(baseline: baseline) }
        let counted = session.id.flatMap { try? database.usage(sessionId: $0).reduce(0) { $0 + $1.estimatedCostUsd } } ?? 0
        return CostLedger(alreadyCounted: session.cliStarted ? counted : 0)
    }

    static let initializePrefix = "kestrel-init-"
    static let contextPrefix = "kestrel-context-"

    /// Puts messages back in the queue: their text after the text that waits, their images in the database.
    private func requeue(_ messages: [UserMessage], into session: inout Session) {
        session.pendingMessage = Self.join(session.pendingMessage, messages.map(\.text))
        guard let id = session.id else { return }
        do {
            try database.appendPendingImages(messages.flatMap(\.images), sessionId: id)
        } catch {
            report(error)
        }
    }

    private func pendingImages(_ id: Int64) -> [PromptImage] {
        do {
            return try database.pendingImages(sessionId: id)
        } catch {
            report(error)
            return []
        }
    }

    private func discardPendingImages(_ id: Int64) {
        do {
            try database.deletePendingImages(sessionId: id)
        } catch {
            report(error)
        }
    }

    static func join(_ existing: String?, _ more: [String]) -> String {
        ([existing].compactMap { $0 } + more).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    static func looksRateLimited(_ text: String?) -> Bool {
        guard let text = text?.lowercased() else { return false }
        return text.contains("usage limit") || text.contains("rate limit") || text.contains("limit reached")
    }
}
