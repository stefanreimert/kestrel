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
    public internal(set) var outbox: [String] = []
    /// Model the CLI reports (`system/init`), e.g. `claude-opus-5-5`.
    public internal(set) var reportedModel: String?
    /// Context of the latest assistant message.
    public internal(set) var contextTokens: Int?
    /// Tokens of all turns of the session together.
    public internal(set) var totalUsage = TokenUsage()

    /// A `claude` process is running for this session (observed, unlike `process`).
    public private(set) var hasProcess = false

    @ObservationIgnored var process: ClaudeProcess? {
        didSet { if hasProcess != (process != nil) { hasProcess = process != nil } }
    }
    @ObservationIgnored var stopReason: StopReason?
    @ObservationIgnored var idleTask: Task<Void, Never>?
    @ObservationIgnored var lastCost: Double = 0
    @ObservationIgnored var rateLimitedThisTurn = false
    @ObservationIgnored var stderrTail: [String] = []
    @ObservationIgnored var turnNumber = 0
    @ObservationIgnored var loaded = false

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
        /// Added to every process environment (tests use it for the fake `claude`).
        public var extraEnvironment: [String: String] = [:]
        /// Home folder whose `.claude/projects` holds the transcripts.
        public var home: URL = FileManager.default.homeDirectoryForCurrentUser

        public init() {}
    }

    /// All sessions, oldest first.
    public private(set) var sessions: [Session] = []
    public private(set) var runtimes: [Int64: SessionRuntime] = [:]
    /// Latest subscription limits from `rate_limit_event`.
    public private(set) var rateLimit: RateLimitInfo?
    /// The queue waits until this moment because the limit was reached.
    public private(set) var pausedUntil: Date?
    /// Last error that did not belong to one session (e.g. the database).
    public var problem: String?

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

    public var activeCount: Int { sessions.filter { $0.status.isActive }.count }

    /// Some agent is at work: keep the Mac awake.
    public var isBusy: Bool { sessions.contains { $0.status.isActive } }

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
        guard session.cliStarted, let url = transcriptURL(for: session) else { return }
        runtime.conversation = Conversation.from(transcript: TranscriptReader.read(url))
    }

    public func transcriptURL(for session: Session) -> URL? {
        let cwd = (try? database.worktree(id: session.worktreeId))?.path
        return TranscriptReader.locate(sessionId: session.claudeSessionId, cwd: cwd, home: configuration.home)
    }

    // MARK: Lifecycle of the app

    /// Reads the sessions and continues what the last run left: busy turns go back into the queue with
    /// `resumeTurn`, so they continue with `--resume` (NOTES, "Hervatten").
    public func restore() {
        reload()
        for session in sessions where session.status.isActive {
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
            let busy = runtime.turnActive
            let leftover = runtime.outbox
            runtime.outbox = []
            runtime.stopReason = .shutdown
            update(id) { s in
                if busy { s.resumeTurn = true }
                if !leftover.isEmpty {
                    s.pendingMessage = Self.join(s.pendingMessage, leftover)
                    if !busy {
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
        worktreeId: Int64, prompt: String, model: ModelChoice, mode: PermissionMode, waitForSlot: Bool = true
    ) throws -> Session {
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let now = Date()
        var session = Session(
            worktreeId: worktreeId, title: Session.title(for: text), model: model, permissionMode: mode,
            status: .queued, planOnly: writer(worktreeId: worktreeId) != nil, startedAt: now,
            pendingMessage: text.isEmpty ? nil : text, queuedAt: now)
        session = try database.insert(session)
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
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let session = session(id), session.status != .done else { return }
        let runtime = runtimeFor(id)
        if runtime.process != nil, runtime.stopReason == nil {
            runtime.outbox.append(text)
            if !runtime.turnActive { sendNext(runtime) }
            return
        }
        update(id) { s in
            s.pendingMessage = Self.join(s.pendingMessage, [text])
            s.lastError = nil
            if s.status != .queued {
                s.status = .queued
                s.queuedAt = Date()
            }
        }
        pump()
    }

    /// Ends the current turn; the process stays, so you can type on (⌘.).
    public func interrupt(_ id: Int64) {
        guard let runtime = runtimes[id], runtime.turnActive, let process = runtime.process else { return }
        let line = StdinMessage.interrupt("interrupt-\(UUID().uuidString.prefix(8))")
        do {
            try process.write(line)
            runtime.log.add(.control, "onderbreken", json: JSONValue.parse(line))
        } catch {
            runtime.log.add(.error, "onderbreken mislukt: \(error.localizedDescription)", isError: true)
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
            runtime.log.add(.control, "modus → \(updated.effectiveMode.rawValue)", json: JSONValue.parse(line))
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
            launch(id)
            active += 1
        }
    }

    private func pause(until date: Date?) {
        let until = max(pausedUntil ?? .distantPast, date ?? Date().addingTimeInterval(5 * 60))
        pausedUntil = until
        scheduleResume(at: until)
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
            fail(id, "De worktree van deze sessie bestaat niet meer.")
            return
        }
        guard FileManager.default.fileExists(atPath: worktree.path) else {
            fail(id, "De map van de worktree ontbreekt: \(worktree.path)")
            return
        }
        let settings = (try? database.settings()) ?? AppSettings()
        guard let claude = ClaudeCLI.locate(override: settings.claudePath) else {
            fail(id, "Claude Code is niet gevonden. Installeer het met Homebrew of stel het pad in bij Instellingen.")
            return
        }
        let trusted = scanner.trustState(of: repo, at: worktree.url) == .trusted
        var config = LaunchConfig.make(claude: claude, worktree: worktree.url, options: .init(
            sessionId: session.claudeSessionId, resume: session.cliStarted, model: session.model,
            mode: session.effectiveMode, trusted: trusted, allowRules: repo.allowRules, port: worktree.port,
            repoRoot: repo.url))
        config.environment.merge(configuration.extraEnvironment) { _, new in new }

        prepare(id)
        let runtime = runtimeFor(id)
        let process = ClaudeProcess(config: config)
        do {
            try process.start()
        } catch {
            fail(id, "Claude Code kon niet starten: \(error.localizedDescription)")
            return
        }
        runtime.process = process
        runtime.stopReason = nil
        runtime.lastCost = 0
        runtime.stderrTail = []
        runtime.log.add(.system, [
            "proces gestart", session.cliStarted ? "hervat" : "nieuw", session.model.rawValue,
            session.effectiveMode.rawValue, trusted ? "vertrouwd" : "beperkt (repo niet vertrouwd)",
        ].joined(separator: " · "), json: .object(["arguments": .array(config.arguments.map { .string($0) })]))
        consume(process, id)

        var first: [String] = []
        if session.resumeTurn { first.append(Conversation.continuationMessage) }
        if let pending = session.pendingMessage, !pending.isEmpty { first.append(pending) }
        runtime.outbox = first + runtime.outbox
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
        guard !runtime.outbox.isEmpty, let process = runtime.process else { return false }
        let text = runtime.outbox.removeFirst()
        let line = StdinMessage.user(text)
        do {
            try process.write(line)
        } catch {
            runtime.outbox.insert(text, at: 0)
            runtime.log.add(.error, "bericht versturen mislukt: \(error.localizedDescription)", isError: true)
            return false
        }
        runtime.idleTask?.cancel()
        runtime.turnActive = true
        runtime.turnStartedAt = Date()
        runtime.turnNumber += 1
        runtime.rateLimitedThisTurn = false
        runtime.conversation.appendUser(text)
        runtime.log.add(.user, SessionLog.short(text), json: JSONValue.parse(line))
        update(runtime.sessionId) { s in
            s.status = .running
            s.lastActivityAt = Date()
        }
        return true
    }

    private func handle(_ output: ClaudeProcess.Output, from process: ClaudeProcess, id: Int64) {
        guard let runtime = runtimes[id], runtime.process === process else { return }
        switch output {
        case .stdout(let line):
            let (event, json) = StreamEvent.decode(line)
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
        switch event {
        case .systemInit(let info):
            runtime.reportedModel = info.model
            if session(id)?.cliStarted == false {
                update(id) { s in
                    s.cliStarted = true
                    s.pendingMessage = nil
                }
            }
        case .assistant(_, let usage, let parent, _):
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
        case .controlRequest(let requestId, let subtype, _):
            // Approvals come in phase 3; refuse anything else so the CLI does not wait for ever.
            try? process.write(StdinMessage.controlError(requestId, "Kestrel ondersteunt '\(subtype)' nog niet."))
        default:
            break
        }
    }

    private func turnEnded(_ info: ResultInfo, runtime: SessionRuntime) {
        let id = runtime.sessionId
        runtime.turnActive = false
        runtime.turnStartedAt = nil

        // `total_cost_usd` adds up since the process started; the usage itself is per turn (NOTES).
        let total = info.totalCostUsd ?? runtime.lastCost
        let cost = max(0, total - runtime.lastCost)
        runtime.lastCost = total
        let rateLimited = runtime.rateLimitedThisTurn || (info.isError && Self.looksRateLimited(info.resultText))
        do {
            try database.insert(UsageRecord(sessionId: id, tokens: info.usage, estimatedCostUsd: cost,
                                            rateLimited: rateLimited, durationMs: info.durationMs))
            runtime.totalUsage = runtime.totalUsage + info.usage
        } catch {
            report(error)
        }
        update(id) { s in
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
            let leftover = runtime.outbox
            runtime.outbox = []
            update(id) { s in
                s.status = .queued
                s.queuedAt = Date()
                s.resumeTurn = true
                if !leftover.isEmpty { s.pendingMessage = Self.join(s.pendingMessage, leftover) }
            }
            runtime.conversation.appendNotice(.info("Abonnementslimiet bereikt; de sessie gaat verder zodra de limiet vrij is."))
            runtime.process?.stop(grace: configuration.stopGrace)
            return
        }
        if info.isAuthError {
            runtime.stopReason = .failed
            runtime.outbox = []
            update(id) { s in
                s.status = .failed
                s.lastError = info.resultText ?? "Inloggen bij Claude is mislukt."
            }
            runtime.process?.stop(grace: configuration.stopGrace)
            pump()
            return
        }
        if sendNext(runtime) { return }
        settleAfterTurn(runtime)
        scheduleIdleStop(runtime)
    }

    /// After a turn: *Review* or *Gereed*, depending on the worktree. Only applies while no new turn started.
    private func settleAfterTurn(_ runtime: SessionRuntime) {
        let id = runtime.sessionId
        let turn = runtime.turnNumber
        Task {
            guard let session = session(id), let worktree = try? database.worktree(id: session.worktreeId) else { return }
            let status = await reviewStatus(worktree)
            guard runtime.turnNumber == turn, !runtime.turnActive,
                  let current = self.session(id), current.status == .running else { return }
            update(id) { $0.status = status }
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
            guard !Task.isCancelled, let runtime, !runtime.turnActive, runtime.stopReason == nil,
                  let process = runtime.process else { return }
            runtime.stopReason = .idle
            runtime.log.add(.system, "geen activiteit: proces gestopt; het volgende bericht hervat de sessie")
            process.stop(grace: grace)
        }
    }

    private func exited(_ code: Int32, runtime: SessionRuntime) {
        let id = runtime.sessionId
        let wasTurnActive = runtime.turnActive
        let reason = runtime.stopReason
        let leftover = runtime.outbox
        runtime.process = nil
        runtime.stopReason = nil
        runtime.turnActive = false
        runtime.turnStartedAt = nil
        runtime.outbox = []
        runtime.idleTask?.cancel()
        runtime.idleTask = nil
        runtime.log.add(.system, "proces gestopt · exitcode \(code)", isError: reason == nil && code != 0)

        switch reason {
        case .shutdown, .rateLimit, .failed:
            break
        case .user, .idle:
            if session(id)?.status == .running { settleAfterTurn(runtime) }
        case nil:
            if wasTurnActive || code != 0 {
                let message = runtime.stderrTail.last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                    ?? "Het claude-proces stopte onverwacht (exitcode \(code))."
                runtime.conversation.appendNotice(.error(message))
                update(id) { s in
                    s.status = .failed
                    s.lastError = message
                    if !leftover.isEmpty { s.pendingMessage = Self.join(s.pendingMessage, leftover) }
                }
            } else if !leftover.isEmpty {
                update(id) { s in
                    s.pendingMessage = Self.join(s.pendingMessage, leftover)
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
    }

    /// Changes a session in memory and in the database.
    private func update(_ id: Int64, _ change: (inout Session) -> Void) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        var session = sessions[index]
        change(&session)
        guard session != sessions[index] else { return }
        do {
            try database.update(session)
            sessions[index] = session
        } catch {
            report(error)
        }
    }

    private func report(_ error: any Error) {
        logger.error("session store: \(error.localizedDescription, privacy: .public)")
        problem = error.localizedDescription
    }

    static func join(_ existing: String?, _ more: [String]) -> String {
        ([existing].compactMap { $0 } + more).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    static func looksRateLimited(_ text: String?) -> Bool {
        guard let text = text?.lowercased() else { return false }
        return text.contains("usage limit") || text.contains("rate limit") || text.contains("limit reached")
    }
}
