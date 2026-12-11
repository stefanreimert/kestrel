import Foundation

/// What the menu bar panel shows (Menubalk.dc.html; PLAN, fase 10 task 1): what waits for you, oldest first, and per
/// agent how many agents work on it and what it cost so far.
public struct MenuBarSummary: Sendable {
    public struct Busy: Identifiable, Sendable, Hashable {
        /// The agent's node in the tree.
        public var nodeId: String
        public var title: String
        /// Main agents whose turn runs or waits in the queue, plus their running subagents.
        public var agents: Int
        public var costUsd: Double

        public var id: String { nodeId }
    }

    /// At most this many waiting items and busy rows; the rest is in Kestrel.
    public static let limit = 6

    public var waiting: [WaitingItem]
    public var waitingCount: Int
    public var busy: [Busy]
    /// Agents at work, as in the status line.
    public var busyAgents: Int

    /// - Parameters:
    ///   - cost: the estimated cost of an agent.
    ///   - subagents: running subagents per session id.
    public init(_ workspace: Workspace, cost: (AgentNode) -> Double, subagents: [Int64: Int] = [:]) {
        waitingCount = workspace.waiting.count
        waiting = Array(workspace.waiting.prefix(Self.limit))
        busyAgents = workspace.busyCount
        var busy: [Busy] = []
        for node in workspace.projects.flatMap(\.nodes) {
            let working = node.state == .running || node.state == .queued ? 1 : 0
            let agents = working + (node.sessionId.flatMap { subagents[$0] } ?? 0)
            guard agents > 0 else { continue }
            busy.append(Busy(nodeId: node.id, title: node.title, agents: agents, costUsd: cost(node)))
        }
        busy.sort { ($0.agents, $1.title) > ($1.agents, $0.title) }
        self.busy = Array(busy.prefix(Self.limit))
    }

    /// The count on the menu bar icon: what waits for you, or nothing.
    public var badge: String? { waitingCount > 0 ? String(waitingCount) : nil }
}

/// The lists of the menu bar panel (Menubalk.html): what waits, every agent at work at every layer, and what is done.
extension MenuBarSummary {
    /// One agent at work: a main agent, a delegated agent or a helper.
    public struct AgentLine: Identifiable, Sendable, Equatable {
        public var id: String
        public var item: TreeRow.Item
        public var title: String
        public var model: ModelChoice?
        /// What a main agent does; "agent van Valuta" or "hulpagent van Koersen" for the others.
        public var context: String
        public var since: Date?
    }

    /// Every agent at work, in the order of the tree: the ones that work, and a main agent whose agents work.
    public static func agentsAtWork(_ tree: MainTree, limit: Int = 8) -> [AgentLine] {
        var lines: [AgentLine] = []
        for project in tree.projects {
            for row in project.rows {
                let working = row.state == .running || row.state == .queued
                guard working || (row.node != nil && row.below.busy > 0) else { continue }
                let parent = tree.parent(of: row.id)?.title
                let context: String
                switch row.item {
                case .agent(let node) where node.parentWorktreeId != nil && parent != nil:
                    context = localized("agent van \(parent ?? "")")
                case .helper where parent != nil:
                    context = localized("hulpagent van \(parent ?? "")")
                default:
                    context = row.line
                }
                var since: Date?
                if case .since(let date) = row.trailing { since = date }
                lines.append(AgentLine(id: row.id, item: row.item, title: row.title, model: row.model,
                                       context: context, since: since))
            }
        }
        return Array(lines.prefix(limit))
    }

    /// Under a waiting item: "kasboek › Valuta › Bedrag in euro tonen".
    public static func crumb(_ item: WaitingItem, in workspace: Workspace) -> String {
        guard let node = workspace.node(id: item.nodeId) else { return item.title }
        var parts: [String] = []
        if let project = workspace.project(node.projectId) { parts.append(project.project.name) }
        if let parent = node.parentWorktreeId.flatMap({ workspace.node(worktreeId: $0) }) { parts.append(parent.title) }
        parts.append(node.title)
        return parts.joined(separator: " › ")
    }

    /// *Wacht op jou* in the panel: questions, plans, errors; reviews go under *Klaar*.
    public var forYou: [WaitingItem] { waiting.filter { $0.kind != .review } }
    /// *Klaar*: agents done that wait for your review.
    public var done: [WaitingItem] { waiting.filter { $0.kind == .review } }
}
