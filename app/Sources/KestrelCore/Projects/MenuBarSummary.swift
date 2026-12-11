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
