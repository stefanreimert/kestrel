import SwiftUI
import KestrelCore

/// The tree (PLAN fase 7): per area the goals with their subtasks and the own features, with
/// status, model and what the agent does now. In Toezicht the goals and own features of every project.
/// ↑↓ choose, ←→ fold and unfold a goal, J goes to the next thing that waits for you.
struct AgentTreeView: View {
    var workspace: Workspace

    @Environment(AppModel.self) private var model
    @FocusState private var listFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 14)
                .padding(.top, 12)
                .padding(.bottom, 8)
            if !waiting.isEmpty {
                WaitingStrip(items: waiting)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
            }
            Divider()
            List(selection: $model.selection) {
                ForEach(rows) { row in
                    rowView(row)
                }
            }
            .listStyle(.inset)
            .focused($listFocused)
            .onKeyPress(.leftArrow) { fold(true) }
            .onKeyPress(.rightArrow) { fold(false) }
            .onKeyPress(characters: CharacterSet(charactersIn: "jJ"), phases: .down) { _ in
                nextWaiting()
                return .handled
            }
            Divider()
            Text(model.scope == .toezicht ? "↑ ↓ kiezen · J volgende die op je wacht"
                 : "↑ ↓ kiezen · ← → in- en uitklappen · J volgende die op je wacht")
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
        }
        .onAppear { listFocused = true }
    }

    // MARK: Header

    private var header: some View {
        @Bindable var model = model
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.title3.weight(.semibold)).lineLimit(1)
                Text(meta).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Toggle("Alleen wat loopt", isOn: $model.onlyRunning)
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Verberg wat klaar, gestopt of gepland is")
        }
    }

    private var title: String {
        switch model.scope {
        case .toezicht, .inbox, .usage: String(localized: "Toezicht")
        case .project(let id): workspace.project(id)?.project.name ?? ""
        case .area(let id): workspace.area(id)?.area.displayName ?? ""
        }
    }

    private var scopeNodes: [AgentNode] {
        switch model.scope {
        case .toezicht, .inbox, .usage: workspace.projects.flatMap(\.nodes)
        case .project(let id): workspace.project(id)?.nodes ?? []
        case .area(let id): workspace.area(id)?.nodes ?? []
        }
    }

    /// "Bus · 2 doelen · 3 agents bezig".
    private var meta: String {
        let nodes = scopeNodes
        let goals = nodes.filter(\.isGoal).count
        let busy = workspace.busyCount(nodes)
        var parts: [String] = []
        switch model.scope {
        case .toezicht, .inbox, .usage:
            let count = workspace.projects.count
            parts.append(count == 1 ? String(localized: "1 project") : String(localized: "\(count) projecten"))
        case .area(let id):
            if let projectId = workspace.area(id)?.area.projectId, let name = workspace.project(projectId)?.project.name {
                parts.append(name)
            }
        case .project:
            break
        }
        parts.append(goals == 1 ? String(localized: "1 doel") : String(localized: "\(goals) doelen"))
        parts.append(busy == 1 ? String(localized: "1 agent bezig") : String(localized: "\(busy) agents bezig"))
        return parts.joined(separator: " · ")
    }

    private var waiting: [WaitingItem] {
        switch model.scope {
        case .toezicht, .inbox, .usage: workspace.waiting
        case .project(let id): workspace.waiting(projectId: id)
        case .area(let id): workspace.waiting(areaId: id)
        }
    }

    // MARK: Rows

    private enum Row: Identifiable {
        case project(ProjectBranch)
        case area(AreaBranch)
        case empty(id: String, text: String)
        case node(AgentNode, depth: Int)
        /// A subagent or background command under the session of a node.
        case subagent(SubagentNode, sessionId: Int64, depth: Int)
        /// "en nog 3 eerdere hulpagents".
        case more(id: String, text: String, depth: Int)

        var id: String {
            switch self {
            case .project(let project): "project-\(project.id)"
            case .area(let area): "area-\(area.id)"
            case .empty(let id, _): "empty-\(id)"
            case .node(let node, _): node.id
            case .subagent(let node, let sessionId, _): "agent-\(sessionId)-\(node.id)"
            case .more(let id, _, _): "more-\(id)"
            }
        }
    }

    private var rows: [Row] {
        switch model.scope {
        case .toezicht, .inbox, .usage:
            return workspace.projects.flatMap { project -> [Row] in
                // The overview: goals and own features, without their subtasks.
                let nodes = visible(project.nodes).map { Row.node($0, depth: 0) }
                return [.project(project)] + (nodes.isEmpty ? [.empty(id: "p\(project.id)", text: String(localized: "Geen lopend werk"))] : nodes)
            }
        case .project(let id):
            guard let project = workspace.project(id) else { return [] }
            return project.areas.flatMap { area in [Row.area(area)] + nodeRows(area) }
        case .area(let id):
            guard let area = workspace.area(id) else { return [] }
            return nodeRows(area)
        }
    }

    private func nodeRows(_ area: AreaBranch) -> [Row] {
        let nodes = visible(area.nodes)
        guard !nodes.isEmpty else {
            let text = area.nodes.isEmpty ? String(localized: "Geen lopend werk") : String(localized: "Niets dat loopt")
            return [.empty(id: "a\(area.id)", text: text)]
        }
        return nodes.flatMap { node -> [Row] in
            var rows = [Row.node(node, depth: 0)]
            if !model.collapsed.contains(node.id) {
                rows += subagentRows(node, depth: 1)
                rows += visible(node.children).flatMap { [Row.node($0, depth: 1)] + subagentRows($0, depth: 2) }
            }
            return rows
        }
    }

    private func agentTree(_ node: AgentNode) -> AgentTree? {
        guard let sessionId = node.sessionId, let tree = model.sessions?.agentTree(sessionId), !tree.isEmpty else { return nil }
        return tree
    }

    /// The subagents and background commands of a node's session, under it (PLAN, fase 8).
    private func subagentRows(_ node: AgentNode, depth: Int) -> [Row] {
        guard let sessionId = node.sessionId, let tree = agentTree(node), !model.collapsed.contains(node.id) else { return [] }
        let (rows, hidden) = tree.rows(onlyRunning: model.onlyRunning)
        var result = rows.map { Row.subagent($0.node, sessionId: sessionId, depth: depth + $0.level) }
        if hidden > 0 {
            let text = hidden == 1 ? String(localized: "en nog 1 eerdere hulpagent") : String(localized: "en nog \(hidden) eerdere hulpagents")
            result.insert(.more(id: "\(sessionId)", text: text, depth: depth), at: 0)
        }
        return result
    }

    /// With *Alleen wat loopt*: what runs or waits, and goals with a subtask that does.
    private func visible(_ nodes: [AgentNode]) -> [AgentNode] {
        guard model.onlyRunning else { return nodes }
        return nodes.filter { node in node.flattened.contains { !$0.state.isQuiet } }
    }

    @ViewBuilder private func rowView(_ row: Row) -> some View {
        switch row {
        case .project(let project):
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 3).fill(project.project.color.tint).frame(width: 9, height: 9)
                Text(project.project.name).font(.callout.weight(.semibold))
                Spacer()
                countText(workspace.busyCount(project.nodes))
            }
            .padding(.top, 6)
            .tag(AppModel.Selection.project(project.id))
        case .area(let area):
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(area.area.displayName).font(.callout.weight(.semibold))
                Text(pathSummary(area)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                countText(workspace.busyCount(area.nodes))
            }
            .padding(.top, 6)
            .tag(AppModel.Selection.area(area.id))
        case .empty(_, let text):
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, 22)
                .selectionDisabled()
        case .subagent(let node, let sessionId, let depth):
            SubagentRow(node: node, depth: depth,
                        waiting: model.sessions?.openRequests.contains { $0.sessionId == sessionId && $0.agentId == node.id } == true)
                .tag(AppModel.Selection.subagent(sessionId: sessionId, taskId: node.id))
        case .more(_, let text, let depth):
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.leading, CGFloat(depth) * 16 + 22)
                .selectionDisabled()
        case .node(let node, let depth):
            NodeRow(node: node, depth: depth,
                    foldable: (depth == 0 && !node.children.isEmpty || agentTree(node) != nil) && model.scope != .toezicht,
                    folded: model.collapsed.contains(node.id), waiting: workspace.waiting.contains { $0.nodeId == node.id },
                    place: model.scope == .toezicht ? workspace.area(node.areaId)?.area.displayName : nil) {
                toggle(node.id)
            }
            .tag(model.selection(for: node))
        }
    }

    private func countText(_ busy: Int) -> some View {
        Text(busy > 0 ? String(localized: "\(busy) bezig") : String(localized: "stil"))
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
    }

    /// "src/users · api/users", with the repo when the project has more than one.
    private func pathSummary(_ area: AreaBranch) -> String {
        if area.area.isCross { return "" }
        let manyRepos = (workspace.project(area.area.projectId)?.repoIds.count ?? 0) > 1
        return area.paths.map { path in
            guard manyRepos, let repo = model.repo(id: path.repoId) else { return path.path }
            return "\(repo.name): \(path.path)"
        }
        .joined(separator: " · ")
    }

    // MARK: Keys

    private var selectedNode: AgentNode? {
        switch model.selection {
        case .goal(let id): workspace.node(id: "goal-\(id)")
        case .task(let id): workspace.node(id: "task-\(id)")
        case .session(let id), .subagent(let id, _): workspace.node(sessionId: id)
        case .worktree(let id): workspace.node(worktreeId: id)
        default: nil
        }
    }

    private func toggle(_ id: String) {
        if model.collapsed.contains(id) { model.collapsed.remove(id) } else { model.collapsed.insert(id) }
    }

    /// ← folds the selected goal or agent, or goes up: from a subagent to the agent that started it, from a subtask to
    /// its goal; → unfolds.
    private func fold(_ fold: Bool) -> KeyPress.Result {
        guard model.scope != .toezicht, let node = selectedNode else { return .ignored }
        if case .subagent(let sessionId, let taskId) = model.selection {
            guard fold else { return .ignored }
            if let parent = model.sessions?.agentTree(sessionId).node(taskId)?.parentId {
                model.selection = .subagent(sessionId: sessionId, taskId: parent)
            } else {
                model.selection = model.selection(for: node)
            }
            return .handled
        }
        if !node.isGoal, agentTree(node) != nil, fold != model.collapsed.contains(node.id) {
            if fold { model.collapsed.insert(node.id) } else { model.collapsed.remove(node.id) }
            return .handled
        }
        if node.isGoal {
            guard !node.children.isEmpty else { return .ignored }
            if fold { model.collapsed.insert(node.id) } else { model.collapsed.remove(node.id) }
            return .handled
        }
        if fold, let goalId = node.goalId {
            model.selection = .goal(goalId)
            return .handled
        }
        return .ignored
    }

    /// J: the next thing in view that waits for you, after the one selected.
    private func nextWaiting() {
        let items = waiting
        guard !items.isEmpty else { return }
        let current = selectedNode?.id
        let index = items.firstIndex { $0.nodeId == current }.map { ($0 + 1) % items.count } ?? 0
        // Skip more items of the same node: they are one row.
        let next = items[index...].first { $0.nodeId != current } ?? items[0]
        guard let node = workspace.node(id: next.nodeId) else { return }
        if let goalId = node.goalId, !node.isGoal { model.collapsed.remove("goal-\(goalId)") }
        if model.scope == .toezicht, !node.isGoal, node.goalId != nil {
            model.reveal(node)
        } else {
            model.selection = model.selection(for: node)
        }
    }
}

