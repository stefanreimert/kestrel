import SwiftUI
import KestrelCore

/// The project chat (Besluiten, *Projectchat*): what a click on a project shows.
/// Questions about the code, answered by a Claude that only reads it; a proposal for an agent as a card that starts
/// nothing until you click *Starten*, a message for an agent as a card that goes only with *Versturen*, and a card for
/// what it wants to do with a connection.
struct ProjectChatView: View {
    var project: Project

    @Environment(AppModel.self) private var model
    /// Model and effort before the chat has a session; after that the session's own.
    @State private var newModel: ModelChoice?
    @State private var newEffort: EffortLevel?
    /// A waiting message you took back; the composer puts it in its field.
    @State private var withdrawn: UserMessage?
    /// The repo's branch and how far it is behind its default branch on origin.
    @State private var checkout: (branch: String?, behind: Int, compareRef: String)?
    /// Whether the repo's folder is as you trusted it: without that nothing the repo brings along runs in the chat.
    @State private var trust: TrustState?

    private var projectId: Int64 { project.id ?? -1 }
    private var repos: [Repo] { model.repos(projectId: projectId) }
    /// The chat runs in the folder of the project's first repo.
    private var repo: Repo? { repos.first }
    private var session: Session? { model.projectChatSession(projectId: projectId) }
    private var runtime: SessionRuntime? { session.flatMap { $0.id }.flatMap { model.sessions?.runtime($0) } }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 10)
            Divider()
            ProjectRunBar(projectId: projectId)
            if let repo, let trust, trust != .trusted {
                UntrustedChatBar(repo: repo, state: trust)
                    .padding(.horizontal, 20)
                    .padding(.top, 10)
                    // Its text wraps: at the smallest width it would be taller than the window, and push that apart.
                    .frame(minHeight: 0)
            }
            if let session, let runtime {
                ConversationView(runtime: runtime, session: session, worktreePath: repo?.path ?? "",
                                 toolRow: cardRow, onWithdrawn: { withdrawn = $0 })
            } else {
                emptyState
            }
            if repo != nil {
                ChatComposer(project: project, session: session, runtime: runtime,
                             model: session?.model ?? newModel ?? model.settings.preferences.featureModel,
                             effort: session == nil ? newEffort : session?.effort,
                             holdsShortcut: latestOpenCard == nil && runtime?.pending.isEmpty != false, withdrawn: $withdrawn,
                             setModel: { choice in
                                 if let id = session?.id { model.sessions?.setModel(choice, for: id) } else { newModel = choice }
                             },
                             setEffort: { level in
                                 if let id = session?.id { model.sessions?.setEffort(level, for: id) } else { newEffort = level }
                             })
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
        .onAppear {
            if let id = session?.id { model.sessions?.prepare(id) }
            model.reloadProposals()
        }
        .task(id: repo?.id) { await readCheckout() }
        .onChange(of: model.projectRuns[repo?.id ?? -1]?.update) {
            // *Project draaien* may have moved the folder on.
            readTrust()
            Task { await readCheckout() }
        }
        .onChange(of: repo, initial: true) { readTrust() }
        .onChange(of: runtime?.turnActive) { readTrust() }
    }

    // MARK: Header

    /// In a narrow window the badge goes, so the buttons keep their full titles.
    private var header: some View {
        ViewThatFits(in: .horizontal) {
            header(showsBadge: true)
            header(showsBadge: false)
        }
    }

    private func header(showsBadge: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            RoundedRectangle(cornerRadius: 3).fill(project.color.tint).frame(width: 12, height: 12)
            Text(project.name)
                .font(.title2.weight(.semibold))
                .lineLimit(1)
            Text("projectchat")
                .font(.callout)
                .foregroundStyle(.secondary)
            if showsBadge {
                Text("verandert niets zonder jou")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.signalGreen)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Color.signalGreen.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                    .fixedSize()
                    .help("Claude leest de code, git en GitHub. Een commando dat meer doet dan lezen vraagt hij je elke keer; wat hij op GitHub en met je koppelingen doet, per actie. Bestanden bewerken kan hij niet: bouwen doet een agent, en die start of krijgt een bericht pas als jij klikt.")
            }
            Spacer(minLength: 8)
            if let cost {
                Text("\(Money.format(cost)) geschat")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .help("Geschatte API-kosten van dit gesprek; ze tellen mee bij het project in Gebruik")
            }
            Group {
                if runtime?.turnActive == true, let id = session?.id {
                    Button("Onderbreken") { model.sessions?.interrupt(id) }
                        .help("Onderbreek het antwoord; je typt direct verder")
                }
                Button("Nieuw gesprek") { model.startOverProjectChat(projectId: projectId) }
                    .disabled(session == nil)
                    .help("Begin opnieuw; dit gesprek gaat naar het archief")
                Button("Project-overzicht") { model.showProjectOverview(projectId) }
            }
            .fixedSize()
        }
    }

    private var cost: Double? {
        guard let id = session?.id else { return nil }
        let value = model.costs.session(id)
        // Below half a cent it would read "$0,00".
        return value >= 0.005 ? value : nil
    }

    // MARK: Empty

    private var emptyState: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Wat wil je weten over \(project.name)?")
                        .font(.title2.weight(.semibold))
                    Text("Stel een vraag over de code, of vertel wat je wilt gaan doen. Claude leest mee in je repo en verandert niets zonder het je te vragen.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if repo == nil {
                    Text("Dit project heeft nog geen repo. Voeg er een toe in het project-overzicht.")
                        .foregroundStyle(.secondary)
                } else {
                    FlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(suggestions, id: \.self) { text in
                            Button(text) { send(text) }
                                .buttonStyle(.bordered)
                        }
                    }
                    howItWorks
                }
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var suggestions: [String] {
        let general = [
            String(localized: "Hoe is dit project opgebouwd?"),
            String(localized: "Wat is er deze week veranderd?"),
            String(localized: "Waar staan de tests?"),
        ]
        // With agents, the question the chat can answer best comes first (Besluiten, *Projectchat ziet de agents*).
        return hasAgents ? [String(localized: "Hoe staan de agents ervoor?")] + general.dropLast() : general
    }

    private var hasAgents: Bool {
        repos.contains { !(model.worktrees[$0.id ?? -1] ?? []).isEmpty }
    }

    private var howItWorks: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                if let repo {
                    Text(folderLine(repo)).font(.callout)
                }
                step(1, "Een vraag kost geen worktree en geen branch. Claude leest de code, kijkt in git en leest issues en pull requests op GitHub. Hij ziet ook hoe je agents ervoor staan. Een commando dat meer doet dan lezen, zoals iets starten of installeren, vraagt hij je elke keer: het draait in je eigen map.")
                step(2, "Op GitHub en met je koppelingen, zoals Jira, Gmail of een browser, werkt hij net als in de terminal. Uit een koppeling lezen vraagt hij één keer per project. Wil hij iets veranderen, versturen of in een bestand opslaan, dan vraagt hij dat per actie, tot je Altijd toestaan kiest.")
                step(3, "Wil je iets bouwen, dan zet Claude een voorstel voor een agent in de chat: een naam en een opdracht, die je nog kunt aanpassen.")
                step(4, "Klik op Starten: Kestrel maakt de worktree, branch en poort en start de agent met die opdracht. Je ziet hem links onder het project.")
                step(5, "Wil je een agent iets laten weten, vraag het hier. Claude zet het bericht klaar op een kaart en de agent krijgt het als jij op Versturen klikt.")
            }
            .padding(14)
        }
    }

    private func folderLine(_ repo: Repo) -> String {
        let folder = PathFormatting.abbreviate(repo.path)
        guard let checkout, let branch = checkout.branch else {
            return String(localized: "Claude leest je map \(folder) zoals hij nu is.")
        }
        if checkout.behind > 0 {
            return String(localized: "Claude leest je map \(folder) zoals hij nu is: op \(branch), \(checkout.behind) commits achter op \(checkout.compareRef).")
        }
        return String(localized: "Claude leest je map \(folder) zoals hij nu is: op \(branch).")
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: "\(number)")
                .font(.caption.weight(.semibold))
                .frame(width: 18, height: 18)
                .background(Color.secondary.opacity(0.15), in: Circle())
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func readCheckout() async {
        guard let repo, let git = model.git else { return }
        let compareRef = "origin/\(repo.defaultBranch)"
        let branch = (try? await git.listWorktrees(repo.url))?.first?.branch
        let behind = (try? await git.status(repo.url, compareRef: compareRef))?.behind ?? 0
        checkout = (branch, behind, compareRef)
    }

    private func readTrust() {
        trust = repo.map { TrustScanner().trustState(of: $0, at: $0.url) }
    }

    private func send(_ text: String) {
        let choice = newModel ?? model.settings.preferences.featureModel
        Task { await model.sendToProjectChat(UserMessage(text: text), projectId: projectId, model: choice, effort: newEffort) }
    }

    // MARK: Cards

    /// The card in place of a `propose_agent` or `send_to_agent` call that Kestrel kept.
    private func cardRow(_ call: ToolCall) -> AnyView? {
        switch call.name {
        case "mcp__\(AgentHost.serverName)__\(ProjectChat.proposeTool)":
            guard let proposal = model.proposals[call.id] else { return nil }
            return AnyView(ProposalCard(proposal: proposal, projectId: projectId, isLatestOpen: call.id == latestOpenCard))
        case "mcp__\(AgentHost.serverName)__\(ProjectChat.sendTool)":
            guard let message = model.agentMessages[call.id] else { return nil }
            return AnyView(AgentMessageCard(message: message, isLatestOpen: call.id == latestOpenCard))
        case "mcp__\(AgentHost.serverName)__\(ProjectChat.runTool)":
            guard call.result != nil, !call.isError, let repo = ProjectChat.repo(named: call.input["repo"]?.string, among: repos) else { return nil }
            return AnyView(ProjectRunCard(repo: repo))
        default:
            return nil
        }
    }

    /// The newest open card of this chat: its *Starten* or *Versturen* answers ⌘↩.
    private var latestOpenCard: String? {
        // What the chat waits for itself goes first.
        guard let id = session?.id, runtime?.pending.isEmpty != false else { return nil }
        let proposals = model.proposals.values.filter { $0.sessionId == id && $0.state == .open }
            .map { (id: $0.toolUseId, at: $0.createdAt) }
        let messages = model.agentMessages.values.filter { $0.sessionId == id && $0.state == .open }
            .map { (id: $0.toolUseId, at: $0.createdAt) }
        return (proposals + messages).max { $0.at < $1.at }?.id
    }
}

