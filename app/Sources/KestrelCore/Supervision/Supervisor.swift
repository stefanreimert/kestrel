import Foundation
import Observation

/// Toezicht (decision X): watches every agent without doing work of its own. The signals come from Core, without
/// tokens: an agent that is stuck, a budget at 80% or spent, two goals in the same files, a context that is almost
/// full, an agent that has been quiet for long. It pauses on a stuck agent and a spent budget (decision Y), never
/// stops one. A Claude session without tools (Sonnet by default) only explains, answers questions and writes the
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
    @ObservationIgnored weak var signalMonitor: SignalMonitor?
    @ObservationIgnored public weak var orchestrator: Orchestrator?
    @ObservationIgnored public var runner: (any SupervisorRunning)?
    @ObservationIgnored private var detectors: [Int64: StuckDetector] = [:]
    /// A session's cost at its last change to the code, for "Dat kostte $5,70".
    @ObservationIgnored private var costAtProgress: [Int64: Double] = [:]
    @ObservationIgnored private var tick: Task<Void, Never>?
    @ObservationIgnored private var chat: (id: String, day: Date, started: Bool, total: Double)?
    @ObservationIgnored private var lastWake: Date?
    @ObservationIgnored private var limitWarnedFor: Date?

    public init(database: AppDatabase, sessions: SessionManager, signalMonitor: SignalMonitor? = nil,
                runner: (any SupervisorRunning)? = nil) {
        self.database = database
        self.sessions = sessions
        self.signalMonitor = signalMonitor
        self.runner = runner
    }

    public var settings: SupervisionSettings { ((try? database.settings()) ?? AppSettings()).supervision }

    /// Hooks into the sessions and checks once a minute.
    public func start(every interval: Duration = .seconds(60)) {
        sessions.onEvent = { [weak self] id, event in self?.observe(event, sessionId: id) }
        sessions.onCostRecorded = { [weak self] id in self?.checkBudgets(sessionId: id) }
        sessions.onContextUsage = { [weak self] id, usage in self?.observe(usage, sessionId: id) }
        sessions.mayLaunch = { [weak self] session in self?.mayLaunch(session) ?? true }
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
        signals = (try? database.signals(resolvedSince: now().addingTimeInterval(-86_400))) ?? []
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
               sessionId: Int64? = nil, goalId: Int64? = nil, worktreeId: Int64? = nil) -> SignalRecord? {
        guard (try? database.openSignal(subject: subject)) == nil else { return nil }
        let record = SignalRecord(kind: kind, tone: tone, subject: subject, title: title, text: text, sessionId: sessionId,
                                  goalId: goalId, worktreeId: worktreeId, createdAt: now())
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
        var detector = detectors[id] ?? StuckDetector(threshold: max(2, settings.stuckRepeats))
        let stuck = detector.apply(event)
        detectors[id] = detector
        if detector.progressed { costAtProgress[id] = (try? database.cost(sessionId: id)) ?? 0 }
        guard let stuck, let session = sessions.session(id) else { return }
        let cost = ((try? database.cost(sessionId: id)) ?? 0) - (costAtProgress[id] ?? 0)
        let agent = stuck.agent.flatMap { sessions.agentTree(id).node(toolUseId: $0)?.name }
        let what = agent.map { localized("\($0) in \(session.title)") } ?? session.title
        let text = localized("\(stuck.repeats) keer dezelfde fout, zonder de code ertussen te veranderen: \(stuck.call) · \(stuck.error)")
        let subject = "stuck:session:\(id)"
        raise(.stuck, .warn, subject: subject,
              title: settings.mayPause ? localized("Gepauzeerd: \(what)") : localized("Loopt vast: \(what)"),
              text: text + " " + localized("Dat kostte \(Money.format(cost))."), sessionId: id,
              goalId: goalId(ofSession: id), worktreeId: session.worktreeId)
        if settings.mayPause {
            sessions.pauseSession(id, SessionPause(
                reason: .stuck, text: localized("\(stuck.repeats) keer dezelfde fout zonder wijziging (\(stuck.call))"),
                at: now(), costUsd: cost))
        }
    }

    // MARK: Budget

    /// After a turn's cost: the budgets of the session's feature and goal (decision W).
    func checkBudgets(sessionId id: Int64) {
        guard let data = try? database.costData() else { return }
        let report = CostReport(data)
        let settings = data.settings.supervision
        let place = report.place(ofSession: id)
        if let session = sessions.session(id), let worktree = data.worktrees.first(where: { $0.id == session.worktreeId }),
           !worktree.isOrchestrator, let status = report.budgetStatus(worktree: worktree), let worktreeId = worktree.id {
            let title = data.tasks.first { $0.worktreeId == worktreeId }.map { "\($0.label) · \($0.title)" } ?? session.title
            check(status, settings: settings, subject: "budget:worktree:\(worktreeId)", name: title,
                  goalId: place.goalId, worktreeId: worktreeId)
        }
        if let goalId = place.goalId, let goal = data.goals.first(where: { $0.id == goalId }), goal.status.isActive {
            check(report.budgetStatus(goal: goal), settings: settings, subject: "budget:goal:\(goalId)", name: goal.title,
                  goalId: goalId, worktreeId: nil)
        }
    }

    private func check(_ status: BudgetStatus, settings: SupervisionSettings, subject: String, name: String,
                       goalId: Int64?, worktreeId: Int64?) {
        // A new budget starts over: the amount is part of the subject.
        let key = subject + "@" + String(format: "%.2f", status.budgetUsd)
        switch status.level(warnPercent: settings.budgetWarnPercent, pausePercent: settings.budgetPausePercent) {
        case .ok:
            return
        case .warning:
            raise(.budgetWarning, .warn, subject: key + ":warn",
                  title: localized("Budget \(status.percent)%: \(name)"),
                  text: localized("\(Money.format(status.spentUsd)) van \(Money.format(status.budgetUsd)) (geschat). Bij \(settings.budgetPausePercent)% pauzeert Toezicht."),
                  goalId: goalId, worktreeId: worktreeId)
        case .spent:
            resolve(key + ":warn")
            let raised = raise(.budgetSpent, .warn, subject: key + ":spent",
                               title: settings.mayPause ? localized("Budget op: \(name) is gepauzeerd") : localized("Budget op: \(name)"),
                               text: localized("\(Money.format(status.spentUsd)) van \(Money.format(status.budgetUsd)) (geschat). Verhoog het budget of laat het afronden."),
                               goalId: goalId, worktreeId: worktreeId)
            guard raised != nil, settings.mayPause else { return }
            let pause = SessionPause(reason: .budget, text: localized("Budget op: \(Money.format(status.spentUsd)) van \(Money.format(status.budgetUsd))"),
                                     at: now(), costUsd: status.spentUsd)
            for id in sessionIds(goalId: worktreeId == nil ? goalId : nil, worktreeId: worktreeId) {
                sessions.pauseSession(id, pause)
            }
        }
    }

    /// The sessions that work for a goal (its orchestrator and features) or in a feature's worktree.
    func sessionIds(goalId: Int64?, worktreeId: Int64?) -> [Int64] {
        var ids: [Int64] = []
        if let goalId {
            if let goal = try? database.goal(id: goalId), let session = goal.sessionId { ids.append(session) }
            for task in (try? database.tasks(goalId: goalId)) ?? [] {
                if let worktree = task.worktreeId { ids += sessions.sessions(worktreeId: worktree).compactMap(\.id) }
            }
        }
        if let worktreeId { ids += sessions.sessions(worktreeId: worktreeId).compactMap(\.id) }
        return Array(Set(ids)).filter { sessions.session($0).map { $0.status != .done } ?? false }.sorted()
    }

    /// A new budget for a goal: the old signals go and what was paused for the budget goes on.
    public func setBudget(_ amount: Double, goalId: Int64) {
        guard var goal = try? database.goal(id: goalId) else { return }
        goal.budgetUsd = amount
        try? database.update(goal)
        resolve("budget:goal:\(goalId)@")
        resumeBudgetPauses(sessionIds(goalId: goalId, worktreeId: nil))
        raise(.resumed, .done, subject: "budget-set:goal:\(goalId)@\(amount)", title: localized("Budget verhoogd: \(goal.title)"),
              text: localized("Nu \(Money.format(amount)). Toezicht meldt zich weer bij \(settings.budgetWarnPercent)%."), goalId: goalId)
        orchestrator?.budgetChanged(goalId: goalId, to: amount)
        checkAll()
    }

    /// A new budget for an own feature or a goal's feature.
    public func setBudget(_ amount: Double, worktreeId: Int64) {
        if var task = (try? database.allTasks())?.first(where: { $0.worktreeId == worktreeId }) {
            task.budgetUsd = amount
            try? database.update(task)
            orchestrator?.reloadTask(task)
        } else if var worktree = try? database.worktree(id: worktreeId) {
            worktree.budgetUsd = amount
            try? database.update(worktree)
        }
        resolve("budget:worktree:\(worktreeId)@")
        resumeBudgetPauses(sessionIds(goalId: nil, worktreeId: worktreeId))
        checkAll()
    }

    private func resumeBudgetPauses(_ ids: [Int64]) {
        for id in ids where sessions.session(id)?.pause?.reason == .budget { sessions.resumeSession(id) }
    }

    private func checkAll() {
        for session in sessions.sessions where session.status != .done { if let id = session.id { checkBudgets(sessionId: id) } }
    }

    // MARK: Pause and go on (decision Y)

    /// *Pauzeren* by the user: the goal's orchestrator and features, or one session.
    public func pause(goalId: Int64) {
        let pause = SessionPause(reason: .user, text: localized("Gepauzeerd door jou"), at: now())
        for id in sessionIds(goalId: goalId, worktreeId: nil) { sessions.pauseSession(id, pause) }
    }

    public func pause(sessionId: Int64) {
        sessions.pauseSession(sessionId, SessionPause(reason: .user, text: localized("Gepauzeerd door jou"), at: now()))
    }

    /// *Alle agents pauzeren* (menu bar): every session whose turn runs or waits in the queue, orchestrators too.
    /// Without a notification per agent; the number paused comes back.
    @discardableResult
    public func pauseAll() -> Int {
        let pause = SessionPause(reason: .user, text: localized("Gepauzeerd door jou (alle agents)"), at: now())
        var count = 0
        for session in sessions.sessions where session.pause == nil && session.status != .done {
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
              sessionId: id, goalId: goalId(ofSession: id), worktreeId: session.worktreeId)
    }

    /// Lets every paused session of a goal go on.
    public func resume(goalId: Int64) {
        for id in sessionIds(goalId: goalId, worktreeId: nil) where sessions.session(id)?.pause != nil {
            resume(sessionId: id)
        }
    }

    /// *Fris beginnen*: a new session in the same worktree with the same work; the changes stay. The old session is
    /// archived. For a goal's feature, the orchestrator goes on with the new session.
    @discardableResult
    public func freshStart(sessionId id: Int64, hint: String? = nil) throws -> Session? {
        guard let old = sessions.session(id) else { return nil }
        let task = (try? database.tasks(sessionId: id))?.first
        let work = task.map { "\($0.title)\n\n\($0.prompt)" } ?? sessions.firstPrompt(of: id) ?? old.title
        var prompt = work + "\n\n" + localized("Een eerdere sessie in deze worktree liep vast (\(old.pause?.text ?? localized("gepauzeerd"))). Haar wijzigingen staan al in de worktree: bekijk ze met git status en git diff voordat je verdergaat, en probeer een andere aanpak.")
        if let hint = hint?.trimmingCharacters(in: .whitespacesAndNewlines), !hint.isEmpty {
            prompt += "\n\n" + localized("Hint van de gebruiker: \(hint)")
        }
        sessions.archive(id)
        let fresh = try sessions.startSession(worktreeId: old.worktreeId, prompt: prompt, model: task?.model ?? old.model,
                                              mode: old.permissionMode)
        if let freshId = fresh.id { orchestrator?.sessionReplaced(id, by: freshId) }
        detectors[id] = nil
        resolve("stuck:session:\(id)")
        raise(.resumed, .done, subject: "fresh:session:\(id)", title: localized("Fris begonnen: \(old.title)"),
              text: localized("Een nieuwe sessie gaat verder met hetzelfde werk; de wijzigingen staan nog in de worktree."),
              sessionId: fresh.id, goalId: goalId(ofSession: id), worktreeId: old.worktreeId)
        return fresh
    }

    // MARK: Context, quiet, overlap, limits

    func observe(_ usage: ContextUsage, sessionId id: Int64) {
        let subject = "context:session:\(id)"
        guard usage.percentage >= settings.contextPercent else {
            resolve(subject)
            return
        }
        guard let session = sessions.session(id) else { return }
        raise(.contextFull, .info, subject: subject, title: localized("Context \(usage.percentage)%: \(session.title)"),
              text: localized("Bijna vol. Laat de agent samenvatten (/compact) of begin fris; anders vat Claude Code het zelf samen."),
              sessionId: id, goalId: goalId(ofSession: id), worktreeId: session.worktreeId)
    }

    /// Once a minute: agents that have been quiet for long, overlap between goals, the limits, the daily report.
    public func check() async {
        let settings = settings
        let date = now()
        for session in sessions.sessions {
            guard let id = session.id, let runtime = sessions.runtime(id), runtime.turnActive,
                  let last = runtime.lastEventAt ?? runtime.turnStartedAt else { continue }
            let quiet = date.timeIntervalSince(last)
            if quiet >= Double(settings.quietMinutes * 60) {
                raise(.quiet, .info, subject: "quiet:session:\(id):\(Int(runtime.turnStartedAt?.timeIntervalSince1970 ?? 0))",
                      title: localized("Lang stil: \(session.title)"),
                      text: localized("Al \(Int(quiet / 60)) minuten geen teken van leven in deze beurt. Kijk of hij op iets wacht."),
                      sessionId: id, goalId: goalId(ofSession: id), worktreeId: session.worktreeId)
            }
        }
        if settings.reportOverlap { checkOverlap() }
        checkLimits(settings)
        if settings.dailyReport { await dailyReportIfDue(settings) }
        if settings.wake == .everyTenMinutes, sessions.isBusy, runner != nil,
           date.timeIntervalSince(lastWake ?? .distantPast) >= 600 {
            lastWake = date
            await askQuietly()
        }
    }

    /// Two worktrees of different goals that change the same files (decision X; the overlap of fase 5).
    func checkOverlap() {
        guard let monitor = signalMonitor else { return }
        let tasks = (try? database.allTasks()) ?? []
        let goalOf = Dictionary(tasks.compactMap { t in t.worktreeId.map { ($0, t.goalId) } }) { a, _ in a }
        var current: Set<String> = []
        for (_, repo) in monitor.signals {
            for pair in repo.overlaps {
                let (a, b) = (goalOf[pair.first], goalOf[pair.second])
                guard a != nil || b != nil, a != b else { continue }
                let subject = "overlap:\(pair.first)-\(pair.second)"
                current.insert(subject)
                let names = [pair.first, pair.second].map { id in
                    goalOf[id].flatMap { try? database.goal(id: $0) }?.title
                        ?? (try? database.worktree(id: id))?.branch ?? "?"
                }
                let files = pair.files.prefix(3).joined(separator: ", ")
                raise(.overlap, .info, subject: subject, title: localized("Overlap: \(files)"),
                      text: localized("\(names[0]) en \(names[1]) wijzigen dezelfde bestanden. Spreek een volgorde af, of los het op bij mergen."),
                      goalId: a ?? b, worktreeId: pair.first)
            }
        }
        for signal in openSignals where signal.kind == .overlap && !current.contains(signal.subject) {
            resolve(signal.subject)
        }
    }

    /// Gebruik › Bij het limiet: a warning at 80% of the 5-hour limit, once per window.
    func checkLimits(_ settings: SupervisionSettings) {
        guard let limit = sessions.rateLimit, let used = limit.fiveHourUtilization else { return }
        let percent = Int((used * 100).rounded())
        if percent >= settings.limitWarnPercent, limitWarnedFor != limit.fiveHourResetsAt {
            limitWarnedFor = limit.fiveHourResetsAt
            onLimitWarning?(percent)
        }
        // A hold may have lifted: let the queue go.
        sessions.pump()
    }

    /// Near the limit: no new agents from `limitHoldPercent` of the 5-hour limit; above `weekHoldPercent` of the weekly
    /// limit only pinned goals.
    func mayLaunch(_ session: Session) -> Bool {
        guard let limit = sessions.rateLimit else { return true }
        let settings = settings
        if let used = limit.fiveHourUtilization, used * 100 >= Double(settings.limitHoldPercent), !session.cliStarted {
            return false
        }
        if let used = limit.sevenDayUtilization, used * 100 >= Double(settings.weekHoldPercent), let id = session.id {
            let goal = goalId(ofSession: id).flatMap { try? database.goal(id: $0) }
            return goal?.pinned == true
        }
        return true
    }

    func goalId(ofSession id: Int64) -> Int64? {
        if let goal = try? database.goal(sessionId: id) { return goal.id }
        guard let session = sessions.session(id) else { return nil }
        return (try? database.allTasks())?.first { $0.worktreeId == session.worktreeId }?.goalId
    }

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

    /// Every 10 minutes (when chosen): only something to say is kept.
    private func askQuietly() async {
        guard let answer = await send(localized("Kijk mee. Is er iets dat de gebruiker nu moet weten? Zo niet, antwoord dan alleen: Niets.")) else { return }
        let word = answer.text.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)).lowercased()
        // Nothing to say: only its cost is kept (the conversation hides an empty message).
        let text = word == "niets" || word == "nothing" ? "" : answer.text
        _ = try? database.insert(SupervisorMessage(role: .supervisor, text: text, at: now(), costUsd: answer.cost))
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

extension OrchestratorTask {
    /// "1", or "1a" after a split.
    public var label: String { "\(number)\(part ?? "")" }
}
