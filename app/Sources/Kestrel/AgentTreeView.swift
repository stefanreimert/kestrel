import SwiftUI
import KestrelCore

/// The tree (PLAN fase 7): per project the agents with their subagents, with status, model and what
/// the agent does now. In Toezicht the agents of every project. ↑↓ choose, ←→ fold and unfold an agent, J goes to the
/// next thing that waits for you.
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
            if case .project(let id) = model.scope {
                Button {
                    model.newAgent(projectId: id)
                } label: {
                    Image(systemName: "plus")
                }
                .controlSize(.small)
                .help("Nieuwe agent (⌘N)")
                .accessibilityLabel("Nieuwe agent")
            }
            Toggle("Alleen wat loopt", isOn: $model.onlyRunning)
                .toggleStyle(.button)
                .controlSize(.small)
                .help("Verberg wat klaar of gestopt is")
        }
    }

    private var title: String {
        switch model.scope {
        case .toezicht, .inbox, .usage: String(localized: "Toezicht")
        case .project(let id): workspace.project(id)?.project.name ?? ""
        }
    }

    private var scopeNodes: [AgentNode] {
        switch model.scope {
        case .toezicht, .inbox, .usage: workspace.projects.flatMap(\.nodes)
        case .project(let id): workspace.project(id)?.nodes ?? []
        }
    }

    /// "2 projecten · 3 agents bezig".
    private var meta: String {
        let busy = workspace.busyCount(scopeNodes)
        var parts: [String] = []
        if case .project = model.scope {} else {
            let count = workspace.projects.count
            parts.append(count == 1 ? String(localized: "1 project") : String(localized: "\(count) projecten"))
        }
        parts.append(busy == 1 ? String(localized: "1 agent bezig") : String(localized: "\(busy) agents bezig"))
        return parts.joined(separator: " · ")
    }

    private var waiting: [WaitingItem] {
        switch model.scope {
        case .toezicht, .inbox, .usage: workspace.waiting
        case .project(let id): workspace.waiting(projectId: id)
        }
    }

    // MARK: Rows

    private enum Row: Identifiable {
        case project(ProjectBranch)
        case empty(id: String, text: String)
        case node(AgentNode, depth: Int)
        /// A subagent or background command under the session of a node.
        case subagent(SubagentNode, sessionId: Int64, depth: Int)
        /// "en nog 3 eerdere hulpagents".
        case more(id: String, text: String, depth: Int)

        var id: String {
            switch self {
            case .project(let project): "project-\(project.id)"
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
                // The overview: the agents, without their subagents.
                let nodes = visible(project.nodes).map { Row.node($0, depth: 0) }
                return [.project(project)] + (nodes.isEmpty ? [.empty(id: "p\(project.id)", text: String(localized: "Geen lopend werk"))] : nodes)
            }
        case .project(let id):
            guard let project = workspace.project(id) else { return [] }
            return nodeRows(project)
        }
    }

    private func nodeRows(_ project: ProjectBranch) -> [Row] {
        let nodes = visible(project.nodes)
        guard !nodes.isEmpty else {
            let text = project.nodes.isEmpty ? String(localized: "Geen lopend werk") : String(localized: "Niets dat loopt")
            return [.empty(id: "p\(project.id)", text: text)]
        }
        let shown = Set(nodes.compactMap(\.worktreeId))
        return nodes.flatMap { node -> [Row] in
            let depth = node.parentWorktreeId.map(shown.contains) == true ? 1 : 0
            return [Row.node(node, depth: depth)] + subagentRows(node, depth: depth + 1)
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

    /// With *Alleen wat loopt*: what runs or waits.
    private func visible(_ nodes: [AgentNode]) -> [AgentNode] {
        guard model.onlyRunning else { return nodes }
        return nodes.filter { !$0.state.isQuiet }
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
                    foldable: agentTree(node) != nil && model.scope != .toezicht,
                    folded: model.collapsed.contains(node.id), waiting: workspace.waiting.contains { $0.nodeId == node.id }) {
                toggle(node.id)
            }
            .tag(model.selection(for: node))
            .contextMenu {
                if case .draft(let id) = node.kind, let draft = model.draft(id: id), !draft.isStarting {
                    Button("Weggooien") { model.discard(draft) }
                }
            }
        }
    }

    private func countText(_ busy: Int) -> some View {
        Text(busy > 0 ? String(localized: "\(busy) bezig") : String(localized: "stil"))
            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
    }

    // MARK: Keys

    private var selectedNode: AgentNode? {
        switch model.selection {
        case .session(let id), .subagent(let id, _): workspace.node(sessionId: id)
        case .worktree(let id): workspace.node(worktreeId: id)
        case .draft(let id): workspace.node(id: AgentNode.Kind.draft(id).nodeId)
        default: nil
        }
    }

    private func toggle(_ id: String) {
        if model.collapsed.contains(id) { model.collapsed.remove(id) } else { model.collapsed.insert(id) }
    }

    /// ← folds the selected agent, or goes up from a subagent to the agent that started it; → unfolds.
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
        if agentTree(node) != nil, fold != model.collapsed.contains(node.id) {
            if fold { model.collapsed.insert(node.id) } else { model.collapsed.remove(node.id) }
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
        model.selection = model.selection(for: node)
    }
}

/// One agent in the tree.
private struct NodeRow: View {
    var node: AgentNode
    var depth: Int
    var foldable: Bool
    var folded: Bool
    var waiting: Bool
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

    /// "Bezig · ◌ Bash(npm test)".
    private var subline: String {
        var parts = [node.state.displayName]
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

/// "$6,10": what an agent cost so far, estimated (decision V).
struct NodeCost: View {
    var node: AgentNode

    @Environment(AppModel.self) private var model

    var body: some View {
        let spent = node.worktreeId.map(model.costs.worktree) ?? 0
        if spent >= 0.01 {
            Text(Money.format(spent))
                .foregroundStyle(.secondary)
                .font(.caption.monospacedDigit())
                .fixedSize()
                .padding(.top, 1)
                .help(String(localized: "Geschatte kosten"))
        }
    }
}

/// The status colour of an agent, as in the design: green busy, orange waits for you, purple review.
struct StateDot: View {
    var state: AgentState

    var body: some View {
        Circle().fill(state.tint)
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
        case .new: .secondary
        case .idle, .done, .merged: .gray
        case .queued: .gray
        case .running: .signalGreen
        case .waiting: .signalOrange
        case .review: .signalPurple
        case .prOpen: .signalBlue
        case .failed, .stopped: .signalRed
        }
    }
}
