import SwiftUI
import KestrelCore

/// The goal part of the Orchestrator screen (Orchestrator.html, fase 6): the goals that run in the repo, each with its
/// own orchestrator (PLAN, besluit U), and a field to give another one.
struct OrchestratorGoalSection: View {
    var repo: Repo

    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var draftImages: [PromptImage] = []
    @State private var submitting = false

    private var repoId: Int64 { repo.id ?? -1 }

    var body: some View {
        if let orchestrator = model.orchestrator {
            let goals = orchestrator.goals(repoId: repoId)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(goals) { goal in
                    if let goalId = goal.id {
                        ActiveGoalView(repo: repo, goal: goal, goalId: goalId)
                    }
                }
                newGoal(first: goals.isEmpty)
                    .padding(.top, goals.isEmpty ? 0 : 10)
                if let problem = orchestrator.problem {
                    Banner(style: .warning, text: problem) {
                        Button("Sluiten") { orchestrator.problem = nil }
                    }
                }
            }
        }
    }

    // MARK: No goal

    private func newGoal(first: Bool) -> some View {
        let _ = model.orchestratorSettingsRevision
        let settings = model.orchestratorSettings(repoId: repoId)
        let empty = draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            Text(first ? "Doel" : "Nog een doel").font(.title3.weight(.semibold))
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    PromptEditor(text: $draft, images: $draftImages,
                                 placeholder: "Wat wil je bereiken in deze repo? Bijvoorbeeld: voeg een CSV-export toe aan de orderpagina, met tests.",
                                 height: 64...140)
                    HStack(spacing: 10) {
                        Button("Doel geven") { give() }
                            .buttonStyle(.borderedProminent)
                            .disabled(empty || submitting)
                        if submitting { ProgressView().controlSize(.small) }
                        Text("Orchestrator op \(settings.orchestratorModel.displayName)")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    Text("Een Claude-sessie leest de repo en maakt een plan met deeltaken. Na jouw akkoord start hij per deeltaak een worktree en een sessie, en volgt ze. Hij schrijft zelf geen code, merget niet en ruimt niets op. Elk doel krijgt een eigen orchestrator; ze kunnen tegelijk lopen.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(12)
            }
        }
    }

    private func give() {
        let text = draft
        let images = draftImages
        submitting = true
        Task {
            if await model.giveGoal(repoId: repoId, text: text, images: images) != nil {
                draft = ""
                draftImages = []
            }
            submitting = false
        }
    }
}

/// One running goal: its plan, subtasks with their log, and the messages it wants to send to sessions you started.
struct ActiveGoalView: View {
    var repo: Repo
    var goal: OrchestratorGoal
    var goalId: Int64

    @Environment(AppModel.self) private var model
    @State private var revising = false
    @State private var feedback = ""
    @State private var feedbackImages: [PromptImage] = []
    @State private var confirmStop = false
    @State private var openLogs: Set<Int64> = []
    @State private var openPrompts: Set<Int64> = []
    @State private var editingBudget = false
    @State private var newBudget: Double = 0
    @State private var otherAnswer = ""
    @Environment(\.approvesFromKeyboard) private var approvesFromKeyboard

    var body: some View {
        if let orchestrator = model.orchestrator {
            active(goal, goalId: goalId, orchestrator: orchestrator)
        }
    }

    private var heading: some View {
        Text("Doel").font(.title3.weight(.semibold))
    }

    // MARK: Active goal