// MARK: - Composer

/// The message field of the chat: ">", the text, model and effort, and *Sturen*.
private struct ChatComposer: View {
    var project: Project
    var session: Session?
    var runtime: SessionRuntime?
    var model: ModelChoice
    var effort: EffortLevel?
    /// ⌘↩ sends, unless a card waits for you.
    var holdsShortcut: Bool
    /// A waiting message you took back (*Intrekken*): it comes back in the field.
    @Binding var withdrawn: UserMessage?
    var setModel: (ModelChoice) -> Void
    var setEffort: (EffortLevel?) -> Void

    @Environment(AppModel.self) private var app
    @State private var draft = ""
    @State private var images: [PromptImage] = []
    @State private var problem: String?
    @State private var sending = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                Text(verbatim: ">")
                    .font(.body.monospaced().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 3)
                VStack(alignment: .leading, spacing: 6) {
                    if !images.isEmpty { AttachmentStrip(images: $images) }
                    PromptTextView(text: $draft, acceptsImages: true, submitsOnReturn: true, maxLines: 8,
                                   focusOnAppear: true, onImages: attach, onSubmit: send)
                        .padding(.horizontal, -5)
                        .overlay(alignment: .topLeading) {
                            if draft.isEmpty {
                                Text(placeholder)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .allowsHitTesting(false)
                            }
                        }
                }
                .help(promptAttachmentHelp)
                ModelEffortMenu(model: model, effort: effort, setModel: setModel, setEffort: setEffort,
                                note: "Geldt voor deze chat. Een agent die je start, kies je op zijn kaart.")
                    .controlSize(.small)
                Button("Sturen", action: send)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!canSend)
                    .keyboardShortcut(holdsShortcut ? .approve : nil)
                    .help("Versturen (↩ of ⌘↩; ⌥↩ voor een nieuwe regel)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
            if let problem { AttachmentProblem(text: problem) }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .onChange(of: draft) { problem = nil }
        .onChange(of: images) { problem = nil }
        .onChange(of: withdrawn, initial: true) {
            guard let message = withdrawn else { return }
            withdrawn = nil
            restore(message, into: $draft, images: $images)
        }
    }

    private var placeholder: String {
        if let runtime, runtime.turnActive {
            return runtime.takesMessagesDuringTurn
                ? String(localized: "Typ gerust verder; Claude leest het bij de volgende stap…")
                : String(localized: "Typ alvast verder; het bericht gaat mee na dit antwoord…")
        }
        return String(localized: "Vraag iets over \(project.name), of vertel wat je wilt gaan doen")
    }

    private var canSend: Bool {
        !sending && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty)
    }

    private func send() {
        guard canSend, let projectId = project.id else { return }
        let message = UserMessage(text: draft, images: images)
        sending = true
        Task {
            if await app.sendToProjectChat(message, projectId: projectId, model: model, effort: effort) {
                draft = ""
                images = []
            }
            sending = false
        }
    }

    private func attach(_ inputs: [PromptImageInput]) {
        Task { problem = await attachImages(inputs, to: $images) }
    }
}

