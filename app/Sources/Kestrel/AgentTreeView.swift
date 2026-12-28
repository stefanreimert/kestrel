import SwiftUI
import KestrelCore

/// The left column of the main screen (spec, *Het hoofdscherm*): the search field, *Voor jou*, the
/// filters and per project the tree of main agent › delegated agent › helper. ↑↓ choose, ←→ fold and unfold, J goes
/// to the next thing that waits for you, ⌘N makes a new agent.
struct TreeColumn: View {
    var workspace: Workspace
    var tree: MainTree

    @Environment(AppModel.self) private var model
    @Environment(\.sidebarRowSize) private var rowSize
    @FocusState private var listFocused: Bool
    /// *Verwijderen…* of an agent, while its confirmation is open.
    @State private var removal: AgentRemovalRequest?

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                SearchField(text: $model.treeOptions.query)
                if !workspace.waiting.isEmpty {
                    WaitingBox(blocking: workspace.blocking, reviews: workspace.reviews)
                }
                filterBar
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 8)
            List(selection: $model.selection) {
                Group {
                    ForEach(tree.projects) { project in
                        projectHeader(project)
                        ForEach(project.groups) { group in
                            if let repo = group.repo {
                                repoHeader(repo, projectId: project.id)
                            }
                            ForEach(group.rows) { row in
                                if let selection = selection(for: row) {
                                    // The tag's type must be the list's own, not an optional of it, or nothing is selected.
                                    TreeRowView(row: row, toggle: { toggle(row.id) })
                                        .tag(selection)
                                        .contextMenu { contextMenu(row) }
                                } else {
                                    TreeRowView(row: row, toggle: { toggle(row.id) })
                                        .selectionDisabled()
                                }
                            }
                        }
                        // A repo heading without agents says nothing: its plus is the way in.
                        if project.rows.isEmpty, !project.showsRepos {
                            Text(emptyText(project))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .padding(.leading, 20)
                                .selectionDisabled()
                        }
                    }
                    if tree.projects.isEmpty {
                        emptyTree
                    }
                }
                .font(rowFont)
            }
            .listStyle(.sidebar)
            // The lowest rows a sidebar has, for the one-line rows; the other rows are higher by themselves.
            .environment(\.sidebarRowSize, .small)
            .focused($listFocused)
            .onKeyPress(.leftArrow) { fold(true) }
            .onKeyPress(.rightArrow) { fold(false) }
            .onKeyPress(characters: CharacterSet(charactersIn: "jJ"), phases: .down) { _ in
                nextWaiting()
                return .handled
            }
            // Without projects the empty tree offers the same button.
            if !tree.projects.isEmpty || model.treeOptions.isFiltering {
                newProjectButton
            }
            Divider()
            KeyHints()
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
        }
        .onAppear { listFocused = true }
        .agentRemoval($removal)
    }

    /// The text of a sidebar row at the size chosen in System Settings; the list itself has the small rows.
    private var rowFont: Font {
        switch rowSize {
        case .small: .subheadline
        case .large: .title3
        default: .body
        }
    }

    /// *Nieuw project…* at the foot of the tree, as *Nieuwe map* sits under the folders in Notes.
    private var newProjectButton: some View {
        HStack {
            Button {
                model.showNewProject = true
            } label: {
                Label("Nieuw project…", systemImage: "plus.circle")
            }
            .buttonStyle(.borderless)
            .help("Nieuw project (⇧⌘N)")
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    // MARK: Filters

    private var filterBar: some View {
        @Bindable var model = model
        return HStack(spacing: 8) {
            CompactSegments(options: TreeFilter.allCases, selection: $model.treeOptions.filter) { $0.displayName }
            Spacer(minLength: 0)
        }
        .controlSize(.small)
    }

    // MARK: Projects

    private func projectHeader(_ project: ProjectTree) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3)
                .fill(project.project.color.tint)
                .frame(width: 10, height: 10)
            Text(project.project.name)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
            CountDots(counts: project.counts, showsFailed: true)
            Spacer(minLength: 4)
            Button {
                model.newAgent(projectId: project.id)
            } label: {
                Image(systemName: "plus")
                    .font(.caption.weight(.semibold))
                    .frame(width: 18, height: 18)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("Nieuwe agent in \(project.project.name) (⌘N)")
            .accessibilityLabel("Nieuwe agent in \(project.project.name)")
        }
        .padding(.top, 8)
        .tag(AppModel.Selection.project(project.id))
        .contextMenu {
            Button("Nieuwe agent") { model.newAgent(projectId: project.id) }
            Button("Projectchat") { model.showProject(project.id) }
            Button("Project-overzicht") { model.showProjectOverview(project.id) }
            Button("Repo toevoegen…") {
                model.linkRepoProject = project.id
                model.showLinkRepo = true
            }
            Button("Ophalen van GitHub…") { model.openFetchFromGitHub(projectId: project.id) }
        }
    }

    /// A repo in a project with more repos (Besluiten, *Repo's in de boom*): its name, with a plus that starts a new
    /// agent in it. Not a row you can select.
    private func repoHeader(_ repo: Repo, projectId: Int64) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "folder")
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(repo.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 4)
            Button {
                model.newAgent(projectId: projectId, repoId: repo.id)
            } label: {
                Image(systemName: "plus")
                    .font(.caption2.weight(.semibold))
                    .frame(width: 18, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .help("Nieuwe agent in \(repo.name)")
            .accessibilityLabel("Nieuwe agent in \(repo.name)")
        }
        .padding(.leading, 4)
        .padding(.top, 4)
        .selectionDisabled()
        .contextMenu {
            Button("Nieuwe agent in \(repo.name)") { model.newAgent(projectId: projectId, repoId: repo.id) }
        }
    }

    private func emptyText(_ project: ProjectTree) -> String {
        if model.treeOptions.isFiltering {
            return String(localized: "Niets dat hier past")
        }
        return String(localized: "Nog geen agents. Het plusje start er een.")
    }

    @ViewBuilder private var emptyTree: some View {
        if model.treeOptions.isFiltering {
            Text("Niets gevonden")
                .font(.callout)
                .foregroundStyle(.secondary)
                .selectionDisabled()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Nog geen projecten").font(.callout.weight(.semibold))
                Text("Een project groepeert je repo's. Daarna start het plusje een agent.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Nieuw project…") { model.showNewProject = true }
            }
            .padding(.vertical, 8)
            .selectionDisabled()
        }
    }

    // MARK: Rows

    private func selection(for row: TreeRow) -> AppModel.Selection? {
        switch row.item {
        case .agent(let node): model.selection(for: node)
        case .helper(let helper, let sessionId): .subagent(sessionId: sessionId, taskId: helper.id)
        case .more: nil
        }
    }

    @ViewBuilder private func contextMenu(_ row: TreeRow) -> some View {
        if case .agent(let node) = row.item {
            if case .draft(let id) = node.kind, let draft = model.draft(id: id), !draft.isStarting {
                Button("Weggooien") { model.discard(draft) }
            }
            if let sessionId = node.sessionId {
                // In the queue for a slot or Toezicht's hold: let it go anyway, as the banner in its screen does.
                if node.queueReason?.canStartNow == true {
                    Button("Nu starten") { model.sessions?.startNow(sessionId) }
                    Divider()
                }
                Button("Onderbreken") { model.sessions?.interrupt(sessionId) }
                    .disabled(model.sessions?.runtime(sessionId)?.turnActive != true)
                Button("Stop") { model.sessions?.stop(sessionId) }
            }
            if let worktree = node.worktreeId.flatMap({ model.worktree(id: $0) }) {
                Divider()
                Button("Open worktree in Finder") { model.openInFinder(worktree.url) }
            }
            Button("Project-overzicht") { model.showProject(node.projectId) }
            if case .feature(let worktreeId) = node.kind, let worktree = model.worktree(id: worktreeId) {
                Divider()
                Button("Verwijderen…") { Task { removal = await model.removalRequest(worktree) } }
                    .disabled(!model.canRemoveAgent(worktreeId: worktreeId))
            }
        }
    }

    private func toggle(_ id: String) {
        if model.treeOptions.collapsed.contains(id) {
            model.treeOptions.collapsed.remove(id)
        } else {
            model.treeOptions.collapsed.insert(id)
        }
    }

    // MARK: Keys

    private var selectedRowId: String? {
        switch model.selection {
        case .session(let id): workspace.node(sessionId: id)?.id
        case .worktree(let id): workspace.node(worktreeId: id)?.id
        case .draft(let id): AgentNode.Kind.draft(id).nodeId
        case .subagent(let sessionId, let taskId): MainTree.helperRowId(sessionId: sessionId, taskId: taskId)
        default: nil
        }
    }

    /// ← folds the selected row, or goes up to the row above it; → unfolds.
    private func fold(_ fold: Bool) -> KeyPress.Result {
        guard let id = selectedRowId, let row = tree.row(id: id) else { return .ignored }
        if row.hasChildren, fold == row.isOpen, !model.treeOptions.isFiltering {
            toggle(id)
            return .handled
        }
        if fold, let parent = tree.parent(of: id), let selection = selection(for: parent) {
            model.selection = selection
            return .handled
        }
        return .ignored
    }

    /// J: the next thing that waits for you, after the one selected. What blocks an agent comes before the reviews.
    private func nextWaiting() {
        let items = workspace.waiting
        guard !items.isEmpty else { return }
        // The project chat has no row in the tree; its messages go by the project.
        var current = selectedRowId
        if case .project(let id) = model.selection { current = WaitingItem.projectNodeId(id) }
        let index = items.firstIndex { $0.nodeId == current }.map { ($0 + 1) % items.count } ?? 0
        // More items of the same agent are one row.
        let next = items[index...].first { $0.nodeId != current } ?? items[0]
        model.openWaiting(itemId: next.id)
    }
}

