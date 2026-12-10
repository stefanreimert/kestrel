import SwiftUI
import KestrelCore

// MARK: - Toezicht

/// Toezicht (Main.html, decision X): the signals, the budget per goal and the conversation with Toezicht's own
/// session, then the projects with where their worktrees collide (fase 5).
struct ToezichtView: View {
    var workspace: Workspace

    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                signals
                budgets
                SupervisorChat()
                projects
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        let settings = model.settings.supervision
        let today = model.supervisor?.messages.reduce(0) { $0 + $1.costUsd } ?? 0
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Toezicht").font(.title2.weight(.semibold))
                SignalChip(text: Text("Houdt alles bij"), tint: .signalBlue).fixedSize()
            }
            Text([settings.model.shortName,
                  String(localized: "\(Money.format(today)) vandaag"),
                  settings.wake == .signals ? String(localized: "wordt wakker bij signalen") : String(localized: "kijkt elke 10 minuten")]
                .joined(separator: " · "))
                .font(.callout).foregroundStyle(.secondary)
            Text("Toezicht doet zelf geen werk en verdeelt niets. Het let op budget, vastlopers en botsingen tussen doelen, zet een tak stil als het moet, en meldt het hier.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Signals

    @ViewBuilder private var signals: some View {
        let list = model.supervisor?.signals ?? []
        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Signalen")
            if list.isEmpty {
                Text("Geen signalen. Toezicht meldt zich als een agent vastloopt, een budget opraakt of twee doelen botsen.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(list) { signal in
                SignalRow(signal: signal, workspace: workspace)
            }
        }
    }

    // MARK: Budget per goal

    @ViewBuilder private var budgets: some View {
        let goals = model.orchestrator?.activeGoals ?? []
        if !goals.isEmpty {
            let report = model.costs
            let warn = model.settings.supervision.budgetWarnPercent
            VStack(alignment: .leading, spacing: 10) {
                PanelHeading(title: "Budget per doel")
                ForEach(goals) { goal in
                    let status = report.budgetStatus(goal: goal)
                    let hot = status.percent >= warn
                    Button {
                        if let id = goal.id { model.selection = .goal(id) }
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(goal.title).fontWeight(.medium).lineLimit(1)
                                Text(place(goal)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Text("\(Money.format(status.spentUsd)) van \(Money.format(status.budgetUsd))")
                                    .font(.callout).monospacedDigit()
                                    .foregroundStyle(hot ? Color.signalOrange : Color.secondary)
                            }
                            BudgetBar(fraction: status.fraction, hot: hot)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Text("Geschatte kosten: wat het werk via de API gekost zou hebben.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func place(_ goal: OrchestratorGoal) -> String {
        guard let areaId = model.areaId(of: goal), let area = model.area(id: areaId) else { return "" }
        return workspace.place(projectId: area.projectId, areaId: areaId)
    }

    // MARK: Projects

    @ViewBuilder private var projects: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Projecten")
            if workspace.projects.isEmpty {
                ContentUnavailableView {
                    Label("Nog geen projecten", systemImage: "square.stack.3d.up")
                } description: {
                    Text("Een project is één klant of product, met één of meer repo’s en vaste onderdelen.")
                } actions: {
                    Button("Nieuw project…") { model.showNewProject = true }
                }
            }
            ForEach(workspace.projects) { project in
                projectCard(project)
            }
        }
    }

    private func projectCard(_ branch: ProjectBranch) -> some View {
        let nodes = branch.nodes
        let goals = nodes.filter(\.isGoal).count
        let busy = workspace.busyCount(nodes)
        let waiting = workspace.waiting(projectId: branch.id).count
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3).fill(branch.project.color.tint).frame(width: 10, height: 10)
                    Button(branch.project.name) { model.show(.project(branch.id)) }
                        .buttonStyle(.link)
                        .font(.headline)
                    Spacer()
                    if waiting > 0 {
                        Button(waiting == 1 ? String(localized: "1 wacht op jou") : String(localized: "\(waiting) wachten op jou")) {
                            model.openInbox(workspace.waiting(projectId: branch.id).first?.id)
                        }
                        .controlSize(.small)
                    }
                }
                Text([goals == 1 ? String(localized: "1 doel") : String(localized: "\(goals) doelen"),
                      busy == 1 ? String(localized: "1 agent bezig") : String(localized: "\(busy) agents bezig")]
                    .joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(branch.repoIds, id: \.self) { repoId in
                    if let repo = model.repo(id: repoId) { repoSignals(repo) }
                }
            }
            .padding(12)
        }
    }

    /// "kasboek: 2 conflicten · Bekijken", from the signals of fase 5.
    @ViewBuilder private func repoSignals(_ repo: Repo) -> some View {
        let count = model.signalMonitor?.signals[repo.id ?? -1]?.attentionCount ?? 0
        HStack(spacing: 6) {
            Image(systemName: count > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle")
                .foregroundStyle(count > 0 ? Color.signalOrange : Color.secondary)
            Text(repo.name)
            Text(count == 0 ? String(localized: "geen botsingen") : count == 1 ? String(localized: "1 punt vraagt aandacht")
                 : String(localized: "\(count) punten vragen aandacht"))
                .foregroundStyle(.secondary)
            Spacer()
            Button("Botsingen en mergevolgorde") { model.selection = .orchestrator(repo.id ?? -1) }
                .controlSize(.small)
        }
        .font(.callout)
    }
}

/// A thin bar: blue, orange from the warning level.
struct BudgetBar: View {
    var fraction: Double
    var hot: Bool

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.15))
                Capsule().fill(hot ? Color.signalOrange : Color.signalBlue)
                    .frame(width: proxy.size.width * min(1, max(0, fraction)))
            }
        }
        .frame(height: 5)
        .accessibilityElement()
        .accessibilityValue(Text("\(Int((fraction * 100).rounded()))%"))
    }
}