// MARK: - Proposal card

/// A proposal for an agent: open, you can change name, assignment, base, model and effort and start it; started, it
/// shows the agent; put aside, one line.
private struct ProposalCard: View {
    var proposal: AgentProposal
    var projectId: Int64
    var isLatestOpen: Bool

    var body: some View {
        switch proposal.state {
        case .open: OpenProposal(proposal: proposal, projectId: projectId, isLatestOpen: isLatestOpen)
        case .started: StartedProposal(proposal: proposal)
        case .dismissed: DismissedProposal(proposal: proposal)
        }
    }
}

private struct OpenProposal: View {
    var proposal: AgentProposal
    var projectId: Int64
    var isLatestOpen: Bool

    @Environment(AppModel.self) private var model
    @State private var name: String
    @State private var prompt: String
    @State private var repoId: Int64?
    /// Nil = the repo's default start point.
    @State private var base: String?
    @State private var agentModel: ModelChoice?
    @State private var effort: EffortLevel?
    @State private var bases: [String] = []

    init(proposal: AgentProposal, projectId: Int64, isLatestOpen: Bool) {
        self.proposal = proposal
        self.projectId = projectId
        self.isLatestOpen = isLatestOpen
        _name = State(initialValue: proposal.name)
        _prompt = State(initialValue: proposal.prompt)
        _repoId = State(initialValue: proposal.repoId)
        _base = State(initialValue: proposal.base)
        _agentModel = State(initialValue: proposal.model)
        _effort = State(initialValue: proposal.effort)
    }

