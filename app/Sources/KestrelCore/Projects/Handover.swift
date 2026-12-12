import Foundation

/// Whose move it is when an agent's turn is over (spec, Besluiten, *Review alleen waar het hoort*). A delegated agent
/// hands its work to its main agent, and a main agent is ready for your review only once none of its agents is
/// still out.
public enum Handover: Sendable, Equatable {
    /// A main agent without agents that are still out: its review is yours.
    case main
    /// An agent a main agent delegated to: its main agent merges the work.
    case delegated
    /// A main agent with agents that work or are not merged into its branch yet.
    case awaitingAgents
}

/// The handover of every worktree of a set, e.g. a repo's worktrees or all of them.
public struct Handovers: Sendable {
    private let present: Set<Int64>
    private let withAgentsOut: Set<Int64>

    /// Removed worktrees do not count: an agent whose main agent is gone stands on its own.
    public init(_ worktrees: [Worktree]) {
        let kept = worktrees.filter { $0.status != .removed }
        present = Set(kept.compactMap(\.id))
        withAgentsOut = Set(kept.filter { $0.mergedIntoParentAt == nil }.compactMap(\.parentWorktreeId))
    }

    public func of(_ worktree: Worktree) -> Handover {
        if let parent = worktree.parentWorktreeId, present.contains(parent) { return .delegated }
        guard let id = worktree.id, withAgentsOut.contains(id) else { return .main }
        return .awaitingAgents
    }
}