extension SignalRecord.Tone {
    var tint: Color {
        switch self {
        case .warn: .signalOrange
        case .info: .signalBlue
        case .note: .gray
        case .done: .signalGreen
        }
    }
}

/// One signal: what, why, where, and Toezicht's explanation when it gave one.
struct SignalRow: View {
    var signal: SignalRecord
    var workspace: Workspace

    @Environment(AppModel.self) private var model

    var body: some View {
        let tint = signal.tone.tint
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(tint).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 3) {
                Text(signal.title).fontWeight(.semibold)
                Text(signal.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let explanation = signal.explanation, !explanation.isEmpty {
                    Text(explanation).italic().fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    if let place { Text(place) }
                    Text(signal.createdAt.formatted(date: .omitted, time: .shortened))
                    if !signal.isOpen { Text("afgehandeld") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 6) {
                if let node {
                    Button("Bekijken") { model.reveal(node) }.controlSize(.small)
                }
                if signal.isOpen {
                    Button("Gezien") { model.supervisor?.dismiss(signal) }
                        .controlSize(.small)
                        .help("Haal dit signaal weg; Toezicht meldt het opnieuw als het weer gebeurt")
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(signal.isOpen && signal.tone != .note ? tint.opacity(0.06) : Color.clear, in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(signal.isOpen ? tint.opacity(0.35) : Color(nsColor: .separatorColor)))
        .opacity(signal.isOpen ? 1 : 0.75)
    }

    /// The session, feature or goal it is about.
    private var node: AgentNode? {
        if let id = signal.sessionId, let node = workspace.node(sessionId: id) { return node }
        if let id = signal.worktreeId, let node = workspace.projects.flatMap(\.nodes).first(where: { $0.worktreeId == id }) { return node }
        if let id = signal.goalId { return workspace.node(id: "goal-\(id)") }
        return nil
    }

    private var place: String? {
        node.map { workspace.place(projectId: $0.projectId, areaId: $0.areaId) }
    }
}

// MARK: - The conversation with Toezicht

/// "Vraag Toezicht: waar staan we? wat kost het meest?": Toezicht's own session, with the daily report.
struct SupervisorChat: View {
    @Environment(AppModel.self) private var model
    @State private var draft = ""

    var body: some View {
        let supervisor = model.supervisor
        let messages = (supervisor?.messages ?? []).filter { !$0.text.isEmpty }
        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Vraag Toezicht")
            ForEach(messages) { message in
                bubble(message)
            }
            if supervisor?.isAnswering == true {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Toezicht denkt na…").foregroundStyle(.secondary)
                }
            }
            if let error = supervisor?.lastError {
                Text(error).font(.caption).foregroundStyle(.signalRed)
            }
            HStack {
                TextField("Vraag Toezicht: waar staan we? wat kost het meest?", text: $draft)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(send)
                Button("Vraag", action: send)
                    .buttonStyle(.borderedProminent)
                    .disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty || supervisor?.isAnswering == true)
            }
            Text("Toezicht kijkt mee met \(model.settings.supervision.model.shortName), zonder tools: het leest wat Kestrel weet en doet zelf niets.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func bubble(_ message: SupervisorMessage) -> some View {
        switch message.role {
        case .user:
            Text(message.text)
                .padding(.horizontal, 10).padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .supervisor, .report:
            VStack(alignment: .leading, spacing: 4) {
                if message.role == .report {
                    Text("Dagrapport · \(message.at.formatted(date: .omitted, time: .shortened))")
                        .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                }
                Text(LocalizedStringKey(message.text))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text(Money.format(message.costUsd)).font(.caption2).foregroundStyle(.tertiary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color(nsColor: .separatorColor)))
        }
    }

    private func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let supervisor = model.supervisor, !supervisor.isAnswering else { return }
        draft = ""
        Task { await supervisor.ask(text) }
    }
}

// MARK: - Gepauzeerd

/// A paused session (Kaarten.html, *Gepauzeerd*; decision Y): go on with a hint, as it was, afresh, or look yourself.
struct PausedCard: View {
    var session: Session
    var pause: SessionPause

    @Environment(AppModel.self) private var model
    @State private var hinting = false
    @State private var hint = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Circle().fill(Color.signalOrange).frame(width: 8, height: 8)
                Text("Gepauzeerd").fontWeight(.semibold)
                Text(pause.at.formatted(date: .omitted, time: .shortened)).foregroundStyle(.secondary)
            }
            Text(explanation).fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: 8) {
                Button("Verder met een hint…") { hinting = true }
                    .buttonStyle(.borderedProminent)
                    .popover(isPresented: $hinting, arrowEdge: .bottom) { hintForm }
                Button("Hervatten") { resume(nil) }
                    .help("Gaat verder zonder iets te veranderen; wat intussen binnenkwam gaat mee")
                if pause.reason != .budget {
                    Button("Fris beginnen") { freshStart() }
                        .help("Een nieuwe sessie in dezelfde worktree, met dezelfde opdracht; de wijzigingen blijven staan")
                }
                if pause.reason == .budget, budgetTarget != nil {
                    Button("Budget verhogen…") { raisingBudget = true }
                        .popover(isPresented: $raisingBudget, arrowEdge: .bottom) { budgetForm }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.signalOrange.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.signalOrange.opacity(0.35)))
        .padding(.top, 4)
    }

    @State private var raisingBudget = false
    @State private var newBudget: Double = 0

    private var explanation: String {
        switch pause.reason {
        case .stuck:
            let cost = pause.costUsd.map { " " + String(localized: "Dat kostte \(Money.format($0)).") } ?? ""
            return String(localized: "Toezicht pauzeerde de agent: \(pause.text).") + cost
        case .budget:
            return String(localized: "Toezicht pauzeerde de agent: \(pause.text). Verhoog het budget, of laat hem afronden met een hint.")
        case .user:
            return String(localized: "Je hebt deze agent gepauzeerd. Berichten wachten tot je hem verder laat gaan.")
        }
    }

    private var hintForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Verder met een hint").font(.headline)
            TextField("Wat moet de agent anders doen?", text: $hint, axis: .vertical)
                .lineLimit(3...8)
                .frame(width: 340)
            HStack {
                Spacer()
                Button("Annuleren") { hinting = false }
                Button("Verder") {
                    resume(hint)
                    hinting = false
                }
                .keyboardShortcut(.defaultAction)
                .disabled(hint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(16)
    }

    enum BudgetTarget {
        case feature(Int64)
        case goal(OrchestratorGoal)
    }

    /// The budget that paused it, from Toezicht's open signal: the feature's own, or its goal's.
    private var budgetTarget: BudgetTarget? {
        let spent = (model.supervisor?.openSignals ?? []).filter { $0.kind == .budgetSpent }
        if spent.contains(where: { $0.worktreeId == session.worktreeId }) { return .feature(session.worktreeId) }
        let orchestrator = model.orchestrator
        let goalId = session.id.flatMap { orchestrator?.goal(sessionId: $0)?.id }
            ?? orchestrator?.task(worktreeId: session.worktreeId)?.goalId
        if let goalId, spent.contains(where: { $0.goalId == goalId && $0.worktreeId == nil }),
           let goal = orchestrator?.goals[goalId] {
            return .goal(goal)
        }
        return nil
    }

    private var budgetForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            if case .goal = budgetTarget {
                Text("Budget van dit doel").font(.headline)
                Text("Voor de orchestrator en alle deeltaken samen.").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Budget van deze feature").font(.headline)
            }
            HStack {
                Text(verbatim: "$")
                TextField("Bedrag", value: $newBudget, format: .number.precision(.fractionLength(0...2)))
                    .frame(width: 90)
            }
            HStack {
                Spacer()
                Button("Annuleren") { raisingBudget = false }
                Button("Opslaan") {
                    if newBudget > 0 {
                        switch budgetTarget {
                        case .feature(let id): model.supervisor?.setBudget(newBudget, worktreeId: id)
                        case .goal(let goal): if let id = goal.id { model.supervisor?.setBudget(newBudget, goalId: id) }
                        case nil: break
                        }
                    }
                    raisingBudget = false
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .onAppear {
            let budget: Double = switch budgetTarget {
            case .goal(let goal): model.costs.budget(ofGoal: goal)
            default: model.worktree(id: session.worktreeId).flatMap { model.costs.budget(ofWorktree: $0) } ?? model.settings.featureBudgetUsd
            }
            newBudget = (budget * 1.5).rounded()
        }
    }

    private func resume(_ text: String?) {
        guard let id = session.id else { return }
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        model.supervisor?.resume(sessionId: id, with: text?.isEmpty == true ? nil : text)
    }

    private func freshStart() {
        guard let id = session.id else { return }
        do {
            if let fresh = try model.supervisor?.freshStart(sessionId: id), let freshId = fresh.id {
                model.reload()
                model.selection = .session(freshId)
            }
        } catch {
            model.errorMessage = error.localizedDescription
        }
    }
}
