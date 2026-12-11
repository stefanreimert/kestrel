import Foundation

/// *Botsing tussen hoofdagents* (spec, *Toezicht en Gebruik*): two main agents in the same files. Overlap between
/// worktrees is lifted to their main agents; overlap within one main agent and its own agents is for that main agent
/// to solve, not for Toezicht.
public enum MainAgentConflicts {
    public struct Conflict: Sendable, Equatable {
        /// The worktrees of the two main agents, the lower id first.
        public var first: Int64
        public var second: Int64
        /// Every file both touch, sorted.
        public var files: [String]

        /// Stays the same while the conflict lasts, for one signal per conflict.
        public var subject: String { "conflict:\(first)-\(second)" }
    }

    public static func conflicts(_ overlaps: [WorktreeOverlap], worktrees: [Worktree]) -> [Conflict] {
        let mainAgent = mainAgents(worktrees)
        var files: [String: Set<String>] = [:]
        var pairs: [String: (Int64, Int64)] = [:]
        for overlap in overlaps {
            let a = mainAgent(overlap.first), b = mainAgent(overlap.second)
            guard a != b else { continue }
            let pair = (min(a, b), max(a, b))
            let key = "\(pair.0)-\(pair.1)"
            pairs[key] = pair
            files[key, default: []].formUnion(overlap.files)
        }
        return pairs.map { key, pair in Conflict(first: pair.0, second: pair.1, files: (files[key] ?? []).sorted()) }
            .sorted { ($0.first, $0.second) < ($1.first, $1.second) }
    }

    /// Whether you get a notification of a new git conflict (Meldingen, *Nieuw conflict met main of tussen
    /// hoofdagents*): a worktree that conflicts with the base, or two worktrees of different main agents. Within one
    /// main agent and its own agents, that main agent merges the work and is told anyway (`AgentEvents.conflict`).
    public static func notifies(_ key: ConflictKey, worktrees: [Worktree]) -> Bool {
        guard case .pair(let a, let b) = key else { return true }
        let mainAgent = mainAgents(worktrees)
        return mainAgent(a) != mainAgent(b)
    }

    /// The main agent of a worktree: the top of its `parentWorktreeId` chain, or itself. A loop stops where it closes.
    private static func mainAgents(_ worktrees: [Worktree]) -> (Int64) -> Int64 {
        let parents = Dictionary(worktrees.compactMap { w in w.id.map { ($0, w.parentWorktreeId) } },
                                 uniquingKeysWith: { a, _ in a })
        return { id in
            var current = id
            var seen: Set<Int64> = [id]
            while let parent = parents[current] ?? nil, seen.insert(parent).inserted { current = parent }
            return current
        }
    }
}
