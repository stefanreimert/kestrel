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
    /// Messages that wait in Kestrel for the end of the turn: Kestrel's own, those of a paused session, and every
    /// message for a CLI that cannot take one during a turn. Sent one by one after each `result`.
    public internal(set) var outbox: [UserMessage] = []
    /// Messages sent during a turn that wait at the CLI until a turn takes them in (Besluiten, *Berichten tijdens een
    /// beurt*).
    public internal(set) var queued: [QueuedMessage] = []
    /// Model the CLI reports (`system/init`), e.g. `claude-opus-5-5`.
    public internal(set) var reportedModel: String?
    /// Context of the latest assistant message.
    public internal(set) var contextTokens: Int?
    /// What `get_context_usage` reported after the latest turn; only asked for hosted sessions or for Toezicht.
    public internal(set) var contextUsage: ContextUsage?
    /// Tokens of all turns of the session together.
    public internal(set) var totalUsage = TokenUsage()
    /// When the process last wrote something; Toezicht's *Lang stil* (Besluiten, *Toezicht*).
    public internal(set) var lastEventAt: Date?
    /// Permission requests, questions and plans that wait for the user, oldest first.
    public internal(set) var pending: [PendingRequest] = []
    /// Tasks the CLI runs in the background (`background_tasks_changed`): subagents and commands. They can outlast
    /// the turn; when they finish, the CLI starts a turn of its own (NOTES, "Achtergrondcommando's").
    public internal(set) var backgroundTasks: [BackgroundTaskInfo] = []
    /// The subagents and background commands under the main agent (Besluiten, *Boom bewaren*).
    public internal(set) var agentTree = AgentTree()

    /// Subagents in the background; unlike commands, they can still ask for permission.
    public var backgroundAgents: [BackgroundTaskInfo] { backgroundTasks.filter(\.isAgent) }
    /// Claude is at work: a turn runs, or subagents or commands do after it (Besluiten, *Achtergrondtaken*).
    public var isWorking: Bool { turnActive || !backgroundTasks.isEmpty }

    /// What the session waits for between turns, for the tree: "Op de achtergrond: make test". Nil during a turn.
    public var backgroundActivity: String? {
        guard !turnActive, let first = backgroundTasks.first else { return nil }
        guard backgroundTasks.count == 1 else { return localized("\(backgroundTasks.count) taken op de achtergrond") }
        let what = first.description ?? first.subagentType ?? first.type
        return localized("Op de achtergrond: \(what)")
    }

    /// A `claude` process is running for this session (observed, unlike `process`).
    public private(set) var hasProcess = false

    @ObservationIgnored var process: ClaudeProcess? {
        didSet { if hasProcess != (process != nil) { hasProcess = process != nil } }
    }
    @ObservationIgnored var stopReason: StopReason?
    /// Who asked for the stop of `StopReason.user`.
    @ObservationIgnored var stoppedBy = Session.CutShort.user
    /// Who cut the latest turn short; goes to the session when the turn settles.
    @ObservationIgnored var cutShort: Session.CutShort?
    /// What ran last is Kestrel's upkeep of the conversation, not the agent's work: *Samenvatten*, the request for a
    /// handover, or a new session that waits for its first message. The agent stands as it stood, and it is no news for
    /// a main agent.
    @ObservationIgnored var isUpkeep = false
    /// What ran under the process when Kestrel stopped it; what is left of it goes with the session's leftovers.
    @ObservationIgnored var descendants: Set<LeftoverProcesses.Identity> = []
    @ObservationIgnored var idleTask: Task<Void, Never>?
    /// Turns the CLI's running totals into the cost per turn and agent (Besluiten, *Kosten*).
    @ObservationIgnored var ledger = CostLedger()
    @ObservationIgnored var rateLimitedThisTurn = false
    @ObservationIgnored var stderrTail: [String] = []
    @ObservationIgnored var turnNumber = 0
    @ObservationIgnored var loaded = false
    /// The process runs for a `SessionHost`.
    @ObservationIgnored var hosted = false
    /// The repo's *Altijd toestaan* rules answer for the user; not in the project chat, which has its own.
    @ObservationIgnored var usesRepoRules = true
    /// What the CLI said it can do in its latest `system/init`.
    @ObservationIgnored var capabilities: Set<String> = []
    /// Its repo was trusted when the process started; without that nothing of the repo runs.
    @ObservationIgnored var trusted = false
    /// The repo the process runs in.
    @ObservationIgnored var repoId: Int64?
    /// What the user set in Claude Code about connections, with what the repo wants asked when it is not trusted. As it was
    /// when the process started: what an agent writes in those files afterwards allows it nothing.
    @ObservationIgnored var connectionRules = ConnectionRules()
    /// Not trusted, and yet with the local settings, for the servers the user added to this repo alone.
    @ObservationIgnored var watchesLocalSettings = false
    /// What changed since the process started and only counts at a start: it stops after the turn, and the next message
    /// starts one that knows.
    @ObservationIgnored var outdated: Outdated?

    enum Outdated {
        /// The user trusted its repo or withdrew that.
        case trust
        /// The user removed a connection it has.
        case connections
        /// The user added a connection that the process cannot get while it runs.
        case newConnection
        /// Its model changed, and with it the models of its helper agents.
        case helpers
    }

    /// The helper agents the process started with (`--agents`).
    @ObservationIgnored var helpers: [HelperAgent] = []

    /// The connections the CLI named at its last `init`, as they were then.
    @ObservationIgnored var servers: [MCPServerStatus] = []
    /// Permission requests for which the host still looks something up (`HostDecision.lookUp`), by request id.
    @ObservationIgnored var lookingUp: Set<String> = []

    /// The requests that get a card. Of those to read from the same connection only the first: one answer is for all.
    public var shownRequests: [PendingRequest] {
        var asked: Set<String> = []
        return pending.filter { record in record.connection.map { asked.insert($0).inserted } ?? true }
    }
    /// The skills and slash commands the CLI named at its last `init`; empty before the process started.
    public internal(set) var skills: [String] = []
    public internal(set) var slashCommands: [String] = []

    /// The CLI takes a message in during a turn and says when (NOTES, "Berichten tijdens een beurt").
    public var takesMessagesDuringTurn: Bool { capabilities.contains("msg_lifecycle_v1") }

    /// What the main agent's turn waits for now: the subagents and commands it started in the foreground. *Nu sturen*
    /// moves them to the background, so Claude reads the message and their work goes on (Besluiten, *Berichten tijdens
    /// een beurt*).
    public var foregroundTasks: [SubagentNode] {
        guard turnActive else { return [] }
        return agentTree.nodes.filter { $0.parentId == nil && $0.isRunning && !$0.isBackground && $0.toolUseId != nil }
    }

    /// *Nu sturen*'s `background_tasks` requests that wait for an answer: request id → the message's `uuid`.
    @ObservationIgnored var movesAside: [String: String] = [:]
    /// Messages for which the CLI moved at least one task to the background.
    @ObservationIgnored var movedAside: Set<String> = []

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

/// A message sent during a turn that waits at the CLI until a turn takes it in; it has *Nu sturen* and *Intrekken*
/// (Besluiten, *Berichten tijdens een beurt*).
public struct QueuedMessage: Sendable, Identifiable, Equatable {
    /// The `uuid` it went to the CLI with.
    public let id: String
    public let message: UserMessage
    /// *Nu sturen* or *Intrekken* was pressed and the CLI is still at it.
    public internal(set) var isHandled = false
}

/// When a message sent during a turn reaches Claude (Besluiten, *Berichten tijdens een beurt*).
public enum Delivery: Sendable {
    /// At Claude's next step in the running turn, as in the terminal: what the user or a main agent sends.
    case duringTurn
    /// After the turn's `result`, as a turn of its own: Kestrel's own messages.
    case afterTurn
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
    /// Toezicht or the user paused the session; it waits for the user (Besluiten, *Pauzeren*).
    case paused(sessionId: Int64)
    /// The agent's turn is over and it waits until the user logs in to a connection.
    case login(sessionId: Int64)
    /// The user logged in or let it go on without; its notification can go.
    case loginClosed(sessionId: Int64)
}

