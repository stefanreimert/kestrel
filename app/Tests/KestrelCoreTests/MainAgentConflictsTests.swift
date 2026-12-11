import Foundation
import Testing
@testable import KestrelCore

/// A collision is between main agents; a main agent and its own agents sort it out themselves.
struct MainAgentConflictsTests {
    func worktree(_ id: Int64, parent: Int64? = nil) -> Worktree {
        var worktree = Worktree(id: id, repoId: 1, path: "/tmp/wt/\(id)", branch: "kestrel/\(id)", baseBranch: "main", port: nil)
        worktree.parentWorktreeId = parent
        return worktree
    }

    /// Main agent 1 with agents 2 and 3 (3 under 2); main agent 4 with agent 5; main agent 6.
    var worktrees: [Worktree] {
        [worktree(1), worktree(2, parent: 1), worktree(3, parent: 2), worktree(4), worktree(5, parent: 4), worktree(6)]
    }

    @Test func overlapWithinOneMainAgentIsNoCollision() {
        let overlaps = [WorktreeOverlap(first: 1, second: 2, files: ["a.ts"]),
                        WorktreeOverlap(first: 2, second: 3, files: ["b.ts"])]
        #expect(MainAgentConflicts.conflicts(overlaps, worktrees: worktrees).isEmpty)
    }

    @Test func overlapBetweenTheirAgentsIsACollisionOfTheMainAgents() {
        let overlaps = [WorktreeOverlap(first: 3, second: 5, files: ["b.ts", "a.ts"]),
                        WorktreeOverlap(first: 4, second: 1, files: ["c.ts", "a.ts"]),
                        WorktreeOverlap(first: 6, second: 2, files: ["d.ts"])]
        let conflicts = MainAgentConflicts.conflicts(overlaps, worktrees: worktrees)
        #expect(conflicts == [
            .init(first: 1, second: 4, files: ["a.ts", "b.ts", "c.ts"]),
            .init(first: 1, second: 6, files: ["d.ts"]),
        ])
        #expect(conflicts[0].subject == "conflict:1-4")
    }

    @Test func youHearOfConflictsWithTheBaseAndBetweenMainAgents() {
        #expect(MainAgentConflicts.notifies(.base(worktreeId: 3), worktrees: worktrees))
        #expect(MainAgentConflicts.notifies(.pair(3, 5), worktrees: worktrees))
        #expect(MainAgentConflicts.notifies(.pair(1, 6), worktrees: worktrees))
        // Within main agent 1 and its own agents: no notification.
        #expect(!MainAgentConflicts.notifies(.pair(1, 2), worktrees: worktrees))
        #expect(!MainAgentConflicts.notifies(.pair(1, 3), worktrees: worktrees))
        #expect(!MainAgentConflicts.notifies(.pair(4, 5), worktrees: worktrees))
    }

    @Test func aLoopOfParentsDoesNotHang() {
        let loop = [worktree(1, parent: 2), worktree(2, parent: 1), worktree(3)]
        #expect(MainAgentConflicts.conflicts([WorktreeOverlap(first: 1, second: 3, files: ["x"])], worktrees: loop).count == 1)
    }
}
