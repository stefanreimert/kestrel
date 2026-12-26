import Foundation
import Observation

/// Toezicht (Besluiten, *Toezicht*): watches every agent without doing work of its own. The signals come from Core,
/// without
/// tokens: an agent that is stuck, two worktrees in the same files, a context that is almost full, an agent that
/// has been quiet for long. It pauses on a stuck agent (Besluiten, *Pauzeren*), never stops one. A Claude session
/// without tools (Sonnet by default) only explains, answers questions and writes the
/// daily report.
@MainActor @Observable
public final class Supervisor {
    /// Open signals, and those settled in the last day; newest first.
    public private(set) var signals: [SignalRecord] = []
    /// The conversation with Toezicht of today.
    public private(set) var messages: [SupervisorMessage] = []
    /// Toezicht's session is answering.
    public private(set) var isAnswering = false
    public private(set) var lastError: String?

    /// A signal that needs the user (orange): for a notification.
    @ObservationIgnored public var onSignal: ((SignalRecord) -> Void)?
    /// The daily report is ready.
    @ObservationIgnored public var onReport: ((SupervisorMessage) -> Void)?
    /// The 5-hour limit passed the warning level (Gebruik › Bij het limiet).
    @ObservationIgnored public var onLimitWarning: ((Int) -> Void)?
    /// Something changed that the screens show.
    @ObservationIgnored public var onChange: (() -> Void)?
    @ObservationIgnored public var now: () -> Date = Date.init

    let database: AppDatabase
    let sessions: SessionManager
    @ObservationIgnored public var runner: (any SupervisorRunning)?
    @ObservationIgnored private var detectors: [Int64: StuckDetector] = [:]
    /// A session's cost at its last change to the code, for "Dat kostte $5,70".
    @ObservationIgnored private var costAtProgress: [Int64: Double] = [:]
    /// Sessions whose context signal is out (`reportContext`).
    @ObservationIgnored private var contextReported: Set<Int64> = []
    @ObservationIgnored private var tick: Task<Void, Never>?
    @ObservationIgnored private var chat: (id: String, day: Date, started: Bool, total: Double)?

    public init(database: AppDatabase, sessions: SessionManager, runner: (any SupervisorRunning)? = nil) {
        self.database = database
        self.sessions = sessions
        self.runner = runner
    }

    public var settings: SupervisionSettings { ((try? database.settings()) ?? AppSettings()).supervision }