/// Starts, feeds and stops the `claude` processes, keeps the queue and the statuses (spec, *Sessies*).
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
        /// How long what a session left running gets to stop before SIGKILL.
        public var leftoverGrace: Duration = .seconds(3)
        /// How long to wait before asking a session again for a server it does not know yet, and when to give up.
        public var newServerRetry: Duration = .seconds(1)
        public var newServerTimeout: Duration = .seconds(15)
        /// How long to wait for the turn the CLI starts itself after its background subagents finished.
        public var backgroundSettleDelay: Duration = .seconds(2)
        /// Added to every process environment (tests use it for the fake `claude`).
        public var extraEnvironment: [String: String] = [:]
        /// Home folder whose `.claude/projects` holds the transcripts.
        public var home: URL = FileManager.default.homeDirectoryForCurrentUser
        /// A Bash command SafeCommandClassifier calls safe needs no card. Not a setting (Besluiten, *Geen keuzes
        /// voor toestemming*); tests switch it off for recordings that ask for safe commands.
        public var allowSafeCommands = true
        /// Where the slash commands of each repo are kept between starts of Kestrel; nil keeps them in memory only.
        public var commandsFile: URL?

        public init() {}
    }

    /// All sessions, oldest first.
    public private(set) var sessions: [Session] = []
    public private(set) var runtimes: [Int64: SessionRuntime] = [:]
    /// Agent trees as saved, for sessions whose runtime has not loaded (after a restart); see `agentTree(_:)`.
    public private(set) var savedAgentTrees: [Int64: AgentTree] = [:]
    /// Latest subscription limits from `rate_limit_event`, kept over a restart (`LimitState`). A window counts until
    /// its reset, so a hold of Toezicht lifts then, also when no agent works to report the new window.
    public internal(set) var rateLimit: RateLimitInfo? {
        get { reportedLimit?.current(at: Date()) }
        set {
            reportedLimit = newValue
            saveLimits()
        }
    }
    private var reportedLimit: RateLimitInfo?
    /// Every event of every session, for Toezicht (Besluiten, *Toezicht*).
    public var onEvent: ((Int64, StreamEvent) -> Void)?
    /// `get_context_usage` answered after a turn.
    public var onContextUsage: ((Int64, ContextUsage) -> Void)?
    /// A session went to the archive, after a handover for example; for Toezicht.
    public var onArchived: ((Int64) -> Void)?
    /// Why a queued session may not start now, if anything: Toezicht holds agents back near the limit.
    public var launchHold: ((Session) -> LaunchHold?)?
    /// The queue waits until this moment because the limit was reached; kept over a restart (`LimitState`).
    public internal(set) var pausedUntil: Date? {
        didSet { if pausedUntil != oldValue { saveLimits() } }
    }
    /// The 5-hour window Toezicht warned about (by its reset), so it warns once per window; kept over a restart
    /// (`LimitState`).
    public internal(set) var limitWarnedFor: Date? {
        didSet { if limitWarnedFor != oldValue { saveLimits() } }
    }
    /// Last error that did not belong to one session (e.g. the database).
    public var problem: String?
    /// Called for notifications: waiting requests, review, errors and the subscription limit.
    @ObservationIgnored public var onAttention: (@MainActor (Attention) -> Void)?
    /// A turn ended, with the worktree it ran in.
    @ObservationIgnored public var onTurnEnded: (@MainActor (_ worktreeId: Int64) -> Void)?
    /// A session's status changed or it was paused: the session as it is now, and the status before.
    @ObservationIgnored public var onStatusChanged: (@MainActor (Session, _ previous: SessionStatus) -> Void)?
    /// Drives the sessions it hosts: their launch, tools and permission requests.
    @ObservationIgnored public weak var host: (any SessionHost)?
    /// Queued sessions that may not start yet: a new agent waits for its setup script (`release`).
    public private(set) var held: Set<Int64> = []
    /// Callers of `ask` waiting for the end of a turn, by session.
    @ObservationIgnored private var turnWaiters: [Int64: [UUID: CheckedContinuation<String?, Never>]] = [:]
    /// Messages at the CLI that Kestrel asked back, by their `uuid`.
    @ObservationIgnored private var withdrawals: [String: Withdrawal] = [:]
    /// `mcp_reconnect` requests that wait for their answer.
    @ObservationIgnored private var reconnects: [String: (_ problem: String?) -> Void] = [:]
    /// `mcp_status` requests that wait for their answer.
    @ObservationIgnored private var statusRequests: [String: (JSONValue?) -> Void] = [:]

    private enum Withdrawal {
        /// *Intrekken*: the message goes back to the input field.
        case toField(CheckedContinuation<UserMessage?, Never>)
        /// A pause: Kestrel keeps it until the session goes on.
        case toOutbox
    }

    @ObservationIgnored public let database: AppDatabase
    @ObservationIgnored let git: GitService
    @ObservationIgnored public let configuration: Configuration
    /// The environment of the user's shell: every process starts with it (Besluiten, *Omgeving van sessies*).
    public let shell: ShellEnvironment
    /// The slash commands the CLI named, by repo (Besluiten, *Skills in het berichtveld*).
    public let slashCommands: SlashCommandStore
    /// Kestrel quits: nothing starts any more, whatever still waited for git or the shell.
    @ObservationIgnored private var isShuttingDown = false
    /// What had to start at once while Kestrel still read the shell.
    @ObservationIgnored private var startAfterShell: Set<Int64> = []
    /// Sessions that start as soon as git has said whose the local settings are; they have their slot already.
    @ObservationIgnored private var preparing: Set<Int64> = []
    @ObservationIgnored private let scanner = TrustScanner()
    @ObservationIgnored private var resumeTask: Task<Void, Never>?
    /// How many times `stopLeftovers` is at work, by session.
    @ObservationIgnored private var stoppingLeftovers: [Int64: Int] = [:]
    @ObservationIgnored private let logger = Logger(subsystem: "local.kestrel.Kestrel", category: "sessions")

    public init(database: AppDatabase, git: GitService, configuration: Configuration = Configuration(),
                shell: ShellEnvironment = ShellEnvironment()) {
        self.database = database
        self.git = git
        self.configuration = configuration
        self.shell = shell
        slashCommands = SlashCommandStore(file: configuration.commandsFile)
    }

    // MARK: Reading

    public func session(_ id: Int64) -> Session? {
        sessions.first { $0.id == id }
    }

    public func sessions(worktreeId: Int64) -> [Session] {
        sessions.filter { $0.worktreeId == worktreeId }
    }

    /// Sessions waiting for a slot, in order: a turn that was cut off (by quitting or the limit) first, as it had a slot
    /// already; then the longest waiting.
    public var queue: [Session] {
        sessions.filter { $0.status == .queued }.sorted { a, b in
            if a.resumeTurn != b.resumeTurn { return a.resumeTurn }
            return (a.queuedAt ?? a.startedAt) < (b.queuedAt ?? b.startedAt)
        }
    }

    /// A paused session, or one that waits for a login, waits for the user but takes no slot; nor does a project chat.
    public var activeCount: Int {
        sessions.filter { $0.status.isActive && $0.pause == nil && !$0.waitsForLogin && !$0.isProjectChat }.count
    }

    /// Some agent is at work: keep the Mac awake.
    public var isBusy: Bool { sessions.contains { $0.status.isActive } }

    /// Whether a turn runs in the worktree (or a subagent of one in the background).
    public func isWorking(worktreeId: Int64) -> Bool {
        sessions(worktreeId: worktreeId).contains { session in
            session.status.isActive || (session.id.flatMap { runtimes[$0]?.isWorking } ?? false)
        }
    }

    /// Whether the session goes on with an agent that ran before: another session in its worktree reached Claude Code
    /// (*Fris verder met overdracht*, *Leeg beginnen*). It is no new agent.
    public func continuesAgent(_ session: Session) -> Bool {
        sessions.contains { $0.worktreeId == session.worktreeId && $0.id != session.id && $0.cliStarted }
    }

    /// The session that may write in this worktree, if any.
    public func writer(worktreeId: Int64) -> Session? {
        sessions.first { $0.worktreeId == worktreeId && $0.status != .done }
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
        runtime.conversation = Conversation.from(transcript: TranscriptReader.read(url), notices: keptNotices(for: session))
    }

    /// Kestrel's own lines in the conversation of a session, kept in the database: Claude Code's transcript does not
    /// have them.
    private func keptNotices(for session: Session) -> [(at: Date, text: String)] {
        ((try? database.agentEvents(worktreeId: session.worktreeId)) ?? [])
            .filter { $0.kind == .notice && $0.createdAt >= session.startedAt }
            .map { ($0.createdAt, $0.text) }
    }

    private func keepNotice(_ text: String, worktreeId: Int64) {
        let now = Date()
        _ = try? database.insert(AgentEventRecord(worktreeId: worktreeId, kind: .notice, text: text, createdAt: now,
                                                  deliveredAt: now))
    }

    /// The subagents and background commands of a session: live once its runtime has loaded, otherwise as saved.
    public func agentTree(_ id: Int64) -> AgentTree {
        if let runtime = runtimes[id], runtime.loaded { return runtime.agentTree }
        return savedAgentTrees[id] ?? AgentTree()
    }

    /// What a background command printed, from its output file. Read while the command runs, so only its end: a long
    /// test run writes megabytes.
    public func commandOutput(of taskId: String, in id: Int64) -> [OutputLine] {
        guard let file = agentTree(id).node(taskId)?.outputFile, let text = CommandOutput.tail(ofFile: file) else { return [] }
        return CommandOutput.lines(text)
    }

    /// The transcript of a subagent, for `SubagentConversation`; nil when Claude Code has none for the session.
    public func subagentTranscriptURL(of taskId: String, in id: Int64) -> URL? {
        guard agentTree(id).node(taskId)?.kind == .agent, let session = session(id),
              let main = transcriptURL(for: session) else { return nil }
        return TranscriptReader.subagentTranscript(main: main, taskId: taskId)
    }

    public func transcriptURL(for session: Session) -> URL? {
        let cwd = (try? database.worktree(id: session.worktreeId))?.path
        return TranscriptReader.locate(sessionId: session.claudeSessionId, cwd: cwd, home: configuration.home)
    }

    // MARK: Lifecycle of the app

    /// Reads the user's shell. At the start of the app, before `restore`: until it is done nothing starts, so no session
    /// misses what the shell has.
    public func readShell() {
        let reading = shell.read()
        Task {
            await reading.value
            let waiting = startAfterShell
            startAfterShell = []
            for id in waiting where session(id)?.status == .queued && runtimes[id]?.process == nil { launch(id) }
            pump()
        }
    }

    /// Reads the sessions and continues what the last run left: busy turns go back into the queue with
    /// `resumeTurn`, so they continue with `--resume` (NOTES, "Hervatten"), before agents that had not started. The
    /// limits of the last run still hold: Toezicht holds back what it held back, and at the limit the queue waits.
    public func restore() {
        // Requests and subagents from the last run belonged to processes that are gone.
        do {
            try database.expireOpenRequests()
            try database.stopOpenAgentRuns()
            savedAgentTrees = try database.agentRunsBySession().mapValues { AgentTree(restoring: $0.map(\.node)) }
        } catch { report(error) }
        do {
            if let limits = try database.limitState() {
                // Each assignment saves what is set so far; the last one saves the whole state.
                reportedLimit = limits.rateLimit
                limitWarnedFor = limits.limitWarnedFor
                pausedUntil = limits.pausedUntil.flatMap { $0 > Date() ? $0 : nil }
            }
        } catch { report(error) }
        reload()
        // A paused session stays paused until the user chooses (Besluiten, *Pauzeren*). The others had a slot: they
        // go first, also when Kestrel did not quit cleanly or Claude Code had not confirmed the session yet. One that
        // waits for a login had ended its turn: it goes on waiting.
        for session in sessions where session.status.isActive && session.pause == nil
            && (!session.waitsForLogin || session.resumeTurn) {
            update(session.id!) { s in
                s.status = .queued
                s.queuedAt = s.queuedAt ?? Date()
                s.resumeTurn = true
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

    /// Stops every process with SIGINT and waits for them, then stops what any session left running. Busy turns are
    /// marked to continue at the next launch.
    public func shutdown() async {
        isShuttingDown = true
        resumeTask?.cancel()
        for runtime in runtimes.values where runtime.process != nil {
            let id = runtime.sessionId
            runtime.idleTask?.cancel()
            // Subagents in the background stop with the process; their turn continues after the restart.
            let busy = runtime.isWorking
            let leftover = takeUnsent(runtime)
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
            stopProcess(runtime)
        }
        let deadline = ContinuousClock.now + configuration.shutdownTimeout
        while runtimes.values.contains(where: { $0.process != nil }) || !stoppingLeftovers.isEmpty,
              ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        // Also of sessions whose process stopped earlier because nothing happened.
        let remembered = runtimes.values.reduce(into: Set()) { $0.formUnion($1.descendants) }
        let stopped = await LeftoverProcesses(grace: configuration.leftoverGrace)
            .stop(sessionIds: Set(sessions.map(\.claudeSessionId)), remembered: remembered)
        if !stopped.isEmpty { logger.info("stopped leftovers: \(stopped.joined(separator: ", "), privacy: .public)") }
    }

    // MARK: Actions

    /// Creates a session with `prompt` as its first message, in auto mode like every agent (spec, *Toestemming*). It
    /// starts at once when a slot is free (or `waitForSlot` is false), otherwise it waits in the queue. With
    /// `projectId` it is that project's chat, in the default mode (Besluiten, *Projectchat*). Without `title` the
    /// first line of the prompt is the title.
    @discardableResult
    public func startSession(
        worktreeId: Int64, prompt: String, images: [PromptImage] = [], model: ModelChoice, effort: EffortLevel? = nil,
        waitForSlot: Bool = true, held: Bool = false, projectId: Int64? = nil, title: String? = nil
    ) throws -> Session {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        var session = Session(
            worktreeId: worktreeId, title: title ?? Session.title(for: text), model: model, effort: effort,
            permissionMode: projectId == nil ? .standard : .default, status: .queued, startedAt: now,
            pendingMessage: text.isEmpty ? nil : text, queuedAt: now)
        session.projectId = projectId
        session = try database.insert(session)
        // The images wait with the first message until Claude Code has the session.
        try database.appendPendingImages(images, sessionId: session.id!)
        sessions.append(session)
        let runtime = runtimeFor(session.id!)
        runtime.loaded = true
        if held {
            self.held.insert(session.id!)
        } else if !waitForSlot, pausedUntil == nil {
            launch(session.id!)
        } else {
            pump()
        }
        return self.session(session.id!) ?? session
    }

    /// Lets a held session start: it takes its place in the queue.
    public func release(_ id: Int64) {
        guard held.remove(id) != nil else { return }
        pump()
    }

    /// Sends a follow-up. During a turn a message `.duringTurn` goes to the CLI at once, which takes it in at its next
    /// step; otherwise it waits for the `result`. Without a process the session is resumed.
    public func send(_ text: String, to id: Int64, delivery: Delivery = .afterTurn) {
        send(UserMessage(text: text), to: id, delivery: delivery)
    }

    /// A message to a subagent: it goes to the main agent, with who it is about (Besluiten, *Hulpagent van dichtbij*).
    public func send(_ message: UserMessage, to id: Int64, about taskId: String, delivery: Delivery = .afterTurn) {
        var message = message
        if let node = runtimes[id]?.agentTree.node(taskId), !message.isEmpty {
            message.text = node.messageAbout(message.text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        send(message, to: id, delivery: delivery)
    }

    /// Sends a follow-up with images; they wait with the text in the queue, also across a restart of the app.
    public func send(_ message: UserMessage, to id: Int64, delivery: Delivery = .afterTurn) {
        let message = message.trimmed
        guard !message.isEmpty, let session = session(id), session.status != .done else { return }
        // You or its main agent says how it goes on, so it waits for the login no more. A message of Kestrel's own does
        // not change that.
        if delivery == .duringTurn { clearLoginRequest(id) }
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
        if runtime.process != nil, runtime.stopReason == nil, !runtime.isWorking, hasForeignLocalSettings(runtime) {
            // Something wrote them after the turn. This process would run its hooks with the message; a new one does not.
            runtime.idleTask?.cancel()
            runtime.outdated = .trust
            runtime.stopReason = .idle
            stopProcess(runtime)
        }
        if runtime.process != nil, runtime.stopReason == nil {
            // A turn runs, or one is about to start for a message at the CLI.
            if delivery == .duringTurn, runtime.turnActive || !runtime.queued.isEmpty, runtime.takesMessagesDuringTurn,
               sendDuringTurn(message, runtime) {
                return
            }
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
              runtimes[id]?.outbox.isEmpty ?? true, runtimes[id]?.queued.isEmpty ?? true else { return nil }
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

    /// A line in the conversation of the worktree's open sessions, e.g. that Kestrel merged the base branch in. It
    /// is kept, so it is still there when the conversation is rebuilt from Claude Code's transcript after a restart,
    /// and it shows in *Wat er gebeurde*.
    public func addNotice(_ text: String, worktreeId: Int64) {
        let open = sessions(worktreeId: worktreeId).filter { $0.status != .done }.compactMap(\.id)
        // Load first: a conversation that loads after the notice is kept would get it twice.
        for id in open { prepare(id) }
        keepNotice(text, worktreeId: worktreeId)
        for id in open { runtimeFor(id).conversation.appendNotice(.info(text)) }
    }

    /// Ends the current turn; the process stays, so you can type on (⌘.). Messages that wait at the CLI run after it.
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

    // MARK: Messages during a turn (Besluiten, *Berichten tijdens een beurt*)

    /// Writes a message the CLI takes in at its next step. It waits in `queued` until the CLI says a turn took it in.
    private func sendDuringTurn(_ message: UserMessage, _ runtime: SessionRuntime) -> Bool {
        guard let process = runtime.process else { return false }
        let uuid = UUID().uuidString.lowercased()
        do {
            try process.write(StdinMessage.user(message, uuid: uuid))
        } catch {
            runtime.log.add(.error, localized("bericht versturen mislukt: \(error.localizedDescription)"), isError: true)
            return false
        }
        runtime.queued.append(QueuedMessage(id: uuid, message: message))
        runtime.log.add(.user, SessionLog.short(message), json: StdinMessage.userJSON(message, includeData: false, uuid: uuid))
        update(runtime.sessionId) { $0.lastActivityAt = Date() }
        return true
    }

    /// *Nu sturen*: Claude takes the waiting message in at once. Does the turn wait for subagents or commands in the
    /// foreground, they go to the background, as with Ctrl+B in the terminal: the turn takes the message in and their
    /// work goes on. Otherwise, or when the CLI moves none of them, the turn stops and the message starts a turn of its
    /// own (NOTES, "Als de beurt op een subagent of commando wacht").
    public func sendNow(_ messageId: String, in id: Int64) {
        guard let runtime = runtimes[id], runtime.process != nil,
              let index = runtime.queued.firstIndex(where: { $0.id == messageId }), !runtime.queued[index].isHandled
        else { return }
        runtime.queued[index].isHandled = true
        if !moveAside(runtime.foregroundTasks.compactMap(\.toolUseId), for: messageId, runtime) {
            stopTurn(for: messageId, runtime)
        }
        // Should the message not reach Claude after all, its buttons come back.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, let index = runtime.queued.firstIndex(where: { $0.id == messageId }),
                  runtime.queued[index].isHandled, self.withdrawals[messageId] == nil else { return }
            runtime.queued[index].isHandled = false
        }
    }

    /// Asks the CLI to move these calls' tasks to the background, one request each: without a `tool_use_id` it would
    /// also move the commands a subagent runs. False when no request went out.
    private func moveAside(_ toolUseIds: [String], for messageId: String, _ runtime: SessionRuntime) -> Bool {
        guard let process = runtime.process else { return false }
        for toolUseId in toolUseIds {
            let requestId = "\(Self.moveAsidePrefix)\(UUID().uuidString.prefix(8))"
            let line = StdinMessage.backgroundTask(requestId, toolUseId: toolUseId)
            do {
                try process.write(line)
                runtime.movesAside[requestId] = messageId
                runtime.log.add(.control, localized("naar de achtergrond"), json: JSONValue.parse(line))
            } catch {
                runtime.log.add(.error, localized("naar de achtergrond mislukt: \(error.localizedDescription)"), isError: true)
            }
        }
        return runtime.movesAside.values.contains(messageId)
    }

    /// The CLI answered a `background_tasks` request. Once all of a message's requests are answered and none moved a
    /// task, the turn stops for the message after all.
    private func movedAside(_ requestId: String, moved: Bool, runtime: SessionRuntime) {
        guard let messageId = runtime.movesAside.removeValue(forKey: requestId) else { return }
        if moved { runtime.movedAside.insert(messageId) }
        guard !runtime.movesAside.values.contains(messageId) else { return }
        if runtime.movedAside.remove(messageId) == nil { stopTurn(for: messageId, runtime) }
    }

    /// `interrupt` with `send_now`: the turn makes way for the waiting message (NOTES, "Berichten tijdens een beurt").
    private func stopTurn(for messageId: String, _ runtime: SessionRuntime) {
        guard let process = runtime.process, let index = runtime.queued.firstIndex(where: { $0.id == messageId }) else {
            return
        }
        let line = StdinMessage.sendNow("send-now-\(UUID().uuidString.prefix(8))", messageUUID: messageId)
        do {
            try process.write(line)
            runtime.log.add(.control, localized("nu sturen"), json: JSONValue.parse(line))
        } catch {
            runtime.queued[index].isHandled = false
            runtime.log.add(.error, localized("nu sturen mislukt: \(error.localizedDescription)"), isError: true)
        }
    }

    /// *Intrekken*: asks a waiting message back before a turn takes it in. Returns it for the input field, or nil when
    /// Claude already has it.
    public func withdraw(_ messageId: String, from id: Int64) async -> UserMessage? {
        guard let runtime = runtimes[id], let process = runtime.process,
              let index = runtime.queued.firstIndex(where: { $0.id == messageId }), !runtime.queued[index].isHandled
        else { return nil }
        let line = StdinMessage.withdraw(Self.withdrawPrefix + messageId, messageUUID: messageId)
        runtime.queued[index].isHandled = true
        return await withCheckedContinuation { continuation in
            withdrawals[messageId] = .toField(continuation)
            do {
                try process.write(line)
                runtime.log.add(.control, localized("intrekken"), json: JSONValue.parse(line))
            } catch {
                runtime.log.add(.error, localized("intrekken mislukt: \(error.localizedDescription)"), isError: true)
                withdrawalFailed(messageId, runtime: runtime)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                self?.withdrawalFailed(messageId, runtime: runtime)
            }
        }
    }

    /// A pause lets nothing through: the messages at the CLI come back and wait in Kestrel until *Hervatten*.
    private func withdrawWaiting(_ runtime: SessionRuntime) {
        guard let process = runtime.process else { return }
        for index in runtime.queued.indices where withdrawals[runtime.queued[index].id] == nil {
            let id = runtime.queued[index].id
            let line = StdinMessage.withdraw(Self.withdrawPrefix + id, messageUUID: id)
            guard (try? process.write(line)) != nil else { continue }
            withdrawals[id] = .toOutbox
            runtime.queued[index].isHandled = true
            runtime.log.add(.control, localized("intrekken (pauze)"), json: JSONValue.parse(line))
        }
    }

    /// The CLI did not give a message back (it already had it) or did not answer: its buttons come back.
    private func withdrawalFailed(_ messageId: String, runtime: SessionRuntime) {
        guard case .toField(let continuation)? = withdrawals[messageId] else { return }
        withdrawals[messageId] = nil
        continuation.resume(returning: nil)
        if let index = runtime.queued.firstIndex(where: { $0.id == messageId }) { runtime.queued[index].isHandled = false }
    }

    /// Where a message sent during a turn is (NOTES, "Berichten tijdens een beurt").
    private func lifecycle(_ uuid: String, _ state: String, runtime: SessionRuntime) {
        guard let index = runtime.queued.firstIndex(where: { $0.id == uuid.lowercased() }) else { return }
        let id = runtime.sessionId
        switch state {
        case "started":
            let queued = runtime.queued.remove(at: index)
            if case .toField(let continuation)? = withdrawals.removeValue(forKey: queued.id) {
                continuation.resume(returning: nil)
            }
            runtime.conversation.appendUser(queued.message)
            if !runtime.turnActive {
                // A turn of its own: after *Nu sturen* or an interrupt, or the message came as the last turn ended.
                turnStarted(runtime, with: queued.message)
                if session(id)?.pause != nil { interrupt(id) }
            }
        case "cancelled":
            let queued = runtime.queued.remove(at: index)
            switch withdrawals.removeValue(forKey: queued.id) {
            case .toField(let continuation)?:
                continuation.resume(returning: queued.message)
            case .toOutbox?, nil:
                runtime.outbox.append(queued.message)
            }
            if !runtime.turnActive, runtime.queued.isEmpty, !sendNext(runtime), runtime.backgroundTasks.isEmpty {
                settleAfterTurn(runtime)
            }
        default:
            break
        }
    }

    /// Empties what still waits to be sent: the messages at the CLI, which go with its process, and the outbox. A
    /// message the user is withdrawing goes back to the field instead.
    private func takeUnsent(_ runtime: SessionRuntime) -> [UserMessage] {
        var unsent: [UserMessage] = []
        for queued in runtime.queued {
            if case .toField(let continuation)? = withdrawals.removeValue(forKey: queued.id) {
                continuation.resume(returning: queued.message)
            } else {
                unsent.append(queued.message)
            }
        }
        runtime.queued = []
        unsent += runtime.outbox
        runtime.outbox = []
        return unsent
    }

    // MARK: Connections (Besluiten, *Koppelingen en inloggen*)

    /// An agent needs a login to a connection (tool `connect`). Its turn goes on; when that ends it waits for the user.
    func requestLogin(_ connection: String, for id: Int64) {
        guard let session = session(id), session.status != .done else { return }
        update(id) { $0.loginRequest = LoginRequest(connection: connection) }
        runtimes[id]?.log.add(.system, localized("vraagt om inloggen bij \(Connection.displayName(connection))"))
    }

    /// The user logged in to `connection`: every session that runs connects to it again, and those that waited for it
    /// go on. A session without a process connects by itself when it starts.
    func connectionReady(_ connection: String) async {
        await withTaskGroup(of: Void.self) { group in
            for runtime in runtimes.values where runtime.process != nil
                && runtime.servers.contains(where: { $0.name == connection && $0.status != "connected" }) {
                group.addTask { _ = await self.reconnect(runtime, to: connection) }
            }
        }
        let name = Connection.displayName(connection)
        for session in sessions where session.loginRequest?.connection == connection {
            guard let id = session.id else { continue }
            clearLoginRequest(id)
            send(UserMessage(text: MessageSender.fromKestrel(localized("""
                De gebruiker is ingelogd bij \(name). De koppeling is nu verbonden: je hebt zijn tools. Ga verder waar je \
                gebleven was.
                """))), to: id)
        }
    }

    /// *Zonder verdergaan*: the agent goes on without the connection.
    public func declineLogin(_ id: Int64) {
        guard let request = session(id)?.loginRequest else { return }
        clearLoginRequest(id)
        send(UserMessage(text: MessageSender.fromKestrel(localized("""
            De gebruiker logt nu niet in bij \(request.displayName). Ga verder zonder die koppeling en vraag er niet \
            opnieuw om. Kan het werk niet zonder, zeg dan wat er niet lukt.
            """))), to: id)
    }

    private func clearLoginRequest(_ id: Int64) {
        guard session(id)?.loginRequest != nil else { return }
        update(id) { s in
            if s.waitsForLogin, runtimes[id]?.isWorking != true { s.status = .idle }
            s.loginRequest = nil
        }
        onAttention?(.loginClosed(sessionId: id))
        Task { await refreshReview(id) }
    }

    /// The connections of a session as they are now, by the CLI's own answer, and those it named at the last turn; nil
    /// while it has no process.
    func currentConnections(of id: Int64) async -> [Connection]? {
        guard let runtime = runtimes[id], runtime.process != nil else { return nil }
        let now = await connections(of: id) ?? []
        let named = runtime.servers.filter { server in server.name != AgentHost.serverName && !now.contains { $0.name == server.name } }
        return now + named.map { Connection(name: $0.name, status: Connection.Status(cli: $0.status)) }
    }

    /// The connections of a session as the CLI knows them now, with their tools; nil when it gives no answer.
    func connections(of id: Int64) async -> [Connection]? {
        guard let process = runtimes[id]?.process else { return nil }
        let requestId = Self.statusPrefix + UUID().uuidString.prefix(8)
        let answer = await withCheckedContinuation { (continuation: CheckedContinuation<JSONValue?, Never>) in
            statusRequests[requestId] = { continuation.resume(returning: $0) }
            do {
                try process.write(StdinMessage.connectionStatus(requestId))
            } catch {
                answered(requestId, with: nil)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(10))
                self?.answered(requestId, with: nil)
            }
        }
        return answer.map(Connection.list)
    }

    private func answered(_ statusRequest: String, with response: JSONValue?) {
        statusRequests.removeValue(forKey: statusRequest)?(response)
    }

    /// The worktree of a session, for a process that sees the same connections as the session.
    func connectionPlace(of id: Int64) async -> ConnectionPlace? {
        guard let session = session(id), let worktree = try? database.worktree(id: session.worktreeId),
              let repo = try? database.repo(id: worktree.repoId) else { return nil }
        return await connectionPlace(in: repo, at: worktree.url)
    }

    /// The main checkout of a repo, for what every session in that repo has.
    func connectionPlace(ofRepo id: Int64) async -> ConnectionPlace? {
        guard let repo = try? database.repo(id: id) else { return nil }
        return await connectionPlace(in: repo, at: repo.url)
    }

    /// `folder`: the repo's own, or that of a worktree.
    func connectionPlace(in repo: Repo, at folder: URL) async -> ConnectionPlace {
        guard scanner.trustState(of: repo, at: folder) != .trusted else {
            return ConnectionPlace(folder: folder, trusted: true, localSettings: true)
        }
        let own = switch scanner.localSettings(of: repo, at: folder) {
        case .none: true
        case .notTheirs: false
        case .unlessInGit(let checkout): await git.isUntracked(TrustScanner.localSettingsPath, in: checkout)
        }
        return ConnectionPlace(folder: folder, trusted: false, localSettings: own)
    }

    /// Claude Code reads the local settings again while it runs, and runs the hooks in them. Claude may not edit that file, but
    /// a script it starts can. So at each step, and before a new turn (`send`), Kestrel looks whether they are still the
    /// user's own; if not the agent stops, and it goes on without them.
    private func hasForeignLocalSettings(_ runtime: SessionRuntime) -> Bool {
        guard runtime.watchesLocalSettings, let session = session(runtime.sessionId),
              let worktree = try? database.worktree(id: session.worktreeId),
              let repo = try? database.repo(id: worktree.repoId) else { return false }
        return scanner.localSettings(of: repo, at: worktree.url) == .notTheirs
    }

    private func checkLocalSettings(after event: StreamEvent, runtime: SessionRuntime) {
        switch event {
        case .user, .assistant: break
        default: return
        }
        guard let session = session(runtime.sessionId), hasForeignLocalSettings(runtime) else { return }
        runtime.watchesLocalSettings = false
        let text = localized("\(TrustScanner.localSettingsPath) is veranderd in een repo die je niet vertrouwt")
        if session.isProjectChat {
            // Your next message is enough to go on.
            runtime.conversation.appendNotice(.info(localized("Gestopt: \(text)")))
            interrupt(runtime.sessionId)
        } else {
            pauseSession(runtime.sessionId, SessionPause(reason: .settings, text: text))
        }
        startAnew(runtime, .trust)
    }

    /// The user trusted a repo or withdrew that: whether a process has the connections and hooks is settled when it
    /// starts, so those that differ now start anew at their next message.
    public func trustChanged(repoId: Int64) {
        guard let repo = try? database.repo(id: repoId) else { return }
        for runtime in runtimes.values where runtime.process != nil {
            guard let session = session(runtime.sessionId), let worktree = try? database.worktree(id: session.worktreeId),
                  worktree.repoId == repoId,
                  runtime.trusted != (scanner.trustState(of: repo, at: worktree.url) == .trusted) else { continue }
            startAnew(runtime, .trust)
        }
    }

    private func startAnew(_ runtime: SessionRuntime, _ reason: SessionRuntime.Outdated) {
        runtime.outdated = reason
        if !runtime.isWorking { scheduleIdleStop(runtime) }
    }

    /// The user added a server to Claude Code (Besluiten, *Koppelingen toevoegen en verwijderen*): the sessions that run
    /// get it now, the others when they start. `repoId`: for that repo only; nil = for all.
    func serverAdded(_ name: String, repoId: Int64?) async {
        await withTaskGroup(of: Void.self) { group in
            for runtime in runtimes.values where runtime.process != nil && isAt(runtime, repoId) {
                if repoId != nil, !runtime.trusted, !runtime.watchesLocalSettings {
                    // It started without the local settings, so it never sees a server for this repo alone.
                    startAnew(runtime, .newConnection)
                } else {
                    group.addTask { await self.connect(runtime, toNew: name) }
                }
            }
        }
    }

    /// Claude Code looks at its settings every few seconds; until then it does not know the name (NOTES, *MCP-servers
    /// zoals in de terminal*).
    private func connect(_ runtime: SessionRuntime, toNew name: String) async {
        let process = runtime.process
        let deadline = ContinuousClock.now + configuration.newServerTimeout
        while runtime.process === process, ContinuousClock.now < deadline {
            let problem = await tryToReconnect(runtime, to: name)
            guard problem?.hasPrefix("Server not found") == true else {
                // The CLI names it only at the next turn. A login that comes before that has to find it here.
                runtime.servers.removeAll { $0.name == name }
                runtime.servers.append(MCPServerStatus(name: name, status: problem == nil ? "connected" : "needs-auth"))
                runtime.log.add(.system, localized("koppeling toegevoegd: \(name)"))
                return
            }
            try? await Task.sleep(for: configuration.newServerRetry)
        }
    }

    /// The user removed a server: a process that has it keeps it, so that one stops after its turn. One that has not named
    /// its servers yet may have it.
    func serverRemoved(_ name: String, repoId: Int64?) {
        for runtime in runtimes.values where runtime.process != nil && isAt(runtime, repoId)
            && (runtime.servers.isEmpty || runtime.servers.contains { $0.name == name }) {
            startAnew(runtime, .connections)
        }
    }

    private func isAt(_ runtime: SessionRuntime, _ repoId: Int64?) -> Bool {
        repoId == nil || repo(of: runtime.sessionId)?.id == repoId
    }

    /// Lets a session connect again; false when that fails or it has no process.
    func reconnect(_ id: Int64, to connection: String) async -> Bool {
        guard let runtime = runtimes[id] else { return false }
        return await reconnect(runtime, to: connection)
    }

    private func reconnect(_ runtime: SessionRuntime, to connection: String) async -> Bool {
        await tryToReconnect(runtime, to: connection) == nil
    }

    /// Waits for the CLI's answer, so the next message finds the tools. Nil when it is connected, else why not.
    private func tryToReconnect(_ runtime: SessionRuntime, to connection: String) async -> String? {
        guard let process = runtime.process else { return "no process" }
        let id = Self.reconnectPrefix + UUID().uuidString.prefix(8)
        return await withCheckedContinuation { continuation in
            reconnects[id] = { problem in
                // The CLI names its connections again only at the next turn; `connect` may ask before that.
                if problem == nil, let index = runtime.servers.firstIndex(where: { $0.name == connection }) {
                    runtime.servers[index].status = "connected"
                }
                continuation.resume(returning: problem)
            }
            do {
                try process.write(StdinMessage.reconnect(id, server: connection))
            } catch {
                reconnected(id, problem: error.localizedDescription)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(20))
                self?.reconnected(id, problem: "no answer")
            }
        }
    }

    private func reconnected(_ requestId: String, problem: String?) {
        reconnects.removeValue(forKey: requestId)?(problem)
    }

    // MARK: Pause (Besluiten, *Pauzeren*)

    /// Pauses a session: the turn is interrupted and no new turn starts, also after a restart, until the user lets it
    /// go on (`resumeSession`) or starts afresh. Messages that come in wait. Toezicht never stops an agent.
    public func pauseSession(_ id: Int64, _ pause: SessionPause, notify: Bool = true) {
        guard let session = session(id), session.pause == nil, session.status != .done else { return }
        update(id) { s in
            s.pause = pause
            s.status = .waiting
        }
        prepare(id)
        keepNotice(localized("Gepauzeerd: \(pause.text)"), worktreeId: session.worktreeId)
        if let runtime = runtimes[id] {
            runtime.conversation.appendNotice(.info(localized("Gepauzeerd: \(pause.text)")))
            runtime.log.add(.system, localized("gepauzeerd: \(pause.text)"))
            withdrawWaiting(runtime)
            if runtime.turnActive { interrupt(id) }
        }
        if notify { onAttention?(.paused(sessionId: id)) }
    }

    /// Lets a paused session go on (*Hervatten*): with `message` (*Bijsturen*), else with what waited, else with a
    /// short request to continue.
    public func resumeSession(_ id: Int64, with message: UserMessage? = nil) {
        guard let session = session(id), session.pause != nil else { return }
        let runtime = runtimeFor(id)
        let waited = !runtime.outbox.isEmpty || !runtime.queued.isEmpty || session.pendingMessage != nil
        update(id) { s in
            s.pause = nil
            if runtime.pending.isEmpty { s.status = .idle }
        }
        prepare(id)
        keepNotice(localized("Hervat."), worktreeId: session.worktreeId)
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

    /// The first thing the user asked of a session: for a fresh start with the same work.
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

    /// Stops the process with SIGINT, and then what the session left running. A queued session leaves the queue; one
    /// that never ran keeps its first message, which is what it is for (a handover, say), and starts with it at
    /// *Starten* or your next message.
    public func stop(_ id: Int64, by stoppedBy: Session.CutShort = .user) {
        guard let session = session(id) else { return }
        clearLoginRequest(id)
        if let runtime = runtimes[id], runtime.process != nil {
            runtime.stopReason = .user
            runtime.stoppedBy = stoppedBy
            _ = takeUnsent(runtime)
            runtime.idleTask?.cancel()
            stopProcess(runtime)
            return
        }
        stopLeftovers(id)
        guard session.status == .queued else { return }
        if session.cliStarted { discardPendingImages(id) }
        update(id) { s in
            if s.cliStarted {
                s.pendingMessage = nil
                s.resumeTurn = false
            }
            s.queuedAt = nil
            s.status = .idle
        }
        Task { await refreshReview(id) }
    }

    /// Marks the session as done (*Klaar*); stops its process first, and then what the session left running.
    public func archive(_ id: Int64) {
        clearLoginRequest(id)
        if let runtime = runtimes[id], runtime.process != nil {
            runtime.stopReason = .user
            _ = takeUnsent(runtime)
            runtime.idleTask?.cancel()
            stopProcess(runtime)
        } else {
            stopLeftovers(id)
        }
        discardPendingImages(id)
        update(id) { s in
            s.status = .done
            s.endedAt = Date()
            s.pendingMessage = nil
            s.resumeTurn = false
            s.queuedAt = nil
        }
        onArchived?(id)
        pump()
    }

    /// *Leeg beginnen*, *Fris verder met overdracht* and Toezicht's *Fris beginnen* (Besluiten, *Schone sessie*): the
    /// session is archived and a new one starts in the same worktree, with a new Claude session, the same title, model
    /// and effort, and `prompt` as its first message. Without a prompt it waits for yours. The changes in the worktree
    /// stay. Nil for a session that is gone or a project chat, which has *Nieuw gesprek*.
    @discardableResult
    public func startAfresh(_ id: Int64, prompt: String = "") throws -> Session? {
        guard let old = session(id), !old.isProjectChat else { return nil }
        // Work that was cut short, now or before, is not done because a new session waits in its worktree; the first
        // turn there clears it.
        let isHalfway = old.pause != nil || runtimes[id]?.isWorking == true
        let cutShort = old.cutShort ?? (isHalfway ? .user : nil)
        archive(id)
        let fresh = try startSession(worktreeId: old.worktreeId, prompt: prompt, model: old.model, effort: old.effort,
                                     title: old.title)
        guard let freshId = fresh.id, let cutShort, runtimes[freshId]?.turnActive != true else { return fresh }
        update(freshId) { $0.cutShort = cutShort }
        return session(freshId) ?? fresh
    }

    /// *Samenvatten*: `/compact` as a message (NOTES, "Context en compacteren"); during a turn it waits for its end.
    public func compact(_ id: Int64) {
        send(Self.compactCommand, to: id)
    }

    public static let compactCommand = "/compact"

    /// Whether a message only looks after the conversation: `/compact`, or the request for a handover.
    static func isUpkeep(_ text: String) -> Bool {
        text == compactCommand || text.hasPrefix(compactCommand + " ") || MessageSender.isHandoffRequest(text)
    }

    public func setModel(_ model: ModelChoice, for id: Int64) {
        update(id) { $0.model = model }
        guard let runtime = runtimes[id], let process = runtime.process else { return }
        let line = StdinMessage.setModel("model-\(UUID().uuidString.prefix(8))", model)
        if (try? process.write(line)) != nil {
            runtime.log.add(.control, "model → \(model.rawValue)", json: JSONValue.parse(line))
        }
        // The helper agents' models are fixed when a process starts. One of them heavier than the agent's new model
        // (or lighter than it may now be) takes a new process (Besluiten, *Model-trap*).
        if let session = session(id), let worktree = try? database.worktree(id: session.worktreeId),
           let repo = try? database.repo(id: worktree.repoId),
           helpers(of: host?.launch(for: session, worktree: worktree, repo: repo), in: worktree, trusted: runtime.trusted)
            != runtime.helpers {
            startAnew(runtime, .helpers)
        }
    }

    /// The helper agents a process gets: those of its role, without the ones the repo or the user defines under the
    /// same name. Claude Code would let Kestrel's win, and their own goes first (Besluiten, *Vaste hulpagents*).
    private func helpers(of hosted: HostedLaunch?, in worktree: Worktree, trusted: Bool) -> [HelperAgent] {
        guard let helpers = hosted?.helpers, !helpers.isEmpty else { return [] }
        let own = scanner.agentNames(home: configuration.home, folder: worktree.url, trusted: trusted)
        return helpers.filter { !own.contains($0.name) }
    }

    /// Stores the effort for the next start and resume, and applies it to a running process without a restart.
    public func setEffort(_ effort: EffortLevel?, for id: Int64) {
        update(id) { $0.effort = effort }
        guard let runtime = runtimes[id], let process = runtime.process else { return }
        let line = StdinMessage.setEffort("effort-\(UUID().uuidString.prefix(8))", effort)
        if (try? process.write(line)) != nil {
            runtime.log.add(.control, "effort → \(effort?.rawValue ?? "standaard")", json: JSONValue.parse(line))
        }
    }

    /// Re-reads the worktree after a turn or outside changes: *Review* with changes, otherwise *In rust*.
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
        // Only `answer(_:to:)` can answer a server; whoever refuses its question here does not leave it waiting.
        if request(requestId)?.request.serverQuestion != nil { return answer(requestId, .decline) }
        guard let (runtime, record) = open(requestId) else { return false }
        let line = StdinMessage.permission(record.requestId, decision)
        guard send(line, answering: record, runtime: runtime) else { return false }
        let state: PendingRequest.State = record.kind == .tool ? (decision.isAllow ? .allowed : .denied) : .answered
        let text = summary ?? Self.describe(decision)
        runtime.log.add(.permission, "\(record.tool) · \(text)", json: JSONValue.parse(line), isSubagent: record.agentId != nil)
        close(record, runtime: runtime, state: state, answer: text)
        return true
    }

    /// Answers the question of an MCP server. What the user filled in goes to that server and nowhere else: not to the
    /// database and not to the logs (Besluiten, *Vraag van een MCP-server*).
    @discardableResult
    public func answer(_ requestId: Int64, _ reply: ServerQuestion.Reply) -> Bool {
        guard let (runtime, record) = open(requestId), record.request.serverQuestion != nil,
              send(StdinMessage.serverReply(record.requestId, reply), answering: record, runtime: runtime) else { return false }
        let text = reply == .decline ? localized("Niet beantwoord") : localized("Beantwoord")
        runtime.log.add(.permission, "\(record.tool) · \(text)", isSubagent: record.agentId != nil)
        close(record, runtime: runtime, state: .answered, answer: text)
        return true
    }

    /// A request that still waits, with its session; one whose process is gone expires.
    private func open(_ requestId: Int64) -> (runtime: SessionRuntime, record: PendingRequest)? {
        guard let runtime = runtimes.values.first(where: { $0.pending.contains { $0.id == requestId } }),
              let record = runtime.pending.first(where: { $0.id == requestId }) else { return nil }
        guard runtime.process == nil else { return (runtime, record) }
        close(record, runtime: runtime, state: .expired, answer: localized("Vervallen"))
        return nil
    }

    /// Writes the answer to the CLI; when that fails the request expires.
    private func send(_ line: String, answering record: PendingRequest, runtime: SessionRuntime) -> Bool {
        do {
            try runtime.process?.write(line)
            return true
        } catch {
            runtime.log.add(.error, localized("antwoord versturen mislukt: \(error.localizedDescription)"), isError: true)
            close(record, runtime: runtime, state: .expired, answer: localized("Vervallen"))
            return false
        }
    }

    /// *Altijd toestaan in deze repo*: stores the rules the CLI suggested in the repo, so new sessions get them
    /// with `--allowedTools`, allows this request with the rules for the rest of the process, and answers other
    /// open requests in the same repo that the rules now cover.
    @discardableResult
    public func allowAlways(_ requestId: Int64) -> Bool {
        guard let record = request(requestId), let session = session(record.sessionId),
              runtimes[record.sessionId]?.usesRepoRules == true,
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
        for other in openRequests where covered(other.request, by: repo) && usesRules(of: repo, sessionId: other.sessionId) {
            answer(other.id!, .allow(), summary: localized("Altijd toegestaan in deze repo"))
        }
        return true
    }

    private func receive(_ request: PermissionRequest, runtime: SessionRuntime, process: ClaudeProcess) {
        let id = runtime.sessionId
        var permission = request
        var answer: ConnectionRules.Answer?
        if request.isConnectionCall, request.ruleSource == PermissionRequest.kestrelsRule {
            answer = runtime.connectionRules.answer(to: request)
        }
        switch answer {
        case .allow:
            settle(request, .answer(.allow(), summary: localized("toegestaan (je instellingen van Claude Code)")), runtime: runtime, process: process)
            return
        case .ask: break
        case nil: permission = request.withRuleForAlways()
        }
        if runtime.hosted, let host {
            // An agent has a host too, and keeps what the CLI suggests: that is its *Altijd toestaan in deze repo*.
            if session(id)?.isProjectChat == true { permission = permission.withGitHubRule() }
            let decision = host.decide(permission, sessionId: id)
            if decision == .lookUp {
                runtime.lookingUp.insert(permission.requestId)
                Task { [weak self] in
                    let decision = await host.resolve(permission, sessionId: id)
                    // Withdrawn by the CLI or gone with its process in the meantime.
                    guard runtime.lookingUp.remove(permission.requestId) != nil, runtime.process === process else { return }
                    self?.settle(permission, decision, runtime: runtime, process: process)
                }
            } else {
                settle(permission, decision, runtime: runtime, process: process)
            }
        } else {
            ask(permission, runtime: runtime, process: process)
        }
    }

    /// Does what the host decided on a request.
    private func settle(_ permission: PermissionRequest, _ decision: HostDecision, runtime: SessionRuntime, process: ClaudeProcess) {
        switch decision {
        case .answer(let decision, let summary):
            let line = StdinMessage.permission(permission.requestId, decision)
            try? process.write(line)
            runtime.log.add(.permission, "\(permission.toolName) · \(summary)", json: JSONValue.parse(line))
        case .askToRead(let connection):
            store(permission, connection: connection, runtime: runtime, process: process)
        case .ask, .lookUp:
            ask(permission, runtime: runtime, process: process)
        }
    }

    /// A request of an agent: what the rules cover is answered at once, the rest goes to the user.
    private func ask(_ permission: PermissionRequest, runtime: SessionRuntime, process: ClaudeProcess) {
        let id = runtime.sessionId
        // What auto mode blocked 3 times in a row goes to the user, whatever the rules say (spec, *Blokkades van de
        // classifier*).
        if !permission.isClassifierBlock, runtime.usesRepoRules, let repo = repo(of: id), covered(permission, by: repo) {
            // The CLI still asks for some commands it was given with --allowedTools, e.g. with `>` (NOTES).
            let line = StdinMessage.permission(permission.requestId, .allow())
            try? process.write(line)
            runtime.log.add(.permission, "\(permission.toolName) · " + localized("automatisch toegestaan (altijd toestaan in deze repo)"),
                            json: JSONValue.parse(line))
            return
        }
        if !permission.isClassifierBlock, isSafeCommandToAllow(permission, sessionId: id) {
            // *Veilige commando's vanzelf toestaan* (Instellingen › Agents): ls, cat, git status, tests and the like.
            let line = StdinMessage.permission(permission.requestId, .allow())
            try? process.write(line)
            runtime.log.add(.permission, "\(permission.toolName) · " + localized("automatisch toegestaan (veilig commando)"),
                            json: JSONValue.parse(line), isSubagent: permission.agentId != nil)
            return
        }
        store(permission, connection: nil, runtime: runtime, process: process)
    }

    /// Keeps a request until the user answers it. `connection`: what the project chat asks to read from.
    private func store(_ permission: PermissionRequest, connection: String?, runtime: SessionRuntime, process: ClaudeProcess) {
        let id = runtime.sessionId
        do {
            let record = try database.insert(PendingRequest(sessionId: id, request: permission, connection: connection))
            let isShown = connection == nil || !runtime.pending.contains { $0.connection == connection }
            runtime.pending.append(record)
            update(id) { s in
                s.status = .waiting
                s.lastActivityAt = Date()
            }
            if isShown { onAttention?(.request(sessionId: id, requestId: record.id!)) }
        } catch {
            report(error)
            try? process.write(permission.serverQuestion != nil ? StdinMessage.serverReply(permission.requestId, .decline)
                : StdinMessage.permission(permission.requestId, .deny(message: localized("Kestrel kon de vraag niet bewaren."))))
        }
    }

    /// A Bash command SafeCommandClassifier calls safe. Plan mode runs nothing. Not for the project chat: safe means
    /// that it stays inside the worktree, and the chat's folder is the user's own (Besluiten, *Projectchat vraagt per
    /// commando*).
    private func isSafeCommandToAllow(_ permission: PermissionRequest, sessionId: Int64) -> Bool {
        guard configuration.allowSafeCommands, permission.toolName == "Bash",
              let session = session(sessionId), session.permissionMode != .plan, !session.isProjectChat,
              let worktree = try? database.worktree(id: session.worktreeId) else { return false }
        return SafeCommandClassifier.classify(permission, worktree: worktree.path).isSafe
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

    private func usesRules(of repo: Repo, sessionId: Int64) -> Bool {
        guard let session = session(sessionId), runtimes[sessionId]?.usesRepoRules == true else { return false }
        return (try? database.worktree(id: session.worktreeId))?.repoId == repo.id
    }

    private func close(_ record: PendingRequest, runtime: SessionRuntime, state: PendingRequest.State, answer: String) {
        runtime.pending.removeAll { $0.id == record.id }
        var closed = record
        closed.state = state
        closed.answeredAt = Date()
        closed.answer = answer
        closed.forgetAddress()
        do { try database.update(closed) } catch { report(error) }
        if state == .expired { runtime.log.add(.permission, "\(record.tool) · " + localized("vervallen")) }
        // A paused session goes on waiting for the user, whatever becomes of its requests.
        if runtime.pending.isEmpty, let session = session(runtime.sessionId), session.status == .waiting, session.pause == nil {
            // Nor does one that waits for a login.
            let waits = session.loginRequest?.turnEnded == true
            update(runtime.sessionId) { $0.status = runtime.isWorking ? .running : waits ? .waiting : .idle }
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
        guard !shell.isFirstReading, !isShuttingDown else { return }
        if let until = pausedUntil {
            if until > Date() {
                scheduleResume(at: until)
                return
            }
            pausedUntil = nil
        }
        let limit = max(1, ((try? database.settings()) ?? AppSettings()).maxParallel)
        var active = activeCount + preparing.filter { session($0)?.isProjectChat == false }.count
        for session in queue {
            guard let id = session.id, runtimes[id]?.process == nil, !held.contains(id), !preparing.contains(id) else { continue }
            // A project chat takes no slot and Toezicht leaves it alone: you are waiting for its answer.
            if session.isProjectChat {
                launch(id)
                continue
            }
            guard active < limit else { continue }
            // Near the subscription limit Toezicht holds new agents back (Gebruik › Bij het limiet).
            if launchHold?(session) != nil { continue }
            launch(id)
            active += 1
        }
    }

    /// Why a queued session has not started; nil for a session that is not in the queue, and while Kestrel starts up.
    public func queueReason(_ id: Int64) -> QueueReason? {
        guard let session = session(id), session.status == .queued, !shell.isFirstReading, !preparing.contains(id) else { return nil }
        if let until = pausedUntil, until > Date() { return .limitReached(until: until) }
        if !session.isProjectChat, let hold = launchHold?(session) { return .hold(hold) }
        return .slots
    }

    /// *Nu starten*: a queued session starts at once, past the slots and Toezicht's hold. Not while the subscription
    /// limit itself is reached: Claude Code would refuse the turn.
    public func startNow(_ id: Int64) {
        guard let session = session(id), session.status == .queued, runtimes[id]?.process == nil, !held.contains(id),
              pausedUntil.map({ $0 <= Date() }) ?? true else { return }
        launch(id)
    }

    /// Whether the session was taken out of the queue before Claude Code had it, with its first message kept (`stop`).
    public func waitsForStart(_ id: Int64) -> Bool {
        guard let session = session(id), !session.cliStarted, session.pendingMessage != nil, session.pause == nil,
              runtimes[id]?.process == nil else { return false }
        return session.status != .queued && session.status != .done && !session.status.isActive
    }

    /// *Starten* at a session that was taken out of the queue: it takes a place in the queue again.
    public func startWaiting(_ id: Int64) {
        guard waitsForStart(id) else { return }
        update(id) { s in
            s.status = .queued
            s.queuedAt = Date()
            s.lastError = nil
        }
        pump()
    }

    private func pause(until date: Date?) {
        let until = max(pausedUntil ?? .distantPast, date ?? Date().addingTimeInterval(5 * 60))
        let wasPaused = pausedUntil != nil
        pausedUntil = until
        scheduleResume(at: until)
        if !wasPaused { onAttention?(.limitReached(until: until)) }
    }

    private func saveLimits() {
        do {
            try database.save(LimitState(rateLimit: reportedLimit, pausedUntil: pausedUntil, limitWarnedFor: limitWarnedFor))
        } catch {
            report(error)
        }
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

    /// `ownsLocalSettings`: what git said of them (`prepare(_:askingGitIn:)`).
    private func launch(_ id: Int64, ownsLocalSettings: Bool? = nil) {
        // Kestrel quits: it stays in the queue for the next start.
        guard !isShuttingDown, let session = session(id) else { return }
        guard !shell.isFirstReading else {
            startAfterShell.insert(id)
            return
        }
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
        var localSettings = trusted
        if !trusted, scanner.hasOwnServers(home: configuration.home, folder: worktree.url) {
            switch scanner.localSettings(of: repo, at: worktree.url) {
            case .none: localSettings = true
            case .notTheirs: localSettings = false
            case .unlessInGit(let checkout):
                guard let ownsLocalSettings else { return prepare(id, askingGitIn: checkout) }
                localSettings = ownsLocalSettings
            }
        }
        let hosted = host?.launch(for: session, worktree: worktree, repo: repo)
        // Settled at the first start of the conversation, and kept: its role stays as it began.
        if let hosted, session.usesHelpers == nil, !session.isProjectChat {
            update(id) { $0.usesHelpers = !hosted.helpers.isEmpty }
        }
        var options = LaunchConfig.Options(
            sessionId: session.claudeSessionId, resume: session.cliStarted, model: session.model, effort: session.effort,
            mode: session.permissionMode, trusted: trusted, localSettings: localSettings, allowRules: repo.allowRules,
            port: worktree.port, repoRoot: repo.url)
        options.compactWindow = settings.preferences.compactPoint.window
        if let hosted {
            let rules = hosted.usesRepoRules ? repo.allowRules : []
            options.allowRules = rules + hosted.allowedTools.filter { !rules.contains($0) }
            options.askRules = hosted.askRules
            options.appendSystemPrompt = hosted.systemPrompt
            options.tools = hosted.tools
            options.additionalDirectories = hosted.additionalDirectories
            options.readsOnly = session.isProjectChat
            options.agents = helpers(of: hosted, in: worktree, trusted: trusted)
        }
        let limits = trusted ? (deny: [], ask: []) : scanner.limits(in: worktree.url, localSettings: localSettings)
        if !trusted {
            // In auto mode the CLI would not ask what an agent does with the user's connections; the project chat's mode
            // does (Besluiten, *Niet-vertrouwde repo*).
            if !session.isProjectChat { options.askRules += ["mcp__*"] + PermissionRequest.resourceTools.sorted() }
            options.askRules += limits.ask
            options.denyRules = limits.deny
        }
        var config = LaunchConfig.make(claude: claude, worktree: worktree.url, options: options, baseEnvironment: shell.variables)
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
        runtime.helpers = options.agents
        runtime.usesRepoRules = hosted?.usesRepoRules ?? true
        runtime.trusted = trusted
        runtime.repoId = repo.id
        runtime.connectionRules = ConnectionRules(
            files: scanner.ruleFiles(home: configuration.home, folder: worktree.url, trusted: trusted), ask: limits.ask)
        runtime.watchesLocalSettings = !trusted && localSettings
        runtime.outdated = nil
        runtime.servers = []
        runtime.lookingUp = []
        runtime.log.add(.system, [
            localized("proces gestart"), session.cliStarted ? localized("hervat") : localized("nieuw"), session.model.rawValue,
            session.permissionMode.rawValue, trusted ? localized("vertrouwd") : localized("beperkt (repo niet vertrouwd)"),
        ].joined(separator: " · "), json: .object(["arguments": .array(config.arguments.map { .string($0) })]))
        consume(process, id)
        // Before the first message, at every start and resume: it announces Kestrel's own tools, and its answer names
        // the slash commands (NOTES).
        let servers = hosted?.mcpServers ?? []
        let line = StdinMessage.initialize(Self.initializePrefix + UUID().uuidString.prefix(8), sdkMcpServers: servers)
        do {
            try process.write(line)
            runtime.log.add(.control, (["initialize"] + servers).joined(separator: " · "), json: JSONValue.parse(line))
        } catch {
            runtime.log.add(.error, localized("initialize versturen mislukt: \(error.localizedDescription)"), isError: true)
        }

        var first: [UserMessage] = []
        // Only a session Claude Code has can go on; one it had not confirmed starts again with its first message.
        if session.resumeTurn, session.cliStarted { first.append(UserMessage(text: Conversation.continuationMessage)) }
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
            // Only a process, without a turn: *Leeg beginnen* waits for your message.
            runtime.isUpkeep = true
            update(id) { $0.status = .idle }
            scheduleIdleStop(runtime)
            Task { await refreshReview(id) }
        }
    }

    /// Starts the session once git has said whether it has the local settings in `checkout`: if so the repo brings them
    /// along, and they do not count without trust.
    private func prepare(_ id: Int64, askingGitIn checkout: URL) {
        guard preparing.insert(id).inserted else { return }
        Task {
            let isUntracked = await git.isUntracked(TrustScanner.localSettingsPath, in: checkout)
            preparing.remove(id)
            // The user can have stopped it in the meantime; then the next one gets the slot.
            guard session(id)?.status == .queued, runtimes[id]?.process == nil else { return pump() }
            launch(id, ownsLocalSettings: isUntracked)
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

    /// Writes the next message from the outbox; false when there was none. While a message waits at the CLI, its turn
    /// comes first.
    @discardableResult
    private func sendNext(_ runtime: SessionRuntime) -> Bool {
        guard !runtime.outbox.isEmpty, runtime.queued.isEmpty, let process = runtime.process,
              session(runtime.sessionId)?.pause == nil else { return false }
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
        turnStarted(runtime, with: message)
        return true
    }

    /// `message`: what the turn is about; nil for one the CLI starts itself.
    private func turnStarted(_ runtime: SessionRuntime, with message: UserMessage? = nil) {
        runtime.idleTask?.cancel()
        runtime.turnActive = true
        runtime.turnStartedAt = Date()
        runtime.turnNumber += 1
        runtime.rateLimitedThisTurn = false
        runtime.cutShort = nil
        runtime.isUpkeep = message.map { Self.isUpkeep($0.text) } ?? false
        update(runtime.sessionId) { s in
            s.status = .running
            s.lastActivityAt = Date()
            if !runtime.isUpkeep { s.cutShort = nil }
        }
    }

    private func handle(_ output: ClaudeProcess.Output, from process: ClaudeProcess, id: Int64) {
        guard let runtime = runtimes[id], runtime.process === process else { return }
        switch output {
        case .stdout(let line):
            let (event, json) = StreamEvent.decode(line)
            runtime.lastEventAt = Date()
            // The answer to `initialize` names the account (e-mail, organisation): keep it out of the logs (NOTES).
            // Kestrel takes the slash commands from it and nothing else.
            if case .controlResponse(let requestId?, let success, let error) = event, requestId.hasPrefix(Self.initializePrefix) {
                runtime.log.add(.control, success ? "initialize · ok" : "initialize · \(error ?? "error")", isError: !success)
                if success, let repoId = runtime.repoId, let commands = SlashCommand.list(from: json?["response"]?["response"]) {
                    slashCommands.setCommands(commands, repoId: repoId, trusted: runtime.trusted)
                }
                return
            }
            // The answer to `mcp_status` has the settings of the servers, which can hold a secret: not in the logs either.
            if case .controlResponse(let requestId?, let success, _) = event, requestId.hasPrefix(Self.statusPrefix) {
                runtime.log.add(.control, success ? "mcp_status · ok" : "mcp_status · error", isError: !success)
                answered(requestId, with: success ? json?["response"]?["response"] : nil)
                return
            }
            // The CLI no longer had the message: a turn took it in (NOTES, "Berichten tijdens een beurt").
            if case .controlResponse(let requestId?, _, _) = event, requestId.hasPrefix(Self.withdrawPrefix),
               json?["response"]?["response"]?["cancelled"]?.bool == false {
                withdrawalFailed(String(requestId.dropFirst(Self.withdrawPrefix.count)), runtime: runtime)
            }
            if case .controlResponse(let requestId?, let success, _) = event, requestId.hasPrefix(Self.moveAsidePrefix) {
                let moved = success && json?["response"]?["response"]?["backgrounded"]?.bool == true
                movedAside(requestId, moved: moved, runtime: runtime)
            }
            if case .controlResponse(let requestId?, _, _) = event, requestId.hasPrefix(Self.contextPrefix) {
                if let usage = ContextUsage(json?["response"]?["response"]) {
                    runtime.contextUsage = usage
                    runtime.log.add(.control, "get_context_usage · \(usage.totalTokens)/\(usage.maxTokens)")
                    onContextUsage?(id, usage)
                }
                return
            }
            if case .controlResponse(let requestId?, let success, let error) = event, requestId.hasPrefix(Self.reconnectPrefix) {
                reconnected(requestId, problem: success ? nil : error ?? "unknown")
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
        if runtime.watchesLocalSettings { checkLocalSettings(after: event, runtime: runtime) }
        switch event {
        case .systemInit(let info):
            runtime.reportedModel = info.model
            runtime.capabilities = Set(info.capabilities)
            runtime.servers = info.mcpServers
            if runtime.skills != info.skills { runtime.skills = info.skills }
            if runtime.slashCommands != info.slashCommands { runtime.slashCommands = info.slashCommands }
            if let repoId = runtime.repoId { slashCommands.setSkills(info.skills, repoId: repoId, trusted: runtime.trusted) }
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
            let hadTasks = !runtime.backgroundTasks.isEmpty
            runtime.backgroundTasks = tasks
            if hadTasks, tasks.isEmpty { backgroundWorkEnded(runtime) }
        case .task(let task) where task.kind != .started:
            // A task that ended leaves the list, also when no `background_tasks_changed` follows, so a session
            // never stays Bezig for a task that is gone.
            if let status = task.status.flatMap(AgentTree.status), status != .running,
               runtime.backgroundTasks.contains(where: { $0.id == task.taskId }) {
                runtime.backgroundTasks.removeAll { $0.id == task.taskId }
                if runtime.backgroundTasks.isEmpty { backgroundWorkEnded(runtime) }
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
        case .permissionDenied:
            // Auto mode blocked a call; Claude goes on. A notice in the chat, the event in Logs.
            runtime.conversation.apply(event)
        case .compacted(let compaction):
            // *Samenvatten* or Claude Code by itself: a notice in the chat, and the smaller context at once.
            runtime.conversation.apply(event)
            if let after = compaction.after { runtime.contextTokens = after }
        case .systemStatus(let mode, _):
            // Into plan mode (`EnterPlanMode`) and back to auto mode after a plan approval.
            if let mode = PermissionMode(cli: mode), let session = session(id),
               session.permissionMode != mode {
                update(id) { $0.permissionMode = mode }
            }
        case .controlRequest(let requestId, "mcp_message", let request) where runtime.hosted && host != nil:
            answerMCP(requestId, request, runtime: runtime, process: process)
        case .controlRequest(let requestId, let subtype, let request):
            if let permission = PermissionRequest(requestId: requestId, request: request) {
                receive(permission, runtime: runtime, process: process)
            } else if let question = PermissionRequest(requestId: requestId, elicitation: request) {
                store(question, connection: nil, runtime: runtime, process: process)
            } else {
                // Refuse what Kestrel does not handle, so the CLI does not wait for ever.
                try? process.write(StdinMessage.controlError(requestId, localized("Kestrel ondersteunt '\(subtype)' niet.")))
            }
        case .controlCancel(let requestId):
            runtime.lookingUp.remove(requestId)
            if let record = runtime.pending.first(where: { $0.requestId == requestId }) {
                close(record, runtime: runtime, state: .expired, answer: localized("Vervallen"))
            }
        case .commandLifecycle(let uuid, let state):
            lifecycle(uuid, state, runtime: runtime)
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
        if info.wasInterrupted { runtime.cutShort = runtime.stopReason == .user ? runtime.stoppedBy : .user }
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
            let leftover = takeUnsent(runtime)
            update(id) { s in
                s.status = .queued
                s.queuedAt = Date()
                s.resumeTurn = true
                if !leftover.isEmpty { requeue(leftover, into: &s) }
            }
            runtime.conversation.appendNotice(.info(localized("Abonnementslimiet bereikt; de sessie gaat verder zodra de limiet vrij is.")))
            stopProcess(runtime)
            return
        }
        if info.isAuthError {
            runtime.stopReason = .failed
            _ = takeUnsent(runtime)
            update(id) { s in
                s.status = .failed
                s.lastError = info.resultText ?? localized("Inloggen bij Claude is mislukt.")
            }
            onAttention?(.failed(sessionId: id, message: info.resultText ?? localized("Inloggen bij Claude is mislukt.")))
            stopProcess(runtime)
            pump()
            return
        }
        // How full the context is: a hosted session keeps one long conversation, and Toezicht watches every agent
        // (Besluiten, *Toezicht*). Before the next message, so the answer never lands inside a
        // turn. It costs no tokens.
        if runtime.hosted || onContextUsage != nil, let process = runtime.process {
            try? process.write(StdinMessage.contextUsage(Self.contextPrefix + UUID().uuidString.prefix(8)))
        }
        if sendNext(runtime) { return }
        // A message at the CLI gets a turn of its own now; settle in case it does not start.
        if !runtime.queued.isEmpty {
            settleAfterTurn(runtime, after: configuration.backgroundSettleDelay)
            scheduleIdleStop(runtime)
            return
        }
        // Subagents or commands still work: the session stays Bezig, and its process stays, until the turn the CLI
        // starts for their results ends (Besluiten, *Achtergrondtaken*).
        guard runtime.backgroundTasks.isEmpty else { return }
        settleAfterTurn(runtime)
        scheduleIdleStop(runtime)
    }

    /// The last background task ended. The CLI normally starts its own turn right away; settle in case it does not.
    private func backgroundWorkEnded(_ runtime: SessionRuntime) {
        guard !runtime.turnActive, runtime.stopReason == nil else { return }
        settleAfterTurn(runtime, after: configuration.backgroundSettleDelay)
        scheduleIdleStop(runtime)
    }

    /// After a turn: *Review* or *In rust*, depending on the worktree. Only applies while no new turn started and
    /// no subagent or command works in the background.
    private func settleAfterTurn(_ runtime: SessionRuntime, after delay: Duration = .zero) {
        let id = runtime.sessionId
        let turn = runtime.turnNumber
        Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard let session = session(id), let worktree = try? database.worktree(id: session.worktreeId) else { return }
            let status = await reviewStatus(worktree)
            guard runtime.turnNumber == turn, !runtime.isWorking,
                  let current = self.session(id), current.status == .running else { return }
            // It asked for a login during the turn: it goes on after that, so there is nothing to review yet.
            let waits = current.loginRequest != nil
            update(id) { s in
                s.status = waits ? .waiting : status
                s.loginRequest?.turnEnded = true
                if !runtime.isUpkeep { s.cutShort = runtime.cutShort }
            }
            if waits {
                if !runtime.isUpkeep { onAttention?(.login(sessionId: id)) }
            } else if status == .review, reviewIsYours(worktree) { onAttention?(.review(sessionId: id)) }
            pump()
        }
    }

    /// Whether a finished turn with changes is for the user to review: only at a main agent with none of its agents
    /// still out (`Handover`). A delegated agent's work goes to its main agent, who hears it from `AgentEvents`.
    private func reviewIsYours(_ worktree: Worktree) -> Bool {
        let worktrees = (try? database.worktrees(repoId: worktree.repoId)) ?? [worktree]
        return Handovers(worktrees).of(worktree) == .main
    }

    private func reviewStatus(_ worktree: Worktree) async -> SessionStatus {
        // The project chat changes nothing: there is nothing to review in the repo's own folder.
        guard !worktree.isCheckout else { return .idle }
        guard let status = try? await git.status(worktree.url, compareRef: worktree.baseCommit ?? worktree.baseBranch) else {
            return .idle
        }
        return status.changedFiles > 0 || status.ahead > 0 ? .review : .idle
    }

    private func scheduleIdleStop(_ runtime: SessionRuntime) {
        runtime.idleTask?.cancel()
        let timeout = runtime.outdated == nil ? configuration.idleTimeout : .zero
        runtime.idleTask = Task { [weak self, weak runtime] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let runtime, !runtime.isWorking, runtime.stopReason == nil,
                  runtime.process != nil else { return }
            runtime.stopReason = .idle
            let reason = switch runtime.outdated {
            case .trust: localized("vertrouwen van de repo veranderd: proces gestopt; het volgende bericht hervat de sessie")
            case .connections: localized("koppeling verwijderd: proces gestopt; het volgende bericht hervat de sessie")
            case .newConnection: localized("koppeling toegevoegd: proces gestopt; het volgende bericht hervat de sessie")
            case .helpers: localized("model gewisseld: proces gestopt, zodat de hulpagents bij het model passen; het volgende bericht hervat de sessie")
            case nil: localized("geen activiteit: proces gestopt; het volgende bericht hervat de sessie")
            }
            runtime.log.add(.system, reason)
            self?.stopProcess(runtime)
        }
    }

    private func exited(_ code: Int32, runtime: SessionRuntime) {
        let id = runtime.sessionId
        resumeWaiters(id, with: nil)
        let wasTurnActive = runtime.isWorking
        let reason = runtime.stopReason
        let leftover = takeUnsent(runtime)
        runtime.movesAside = [:]
        runtime.movedAside = []
        runtime.backgroundTasks = []
        // Subagents and background commands end with the process.
        applyToAgentTree(runtime) { $0.stopRunning() }
        expirePending(runtime)
        runtime.process = nil
        runtime.stopReason = nil
        runtime.turnActive = false
        runtime.turnStartedAt = nil
        runtime.idleTask?.cancel()
        runtime.idleTask = nil
        runtime.log.add(.system, localized("proces gestopt · exitcode \(code)"), isError: reason == nil && code != 0)
        // Only when the user is done with it: after a limit, an error or a quiet quarter the session goes on, and a
        // server it started may still be in use (Besluiten, *Achterblijvende processen*).
        if reason == .user { stopLeftovers(id) }

        switch reason {
        case .shutdown, .rateLimit, .failed:
            break
        case .idle where !leftover.isEmpty:
            // Messages that still waited at the CLI: the next process sends them.
            update(id) { s in
                requeue(leftover, into: &s)
                s.status = .queued
                s.queuedAt = Date()
            }
        case .user, .idle:
            // Stopped in the middle, or while a subagent or command still worked for it.
            if reason == .user, wasTurnActive { runtime.cutShort = runtime.stoppedBy }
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

    /// Stops the process with SIGINT and remembers what ran under it.
    private func stopProcess(_ runtime: SessionRuntime) {
        guard let process = runtime.process else { return }
        runtime.descendants.formUnion(LeftoverProcesses.descendants(of: process.processIdentifier))
        process.stop(grace: configuration.stopGrace)
    }

    /// Stops what the session left running now that its process ended; its log says what that was.
    private func stopLeftovers(_ id: Int64) {
        guard let session = session(id) else { return }
        let remembered = runtimes[id]?.descendants ?? []
        runtimes[id]?.descendants = []
        stoppingLeftovers[id, default: 0] += 1
        let leftovers = LeftoverProcesses(grace: configuration.leftoverGrace)
        Task {
            let stopped = await leftovers.stop(sessionIds: [session.claudeSessionId], remembered: remembered)
            let others = (stoppingLeftovers[id] ?? 1) - 1
            stoppingLeftovers[id] = others > 0 ? others : nil
            guard !stopped.isEmpty else { return }
            runtimes[id]?.log.add(.system, localized("achtergebleven processen gestopt: \(stopped.joined(separator: ", "))"))
        }
    }

    /// Its process still runs, or Kestrel still stops what it left running: its folder cannot go yet.
    public func isStopping(_ id: Int64) -> Bool {
        runtimes[id]?.process != nil || stoppingLeftovers[id] != nil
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
        let wasPaused = sessions[index].pause != nil
        do {
            try database.update(session)
            sessions[index] = session
        } catch {
            report(error)
            return
        }
        // A pause of a session that waited already is news too.
        if previous != session.status || (session.pause != nil && !wasPaused) { onStatusChanged?(session, previous) }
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
    /// Request ids of `cancel_async_message`: this prefix and the message's `uuid`.
    static let withdrawPrefix = "kestrel-withdraw-"
    /// Request ids of `mcp_reconnect`.
    static let reconnectPrefix = "kestrel-reconnect-"
    /// Request ids of `mcp_status`.
    static let statusPrefix = "kestrel-status-"
    /// Request ids of *Nu sturen*'s `background_tasks`.
    static let moveAsidePrefix = "kestrel-background-"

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