/// "Zoek een agent of project" with ⌘K beside it: filters the tree as you type; ⌘K searches everything.
private struct SearchField: View {
    @Binding var text: String

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Zoek een agent of project", text: $text)
                .textFieldStyle(.plain)
                .onExitCommand { text = "" }
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Zoekveld leegmaken")
            }
            Button {
                model.fileSearch = nil
                model.showSearch = true
            } label: {
                KeyCap(text: "⌘K")
            }
            .buttonStyle(.plain)
            .help("Zoeken en acties (⌘K)")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor)))
    }
}

/// *Voor jou · 3*: what stands still until you act, oldest first, and under it what is ready for review. The number
/// is the same one as in the status line, the menu bar and the Dock. A click opens the agent with its card.
struct WaitingBox: View {
    var blocking: [WaitingItem]
    var reviews: [WaitingItem]

    @Environment(AppModel.self) private var model

    private var accent: Color { blocking.isEmpty ? .signalPurple : .signalOrange }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(blocking.isEmpty ? String(localized: "Voor jou") : String(localized: "Voor jou · \(blocking.count)"))
                    .font(.caption.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(accent)
                Spacer()
                HStack(spacing: 4) {
                    KeyCap(text: "J")
                    Text("volgende").font(.caption).foregroundStyle(.secondary)
                }
            }
            rows(blocking, limit: 5)
            if !reviews.isEmpty {
                Text("Klaar voor review · \(reviews.count)")
                    .font(.caption2.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(Color.signalPurple)
                    .padding(.top, blocking.isEmpty ? 0 : 3)
                rows(reviews, limit: 3)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(accent.opacity(0.35)))
    }

