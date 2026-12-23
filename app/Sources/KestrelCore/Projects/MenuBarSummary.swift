import Foundation

/// What the menu bar panel shows (spec, *Menubalk en meldingen*): what waits on you and what is ready for
/// review, oldest first, and per agent how many agents work on it and what it cost so far.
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

    /// At most this many waiting items, reviews and busy rows; the rest is in Kestrel.
    public static let limit = 6

    /// *Wacht op jou*: the first few things an agent stands still for.
    public var waiting: [WaitingItem]
    /// All of them: the number on the icon, the same one as *Voor jou* and the status line (`Workspace.blocking`).
    public var waitingCount: Int
    /// *Klaar voor review*: the first few, and how many there are.
    public var reviews: [WaitingItem]
    public var reviewCount: Int
    public var busy: [Busy]
    /// Agents at work, as in the status line.
    public var busyAgents: Int

    /// - Parameters:
    ///   - cost: the estimated cost of an agent.
    ///   - subagents: running subagents per session id.
    public init(_ workspace: Workspace, cost: (AgentNode) -> Double, subagents: [Int64: Int] = [:]) {
        waitingCount = workspace.blocking.count
        waiting = Array(workspace.blocking.prefix(Self.limit))
        reviewCount = workspace.reviews.count
        reviews = Array(workspace.reviews.prefix(Self.limit))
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

    /// The count on the menu bar icon: what waits on you, or nothing. A review does not count: nothing stands still
    /// for it.
    public var badge: String? { waitingCount > 0 ? String(waitingCount) : nil }
}

/// The lists of the menu bar panel: what waits, every agent at work at every layer, and what is done.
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
        if item.kind == .message, let project = workspace.project(item.projectId) {
            return [project.project.name, localized("Projectchat"), item.title].joined(separator: " › ")
        }
        guard let node = workspace.node(id: item.nodeId) else { return item.title }
        var parts: [String] = []
        if let project = workspace.project(node.projectId) { parts.append(project.project.name) }
        if let parent = node.parentWorktreeId.flatMap({ workspace.node(worktreeId: $0) }) { parts.append(parent.title) }
        parts.append(node.title)
        return parts.joined(separator: " › ")
    }

    /// *Wacht op jou* in the panel: questions, plans, errors; reviews go under *Klaar*.
    public var forYou: [WaitingItem] { waiting }
    /// *Klaar*: agents done that wait for your review.
    public var done: [WaitingItem] { reviews }
}