/// One goal, subtask or own feature in the tree.
private struct NodeRow: View {
    var node: AgentNode
    var depth: Int
    var foldable: Bool
    var folded: Bool
    var waiting: Bool
    /// The area, in Toezicht.
    var place: String?
    var toggle: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Group {
                if foldable {
                    Button(action: toggle) {
                        Image(systemName: folded ? "chevron.right" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14, height: 14)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(folded ? "Uitklappen" : "Inklappen")
                    .accessibilityLabel(folded ? "Uitklappen" : "Inklappen")
                } else {
                    Color.clear.frame(width: 14, height: 14)
                }
            }
            .padding(.leading, CGFloat(depth) * 16)
            StateDot(state: node.state)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if node.isGoal {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.caption)
                            .foregroundStyle(Color.accentColor)
                            .help("Doel met een orchestrator")
                    }
                    Text(node.title)
                        .fontWeight(depth == 0 ? .medium : .regular)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if let model = node.model {
                        ModelChip(model: model)
                    }
                }
                Text(subline)
                    .font(.caption)
                    .foregroundStyle(node.state == .waiting ? Color.signalOrange : node.state == .failed ? Color.signalRed : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            NodeCost(node: node)
            if waiting {
                Image(systemName: "hand.raised.fill")
                    .font(.caption)
                    .foregroundStyle(.signalOrange)
                    .help("Wacht op jou")
            }
        }
        .padding(.vertical, 2)
        .help(node.branch ?? "")
    }

    /// "deeltaak 2 · Bezig · ◌ Bash(npm test)".
    private var subline: String {
        var parts = [place, node.role, node.state.displayName].compactMap { $0 }
        if let now = node.now { parts.append("◌ " + now) }
        return parts.joined(separator: " · ")
    }
}