    @ViewBuilder private func rows(_ items: [WaitingItem], limit: Int) -> some View {
        ForEach(items.prefix(limit)) { item in
            Button {
                model.openWaiting(itemId: item.id)
            } label: {
                HStack(spacing: 6) {
                    Circle().fill(item.kind.tint).frame(width: 6, height: 6)
                    Text(item.kind.displayName).fontWeight(.semibold)
                    Text(item.title).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 4)
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(Format.age(since: item.since, now: context.date))
                            .foregroundStyle(item.kind.isBlocking ? item.kind.tint : Color.secondary)
                            .monospacedDigit()
                    }
                }
                .font(.caption)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(item.detail)
        }
        if items.count > limit {
            Text("en nog \(items.count - limit)").font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// One row of the tree: fold arrow, status dot, name, model, what is under it and the time; below it what it does. A
/// finished helper is one light line with ↳.
private struct TreeRowView: View {
    var row: TreeRow
    var toggle: () -> Void

    @Environment(AppModel.self) private var model

    var body: some View {
        switch row.item {
        case .more:
            Text(row.title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, indent + 34)
                .selectionDisabled()
        default:
            if row.isFinishedHelper { finishedHelper } else { content }
        }
    }

    private var indent: CGFloat { CGFloat(row.depth) * 14 }

    /// "↳ Koersbronnen vergelijken": what it did, and "gestopt" when it did not finish. A click opens its report.
    private var finishedHelper: some View {
        HStack(spacing: 5) {
            chevron
            Text(verbatim: "↳").foregroundStyle(.tertiary).accessibilityHidden(true)
            Text(row.title).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if row.state == .stopped { trailing }
        }
        .font(.caption)
        .padding(.leading, indent)
        .help(help)
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 5) {
            chevron
            StateDot(state: row.state)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(row.title)
                        .fontWeight(row.state == .done || row.state == .merged ? .regular : .semibold)
                        .foregroundStyle(row.state == .done || row.state == .merged ? Color.secondary : Color.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let choice = row.model {
                        ModelChip(model: choice)
                    }
                    if let marks = row.node?.marks.filter(\.kind.showsInTree), !marks.isEmpty {
                        MarkGlyph(marks: marks)
                    }
                    if row.hasChildren {
                        CountDots(counts: row.below, showsFailed: false, showsDone: true)
                    }
                    Spacer(minLength: 4)
                    if let progress = row.node?.progress, progress.done < progress.total || row.state == .running {
                        // How far it is in its own task list.
                        Text(verbatim: progress.label)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .help("\(progress.done) van \(progress.total) taken klaar")
                    }
                    trailing
                }
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(row.line)
                        .font(row.state == .running ? .caption.monospaced() : .caption)
                        .foregroundStyle(lineColor)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                    if row.canAnswer {
                        Button("Beantwoorden") { answer() }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .padding(.leading, indent)
        .padding(.vertical, 2)
        .background {
            if row.state == .waiting {
                // Waits for you: a light orange row, as in the design.
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color.signalOrange.opacity(0.1))
                    .padding(.horizontal, -6)
                    .padding(.vertical, -2)
            }
        }
        .help(help)
    }

    @ViewBuilder private var chevron: some View {
        if row.hasChildren {
            Button(action: toggle) {
                Image(systemName: row.isOpen ? "chevron.down" : "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 12, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.treeOptions.isFiltering)
            .help(row.isOpen ? "Inklappen" : "Uitklappen")
            .accessibilityLabel(row.isOpen ? "Inklappen" : "Uitklappen")
        } else {
            Color.clear.frame(width: 12, height: 14)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch row.trailing {
        case .since(let date):
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(Format.age(since: date, now: context.date))
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(row.state == .waiting ? Color.signalOrange : Color.secondary)
        case .text(let text):
            Text(text)
                .font(.caption)
                .foregroundStyle(row.state == .failed ? Color.signalRed : Color.secondary)
        case nil:
            EmptyView()
        }
    }

    private var lineColor: Color {
        switch row.state {
        case .waiting: .signalOrange
        case .failed: .signalRed
        default: .secondary
        }
    }

    private var help: String {
        switch row.item {
        case .agent(let node): node.branch ?? ""
        case .helper(let helper, _): row.isFinishedHelper ? "\(helper.role) · \(row.line)" : helper.role
        case .more: ""
        }
    }

    /// *Beantwoorden*: the agent, with its card in the conversation.
    private func answer() {
        switch row.item {
        case .agent(let node):
            if let item = model.workspace.waiting.first(where: { $0.nodeId == node.id }) {
                model.openWaiting(itemId: item.id)
            } else {
                model.reveal(node)
            }
        case .helper(let helper, let sessionId):
            model.reveal(sessionId: sessionId, taskId: helper.id)
        case .more:
            break
        }
    }
}

/// "● 3 ● 1 · 2 klaar": what is busy, waits or is done, in the colours of the design.
struct CountDots: View {
    var counts: TreeCounts
    var showsFailed: Bool
    var showsDone = false

    var body: some View {
        HStack(spacing: 5) {
            dot(counts.busy, .signalGreen, help: "bezig")
            dot(showsFailed ? counts.waiting : counts.waiting + counts.failed, .signalOrange, help: "wacht op jou")
            if showsFailed { dot(counts.failed, .signalRed, help: "fout") }
            dot(counts.reviews, .signalPurple, help: "klaar voor review")
            if showsDone, counts.done > 0 {
                Text("\(counts.done) klaar")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
            }
        }
        .fixedSize()
    }

    @ViewBuilder private func dot(_ count: Int, _ color: Color, help: LocalizedStringKey) -> some View {
        if count > 0 {
            HStack(spacing: 2) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(verbatim: "\(count)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
            .help(help)
        }
    }
}

/// "↑ ↓ kiezen · ← → in- en uitklappen · ⌘N nieuwe agent" under the tree.
private struct KeyHints: View {
    var body: some View {
        HStack(spacing: 10) {
            hint(["↑", "↓"], "kiezen")
            hint(["←", "→"], "in- en uitklappen")
            hint(["⌘N"], "nieuwe agent")
            Spacer(minLength: 0)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private func hint(_ keys: [String], _ text: LocalizedStringKey) -> some View {
        HStack(spacing: 3) {
            ForEach(keys, id: \.self) { KeyCap(text: $0) }
            Text(text)
        }
    }
}

/// The status colour of an agent, as in the design: green busy, orange waits for you, purple review.
struct StateDot: View {
    var state: AgentState

    var body: some View {
        Group {
            if state == .idle || state == .awaitingAgents || state == .stopped || state == .new {
                // Waits for your message or for its agents, or stopped: a ring, as in the design.
                Circle().strokeBorder(state == .idle || state == .awaitingAgents ? Color.signalGreen : Color.secondary,
                                      lineWidth: 1.5)
            } else {
                Circle().fill(state.tint)
            }
        }
        .frame(width: 8, height: 8)
        .accessibilityHidden(true)
    }
}

/// A small mark beside an agent's name when Toezicht saw something. Orange when it
/// needs you, blue for information; what it is shows on hover and in the agent's screen.
struct MarkGlyph: View {
    var marks: [AgentMark]

    private var warns: Bool { marks.contains { $0.tone == .warn } }

    var body: some View {
        Image(systemName: warns ? "exclamationmark.triangle.fill" : "info.circle.fill")
            .font(.caption2)
            .foregroundStyle(warns ? Color.signalOrange : Color.signalBlue)
            .help(marks.map(\.text).joined(separator: "\n"))
            .accessibilityLabel(marks.map(\.text).joined(separator: ", "))
    }
}

/// "Sonnet", "Opus" beside a name.
struct ModelChip: View {
    var model: ModelChoice

    var body: some View {
        Text(model.shortName)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(nsColor: .separatorColor)))
            .fixedSize()
    }
}

extension AgentState {
    var tint: Color {
        switch self {
        case .new, .queued: .secondary
        case .idle, .done, .merged, .stopped, .handedIn: .gray
        case .running, .awaitingAgents: .signalGreen
        case .waiting: .signalOrange
        case .review: .signalPurple
        case .prOpen: .signalBlue
        case .failed: .signalRed
        }
    }
}

extension WaitingItem.Kind {
    var tint: Color {
        switch self {
        case .approval, .question, .plan, .paused, .login, .message: .signalOrange
        case .review: .signalPurple
        case .failed: .signalRed
        }
    }
}

extension Format {
    /// "<1 min", "6 min", "2 u", "3 d": how long ago, as in the tree.
    static func age(since date: Date, now: Date = Date()) -> String {
        let minutes = max(0, Int(now.timeIntervalSince(date))) / 60
        if minutes < 1 { return String(localized: "<1 min") }
        if minutes < 60 { return String(localized: "\(minutes) min") }
        if minutes < 24 * 60 { return String(localized: "\(minutes / 60) u") }
        return String(localized: "\(minutes / (24 * 60)) d")
    }
}
