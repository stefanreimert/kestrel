import Foundation
import Testing
@testable import KestrelCore

/// *Agents en worktrees*: open work first, delegated agents under their main agent, merged work last.
struct WorktreeTableTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func worktree(_ id: Int64, minutes: Double, parent: Int64? = nil, status: WorktreeState = .active) -> Worktree {
        var worktree = Worktree(id: id, repoId: 1, path: "/tmp/wt/\(id)", branch: "kestrel/\(id)", baseBranch: "main",
                                port: nil, createdAt: start.addingTimeInterval(minutes * 60), status: status)
        worktree.parentWorktreeId = parent
        return worktree
    }

    func order(_ worktrees: [Worktree]) -> [String] {
        WorktreeTable.order(worktrees).map { String(repeating: "↳", count: $0.depth) + String($0.worktreeId) }
    }

    @Test func delegatedAgentsComeUnderTheirMainAgent() {
        let worktrees = [
            worktree(1, minutes: 0),
            worktree(2, minutes: 5),
            worktree(3, minutes: 10, parent: 1),
            worktree(4, minutes: 12, parent: 3),
            worktree(5, minutes: 11, parent: 1),
        ]
        #expect(order(worktrees) == ["1", "↳3", "↳↳4", "↳5", "2"])
    }

    @Test func mergedWorkComesLast() {
        let worktrees = [
            worktree(1, minutes: 0, status: .merged),
            worktree(2, minutes: 5, status: .prOpen),
            worktree(3, minutes: 1),
        ]
        #expect(order(worktrees) == ["3", "2", "1"])
    }

    @Test func aDelegatedAgentWithoutItsMainAgentStandsAlone() {
        #expect(order([worktree(7, minutes: 0, parent: 99), worktree(8, minutes: -1)]) == ["8", "7"])
        // A loop of parents still lists every worktree once.
        #expect(order([worktree(1, minutes: 0, parent: 2), worktree(2, minutes: 1, parent: 1)]).count == 2)
    }
}