/// A subagent or background command in the tree: name, subject, model, and what it does now.
private struct SubagentRow: View {
    var node: SubagentNode
    var depth: Int
    var waiting: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Color.clear.frame(width: 14, height: 14)
                .padding(.leading, CGFloat(depth) * 16)
            StateDot(state: node.state(waiting: waiting))
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: node.kind == .command ? "terminal" : "person.crop.circle.badge.questionmark")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Text(node.title).lineLimit(1)
                    if !node.subject.isEmpty {
                        Text(node.subject).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    if let model = node.modelChoice {
                        ModelChip(model: model)
                    }
                }
                Text(subline)
                    .font(.caption)
                    .foregroundStyle(waiting ? Color.signalOrange : node.status == .failed ? Color.signalRed : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if waiting {
                Image(systemName: "hand.raised.fill")
                    .font(.caption)
                    .foregroundStyle(.signalOrange)
                    .help("Wacht op jou")
            }
        }
        .padding(.vertical, 2)
    }

    /// "subagent · Bezig · ◌ Read src/app.ts", "achtergrondtaak · Klaar".
    private var subline: String {
        var parts = [node.role, node.state(waiting: waiting).displayName]
        if node.stopRequested {
            parts.append(String(localized: "stopt…"))
        } else if node.isRunning, let activity = node.activity {
            parts.append("◌ " + activity)
        }
        return parts.joined(separator: " · ")
    }
}