    /// Hooks into the sessions and checks once a minute.
    public func start(every interval: Duration = .seconds(60)) {
        sessions.onEvent = { [weak self] id, event in self?.observe(event, sessionId: id) }
        sessions.onContextUsage = { [weak self] id, usage in self?.observe(usage, sessionId: id) }
        sessions.onArchived = { [weak self] id in self?.sessionArchived(id) }
        sessions.launchHold = { [weak self] session in self?.hold(for: session) }
        reload()
        tick?.cancel()
        tick = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard !Task.isCancelled else { return }
                await self?.check()
            }
        }
    }

    public func stop() {
        tick?.cancel()
        tick = nil
    }

    public func reload() {
        let day = Calendar.current.startOfDay(for: now())
        // Without *Botsing tussen hoofdagents*, reported up to `v0.27.0`.
        signals = ((try? database.signals(resolvedSince: now().addingTimeInterval(-86_400))) ?? []).filter { $0.kind != .overlap }
        messages = (try? database.supervisorMessages(since: day)) ?? []
        onChange?()
    }

    public var openSignals: [SignalRecord] { signals.filter(\.isOpen) }
    /// Orange signals that are still open: the number next to Toezicht in the sidebar.
    public var attentionCount: Int { openSignals.filter { $0.tone == .warn }.count }

    // MARK: Signals

    /// Records a signal unless one about the same subject is still open. Returns the new one.
    @discardableResult
    func raise(_ kind: SignalRecord.Kind, _ tone: SignalRecord.Tone, subject: String, title: String, text: String,
               sessionId: Int64? = nil, worktreeId: Int64? = nil) -> SignalRecord? {
        guard (try? database.openSignal(subject: subject)) == nil else { return nil }
        let record = SignalRecord(kind: kind, tone: tone, subject: subject, title: title, text: text, sessionId: sessionId,
                                  worktreeId: worktreeId, createdAt: now())
        guard let saved = try? database.insert(record) else { return nil }
        reload()
        if tone == .warn {
            onSignal?(saved)
            if runner != nil { Task { await explain(saved) } }
        }
        return saved
    }

    func resolve(_ prefix: String) {
        guard let resolved = try? database.resolveSignals(subjectPrefix: prefix, at: now()), !resolved.isEmpty else { return }
        reload()
    }

    /// The user has seen it.
    public func dismiss(_ signal: SignalRecord) {
        guard var signal = signals.first(where: { $0.id == signal.id }), signal.isOpen else { return }
        signal.resolvedAt = now()
        try? database.update(signal)
        reload()
    }

    // MARK: Stuck

    func observe(_ event: StreamEvent, sessionId id: Int64) {
        // The project chat is no agent: Toezicht leaves it alone (Besluiten, *Projectchat*).
        guard sessions.session(id)?.isProjectChat != true else { return }
        observeContext(in: event, sessionId: id)
        var detector = detectors[id] ?? StuckDetector(threshold: max(2, settings.stuckRepeats))
        let stuck = detector.apply(event)
        detectors[id] = detector
        if detector.progressed { costAtProgress[id] = (try? database.cost(sessionId: id)) ?? 0 }
        guard let stuck, settings.reportStuck, let session = sessions.session(id) else { return }
        let cost = ((try? database.cost(sessionId: id)) ?? 0) - (costAtProgress[id] ?? 0)
        let agent = stuck.agent.flatMap { sessions.agentTree(id).node(toolUseId: $0)?.name }
        let what = agent.map { localized("\($0) in \(session.title)") } ?? session.title
        let text = localized("\(stuck.repeats) keer dezelfde fout, zonder de code ertussen te veranderen: \(stuck.call) · \(stuck.error)")
        let subject = "stuck:session:\(id)"
        raise(.stuck, .warn, subject: subject,
              title: settings.mayPause ? localized("Gepauzeerd: \(what)") : localized("Loopt vast: \(what)"),
              text: text + " " + localized("Dat kostte \(Money.format(cost))."), sessionId: id, worktreeId: session.worktreeId)
        if settings.mayPause {
            sessions.pauseSession(id, SessionPause(
                reason: .stuck, text: localized("\(stuck.repeats) keer dezelfde fout zonder wijziging (\(stuck.call))"),
                at: now(), costUsd: cost))
        }
    }

    // MARK: Pause and go on (Besluiten, *Pauzeren*)

    /// *Pauzeren* by the user.
    public func pause(sessionId: Int64) {
        sessions.pauseSession(sessionId, SessionPause(reason: .user, text: localized("Gepauzeerd door jou"), at: now()))
    }

    /// *Alle agents pauzeren* (menu bar): every session whose turn runs or waits in the queue.
    /// Without a notification per agent; the number paused comes back.
    @discardableResult
    public func pauseAll(_ text: String? = nil) -> Int {
        let pause = SessionPause(reason: .user, text: text ?? localized("Gepauzeerd door jou (alle agents)"), at: now())
        var count = 0
        for session in sessions.sessions where session.pause == nil && session.status != .done && !session.isProjectChat {
            guard let id = session.id else { continue }
            let busy = sessions.runtime(id)?.turnActive == true || session.status == .running || session.status == .queued
            guard busy else { continue }
            sessions.pauseSession(id, pause, notify: false)
            count += 1
        }
        return count
    }

    /// *Alles hervatten*: every session you paused; what Toezicht paused stays, it needs a choice.
    @discardableResult
    public func resumeAllPausedByUser() -> Int {
        let paused = sessions.sessions.filter { $0.pause?.reason == .user }.compactMap(\.id)
        for id in paused { sessions.resumeSession(id) }
        return paused.count
    }

    /// How many sessions you paused, for *Alles hervatten*.
    public var pausedByUserCount: Int { sessions.sessions.filter { $0.pause?.reason == .user }.count }

    /// *Hervatten*, or *Verder met een hint…* with `message`.
    public func resume(sessionId id: Int64, with message: String? = nil) {
        guard let session = sessions.session(id), session.pause != nil else { return }
        sessions.resumeSession(id, with: message.map { UserMessage(text: $0) })
        detectors[id] = nil
        costAtProgress[id] = (try? database.cost(sessionId: id)) ?? 0
        resolve("stuck:session:\(id)")
        raise(.resumed, .done, subject: "resumed:session:\(id):\(Int(now().timeIntervalSince1970))",
              title: localized("Hervat door jou: \(session.title)"), text: localized("Toezicht blijft opletten of het nu wel vooruitgaat."),
              sessionId: id, worktreeId: session.worktreeId)
    }

    /// *Fris beginnen*: a new session in the same worktree with the same work (Besluiten, *Schone sessie*); the
    /// changes stay. The old session is archived.
    @discardableResult
    public func freshStart(sessionId id: Int64, hint: String? = nil) throws -> Session? {
        guard let old = sessions.session(id) else { return nil }
        let work = sessions.firstPrompt(of: id) ?? old.title
        var prompt = work + "\n\n" + localized("Een eerdere sessie in deze worktree liep vast (\(old.pause?.text ?? localized("gepauzeerd"))). Haar wijzigingen staan al in de worktree: bekijk ze met git status en git diff voordat je verdergaat, en probeer een andere aanpak.")
        if let hint = hint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            prompt += "\n\n" + localized("Hint van de gebruiker: \(hint)")
        }
        guard let fresh = try sessions.startAfresh(id, prompt: prompt) else { return nil }
        detectors[id] = nil
        resolve("stuck:session:\(id)")
        raise(.resumed, .done, subject: "fresh:session:\(id)", title: localized("Fris begonnen: \(old.title)"),
              text: localized("Een nieuwe sessie gaat verder met hetzelfde werk; de wijzigingen staan nog in de worktree."),
              sessionId: fresh.id, worktreeId: old.worktreeId)
        return fresh
    }

    // MARK: Context, quiet, limits

    /// After a turn: what Claude Code itself counts, with the limit it compacts against.
    func observe(_ usage: ContextUsage, sessionId id: Int64) {
        guard sessions.session(id)?.isProjectChat != true else { return }
        // The latest message may count a little more than Claude Code does: the larger of the two, so a signal raised
        // during the turn does not go away and come back around the threshold.
        let tokens = max(usage.totalTokens, sessions.runtime(id)?.contextTokens ?? 0)
        reportContext(tokens: tokens, limit: usage.maxTokens, sessionId: id, mayResolve: true)
    }

    /// During a turn: a message of the main agent says how large its context is by now, a compaction how small. An
    /// agent it delegated to has a context of its own.
    private func observeContext(in event: StreamEvent, sessionId id: Int64) {
        switch event {
        case .assistant(_, let usage?, nil, _, _) where usage.contextTokens > 0:
            reportContext(tokens: usage.contextTokens, limit: sessions.runtime(id)?.contextUsage?.maxTokens,
                          sessionId: id, mayResolve: false)
        case .compacted(let compaction):
            guard let after = compaction.after else { return }
            reportContext(tokens: after, limit: sessions.runtime(id)?.contextUsage?.maxTokens, sessionId: id, mayResolve: true)
        default:
            break
        }
    }

    /// A session in the archive has no context to look after: its signal goes, so the agent's row is clean for the
    /// session that follows it.
    func sessionArchived(_ id: Int64) {
        contextReported.remove(id)
        resolve("context:session:\(id)")
    }

    /// The signal *Grote context* (`ContextSize`): once per session until the context shrinks, so one the user
    /// dismissed does not come back with every message. It informs; it never pauses.
    private func reportContext(tokens: Int, limit: Int?, sessionId id: Int64, mayResolve: Bool) {
        let subject = "context:session:\(id)"
        let size = ContextSize(tokens: tokens, limit: limit)
        if size == .normal {
            guard mayResolve else { return }
            contextReported.remove(id)
            resolve(subject)
            return
        }
        guard settings.reportContext else {
            if contextReported.remove(id) != nil || mayResolve { resolve(subject) }
            return
        }
        guard contextReported.insert(id).inserted, let session = sessions.session(id) else { return }
        switch size {
        case .normal:
            break
        case .large:
            raise(.contextFull, .info, subject: subject, title: localized("Grote context: \(session.title)"),
                  text: localized("Meer dan \(SupervisionSettings.contextTokens / 1000)k tokens, en elke stap van de agent leest die opnieuw. Kies in het menu ⋯ van de agent Samenvatten of Fris verder met overdracht; anders vat Claude Code het later zelf samen."),
                  sessionId: id, worktreeId: session.worktreeId)
        case .nearlyFull(let percent):
            raise(.contextFull, .info, subject: subject, title: localized("Context \(percent)%: \(session.title)"),
                  text: localized("Bijna vol. Kies in het menu ⋯ van de agent Samenvatten of Fris verder met overdracht; anders vat Claude Code het zelf samen."),
                  sessionId: id, worktreeId: session.worktreeId)
        }
    }

    /// Once a minute: agents that have been quiet for long, the limits, the daily report.
    public func check() async {
        let settings = settings
        let date = now()
        for session in sessions.sessions where !session.isProjectChat {
            guard let id = session.id, let runtime = sessions.runtime(id), runtime.turnActive,
                  let last = runtime.lastEventAt ?? runtime.turnStartedAt else { continue }
            let quiet = date.timeIntervalSince(last)
            if settings.reportQuiet, quiet >= Double(SupervisionSettings.quietMinutes * 60) {
                raise(.quiet, .info, subject: "quiet:session:\(id):\(Int(runtime.turnStartedAt?.timeIntervalSince1970 ?? 0))",
                      title: localized("Lang stil: \(session.title)"),
                      text: localized("Al \(Int(quiet / 60)) minuten geen teken van leven in deze beurt. Kijk of hij op iets wacht."),
                      sessionId: id, worktreeId: session.worktreeId)
            }
        }
        checkLimits(settings)
        if settings.dailyReport { await dailyReportIfDue(settings) }
    }

    /// Gebruik › Bij het limiet: a warning at 80% of the 5-hour limit, once per window, also over a restart
    /// (`SessionManager.limitWarnedFor`). At the limit itself agents wait for the reset and go on by themselves
    /// (`SessionManager.pausedUntil`); there is no setting for it.
    func checkLimits(_ settings: SupervisionSettings) {
        // A hold may have lifted, also because its window reset and no agent reported the new one: let the queue go.
        defer { sessions.pump() }
        guard let limit = sessions.rateLimit, let used = limit.fiveHourUtilization else { return }
        let percent = Int((used * 100).rounded())
        // The window by its reset to the second: the database keeps a date to the millisecond.
        let window = limit.fiveHourResetsAt.map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.rounded()) }
        if percent >= settings.limitWarnPercent, sessions.limitWarnedFor != window {
            sessions.limitWarnedFor = window
            onLimitWarning?(percent)
        }
    }

    /// Near the limit: no new agents from `limitHoldPercent` of the 5-hour limit; above `weekHoldPercent` of the weekly
    /// limit nothing starts.
    /// A session that goes on with an agent that ran before, after a handover say, is no new agent.
    func hold(for session: Session) -> LaunchHold? {
        guard let limit = sessions.rateLimit else { return nil }
        let settings = settings
        if let used = limit.sevenDayUtilization, used * 100 >= Double(settings.weekHoldPercent) {
            return .week(percent: settings.weekHoldPercent)
        }
        if let used = limit.fiveHourUtilization, used * 100 >= Double(settings.limitHoldPercent),
           !session.cliStarted, !sessions.continuesAgent(session) {
            return .fiveHour(percent: settings.limitHoldPercent)
        }
        return nil
    }

    func mayLaunch(_ session: Session) -> Bool { hold(for: session) == nil }

    // MARK: Toezicht's session

    /// What is going on now, for Toezicht's session: it has no tools.
    public func digest() -> String {
        guard let data = try? database.costData(since: Calendar.current.startOfDay(for: now())),
              let all = try? database.costData() else { return "" }
        return SupervisorDigest.text(today: CostReport(data), all: CostReport(all), sessions: sessions.sessions,
                                     signals: openSignals, now: now())
    }

    /// A question from the Toezicht view.
    public func ask(_ question: String) async {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        _ = try? database.insert(SupervisorMessage(role: .user, text: text, at: now()))
        reload()
        if let answer = await send(localized("Vraag van de gebruiker: \(text)")) {
            _ = try? database.insert(SupervisorMessage(role: .supervisor, text: answer.text, at: now(), costUsd: answer.cost))
        }
        reload()
    }

    /// A short explanation under a signal that needs the user.
    func explain(_ signal: SignalRecord) async {
        guard let answer = await send(localized("Signaal: \(signal.title). \(signal.text) Leg in twee zinnen uit wat er waarschijnlijk aan de hand is en wat de gebruiker het best kan doen."))
        else { return }
        if var current = (try? database.signals(resolvedSince: .distantPast))?.first(where: { $0.id == signal.id }) {
            current.explanation = answer.text
            try? database.update(current)
        }
        _ = try? database.insert(SupervisorMessage(role: .supervisor, text: answer.text, at: now(), costUsd: answer.cost))
        reload()
    }

    /// At the chosen hour, once a day when something happened: what is done, what waits, what it cost.
    func dailyReportIfDue(_ settings: SupervisionSettings) async {
        let calendar = Calendar.current
        let date = now()
        guard runner != nil, calendar.component(.hour, from: date) >= settings.dailyReportHour else { return }
        let day = calendar.startOfDay(for: date)
        let today = (try? database.supervisorMessages(since: day)) ?? []
        guard !today.contains(where: { $0.role == .report }),
              let costs = try? database.turnCosts(since: day), !costs.isEmpty else { return }
        // Written down first, so a slow answer does not lead to a second report.
        guard let answer = await send(localized("Schrijf het dagrapport: wat is vandaag klaar gekomen, wat wacht op de gebruiker, wat kostte het (geschat) en wat valt op. Kort, met kopjes Klaar, Wacht, Kosten.")),
              !answer.text.isEmpty else { return }
        guard let report = try? database.insert(SupervisorMessage(role: .report, text: answer.text, at: now(), costUsd: answer.cost)) else { return }
        reload()
        onReport?(report)
    }

    /// One turn of Toezicht's session; a new CLI session each day.
    private func send(_ request: String) async -> (text: String, cost: Double)? {
        guard let runner else { return nil }
        let day = Calendar.current.startOfDay(for: now())
        if chat == nil || chat?.day != day { chat = (UUID().uuidString.lowercased(), day, false, 0) }
        guard let current = chat else { return nil }
        var prompt = ""
        if !current.started { prompt += SupervisorDigest.instructions + "\n\n" }
        prompt += localized("Stand van zaken:") + "\n" + digest() + "\n\n" + request
        isAnswering = true
        defer { isAnswering = false }
        do {
            let answer = try await runner.ask(prompt, model: settings.model, session: current.id, resume: current.started)
            let cost = max(0, answer.totalCostUsd - current.total)
            chat = (current.id, current.day, true, answer.totalCostUsd)
            lastError = nil
            return (answer.text, cost)
        } catch {
            lastError = error.localizedDescription
            // A failed first turn may have created the session or not: start a new one next time.
            if !current.started { chat = nil }
            return nil
        }
    }
}
