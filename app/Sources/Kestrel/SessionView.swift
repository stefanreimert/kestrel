import AppKit
import SwiftUI
import KestrelCore

/// The chosen agent (spec, *Het hoofdscherm*): a header with project, name, status, *Onderbreken* and
/// *Stop*, and *Commit en PR…* when there is something to hand in; the tabs *Claude* (what Claude does, as in the
/// terminal, with its cards), *Wijzigingen* and *Terminal*; and under them, beside *Claude*, a column with its agents or
/// what happened, the dev server and the PR.
struct SessionView: View {
    var session: Session

    @Environment(AppModel.self) private var model
    @State private var showsEvents = false
    @State private var showPullRequest = false
    /// A waiting message you took back; the composer puts it in its field.
    @State private var withdrawn: UserMessage?

    private var id: Int64 { session.id ?? -1 }
    /// The tab lives in the model, so the menu (⌘4, ⌘5 and ⌘6) can choose it too.
    private var tab: AgentTab { model.agentTab(of: id) }
    private func show(_ tab: AgentTab) { model.showAgentTab(tab, sessionId: id) }
    private var manager: SessionManager? { model.sessions }
    private var runtime: SessionRuntime? { manager?.runtime(id) }
    private var worktree: Worktree? { model.worktree(id: session.worktreeId) }
    private var repo: Repo? { model.repo(id: worktree?.repoId) }
    private var review: ReviewStore? { model.reviewStore(for: session.worktreeId) }
    /// Changes and terminal need the worktree folder.
    private var liveWorktree: Worktree? {
        guard let worktree, worktree.status != .removed, FileManager.default.fileExists(atPath: worktree.path) else { return nil }
        return worktree
    }

    /// The main agent, when this is the conversation it started with `delegate`: its first message is the
    /// assignment, not something you typed.
    private var assignedBy: MessageSender? {
        guard let worktree, let parent = worktree.parentWorktreeId,
              manager?.sessions(worktreeId: session.worktreeId).min(by: { $0.startedAt < $1.startedAt })?.id == session.id
        else { return nil }
        return .mainAgent(model.workspace.node(worktreeId: parent)?.title)
    }

    /// Below this width the side column stays away, so the conversation keeps its room.
    private static let sideColumnMinWidth: CGFloat = 740

    var body: some View {
        GeometryReader { proxy in
            content(showsSide: proxy.size.width >= Self.sideColumnMinWidth)
        }
        .onAppear {
            manager?.prepare(id)
            if let review, review.changes == nil, liveWorktree != nil { Task { await review.refresh() } }
        }
        .onDisappear { model.leaveAgent(id) }
        .sheet(isPresented: $showPullRequest) {
            if let worktree { PullRequestSheet(session: session, worktree: worktree) }
        }
    }

    /// The header and the tabs go over the full width, above the side column: that is only there beside *Claude*, and
    /// the buttons stay where they are on every tab.
    private func content(showsSide: Bool) -> some View {
        VStack(spacing: 0) {
            AgentHeader(session: session, worktree: worktree, runtime: runtime,
                        hasChanges: review?.changes?.isEmpty == false, commitAndPR: { showPullRequest = true })
                .padding(.horizontal, 20)
                .padding(.top, 14)
                .padding(.bottom, 6)
            banners.padding(.horizontal, 20)
            tabBar
            Divider()
            HStack(spacing: 0) {
                VStack(spacing: 0) { tabContent }
                if tab == .claude, !showsEvents, showsSide {
                    // *Alle events* has its own side panel.
                    Divider()
                    AgentSideColumn(session: session, worktree: worktree)
                        .frame(width: 260)
                }
            }
        }
        // An agent can change what the repo brings along during its turn. Not on the bar: that is not there yet then.
        .task(id: [session.id.map(String.init), session.status.rawValue]) {
            if let liveWorktree { model.updateTrust(of: liveWorktree) }
        }
    }