/// "$6,10 / $10": what a goal or feature cost so far and its budget, both estimated (decision V).
struct NodeCost: View {
    var node: AgentNode

    @Environment(AppModel.self) private var model

    var body: some View {
        if let (spent, budget) = figures, spent >= 0.01 {
            let hot = budget.map { $0 > 0 && spent / $0 * 100 >= Double(model.settings.supervision.budgetWarnPercent) } ?? false
            HStack(spacing: 0) {
                Text(Money.format(spent)).foregroundStyle(hot ? Color.signalOrange : Color.secondary)
                if let budget { Text(verbatim: " / \(Money.format(budget))").foregroundStyle(.tertiary) }
            }
            .font(.caption.monospacedDigit())
            .fixedSize()
            .padding(.top, 1)
            .help(budget == nil ? String(localized: "Geschatte kosten") : String(localized: "Geschatte kosten van het budget"))
        }
    }

    private var figures: (Double, Double?)? {
        let costs = model.costs
        switch node.kind {
        case .goal(let id):
            guard let goal = model.orchestrator?.goals[id] else { return nil }
            let status = costs.budgetStatus(goal: goal)
            return (status.spentUsd, status.budgetUsd)
        case .task(let goalId, let taskId):
            guard let task = model.orchestrator?.tasks(goalId: goalId).first(where: { $0.id == taskId }) else { return nil }
            return (costs.task(task), task.budgetUsd)
        case .feature(let worktreeId):
            let worktree = model.worktree(id: worktreeId)
            return (costs.worktree(worktreeId), worktree.flatMap { costs.budget(ofWorktree: $0) })
        }
    }
}

/// The status colour of a goal or feature, as in the design: green busy, orange waits for you, purple review.
struct StateDot: View {
    var state: AgentState

    var body: some View {
        Group {
            if state == .planned {
                Circle().strokeBorder(Color.secondary, style: StrokeStyle(lineWidth: 1.2, dash: [2, 2]))
            } else {
                Circle().fill(state.tint)
            }
        }
        .frame(width: 8, height: 8)
        .accessibilityHidden(true)
    }
}

/// "Sonnet", "Opus" beside a name.
struct ModelChip: View {
    var model: ModelChoice

    var body: some View {
        Text(model.displayName)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(nsColor: .separatorColor)))
            .fixedSize()
    }
}

/// *Voor jou · 3* above the tree: what waits in view, with a way to handle it all.
struct WaitingStrip: View {
    var items: [WaitingItem]

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Circle().fill(Color.signalOrange).frame(width: 7, height: 7)
                Text("Voor jou · \(items.count)").font(.callout.weight(.semibold))
                Spacer()
                Button("Alles afhandelen") { model.openInbox(items.first?.id) }
                    .controlSize(.small)
            }
            ForEach(items.prefix(3)) { item in
                Button {
                    model.openInbox(item.id)
                } label: {
                    HStack(spacing: 6) {
                        Text(item.kind.displayName).fontWeight(.medium)
                        Text(item.title).lineLimit(1)
                        Text(item.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .font(.caption)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if items.count > 3 {
                Text("en nog \(items.count - 3)").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .background(Color.signalOrange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.signalOrange.opacity(0.35)))
    }
}

extension AgentState {
    var tint: Color {
        switch self {
        case .planned, .idle, .done, .merged, .sleeping: .gray
        case .queued: .gray
        case .running: .signalGreen
        case .waiting: .signalOrange
        case .review: .signalPurple
        case .prOpen: .signalBlue
        case .failed, .stopped: .signalRed
        }
    }
}
