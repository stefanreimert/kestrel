import Foundation

/// The order of *Agents en worktrees* in the project overview (Project.html): open work first and merged work
/// last, each oldest first, with an agent's delegated agents right under it (↳), at every layer.
public enum WorktreeTable {
    public struct Entry: Equatable, Sendable {
        public var worktreeId: Int64
        /// 0 for a main agent; 1 for an agent it delegated to, and so on.
        public var depth: Int
    }

    public static func order(_ worktrees: [Worktree]) -> [Entry] {
        let ids = Set(worktrees.compactMap(\.id))
        let sorted = worktrees.filter { $0.id != nil }.sorted { a, b in
            if a.isFinished != b.isFinished { return !a.isFinished }
            return a.createdAt < b.createdAt
        }
        var children: [Int64: [Worktree]] = [:]
        var roots: [Worktree] = []
        for worktree in sorted {
            // A delegated agent whose main agent is not in the list stands on its own.
            if let parent = worktree.parentWorktreeId, ids.contains(parent), parent != worktree.id {
                children[parent, default: []].append(worktree)
            } else {
                roots.append(worktree)
            }
        }
        var entries: [Entry] = []
        var seen: Set<Int64> = []
        func add(_ worktree: Worktree, depth: Int) {
            guard let id = worktree.id, seen.insert(id).inserted else { return }
            entries.append(Entry(worktreeId: id, depth: depth))
            for child in children[id] ?? [] { add(child, depth: depth + 1) }
        }
        for root in roots { add(root, depth: 0) }
        // A loop of parents has no root: its worktrees come last, on their own.
        for worktree in sorted where !seen.contains(worktree.id ?? -1) { add(worktree, depth: 0) }
        return entries
    }
}

private extension Worktree {
    var isFinished: Bool { status == .merged || status == .removed }
}