    private func active(_ goal: OrchestratorGoal, goalId: Int64, orchestrator: Orchestrator) -> some View {
        let tasks = orchestrator.tasks(goalId: goalId)
        let planned = tasks.filter { $0.status == .planned }
        let starting = orchestrator.startingGoals.contains(goalId)
        return VStack(alignment: .leading, spacing: 10) {
            // The buttons go under the heading when they do not fit beside it.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    heading
                    SignalChip(text: Text(goal.status.displayName), tint: goal.status.tint)
                    Spacer(minLength: 12)
                    goalButtons(goal)
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        heading
                        SignalChip(text: Text(goal.status.displayName), tint: goal.status.tint)
                    }
                    goalButtons(goal)
                }
            }
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    Text(goal.text)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(metaLine(goal, goalId: goalId, orchestrator: orchestrator))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(12)
            }
            if starting || goal.status == .planning {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(starting ? "De worktree van de orchestrator wordt klaargezet…"
                         : planned.isEmpty ? "De orchestrator leest de repo en maakt een plan…" : "De orchestrator past het plan aan…")
                        .foregroundStyle(.secondary)
                }
            }
            if let request = goal.budgetRequest {
                budgetCard(goal, request: request, goalId: goalId, orchestrator: orchestrator)
            }
            if goal.status == .awaitingApproval, !planned.isEmpty {
                planCard(goal, goalId: goalId, planned: planned, orchestrator: orchestrator)
            }
            let cards = orchestrator.cards(repoId: repo.id ?? -1).filter { $0.goalId == goalId }
            ForEach(cards) { card in
                // ⌘↩ sends the first message, unless a plan waits.
                messageCard(card, orchestrator: orchestrator,
                            primary: approvesFromKeyboard && card.id == cards.first?.id && goal.status != .awaitingApproval)
            }
            let shown = goal.status == .running ? tasks : tasks.filter { $0.status != .planned }
            if !shown.isEmpty {
                taskList(shown, orchestrator: orchestrator)
            }
        }
        .confirmationDialog("Doel stoppen?", isPresented: $confirmStop) {
            Button("Doel stoppen", role: .destructive) { orchestrator.stopGoal(goalId: goalId) }
        } message: {
            Text("De orchestrator stopt. De sessies van de deeltaken blijven als gewone sessies; worktrees en branches blijven bestaan.")
        }
    }

    private func goalButtons(_ goal: OrchestratorGoal) -> some View {
        HStack(spacing: 8) {
            if let sessionId = goal.sessionId {
                Button("Gesprek openen") { model.selection = .session(sessionId) }
                    .help("Het gesprek van de orchestrator; je kunt hem daar ook zelf een bericht sturen")
            }
            if goal.status == .running, let supervisor = model.supervisor {
                if paused(goal) {
                    Button("Hervatten") { supervisor.resume(goalId: goalId) }
                        .help("De gepauzeerde sessies van dit doel gaan verder")
                } else {
                    Button("Pauzeren") { supervisor.pause(goalId: goalId) }
                        .help("De orchestrator en de deeltaken stoppen na hun huidige stap; niets gaat verloren")
                }
            }
            Button("Doel stoppen…", role: .destructive) { confirmStop = true }
        }
        .fixedSize()
    }

    /// Whether a session of the goal is paused (by the user or by Toezicht).
    private func paused(_ goal: OrchestratorGoal) -> Bool {
        let ids = [goal.sessionId] + (model.orchestrator?.tasks(goalId: goalId).map(\.sessionId) ?? [])
        return ids.compactMap { $0 }.contains { model.session(id: $0)?.pause != nil }
    }

    /// "Orchestrator op Sonnet 5.5 · $0,40 van $25 · 48k tokens · context 21%".
    private func metaLine(_ goal: OrchestratorGoal, goalId: Int64, orchestrator: Orchestrator) -> String {
        var parts: [String] = []
        let session = goal.sessionId.flatMap { model.session(id: $0) }
        if let session { parts.append(String(localized: "Orchestrator op \(session.model.displayName)")) }
        let budget = model.costs.budgetStatus(goal: goal)
        parts.append(String(localized: "\(Money.format(budget.spentUsd)) van \(Money.format(budget.budgetUsd)) (geschat)"))
        let usage = orchestrator.usage(goalId: goalId)
        let tokens = usage.input + usage.output + usage.cacheRead + usage.cacheCreation
        if tokens > 0 { parts.append(String(localized: "\(Format.tokens(tokens)) tokens")) }
        if let usage = goal.sessionId.flatMap({ model.sessions?.runtime($0)?.contextUsage }) {
            parts.append(String(localized: "context \(usage.percentage)% van \(Format.tokens(usage.maxTokens))"))
        } else if let session, let used = session.contextTokens, used > 0 {
            if let window = session.contextWindow, window > 0 {
                parts.append(String(localized: "context \(Int((Double(used) / Double(window) * 100).rounded()))%"))
            } else {
                parts.append(String(localized: "context \(Format.tokens(used))"))
            }
        }
        parts.append(String(localized: "gestart \(goal.createdAt.formatted(date: .omitted, time: .shortened))"))
        return parts.joined(separator: " · ")
    }

    // MARK: Plan card

    private func planCard(_ goal: OrchestratorGoal, goalId: Int64, planned: [OrchestratorTask], orchestrator: Orchestrator) -> some View {
        let empty = feedback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("Plan").font(.headline)
                    SignalChip(text: Text("Wacht op je akkoord"), tint: .signalOrange)
                }
                if let summary = goal.planSummary, !summary.isEmpty {
                    Text(summary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                planTable(planned)
                let plannedSum = planned.compactMap(\.budgetUsd).reduce(0, +)
                let budget = model.costs.budget(ofGoal: goal)
                if plannedSum > 0 {
                    Text(plannedSum <= budget
                         ? String(localized: "Samen \(Money.format(plannedSum)) van \(Money.format(budget)). \(Money.format(budget - plannedSum)) blijft over voor de orchestrator, hulpagents en herkansingen.")
                         : String(localized: "Samen \(Money.format(plannedSum)), meer dan het budget van \(Money.format(budget))."))
                        .font(.callout)
                        .foregroundStyle(plannedSum <= budget ? Color.secondary : Color.signalOrange)
                }
                Text("Deeltaken met dezelfde stap lopen tegelijk. Klik op een deeltaak voor de volledige opdracht.")
                    .font(.caption).foregroundStyle(.secondary)
                if let question = goal.planQuestion {
                    planQuestion(question, orchestrator: orchestrator)
                }
                if let reason = goal.modelReason, !reason.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Waarom deze modellen").font(.callout.weight(.semibold))
                        Text(reason).font(.callout).foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 6) {
                    Text("Budget").font(.callout.weight(.semibold))
                    Text(Money.format(budget)).font(.callout.monospacedDigit())
                    Text("voor het hele doel").font(.callout).foregroundStyle(.secondary)
                    budgetButton(goal, label: "Wijzigen")
                }
                Text("Geschatte kosten. Toezicht meldt zich bij \(model.settings.supervision.budgetWarnPercent)%.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button {
                        revising = false
                        orchestrator.approvePlan(goalId: goalId)
                    } label: {
                        HStack(spacing: 6) {
                            Text("Akkoord")
                            if approvesFromKeyboard { Text(verbatim: "⌘↩").opacity(0.7) }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(approvesFromKeyboard ? .approve : nil)
                    Button("Aanpassen…") { revising.toggle() }
                    Button("Afwijzen", role: .destructive) { orchestrator.rejectPlan(goalId: goalId) }
                        .help("Het doel stopt; er is nog niets gestart")
                }
                if revising {
                    Divider()
                    PromptEditor(text: $feedback, images: $feedbackImages,
                                 placeholder: "Wat moet anders? Bijvoorbeeld: sla de documentatie over.", height: 48...110)
                    Button("Terugsturen") {
                        orchestrator.revisePlan(goalId: goalId, feedback: feedback, images: feedbackImages)
                        feedback = ""
                        feedbackImages = []
                        revising = false
                    }
                    .disabled(empty)
                }
            }
            .padding(12)
        }
        .overlay(alignment: .leading) { accent(.accentColor) }
    }

    /// Feature, model, budget and start: one row per subtask, its parts under it (↳).
    private func planTable(_ planned: [OrchestratorTask]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text("Feature").frame(maxWidth: .infinity, alignment: .leading)
                Text("Model").frame(width: 58, alignment: .leading)
                Text("Budget").frame(width: 54, alignment: .trailing)
                Text("Start").frame(width: 76, alignment: .leading)
            }
            .font(.caption).foregroundStyle(.secondary)
            .padding(.leading, 20)
            Divider()
            ForEach(planned) { task in
                DisclosureGroup(isExpanded: member(task.id, of: $openPrompts)) {
                    Text(task.prompt)
                        .font(.callout)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 4)
                } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Group {
                            if let part = task.part {
                                Text(verbatim: "↳ \(task.title) (\(task.number)\(part))")
                            } else {
                                Text(verbatim: "\(task.number). \(task.title)")
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(task.model?.shortName ?? "—").frame(width: 58, alignment: .leading)
                        Text(task.budgetUsd.map { Money.format($0) } ?? "—").monospacedDigit().frame(width: 54, alignment: .trailing)
                        Text(task.step <= 1 ? "—" : String(localized: "na stap \(task.step - 1)"))
                            .foregroundStyle(.secondary).frame(width: 76, alignment: .leading)
                    }
                    .padding(.leading, task.part == nil ? 0 : 12)
                }
            }
        }
    }

    /// "Eén vraag voordat ik begin": the options, the recommended one marked, or a different answer.
    private func planQuestion(_ question: PlanQuestion, orchestrator: Orchestrator) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Eén vraag voordat ik begin").font(.callout.weight(.semibold))
            Text(question.question).fixedSize(horizontal: false, vertical: true)
            ForEach(Array(question.options.enumerated()), id: \.offset) { index, option in
                Button {
                    orchestrator.answerPlanQuestion(goalId: goalId, answer: option)
                } label: {
                    HStack(spacing: 6) {
                        Text(option).multilineTextAlignment(.leading)
                        if index == question.recommended { Text("(aanbevolen)").foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.bordered)
            }
            HStack {
                TextField("Of schrijf iets anders…", text: $otherAnswer)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(answerOther)
                Button("Antwoorden", action: answerOther)
                    .disabled(otherAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(10)
        .background(Color.signalOrange.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
    }

    private func answerOther() {
        let text = otherAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        model.orchestrator?.answerPlanQuestion(goalId: goalId, answer: text)
        otherAnswer = ""
    }

    /// *Wijzigen*: a new budget for the whole goal.
    private func budgetButton(_ goal: OrchestratorGoal, label: LocalizedStringKey) -> some View {
        Button(label) {
            newBudget = model.costs.budget(ofGoal: goal)
            editingBudget = true
        }
        .controlSize(.small)
        .popover(isPresented: $editingBudget, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Budget van dit doel").font(.headline)
                HStack {
                    Text(verbatim: "$")
                    TextField("Bedrag", value: $newBudget, format: .number.precision(.fractionLength(0...2)))
                        .frame(width: 90)
                }
                Text("Geschatte dollars, voor de orchestrator en alle deeltaken samen.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Spacer()
                    Button("Annuleren") { editingBudget = false }
                    Button("Opslaan") {
                        if newBudget > 0 { model.supervisor?.setBudget(newBudget, goalId: goalId) }
                        editingBudget = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
            .padding(16)
        }
    }

    // MARK: Budget card

    /// The orchestrator asks for more (`request_budget`): raise it, or let it finish within the budget.
    private func budgetCard(_ goal: OrchestratorGoal, request: BudgetRequest, goalId: Int64, orchestrator: Orchestrator) -> some View {
        let status = model.costs.budgetStatus(goal: goal)
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Budget").font(.headline)
                    SignalChip(text: Text("Wacht op jou"), tint: .signalOrange)
                }
                Text("De orchestrator vraagt het budget te verhogen naar \(Money.format(request.amountUsd)).")
                    .fixedSize(horizontal: false, vertical: true)
                if !request.reason.isEmpty {
                    Text(request.reason).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Nu \(Money.format(status.spentUsd)) van \(Money.format(status.budgetUsd)) (geschat)")
                        .font(.callout).monospacedDigit()
                    BudgetBar(fraction: status.fraction, hot: status.percent >= model.settings.supervision.budgetWarnPercent)
                        .frame(maxWidth: 280)
                }
                HStack(spacing: 8) {
                    Button("Budget naar \(Money.format(request.amountUsd))") {
                        model.supervisor?.setBudget(request.amountUsd, goalId: goalId)
                    }
                    .buttonStyle(.borderedProminent)
                    Button("Afronden binnen \(Money.format(status.budgetUsd))") { orchestrator.declineBudget(goalId: goalId) }
                        .help("De orchestrator maakt af wat kan binnen het huidige budget, en zegt wat blijft liggen")
                    budgetButton(goal, label: "Ander bedrag…")
                }
            }
            .padding(12)
        }
        .overlay(alignment: .leading) { accent(.signalOrange) }
    }

    // MARK: Message cards

    private func messageCard(_ card: MessageCard, orchestrator: Orchestrator, primary: Bool) -> some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Bericht aan \(card.branch)").font(.headline)
                        Text("jouw sessie, gaat pas na akkoord").font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Bericht aan \(card.branch)").font(.headline)
                }
                if let reason = card.reason, !reason.isEmpty {
                    Text("Waarom: \(reason)").font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(card.text)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
                HStack(spacing: 8) {
                    Button {
                        orchestrator.approveCard(card.id)
                    } label: {
                        HStack(spacing: 6) {
                            Text("Doorsturen")
                            if primary { Text(verbatim: "⌘↩").opacity(0.7) }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(primary ? .approve : nil)
                        .help("Naar de schrijvende sessie van de worktree, of een nieuwe sessie als die er niet is")
                    Button("Niet sturen") { orchestrator.dismissCard(card.id) }
                }
            }
            .padding(12)
        }
        .overlay(alignment: .leading) { accent(.signalOrange) }
    }

    private func accent(_ color: Color) -> some View {
        UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 10)
            .fill(color)
            .frame(width: 3)
    }

    // MARK: Subtasks

    private func taskList(_ tasks: [OrchestratorTask], orchestrator: Orchestrator) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("Deeltaken").font(.title3.weight(.semibold))
                Text("elke deeltaak een eigen worktree en sessie").font(.callout).foregroundStyle(.secondary)
            }
            Card {
                ForEach(Array(tasks.enumerated()), id: \.element.id) { index, task in
                    if index > 0 { Divider() }
                    taskRow(task, orchestrator: orchestrator)
                }
            }
            Text("De orchestrator leest en beslist; de sessies schrijven de code. Vragen en approvals van de sessies komen bij jou, zoals altijd.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func taskRow(_ task: OrchestratorTask, orchestrator: Orchestrator) -> some View {
        let session = task.sessionId.flatMap { model.session(id: $0) }
        let worktree = task.worktreeId.flatMap { model.worktree(id: $0) }
        let busy = task.id.map { orchestrator.busyTasks.contains($0) } ?? false
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(verbatim: task.label)
                    .font(.headline.monospacedDigit())
                    .frame(minWidth: 16, alignment: .trailing)
                VStack(alignment: .leading, spacing: 3) {
                    Text(task.title).fontWeight(.medium)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 6) {
                        if let worktree, let id = worktree.id {
                            Button(worktree.branch) { model.selection = .worktree(id) }
                                .buttonStyle(.link)
                                .font(.caption.monospaced())
                        } else if task.worktreeId != nil {
                            Text("worktree opgeruimd")
                        } else {
                            Text("nog geen worktree")
                        }
                        if let number = worktree?.prNumber { Text("PR #\(number)") }
                        Text("stap \(task.step)")
                        if let model = task.model { Text(model.shortName) }
                        costText(task)
                    }
                    .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if busy { ProgressView().controlSize(.small) }
                SignalChip(text: Text(task.displayStatus(session: session)), tint: tint(task, session: session))
                    .fixedSize()
                if let sessionId = session?.id {
                    Button("Sessie openen") { model.selection = .session(sessionId) }
                        .controlSize(.small)
                }
            }
            if !task.log.isEmpty {
                DisclosureGroup(isExpanded: member(task.id, of: $openLogs)) {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(Array(task.log.enumerated()), id: \.offset) { _, entry in
                            logLine(entry)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 2)
                } label: {
                    if let last = task.log.last, !openLogs.contains(task.id ?? -1) {
                        logLine(last)
                    } else {
                        Text("Logboek").font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.leading, 26)
            }
        }
        .padding(10)
    }

    /// "$6,10 van $10", orange from the warning level.
    @ViewBuilder private func costText(_ task: OrchestratorTask) -> some View {
        let spent = model.costs.task(task)
        if let budget = task.budgetUsd, budget > 0 {
            Text("\(Money.format(spent)) van \(Money.format(budget))")
                .monospacedDigit()
                .foregroundStyle(spent / budget * 100 >= Double(model.settings.supervision.budgetWarnPercent) ? Color.signalOrange : Color.secondary)
        } else if spent > 0 {
            Text(Money.format(spent)).monospacedDigit()
        }
    }

    private func logLine(_ entry: TaskLogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(entry.at.formatted(date: .omitted, time: .shortened)).monospacedDigit()
            if let reason = entry.reason {
                Text("\(entry.action) · \(Text(reason).italic())")
            } else {
                Text(entry.action)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(3)
        .textSelection(.enabled)
    }

    private func tint(_ task: OrchestratorTask, session: Session?) -> Color {
        switch task.status {
        case .planned, .stopped: .gray
        case .done: .signalGreen
        case .started: session?.status.tint ?? .signalBlue
        }
    }

    private func member(_ id: Int64?, of set: Binding<Set<Int64>>) -> Binding<Bool> {
        Binding(get: { id.map { set.wrappedValue.contains($0) } ?? false }, set: { open in
            guard let id else { return }
            if open { set.wrappedValue.insert(id) } else { set.wrappedValue.remove(id) }
        })
    }
}