    @ViewBuilder private var tabContent: some View {
        if let runtime {
            switch tab {
            case .claude:
                if showsEvents {
                    SessionLogsView(session: session, runtime: runtime)
                } else {
                    ConversationView(runtime: runtime, session: session, worktreePath: worktree?.path ?? "",
                                     openTerminal: { show(.terminal) }, assignedBy: assignedBy,
                                     onWithdrawn: { withdrawn = $0 })
                    Composer(session: session, runtime: runtime, worktreeGone: liveWorktree == nil,
                             withdrawn: $withdrawn)
                }
            case .changes:
                if let worktree = liveWorktree, let review {
                    DiffView(session: session, worktree: worktree, store: review, runInTerminal: { command in
                        _ = model.terminals.open(.command(command), worktree: worktree, repo: repo)
                        show(.terminal)
                    })
                } else {
                    worktreeGone
                }
            case .terminal:
                if let worktree = liveWorktree {
                    TerminalPane(session: session, worktree: worktree, onShared: { show(.claude) })
                } else {
                    worktreeGone
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Tabs

    private var tabBar: some View {
        HStack(spacing: 18) {
            ForEach(AgentTab.allCases) { item in
                TabButton(title: item.title, count: item == .changes ? review?.changes?.files.count : nil,
                          shortcut: item.shortcut, selected: tab == item) { show(item) }
            }
            Spacer()
            if tab == .claude {
                CompactSegments(options: [false, true], selection: $showsEvents) { events in
                    events ? String(localized: "Alle events") : String(localized: "Gesprek")
                }
                .help("Het gesprek, of alle stream-events van deze agent")
            }
        }
        .padding(.horizontal, 20)
    }

    private var worktreeGone: some View {
        ContentUnavailableView("De worktree is opgeruimd", systemImage: "tray",
                               description: Text("De map van deze worktree bestaat niet meer."))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Banners

    @ViewBuilder private var banners: some View {
        if let repo {
            UntrustedRepoBar(repo: repo, worktree: liveWorktree)
                .padding(.bottom, 6)
        }
        switch session.status {
        case .queued:
            queueBanner.padding(.bottom, 6)
        case .done:
            Banner(style: .info, text: liveWorktree == nil
                   ? "Gearchiveerd. De worktree is opgeruimd, dus deze agent kan niet verder; het gesprek blijft hier te lezen."
                   : "Gearchiveerd. Stuur een bericht om de agent te hervatten.")
                .padding(.bottom, 6)
        default:
            if manager?.waitsForStart(id) == true {
                Banner(style: .info, text: "Uit de wachtrij gehaald. Het eerste bericht is bewaard.") {
                    Button("Starten") { manager?.startWaiting(id) }
                }
                .padding(.bottom, 6)
            }
        }
    }

    /// Why the agent waits, and *Nu starten* to let it go anyway. At the limit itself nothing can start.
    @ViewBuilder private var queueBanner: some View {
        switch manager?.queueReason(id) {
        case .limitReached(let until)?:
            Banner(style: .info, text: "Abonnementslimiet bereikt. De wachtrij gaat verder om \(until.formatted(date: .omitted, time: .shortened)).")
        case .hold(.fiveHour(let percent))?:
            Banner(style: .info, text: "In de wachtrij: het 5-uurslimiet staat op \(percent)% of hoger, dus Toezicht start geen nieuwe agents.") {
                startNowButton
            }
        case .hold(.week(let percent))?:
            Banner(style: .info, text: "In de wachtrij: het weeklimiet staat op \(percent)% of hoger, dus Toezicht start niets.") {
                startNowButton
            }
        default:
            Banner(style: .info, text: queueText) { startNowButton }
        }
    }

    private var startNowButton: some View {
        Button("Nu starten") { manager?.startNow(id) }
            .help("Start de agent nu, ook als alle plekken bezet zijn of Toezicht hem tegenhoudt")
    }

    private var queueText: String {
        let queue = manager?.queue ?? []
        let place = (queue.firstIndex { $0.id == id } ?? 0) + 1
        return String(localized: "In de wachtrij (plek \(place) van \(queue.count)): de agent start zodra er een plek vrij is.")
    }
}

/// "Claude", "Wijzigingen 4", "Terminal": tabs with a line under the chosen one.
private struct TabButton: View {
    var title: String
    var count: Int?
    /// "⌘4": shown when you rest the pointer on the tab.
    var shortcut: String
    var selected: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                HStack(spacing: 5) {
                    Text(title)
                        .fontWeight(selected ? .semibold : .regular)
                        .foregroundStyle(selected ? Color.primary : Color.secondary)
                    if let count, count > 0 {
                        Text(verbatim: "\(count)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .background(Color.secondary.opacity(0.15), in: Capsule())
                    }
                }
                Rectangle()
                    .fill(selected ? Color.accentColor : Color.clear)
                    .frame(height: 2)
            }
            .padding(.top, 6)
            .fixedSize()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(Text(verbatim: "\(title) (\(shortcut))"))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The tabs of an agent: what Claude does, what changed and the terminal. ⌘4, ⌘5 and ⌘6 choose them, after ⌘1, ⌘2 and
/// ⌘3 for Toezicht, Gebruik and *Voor jou*.
enum AgentTab: Int, CaseIterable, Identifiable, Hashable {
    case claude, changes, terminal

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .claude: String(localized: "Claude")
        case .changes: String(localized: "Wijzigingen")
        case .terminal: String(localized: "Terminal")
        }
    }

    /// The key that chooses it, with ⌘.
    var key: Character {
        switch self {
        case .claude: "4"
        case .changes: "5"
        case .terminal: "6"
        }
    }

    var shortcut: String { "⌘" + String(key) }
}

// MARK: - Header

/// "kasboek · gestart door jou", the name with its status, the buttons, and "Sonnet · high · 42 min · worktree
/// valuta-omrekening · poort 3002".
private struct AgentHeader: View {
    var session: Session
    var worktree: Worktree?
    var runtime: SessionRuntime?
    /// Its worktree differs from the base branch, as far as the diff was read.
    var hasChanges: Bool
    var commitAndPR: () -> Void

    @Environment(AppModel.self) private var model
    /// *Verwijderen…*, while its confirmation is open.
    @State private var removal: AgentRemovalRequest?
    /// *Fris verder met overdracht…*, while its sheet is open.
    @State private var handingOff = false

    private var id: Int64 { session.id ?? -1 }
    private var workspace: Workspace { model.workspace }
    private var node: AgentNode? { workspace.node(sessionId: id) }
    private var mainAgent: AgentNode? { worktree?.parentWorktreeId.flatMap { workspace.node(worktreeId: $0) } }
    private var project: Project? { node.flatMap { model.project(id: $0.projectId) } }
    private var makesPullRequest: Bool { node?.handover != .delegated }
    private var liveWorktree: Worktree? {
        guard let worktree, worktree.status != .removed, FileManager.default.fileExists(atPath: worktree.path) else { return nil }
        return worktree
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            crumb
            // The name and the buttons on one line; when they do not fit, the buttons get a line of their own, so the
            // name does not disappear behind them.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 10) {
                    nameAndState
                    Spacer(minLength: 8)
                    buttons
                }
                VStack(alignment: .leading, spacing: 6) {
                    nameAndState
                    buttons
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text(meta)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .agentRemoval($removal)
        .sheet(isPresented: $handingOff) { HandoffSheet(session: session) }
    }

    private var nameAndState: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(node?.title ?? session.title)
                .font(.title2.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .textSelection(.enabled)
            if let node { StateChip(state: node.state, since: since) }
        }
    }

    private var crumb: some View {
        HStack(spacing: 4) {
            if let project, let projectId = project.id {
                Button(project.name) { model.showProject(projectId) }
                    .buttonStyle(.link)
                // In a project with more repos also the repo (Besluiten, *Repo's in de boom*).
                if let repo = workspace.repoToShow(worktree?.repoId, projectId: projectId), let repoId = repo.id {
                    Text(verbatim: "›").foregroundStyle(.tertiary)
                    Button(repo.name) { model.selection = .repo(repoId) }
                        .buttonStyle(.link)
                }
                Text(verbatim: "·").foregroundStyle(.tertiary)
            }
            if let mainAgent {
                Text("opdracht van").foregroundStyle(.secondary)
                Button(mainAgent.title) { model.reveal(mainAgent) }
                    .buttonStyle(.link)
            } else {
                Text("gestart door jou").foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .lineLimit(1)
    }

    /// Since when it waits or failed, for the chip.
    private var since: Date? {
        guard let node, node.state == .waiting || node.state == .failed else { return nil }
        return workspace.waiting.first { $0.nodeId == node.id }?.since ?? session.lastActivityAt
    }

    @ViewBuilder private var buttons: some View {
        HStack(spacing: 8) {
            if runtime?.turnActive == true {
                Button("Onderbreken") { model.sessions?.interrupt(id) }
                    .help("Onderbreek de beurt; het proces blijft en je typt direct verder (⌘.)")
            }
            if let worktree = liveWorktree, runtime?.turnActive != true {
                if session.status == .review || worktree.status == .prOpen {
                    Button("Openen in editor") { model.openInEditor(worktree.url) }
                }
                if makesPullRequest, let number = worktree.prNumber, worktree.status == .prOpen,
                   let url = worktree.prUrl.flatMap(URL.init(string:)) {
                    Button("PR #\(number) openen") { NSWorkspace.shared.open(url) }
                }
                switch node?.commitButton(hasChanges: hasChanges) {
                case .prominent?:
                    Button("Commit en PR…", action: commitAndPR)
                        .buttonStyle(.borderedProminent)
                case .plain?:
                    Button("Commit en PR…", action: commitAndPR)
                case .hidden?, nil:
                    EmptyView()
                }
            }
            if runtime?.hasProcess == true || session.status == .queued {
                Button("Stop") { model.sessions?.stop(id) }
                    .help(session.status == .queued ? "Haal de agent uit de wachtrij" : "Stop het claude-proces; een volgend bericht hervat de agent")
            }
            menu
        }
        .controlSize(.regular)
        .fixedSize()
        .layoutPriority(1)
    }

    private var menu: some View {
        Menu {
            if let worktree = liveWorktree {
                Button("Openen in editor") { model.openInEditor(worktree.url) }
                Button("Open worktree in Finder") { model.openInFinder(worktree.url) }
                Button("Bijwerken met main") {
                    model.updateWithBase(worktree, method: model.signalMonitor?.preferredMethod(worktreeId: worktree.id ?? -1) ?? .merge)
                }
                .disabled(runtime?.isWorking == true)
                if makesPullRequest {
                    Button("Commit en PR…", action: commitAndPR)
                }
            }
            if session.projectId == nil, liveWorktree != nil, session.status != .done {
                // Besluiten, *Schone sessie*: go on with less context.
                Divider()
                Button("Samenvatten") { model.sessions?.compact(id) }
                    .disabled(!session.cliStarted)
                Button("Fris verder met overdracht…") { handingOff = true }
                    .disabled(!session.cliStarted)
                Button("Leeg beginnen") { model.startEmpty(session) }
                    .disabled(runtime?.isWorking == true)
                Divider()
            }
            Button("Toon transcript in Finder") { model.revealTranscript(session) }
                .disabled(!session.cliStarted)
            Divider()
            Button("Archiveren") { model.sessions?.archive(id) }
                .disabled(session.status == .done)
            if session.projectId == nil, let worktree, let worktreeId = worktree.id,
               worktree.status != .removed, worktree.status != .checkout {
                Button("Verwijderen…") { Task { removal = await model.removalRequest(worktree) } }
                    .disabled(!model.canRemoveAgent(worktreeId: worktreeId))
            }
        } label: {
            MoreMenuLabel()
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Meer")
    }

    /// "Sonnet 5.6 · high · 42 min · worktree valuta-omrekening · poort 3002 · geschat $1,20".
    private var meta: String {
        let name = model.modelName(of: session)
        var parts = [session.effort.map { "\(name) · \($0.rawValue)" } ?? name]
        parts.append(Format.age(since: session.startedAt))
        if let worktree {
            parts.append(String(localized: "worktree \(URL(fileURLWithPath: worktree.path).lastPathComponent)"))
            if let port = worktree.port { parts.append(String(localized: "poort \(String(port))")) }
        }
        if let cost { parts.append(cost) }
        return parts.joined(separator: " · ")
    }

    /// What the agent cost so far, estimated as in Gebruik; for a main agent also with its agents.
    private var cost: String? {
        guard let worktreeId = worktree?.id else { return nil }
        let own = model.costs.worktree(worktreeId)
        let agents = model.costs.delegated(of: worktreeId)
        guard own + agents > 0 else { return nil }
        if agents > 0 {
            return String(localized: "geschat \(Money.format(own)), met agents \(Money.format(own + agents))")
        }
        return String(localized: "geschat \(Money.format(own))")
    }
}

/// "Bezig", "Wacht op jou · 9 min", "Fout · 20 min": the status beside an agent's name.
struct StateChip: View {
    var state: AgentState
    var since: Date?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(since.map { "\(state.displayName) · \(Format.age(since: $0, now: context.date))" } ?? state.displayName)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
        .fixedSize()
    }

    private var tint: Color {
        switch state {
        case .idle, .done, .merged, .stopped, .new, .queued, .handedIn: .secondary
        default: state.tint
        }
    }
}

// MARK: - Side column

/// Beside *Claude*: what stands out, its agents, its task list, what happened, the dev server and the pull request.
private struct AgentSideColumn: View {
    var session: Session
    var worktree: Worktree?

    @Environment(AppModel.self) private var model

    var body: some View {
        let workspace = model.workspace
        let node = workspace.node(sessionId: session.id ?? -1)
        let rows = node.map { below($0, workspace: workspace) } ?? []
        let delegated = rows.contains { if case .agent = $0.row.item { true } else { false } }
        let agentsOut = TreeRow.hasAgentsOut(rows.map(\.row))
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let worktree, worktree.status != .removed, AgentSignalsBox.hasSomething(worktree, model: model) {
                    SideBox { AgentSignalsBox(worktree: worktree) }
                }
                // While its agents still work, theirs comes first: a review of half the work is for later.
                if !agentsOut { reviewSkills(agentsOut: false) }
                if !rows.isEmpty {
                    SideBox { TheirAgents(rows: rows) }
                }
                if agentsOut { reviewSkills(agentsOut: true) }
                if let tasks = model.sessions?.runtime(session.id ?? -1)?.conversation.tasks, !tasks.isEmpty {
                    SideBox { TaskListBox(tasks: tasks) }
                }
                SideBox { HistoryList(session: session, worktree: worktree, mainAgent: mainAgentName(workspace)) }
                if let worktree, worktree.status != .removed {
                    SideBox { DevServerBox(worktree: worktree) }
                    SideBox { PullRequestBox(session: session, worktree: worktree, hasAgents: delegated,
                                             isDelegated: node?.handover == .delegated) }
                }
            }
            .padding(12)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    @ViewBuilder private func reviewSkills(agentsOut: Bool) -> some View {
        if let worktree, ReviewSkillsBox.shows(worktree, model: model) {
            SideBox { ReviewSkillsBox(session: session, worktree: worktree, agentsOut: agentsOut) }
        }
    }

    private func mainAgentName(_ workspace: Workspace) -> String? {
        worktree?.parentWorktreeId.flatMap { workspace.node(worktreeId: $0)?.title }
    }

    /// Everything under the agent in the tree, at every layer, whatever the tree's filter shows.
    private func below(_ node: AgentNode, workspace: Workspace) -> [(row: TreeRow, level: Int)] {
        let tree = model.fullTree(workspace)
        guard let rows = tree.projects.first(where: { $0.id == node.projectId })?.rows,
              let index = rows.firstIndex(where: { $0.id == node.id }) else { return [] }
        let depth = rows[index].depth
        return rows[(index + 1)...].prefix { $0.depth > depth }.map { ($0, $0.depth - depth - 1) }
    }
}

/// A rounded box in the side column, as in the design.
private struct SideBox<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color(nsColor: .separatorColor).opacity(0.7)))
    }
}

/// A heading in the side column: "ZIJN AGENTS", with something on the right.
struct SideHeading: View {
    var title: LocalizedStringKey
    var trailing: String?