    private var repos: [Repo] { model.repos(projectId: projectId) }
    private var repo: Repo? { repos.first { $0.id == repoId } ?? repos.first }
    private var starting: Bool { model.startingProposals.contains(proposal.toolUseId) }
    private var chosenModel: ModelChoice { agentModel ?? model.settings.preferences.featureModel }
    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedPrompt: String { prompt.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var branch: String {
        BranchName.conventional(from: trimmedName.isEmpty ? trimmedPrompt : trimmedName, message: trimmedPrompt)
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "sparkles").foregroundStyle(Color.accentColor)
                    Text("Voorstel voor een agent").font(.headline)
                    Text("start pas als jij op Starten klikt").font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Naam").font(.caption).foregroundStyle(.secondary)
                    TextField("Naam", text: $name, prompt: Text("Naam van de agent"))
                        .textFieldStyle(.roundedBorder)
                        .labelsHidden()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("Opdracht, het eerste bericht van de agent").font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $prompt)
                        .font(.callout)
                        .frame(minHeight: 90, maxHeight: 220)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                }
                HStack(spacing: 10) {
                    if repos.count > 1 { repoMenu }
                    baseMenu
                    ModelEffortMenu(model: chosenModel, effort: effort, setModel: { agentModel = $0 }, setEffort: { effort = $0 })
                        .fixedSize()
                    Spacer(minLength: 0)
                    Text("branch").font(.caption).foregroundStyle(.secondary)
                    Text(branch).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                }
                .controlSize(.small)
                if let advised = proposal.model, let reason = proposal.modelReason {
                    Text("Claude stelt \(advised.shortName) voor: \(reason)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("Kestrel maakt de worktree, branch en poort, draait het setup-script en start een hoofdagent met deze opdracht. Het gesprek hier gaat niet mee, alleen de opdracht.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button(action: start) {
                        if starting {
                            HStack(spacing: 6) {
                                ProgressView().controlSize(.mini)
                                Text("Starten…")
                            }
                        } else {
                            Text("Starten")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canStart)
                    .keyboardShortcut(isLatestOpen ? .approve : nil)
                    Button("Niet nu") { model.dismissProposal(proposal.toolUseId) }
                        .disabled(starting)
                    if isLatestOpen {
                        Text("⌘↩ starten").font(.caption).foregroundStyle(.tertiary)
                    }
                }
            }
            .padding(14)
        }
        .font(.body)
        .task(id: repo?.id) { await loadBases() }
    }

    private var canStart: Bool { !starting && !trimmedName.isEmpty && !trimmedPrompt.isEmpty && repo != nil }

    private var repoMenu: some View {
        Menu {
            ForEach(repos) { item in
                Button {
                    repoId = item.id
                    base = nil
                } label: {
                    if item.id == repo?.id { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                }
            }
        } label: {
            Text("in \(repo?.name ?? "")")
        }
        .fixedSize()
        .help("De repo waar de worktree van de agent in komt")
    }

    private var baseMenu: some View {
        let current = base ?? bases.first ?? repo.map { "origin/\($0.defaultBranch)" } ?? ""
        return Menu {
            ForEach(bases, id: \.self) { ref in
                Button {
                    base = ref == bases.first ? nil : ref
                } label: {
                    if ref == current { Label(ref, systemImage: "checkmark") } else { Text(ref) }
                }
            }
        } label: {
            Text("vanaf \(AgentDraft.baseName(current))")
        }
        .fixedSize()
        .help("Waar de branch van de agent begint")
    }

    private func loadBases() async {
        guard let repo, let service = model.worktreeService else { return }
        bases = await service.bases(for: repo)
    }

    private func start() {
        guard canStart else { return }
        var edited = proposal
        edited.name = trimmedName
        edited.prompt = trimmedPrompt
        edited.repoId = repo?.id
        edited.base = base
        edited.model = chosenModel
        edited.effort = effort
        Task { await model.startProposal(edited, projectId: projectId, model: chosenModel, effort: effort) }
    }
}

