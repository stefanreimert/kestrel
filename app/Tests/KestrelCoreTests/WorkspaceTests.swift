import Foundation
import Testing
@testable import KestrelCore

/// The main screen's model: tree, board and *Voor jou* (PLAN, fase 7 task 5).
struct WorkspaceTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    /// Two projects: Bus (repo 1) with Users, Ritten and *Meerdere onderdelen*; Zorg (repo 2) with only the latter.
    func snapshot() -> WorkspaceSnapshot {
        var s = WorkspaceSnapshot()
        s.projects = [Project(id: 2, name: "Zorg"), Project(id: 1, name: "Bus")]
        s.areas = [
            Area(id: 10, projectId: 1, name: Area.crossName, isCross: true),
            Area(id: 11, projectId: 1, name: "Users", sortOrder: 1),
            Area(id: 12, projectId: 1, name: "Ritten", sortOrder: 2),
            Area(id: 20, projectId: 2, name: Area.crossName, isCross: true),
        ]
        s.paths = [11: [AreaPath(areaId: 11, repoId: 1, path: "src/users")]]
        s.repos = [repo(1, "bus"), repo(2, "zorg")]
        s.projectOfRepo = [1: 1, 2: 2]
        return s
    }

    func repo(_ id: Int64, _ name: String) -> Repo {
        Repo(id: id, name: name, path: "/tmp/\(name)", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/wt",
             portRangeStart: 5000, portRangeEnd: 5100)
    }

    func worktree(_ id: Int64, repo: Int64, area: Int64?, branch: String, minutes: Double,
                  status: WorktreeState = .active) -> Worktree {
        var worktree = Worktree(id: id, repoId: repo, path: "/tmp/wt/\(branch)", branch: branch, baseBranch: "origin/main",
                                port: nil, createdAt: at(minutes), status: status)
        worktree.areaId = area
        return worktree
    }

    func session(_ id: Int64, worktree: Int64, title: String, status: SessionStatus, minutes: Double,
                 model: ModelChoice = .sonnet) -> Session {
        Session(id: id, worktreeId: worktree, title: title, model: model, permissionMode: .default, status: status,
                startedAt: at(minutes), lastActivityAt: at(minutes))
    }

    func request(_ id: Int64, session: Int64, tool: String, input: JSONValue, minutes: Double) -> PendingRequest {
        var record = PendingRequest(sessionId: session, request: PermissionRequest(requestId: "r\(id)", toolName: tool, input: input),
                                    createdAt: at(minutes))
        record.id = id
        return record
    }

    /// A goal in Users with a started and a planned subtask, an own feature in Ritten, and an old worktree without
    /// an area.
    func busy() -> WorkspaceSnapshot {
        var s = snapshot()
        s.worktrees = [
            worktree(100, repo: 1, area: 11, branch: "feat/task-1", minutes: 5),
            worktree(101, repo: 1, area: 12, branch: "fix/delay", minutes: 2),
            worktree(102, repo: 1, area: nil, branch: "old/thing", minutes: 1, status: .prOpen),
            worktree(200, repo: 2, area: nil, branch: "feat/shift", minutes: 3),
        ]
        s.sessions = [
            session(1, worktree: 999, title: "Passkeys", status: .idle, minutes: 4),
            session(2, worktree: 100, title: "Passkeys · 1", status: .running, minutes: 5, model: .opus),
            session(3, worktree: 101, title: "Vertraging repareren", status: .review, minutes: 6),
            session(4, worktree: 102, title: "Oud ding", status: .idle, minutes: 1),
            session(5, worktree: 200, title: "Diensten", status: .waiting, minutes: 3),
        ]
        s.goals = [OrchestratorGoal(id: 7, repoId: 1, areaId: 11, text: "Inloggen met passkeys", sessionId: 1,
                                    status: .running, createdAt: at(4))]
        s.tasks = [7: [
            OrchestratorTask(id: 71, goalId: 7, number: 2, title: "Knop", prompt: "…", step: 2, createdAt: at(4)),
            OrchestratorTask(id: 70, goalId: 7, number: 1, title: "API", prompt: "…", step: 1, worktreeId: 100,
                             sessionId: 2, status: .started, createdAt: at(4)),
        ]]
        s.working = [2]
        s.activity = [2: "Bash(npm test)"]
        return s
    }

    @Test func goalsAndFeaturesHangUnderTheirArea() {
        let workspace = Workspace(busy())
        #expect(workspace.projects.map(\.project.name) == ["Bus", "Zorg"])
        let bus = workspace.projects[0]
        #expect(bus.areas.map(\.area.name) == ["Users", "Ritten", Area.crossName])

        let users = bus.areas[0]
        #expect(users.nodes.count == 1)
        let goal = users.nodes[0]
        #expect(goal.kind == .goal(7))
        #expect(goal.state == .sleeping)
        #expect(goal.children.map(\.title) == ["API", "Knop"])
        #expect(goal.children.map(\.state) == [.running, .planned])
        #expect(goal.children[0].now == "Bash(npm test)")
        #expect(goal.children[0].model == .opus)
        #expect(goal.children[0].branch == "feat/task-1")

        #expect(bus.areas[1].nodes.map(\.title) == ["Vertraging repareren"])
        #expect(bus.areas[1].nodes[0].state == .review)
        // A worktree without an area is *Meerdere onderdelen*; its open PR says more than an idle session.
        #expect(bus.areas[2].nodes.map(\.branch) == ["old/thing"])
        #expect(bus.areas[2].nodes[0].state == .prOpen)
        #expect(workspace.projects[1].areas[0].nodes.map(\.state) == [.waiting])
    }

    @Test func busyCountsRunningAgents() {
        var s = busy()
        s.working = [1, 2]
        s.sessions[0].status = .running
        let workspace = Workspace(s)
        #expect(workspace.busyCount == 2)
        #expect(workspace.busyCount(workspace.area(11)?.nodes ?? []) == 2)
        #expect(workspace.busyCount(workspace.area(12)?.nodes ?? []) == 0)
        #expect(workspace.area(11)?.nodes.first?.state == .running)
    }

    @Test func theBoardShowsFeaturesPerStatus() {
        let workspace = Workspace(busy())
        let board = workspace.board(workspace.projects.flatMap(\.nodes))
        #expect(board[.planned]?.map(\.title) == ["Knop"])
        #expect(board[.busy]?.map(\.title) == ["API"])
        #expect(board[.waiting]?.map(\.title) == ["Diensten"])
        #expect(board[.review]?.map(\.title) == ["Vertraging repareren"])
        #expect(board[.finished]?.map(\.title) == ["Oud ding"])
        // Goals are not on the board; their subtasks are.
        #expect(!(board.values.flatMap { $0 }).contains { $0.isGoal })
    }

    @Test func waitingIsOldestFirst() throws {
        var s = busy()
        s.requests = [
            request(1, session: 2, tool: "Bash", input: .object(["command": .string("npm install x")]), minutes: 20),
            request(2, session: 5, tool: "AskUserQuestion", input: .object(["questions": .array([.object([
                "question": .string("Welke diensten?"), "options": .array([]),
            ])])]), minutes: 8),
        ]
        s.goals.append(OrchestratorGoal(id: 8, repoId: 2, text: "Overdracht per dienst", sessionId: nil,
                                        status: .awaitingApproval, planSummary: "# Plan\nEerst de API.", createdAt: at(12)))
        s.cards = [MessageCard(goalId: 7, repoId: 1, worktreeId: 101, branch: "fix/delay", text: "Rebase graag.",
                               reason: nil, createdAt: at(15))]
        let workspace = Workspace(s)
        #expect(workspace.waiting.map(\.kind) == [.review, .question, .goalPlan, .message, .approval])
        #expect(workspace.waiting.map(\.detail) == ["fix/delay", "Welke diensten?", "Plan", "Rebase graag.", "npm install x"])
        #expect(workspace.waiting.map(\.nodeId) == ["feature-101", "feature-200", "goal-8", "goal-7", "task-70"])
        #expect(workspace.waiting(areaId: 11).map(\.kind) == [.message, .approval])
        #expect(workspace.waiting(projectId: 2).count == 2)
        // The plan of goal 8 waits: the goal is in *Meerdere onderdelen* of Zorg.
        #expect(workspace.area(20)?.nodes.first?.state == .waiting)
    }

    @Test func aSubtaskInReviewIsForItsOrchestrator() {
        var s = busy()
        s.sessions[1].status = .review
        s.working = []
        let workspace = Workspace(s)
        #expect(workspace.area(11)?.nodes.first?.children.first?.state == .review)
        #expect(!workspace.waiting.contains { $0.nodeId == "task-70" })
    }

    @Test func aFailedAgentWaits() {
        var s = busy()
        s.sessions[1].status = .failed
        s.sessions[1].lastError = "API Error: overloaded\nmeer"
        s.working = []
        let workspace = Workspace(s)
        let failed = workspace.waiting.filter { $0.kind == .failed }
        #expect(failed.map(\.nodeId) == ["task-70"])
        #expect(failed.first?.detail == "API Error: overloaded")
    }

    @Test func nodesAreFoundBySessionAndWorktree() {
        let workspace = Workspace(busy())
        #expect(workspace.node(sessionId: 1)?.id == "goal-7")
        #expect(workspace.node(sessionId: 2)?.id == "task-70")
        #expect(workspace.node(worktreeId: 101)?.id == "feature-101")
        #expect(workspace.place(projectId: 1, areaId: 11) == "Bus › Users")
        #expect(workspace.place(projectId: 1, areaId: 10) == "Bus › Meerdere onderdelen")
    }

    @Test func anAreaWorksInTheReposOfItsPaths() {
        var s = busy()
        s.repos.append(repo(3, "bus-app"))
        s.projectOfRepo[3] = 1
        s.paths[12] = [AreaPath(areaId: 12, repoId: 3, path: "src/rides"), AreaPath(areaId: 12, repoId: 1, path: "api/rides"),
                       AreaPath(areaId: 12, repoId: 3, path: "src/delays")]
        let workspace = Workspace(s)
        #expect(workspace.repoIds(areaId: 11) == [1])
        #expect(workspace.repoIds(areaId: 12) == [3, 1])
        #expect(workspace.repoIds(areaId: 10) == [1, 3])
        #expect(workspace.repoIds(areaId: 99).isEmpty)
    }

    @Test func aRemovedOrOrchestratorWorktreeIsNoFeature() {
        var s = busy()
        s.worktrees[1].status = .removed
        var own = worktree(300, repo: 1, area: nil, branch: "_orchestrator", minutes: 0)
        own.isOrchestrator = true
        s.worktrees.append(own)
        let workspace = Workspace(s)
        #expect(workspace.node(worktreeId: 101) == nil)
        #expect(workspace.node(worktreeId: 300) == nil)
    }
}