    var body: some View {
        HStack {
            Text(title)
                .font(.caption.weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(.secondary)
            Spacer()
            if let trailing {
                Text(trailing).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
    }
}

/// *Zijn agents*: delegated agents and helpers under this agent; a click opens one.
private struct TheirAgents: View {
    var rows: [(row: TreeRow, level: Int)]

    @Environment(AppModel.self) private var model

    var body: some View {
        let layers = (rows.map(\.level).max() ?? 0) + 1
        let agents = rows.filter { if case .more = $0.row.item { false } else { true } }
        SideHeading(title: "Zijn agents",
                    trailing: layers > 1 ? String(localized: "\(agents.count) · \(layers) lagen") : "\(agents.count)")
        ForEach(rows, id: \.row.id) { entry in
            Button {
                open(entry.row)
            } label: {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        if entry.level > 0 {
                            Text(verbatim: "↳").foregroundStyle(.tertiary)
                        }
                        StateDot(state: entry.row.state)
                        Text(entry.row.title).lineLimit(1).truncationMode(.tail)
                        Spacer(minLength: 4)
                        Text(entry.row.state.displayName.lowercased())
                            .font(.caption)
                            .foregroundStyle(entry.row.state == .waiting ? Color.signalOrange
                                             : entry.row.state == .failed ? Color.signalRed : Color.secondary)
                            .fixedSize()
                    }
                    // On which model it works and what it does now, or waits for. How it ended is the word on the
                    // right, and beside a long one ("wacht op samenvoegen") the card has no room for more. A helper
                    // also says which helper agent it is, and keeps that line with its model once it is done.
                    if entry.row.state == .running || entry.row.state == .waiting {
                        HStack(spacing: 5) {
                            if let choice = entry.row.model { ModelChip(model: choice) }
                            if let kind = entry.row.helperKind {
                                Text(verbatim: kind).font(.caption).foregroundStyle(.secondary).fixedSize()
                            }
                            Text(entry.row.line)
                                .font(entry.row.state == .running ? .caption.monospaced() : .caption)
                                .foregroundStyle(entry.row.state == .waiting ? Color.signalOrange : Color.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .padding(.leading, entry.level > 0 ? 28 : 14)
                    } else if let kind = entry.row.helperKind {
                        HStack(spacing: 5) {
                            if let choice = entry.row.model { ModelChip(model: choice) }
                            Text(verbatim: kind).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .padding(.leading, entry.level > 0 ? 28 : 14)
                    }
                }
                .help([entry.row.helperKind, entry.row.model?.shortName, entry.row.line].compactMap { $0 }.joined(separator: " · "))
                .padding(.leading, CGFloat(max(0, entry.level - 1)) * 12)
                .font(.callout)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled({ if case .more = entry.row.item { true } else { false } }())
        }
    }

    private func open(_ row: TreeRow) {
        switch row.item {
        case .agent(let node): model.reveal(node)
        case .helper(let helper, let sessionId): model.reveal(sessionId: sessionId, taskId: helper.id)
        case .more: break
        }
    }
}

/// *Signalen*: what Toezicht saw at this agent, how far it is behind main and what conflicts with it, with the
/// buttons to bring it up to date. Only there when there is something.
private struct AgentSignalsBox: View {
    var worktree: Worktree

    @Environment(AppModel.self) private var model

    /// Something to show: a signal of Toezicht, commits to catch up with, or a worktree that cannot be read.
    static func hasSomething(_ worktree: Worktree, model: AppModel) -> Bool {
        let id = worktree.id ?? -1
        if !supervision(id, model: model).isEmpty { return true }
        guard let signals = model.signalMonitor?.signals[worktree.repoId], let item = signals.worktree(id) else { return false }
        return item.error != nil || item.behind > 0
    }

    /// At most 3 files, then how many more.
    static func files(_ paths: [String]) -> String {
        guard paths.count > 3 else { return paths.joined(separator: ", ") }
        return paths.prefix(3).joined(separator: ", ") + String(localized: " en nog \(paths.count - 3)")
    }

    static func supervision(_ worktreeId: Int64, model: AppModel) -> [SignalRecord] {
        AgentMarks.signals(about: worktreeId, in: model.supervisor?.openSignals ?? [], sessions: model.sessions?.sessions ?? [])
    }

    var body: some View {
        let id = worktree.id ?? -1
        SideHeading(title: "Signalen", trailing: nil)
        ForEach(Self.supervision(id, model: model)) { signal in
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle().fill(signal.tone == .warn ? Color.signalOrange : Color.signalBlue).frame(width: 7, height: 7)
                    Text(signal.title).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                }
                Text(signal.text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Gezien") { model.supervisor?.dismiss(signal) }
                    .controlSize(.small)
                    .help("Haal dit signaal weg; Toezicht meldt het opnieuw als het weer gebeurt")
            }
        }
        if let signals = model.signalMonitor?.signals[worktree.repoId], let item = signals.worktree(id) {
            if let error = item.error {
                Text(error).font(.caption).foregroundStyle(Color.signalRed)
            } else if item.behind > 0 {
                Text(item.behind == 1 ? "1 commit achter op \(signals.baseName)" : "\(item.behind) commits achter op \(signals.baseName)")
                    .font(.callout)
                if !item.baseTouches.isEmpty {
                    Text("Raakt \(Self.files(item.baseTouches))")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(item.baseTouches.joined(separator: "\n"))
                }
                if !item.baseConflicts.isEmpty { BaseConflict(files: item.baseConflicts, base: signals.baseName) }
                SignalActions(worktree: worktree, base: model.repo(id: worktree.repoId)?.defaultBranch ?? "main",
                              alignment: .leading)
                    .controlSize(.small)
            }
        }
    }
}

/// *Taken*: Claude's own task list in this conversation, with how far it is.
private struct TaskListBox: View {
    var tasks: TaskList

    var body: some View {
        SideHeading(title: "Taken", trailing: tasks.progress?.label)
        ForEach(tasks.items) { item in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: symbol(item.status))
                    .font(.caption)
                    .foregroundStyle(item.status == .pending ? Color.secondary : Color.signalGreen)
                Text(item.subject)
                    .font(.callout)
                    .fontWeight(item.status == .inProgress ? .medium : .regular)
                    .foregroundStyle(item.status == .completed ? Color.secondary : Color.primary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func symbol(_ status: TaskList.Item.Status) -> String {
        switch status {
        case .pending: "circle"
        case .inProgress: "circle.lefthalf.filled"
        case .completed: "checkmark.circle.fill"
        }
    }
}

/// *Wat er gebeurde*: when it started, its helpers and its agents, what it asks and how it stands.
private struct HistoryList: View {
    var session: Session
    var worktree: Worktree?
    var mainAgent: String?

    @Environment(AppModel.self) private var model

    var body: some View {
        let id = session.id ?? -1
        // The records come from the database, which SwiftUI does not watch. A scan follows every update with main,
        // so reading its time draws the line Kestrel wrote about it.
        let _ = worktree.flatMap { model.signalMonitor?.signals[$0.repoId]?.scannedAt }
        let story = model.story(of: worktree)
        let history = AgentHistory(session: session, delegatedBy: mainAgent,
                                   helpers: model.sessions?.agentTree(id).nodes ?? [],
                                   requests: model.sessions?.runtime(id)?.pending ?? [],
                                   agents: story.agents, records: story.records, handover: story.handover,
                                   limit: story.agents.isEmpty && story.records.isEmpty ? 8 : 14)
        SideHeading(title: "Wat er gebeurde", trailing: nil)
        ForEach(history.events) { event in
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(event.at.formatted(date: .omitted, time: .shortened))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(event.text)
                    .font(.callout)
                    .foregroundStyle(color(event.tone))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func color(_ tone: AgentHistory.Event.Tone) -> Color {
        switch tone {
        case .plain: .primary
        case .waiting: .signalOrange
        case .failed: .signalRed
        case .done: .secondary
        }
    }
}

/// *Dev-server*: the agent's own port, with *Openen in browser*, *Starten* and *Stop* (spec, Besluiten
/// *Dev-server per worktree*). *Openen in browser* comes when something listens on the port; until then it says
/// *Starten…*, and a command that ended says so. Without a dev command for the repo, *Starten* lets Claude find one
/// first; where the worktree is not trusted, you see that command before it runs.
private struct DevServerBox: View {
    var worktree: Worktree

    @Environment(AppModel.self) private var model

    private var repo: Repo? { model.repo(id: worktree.repoId) }
    private var tab: TerminalTab? { model.terminals.devServer(for: worktree.id ?? -1) }
    private var start: DevServerStart? { model.devServerStart(worktree) }

    var body: some View {
        let state = tab?.devServer.state
        let tint = state.tint
        HStack {
            SideHeading(title: "Dev-server", trailing: nil)
            Text(state.label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(tint)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
        }
        if let port = worktree.port {
            Text(verbatim: "localhost:\(port)")
                .font(.callout.monospaced().weight(.semibold))
                .textSelection(.enabled)
        }
        if state == nil, case .confirm(let command) = start {
            DevCommandConfirmation(command: command, worktree: worktree)
        } else {
            HStack(spacing: 6) {
                switch state {
                case .running:
                    if let port = worktree.port, let url = URL(string: "http://localhost:\(port)") {
                        Button("Openen in browser") { NSWorkspace.shared.open(url) }
                            .buttonStyle(.borderedProminent)
                    }
                    Button("Stop") { stop() }
                case .starting:
                    ProgressView().controlSize(.small)
                    Text("Starten…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Stop") { stop() }
                case .stopped:
                    Button("Starten") { model.startDevServer(worktree) }
                    Button("Toon terminal") { showTerminal() }
                case nil where start == .searching:
                    ProgressView().controlSize(.small)
                    Text("Claude zoekt het startcommando…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                case nil:
                    Button("Starten") { model.startDevServer(worktree) }
                }
            }
            .controlSize(.small)
        }
        if state == .stopped {
            Text("Het startcommando is gestopt. De uitvoer staat in de terminal.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if let tab, tab.devServer.isSlow {
            DevServerSlowHint(port: tab.port)
            Button("Toon terminal") { showTerminal() }
                .controlSize(.small)
        }
        if state == nil, case .failed(let reason) = start {
            Text(reason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let repo {
                Button("Zelf instellen…") { model.repoSettings = repo }
                    .controlSize(.small)
            }
        }
        Text("Elke agent heeft een eigen worktree en poort, dus servers draaien naast elkaar.")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The tab the server runs in, for what it says while it starts or why it stopped.
    private func showTerminal() {
        guard let tab else { return }
        model.terminals.selected[tab.worktreeId] = tab.id
        model.showAgentTab(.terminal)
    }

    /// Ctrl-C, then the tab goes, so the next *Starten* begins anew.
    private func stop() {
        guard let tab else { return }
        tab.interrupt()
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            model.terminals.close(tab)
        }
    }
}

/// *Pull request*: the PR with its checks, or when it comes; and the signals of the worktree.
private struct PullRequestBox: View {
    var session: Session
    var worktree: Worktree
    var hasAgents: Bool
    var isDelegated: Bool

    var body: some View {
        if worktree.prNumber != nil, worktree.status == .prOpen || worktree.status == .merged {
            PullRequestSection(session: session, worktree: worktree)
        } else {
            SideHeading(title: "Pull request", trailing: nil)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var text: String {
        if isDelegated {
            return String(localized: "Een uitbestede agent maakt geen PR: zijn werk gaat terug in de branch van zijn hoofdagent.")
        }
        if hasAgents {
            return String(localized: "Eén PR als zijn agents klaar zijn; hij voegt hun werk eerst samen in zijn branch.")
        }
        return String(localized: "Komt er als het werk klaar is.")
    }
}

/// The message field, as in the terminal: ">", the text, model and effort, and *Stuur*; the context below it.
private struct Composer: View {
    var session: Session
    var runtime: SessionRuntime
    /// The worktree folder is gone: the session cannot run again.
    var worktreeGone = false
    /// A waiting message you took back (*Intrekken*): it comes back in the field.
    @Binding var withdrawn: UserMessage?

    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var images: [PromptImage] = []
    @State private var problem: String?
    /// The row of the `/` list that ↩ and ⇥ choose.
    @State private var chosenRow = 0
    /// Esc closed the `/` list; it stays closed until the field holds no command that is being typed any more.
    @State private var listClosed = false

    private var id: Int64 { session.id ?? -1 }

    var body: some View {
        let suggestion = suggestion
        let showsList = !listClosed && suggestion.isOpen
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 8) {
                Text(verbatim: ">")
                    .font(.body.monospaced().weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 3)
                VStack(alignment: .leading, spacing: 6) {
                    if !images.isEmpty {
                        AttachmentStrip(images: $images)
                    }
                    PromptTextView(text: $draft, acceptsImages: true, submitsOnReturn: true, maxLines: 8,
                                   focusOnAppear: true, onImages: attach, onSubmit: send, onListKey: listKey)
                        .padding(.horizontal, -5)
                        .overlay(alignment: .topLeading) {
                            if draft.isEmpty {
                                Text(placeholder)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .allowsHitTesting(false)
                            } else if let argumentHint = SlashCommands.argumentHint(for: draft, in: suggestion.commands) {
                                // Behind what stands there: the text itself is drawn unseen, so the hint starts after it.
                                (Text(verbatim: draft).foregroundStyle(.clear) + Text(verbatim: argumentHint).foregroundStyle(.tertiary))
                                    .lineLimit(1)
                                    .allowsHitTesting(false)
                                    .accessibilityHidden(true)
                            }
                        }
                }
                .help(promptAttachmentHelp)
                .disabled(worktreeGone)
                ModelEffortMenu(
                    model: session.model, effort: session.effort,
                    setModel: { model.sessions?.setModel($0, for: id) },
                    setEffort: { model.sessions?.setEffort($0, for: id) })
                    .controlSize(.small)
                Button("Stuur", action: send)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(!canSend)
                    // While a card waits, ⌘↩ belongs to its main button, unless you answer it here.
                    .keyboardShortcut(runtime.pending.first?.isAnsweredInMessageField ?? true ? .approve : nil)
                    .help("Versturen (↩ of ⌘↩; ⌥↩ voor een nieuwe regel)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
            // The `/` list floats above the field, over the conversation: nothing moves when it opens.
            .overlay(alignment: .top) {
                if showsList {
                    SlashCommandList(suggestion: suggestion, selection: chosenRow, onChoose: choose)
                        .offset(y: -(SlashCommandList.height(of: suggestion) + 6))
                }
            }
            if let problem {
                AttachmentProblem(text: problem)
            }
            HStack(spacing: 12) {
                if showsList, !suggestion.matches.isEmpty {
                    HStack(spacing: 14) {
                        Text("↑↓ kiezen")
                        Text("⇥ invullen")
                        Text("esc sluiten")
                    }
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                } else if let hint {
                    Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
                if let context = contextText {
                    // Orange from where Toezicht calls it large (Besluiten, *Toezicht*); the number itself is live.
                    Text(context).font(.caption).monospacedDigit()
                        .foregroundStyle(contextIsLarge ? Color.signalOrange : Color.secondary)
                        .help(contextIsLarge
                              ? String(localized: "Grote context: elke stap van de agent leest die opnieuw. Samenvatten en Fris verder met overdracht staan in het menu ⋯.")
                              : "")
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
        .onChange(of: draft) {
            problem = nil
            chosenRow = 0
            if SlashCommands.query(in: draft) == nil { listClosed = false }
        }
        .onChange(of: images) { problem = nil }
        .onChange(of: withdrawn, initial: true) {
            guard let message = withdrawn else { return }
            withdrawn = nil
            restore(message, into: $draft, images: $images)
        }
    }

    /// What a `/` offers now: the commands of the agent's repo, and what is typed of one. Nothing while the field
    /// answers a question or a plan: there a `/` is just text.
    private var suggestion: SlashSuggestion {
        guard draft.hasPrefix("/"), !worktreeGone, waitingQuestion == nil, waitingPlan == nil,
              let store = model.sessions?.slashCommands, let worktree = model.worktree(id: session.worktreeId)
        else { return SlashSuggestion() }
        // An untrusted repo has its own list: the CLI leaves the repo's skills out there.
        let trusted = model.worktreeTrust[session.worktreeId].map { $0 == .trusted }
            ?? (model.repo(id: worktree.repoId)?.isTrusted ?? false)
        let commands = store.offered(repoId: worktree.repoId, trusted: trusted)
        // With its arguments a command is chosen already: the list is closed, the hint still needs the commands.
        guard let query = SlashCommands.query(in: draft) else { return SlashSuggestion(commands: commands) }
        return SlashSuggestion(commands: commands, query: query,
                               isTypedInFull: store.isCommand(query, repoId: worktree.repoId, trusted: trusted))
    }

    /// The keys of the `/` list while it is open. ↩ fills the chosen command in, unless a whole command stands there
    /// already: then it sends, as always.
    private func listKey(_ key: PromptListKey) -> Bool {
        let suggestion = suggestion
        guard !listClosed, suggestion.isOpen else { return false }
        let matches = suggestion.matches
        switch key {
        case .cancel:
            listClosed = true
            return true
        case .up, .down:
            guard !matches.isEmpty else { return false }
            chosenRow = (min(chosenRow, matches.count - 1) + (key == .up ? matches.count - 1 : 1)) % matches.count
            return true
        case .complete, .accept:
            guard matches.indices.contains(chosenRow) else { return false }
            if key == .accept, suggestion.isTypedInFull { return false }
            choose(matches[chosenRow])
            return true
        }
    }

    private func choose(_ command: SlashCommand) {
        draft = SlashCommands.completion(command)
    }

    /// Under the field: what typing does now.
    private var hint: String? {
        if runtime.pending.contains(where: { $0.kind == .question && $0.agentId == nil && $0.request.serverQuestion == nil }) {
            return String(localized: "Aanbevolen is wat Claude zelf zou kiezen. Het staat bovenaan.")
        }
        if waitingPlan != nil { return String(localized: "Wat je typt, gaat als feedback op het plan.") }
        return nil
    }

    private var placeholder: String {
        if worktreeGone { return String(localized: "De worktree is opgeruimd; deze sessie kan niet verder.") }
        if waitingQuestion != nil { return String(localized: "Typ je eigen antwoord") }
        if waitingPlan != nil { return String(localized: "Of geef feedback op het plan…") }
        if runtime.pending.contains(where: { $0.kind == .question }) {
            return String(localized: "Antwoord in de kaart; een bericht leest Claude daarna")
        }
        guard runtime.turnActive else { return String(localized: "Typ een bericht, of plak een link of tekst") }
        return runtime.takesMessagesDuringTurn && session.pause == nil
            ? String(localized: "Typ gerust verder; Claude leest het bij de volgende stap…")
            : String(localized: "Typ alvast verder; het bericht gaat mee na deze beurt…")
    }

    /// A plan that waits for approval: what you type is feedback on it.
    private var waitingPlan: PendingRequest? {
        runtime.pending.first { $0.kind == .plan }
    }

    /// A question you answer here: what you type is your own answer. The others have their fields in the card.
    private var waitingQuestion: PendingRequest? {
        runtime.pending.first(where: \.isAnsweredInMessageField)
    }

    private var canSend: Bool {
        !worktreeGone && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty)
    }

    /// The size first: with a window of 1M the share stays small while the context is already large.
    private var contextText: String? {
        guard let tokens = runtime.contextTokens ?? session.contextTokens, tokens > 0 else { return nil }
        guard let window = session.contextWindow, window > 0 else { return "Context \(Format.tokens(tokens))" }
        let percent = Int((Double(tokens) / Double(window) * 100).rounded())
        return "Context \(Format.tokens(tokens)) / \(Format.tokens(window)) · \(percent)%"
    }

    private var contextIsLarge: Bool {
        guard let tokens = runtime.contextTokens ?? session.contextTokens else { return false }
        return ContextSize(tokens: tokens, limit: runtime.contextUsage?.maxTokens) != .normal
    }

    private func send() {
        guard canSend else { return }
        if let question = waitingQuestion, images.isEmpty {
            let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            let answers = Dictionary(question.request.questions.map { ($0.question, text) }, uniquingKeysWith: { a, _ in a })
            model.answer(question, question.request.answering(answers), summary: text)
            draft = ""
            return
        }
        if let plan = waitingPlan {
            // The answer to a plan is a permission answer: text only (SPEC, Besluiten).
            guard images.isEmpty else {
                problem = String(localized: "Feedback op een plan gaat zonder afbeeldingen. Haal ze weg, of stuur ze na het plan als vervolgbericht.")
                return
            }
            model.revisePlan(plan, feedback: draft)
            draft = ""
            return
        }
        model.sessions?.send(UserMessage(text: draft, images: images), to: id, delivery: .duringTurn)
        draft = ""
        images = []
        model.updateKeepAwake()
    }

    private func attach(_ inputs: [PromptImageInput]) {
        Task { problem = await attachImages(inputs, to: $images) }
    }
}

/// The pull request of the worktree: state, CI checks, and a red build to Claude in one click.
struct PullRequestSection: View {
    var session: Session
    var worktree: Worktree

    @Environment(AppModel.self) private var model

    var body: some View {
        if let number = worktree.prNumber, worktree.status == .prOpen || worktree.status == .merged, let wid = worktree.id {
            let status = model.pullRequests?.statuses[wid]
            VStack(alignment: .leading, spacing: 8) {
                PanelHeading(title: "Pull request")
                HStack {
                    if let link = (status?.info.url ?? worktree.prUrl).flatMap(URL.init(string:)) {
                        Link("#\(number)", destination: link)
                    } else {
                        Text("#\(number)")
                    }
                    if let title = status?.info.title { Text(title).lineLimit(1).foregroundStyle(.secondary) }
                    Spacer()
                    Text(stateText(status)).foregroundStyle(.secondary)
                }
                .font(.callout)
                if worktree.status == .merged {
                    if let note = model.pullRequests?.mergeNotes[wid] {
                        Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else if let status {
                    ChecksLabel(summary: status.summary)
                    let failed = status.checks.filter { $0.bucket == .fail || $0.bucket == .cancel }
                    ForEach(failed) { check in
                        HStack {
                            Image(systemName: "xmark").foregroundStyle(.signalRed)
                            if let link = check.link.flatMap(URL.init(string:)), !(check.link ?? "").isEmpty {
                                Link(check.name, destination: link)
                            } else {
                                Text(check.name)
                            }
                        }
                        .font(.caption)
                    }
                    if !failed.isEmpty {
                        Button("Fout naar Claude sturen") {
                            if let id = session.id {
                                model.sessions?.send(ChecksSummary.failureMessage(status.checks, pullRequest: number), to: id,
                                                     delivery: .duringTurn)
                                model.updateKeepAwake()
                            }
                        }
                        .disabled(session.status == .done)
                    }
                    if let error = status.error {
                        Text(error).font(.caption).foregroundStyle(.signalOrange).lineLimit(3)
                    }
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text("Bijgewerkt \(Format.elapsed(since: status.checkedAt, now: context.date)) geleden")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                }
                if worktree.status == .prOpen {
                    Button("Vernieuwen") { Task { await model.pullRequests?.refresh(wid) } }
                        .controlSize(.small)
                }
            }
        }
    }

    private func stateText(_ status: PullRequestMonitor.Status?) -> String {
        if worktree.status == .merged { return String(localized: "Gemerged") }
        guard let info = status?.info else { return String(localized: "Open") }
        switch info.state {
        case .open: return info.isDraft == true ? String(localized: "Concept") : String(localized: "Open")
        case .closed: return String(localized: "Gesloten")
        case .merged: return String(localized: "Gemerged")
        }
    }
}

/// "3 controles geslaagd" with a coloured icon.
struct ChecksLabel: View {
    var summary: ChecksSummary

    var body: some View {
        Label {
            Text(summary.text)
        } icon: {
            switch summary {
            case .none: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
            case .pending: Image(systemName: "clock").foregroundStyle(.signalOrange)
            case .passed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.signalGreen)
            case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.signalRed)
            }
        }
        .font(.callout)
    }
}