/// The orchestrator's part of the side panel: its model and earlier goals.
struct OrchestratorPanel: View {
    var repo: Repo

    @Environment(AppModel.self) private var model

    var body: some View {
        let repoId = repo.id ?? -1
        let _ = model.orchestratorSettingsRevision
        let settings = model.orchestratorSettings(repoId: repoId)
        // Read the goals so the history redraws when one ends.
        let _ = model.orchestrator?.goals(repoId: repoId)
        let history = Array(model.orchestrator?.history(repoId: repoId).prefix(3) ?? [])
        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Orchestrator")
            Picker("Model", selection: Binding(get: { settings.orchestratorModel }, set: { value in
                var copy = settings
                copy.orchestratorModel = value
                model.save(copy)
            })) {
                ForEach(ModelChoice.allCases) { choice in
                    Text(choice.displayName).tag(choice)
                }
            }
            Text("Telt mee in het maximum aantal sessies tegelijk, net als de sessies die hij start. Tussen gebeurtenissen staat hij stil. Een ander model geldt vanaf het volgende doel.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !history.isEmpty {
                PanelHeading(title: "Eerdere doelen").padding(.top, 6)
                ForEach(history) { goal in
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(goal.title).fontWeight(.medium).lineLimit(1)
                            SignalChip(text: Text(goal.status.displayName), tint: goal.status.tint).fixedSize()
                        }
                        Text(goal.summary.flatMap { $0.isEmpty ? nil : $0 }
                             ?? (goal.endedAt ?? goal.createdAt).formatted(date: .abbreviated, time: .shortened))
                            .font(.caption).foregroundStyle(.secondary)
                            .lineLimit(3)
                            .textSelection(.enabled)
                    }
                }
            }
        }
    }
}

extension GoalStatus {
    var tint: Color {
        switch self {
        case .planning: .signalBlue
        case .awaitingApproval: .signalOrange
        case .running: .signalGreen
        case .done: .signalGreen
        case .stopped: .gray
        }
    }
}