private struct StartedProposal: View {
    var proposal: AgentProposal

    @Environment(AppModel.self) private var model

    private var worktree: Worktree? { proposal.worktreeId.flatMap { model.worktree(id: $0) } }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.signalGreen)
                    Text(proposal.name).font(.headline)
                    if let decided = proposal.decidedAt {
                        Text("gestart door jou om \(decided.formatted(date: .omitted, time: .shortened))")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if let id = proposal.worktreeId {
                        Button("Naar de agent") { model.showAgent(worktreeId: id) }
                            .controlSize(.small)
                            .disabled(worktree == nil)
                    }
                }
                Text(worktreeLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text("Opdracht: \(proposal.prompt)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(proposal.prompt)
            }
            .padding(12)
        }
        .font(.body)
    }

    private var worktreeLine: String {
        guard let worktree else { return String(localized: "De worktree van deze agent is opgeruimd.") }
        var parts = [String(localized: "Worktree en branch \(worktree.branch)")]
        if let port = worktree.port { parts.append(String(localized: "poort \(String(port))")) }
        switch worktree.setupState {
        case .pending, .running: parts.append(String(localized: "setup-script loopt"))
        case .succeeded: parts.append(String(localized: "setup-script klaar"))
        case .failed: parts.append(String(localized: "setup-script mislukt"))
        case .skipped: break
        }
        return parts.joined(separator: " · ")
    }
}

private struct DismissedProposal: View {
    var proposal: AgentProposal

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "pause.circle").foregroundStyle(.secondary)
            Text("Voorstel \(proposal.name): niet nu")
                .foregroundStyle(.secondary)
            Button("Toch bekijken") { model.reopenProposal(proposal.toolUseId) }
                .buttonStyle(.link)
        }
        .font(.callout)
    }
}
