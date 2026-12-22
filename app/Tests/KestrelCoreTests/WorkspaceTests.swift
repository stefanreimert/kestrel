import Foundation
import Testing
@testable import KestrelCore

/// The main screen's model: the tree and *Voor jou* (spec, *Het hoofdscherm*).
struct WorkspaceTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    /// Two projects: Bus (repo 1) and Zorg (repo 2).
    func snapshot() -> WorkspaceSnapshot {
        var s = WorkspaceSnapshot()
        s.projects = [Project(id: 2, name: "Zorg"), Project(id: 1, name: "Bus")]
        s.repos = [repo(1, "bus"), repo(2, "zorg")]
        s.projectOfRepo = [1: 1, 2: 2]
        return s
    }

    func repo(_ id: Int64, _ name: String) -> Repo {
        Repo(id: id, name: name, path: "/tmp/\(name)", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/wt",
             portRangeStart: 5000, portRangeEnd: 5100)
    }

    func worktree(_ id: Int64, repo: Int64, branch: String, minutes: Double, status: WorktreeState = .active) -> Worktree {
        Worktree(id: id, repoId: repo, path: "/tmp/wt/\(branch)", branch: branch, baseBranch: "origin/main",
                 port: nil, createdAt: at(minutes), status: status)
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

    /// Three agents in Bus (one at work, one in review, one with an open PR) and one in Zorg that waits.
    func busy() -> WorkspaceSnapshot {
        var s = snapshot()
        s.worktrees = [
            worktree(100, repo: 1, branch: "feat/passkeys", minutes: 5),
            worktree(101, repo: 1, branch: "fix/delay", minutes: 2),
            worktree(102, repo: 1, branch: "old/thing", minutes: 1, status: .prOpen),
            worktree(200, repo: 2, branch: "feat/shift", minutes: 3),
        ]
        s.sessions = [
            session(2, worktree: 100, title: "Passkeys", status: .running, minutes: 5, model: .opus),
            session(3, worktree: 101, title: "Vertraging repareren", status: .review, minutes: 6),
            session(4, worktree: 102, title: "Oud ding", status: .idle, minutes: 1),
            session(5, worktree: 200, title: "Diensten", status: .waiting, minutes: 3),
        ]
        s.working = [2]
        s.activity = [2: "Bash(npm test)"]
        return s
    }

    @Test func oneButtonForCommitAndPullRequest() throws {
        let bus = Workspace(busy()).projects[0]
        // The one with an open PR takes new work in it, the one in review comes next, the one at work not yet.
        #expect(bus.nodes.map { $0.commitButton(hasChanges: true) } == [.plain, .prominent, .hidden])

        func button(_ state: AgentState, handover: Handover = .main, hasChanges: Bool = true) -> AgentNode.CommitButton {
            var node = bus.nodes[0]
            node.state = state
            node.handover = handover
            return node.commitButton(hasChanges: hasChanges)
        }
        for state in [AgentState.idle, .failed, .stopped] {
            #expect(button(state) == .plain)
            #expect(button(state, hasChanges: false) == .hidden)
        }
        for state in [AgentState.new, .queued, .running, .waiting, .merged, .done] { #expect(button(state) == .hidden) }
        // A delegated agent makes no pull request, and a main agent merges his agents in first.
        for state in [AgentState.handedIn, .idle, .failed, .stopped] { #expect(button(state, handover: .delegated) == .hidden) }
        for state in [AgentState.awaitingAgents, .prOpen, .failed] { #expect(button(state, handover: .awaitingAgents) == .hidden) }
    }

    @Test func anAgentWhoseMainAgentIsGoneMakesItsOwnPullRequest() throws {
        func delayed(mainAgent: WorktreeState) throws -> AgentNode {
            var s = busy()
            let main = try #require(s.worktrees.firstIndex { $0.id == 102 })
            let agent = try #require(s.worktrees.firstIndex { $0.id == 101 })
            s.worktrees[main].status = mainAgent
            s.worktrees[agent].parentWorktreeId = 102
            return try #require(Workspace(s).node(worktreeId: 101))
        }
        let delegated = try delayed(mainAgent: .active)
        #expect(delegated.handover == .delegated)
        #expect(delegated.commitButton(hasChanges: true) == .hidden)
        let onItsOwn = try delayed(mainAgent: .removed)
        #expect(onItsOwn.handover == .main)
        #expect(onItsOwn.commitButton(hasChanges: true) == .prominent)
    }

    @Test func agentsHangUnderTheirProject() {
        let workspace = Workspace(busy())
        #expect(workspace.projects.map(\.project.name) == ["Bus", "Zorg"])
        let bus = workspace.projects[0]
        #expect(bus.repoIds == [1])
        #expect(bus.nodes.map(\.title) == ["Oud ding", "Vertraging repareren", "Passkeys"])
        // Its open PR says more than an idle session.
        #expect(bus.nodes.map(\.state) == [.prOpen, .review, .running])
        let passkeys = bus.nodes[2]
        #expect(passkeys.now == "Bash(npm test)")
        #expect(passkeys.model == .opus)
        #expect(passkeys.branch == "feat/passkeys")
        #expect(workspace.projects[1].nodes.map(\.state) == [.waiting])
    }

    @Test func busyCountsRunningAgents() {
        let workspace = Workspace(busy())
        #expect(workspace.busyCount == 1)
        #expect(workspace.busyCount(workspace.project(1)?.nodes ?? []) == 1)
        #expect(workspace.busyCount(workspace.project(2)?.nodes ?? []) == 0)
    }

    @Test func whatBlocksAnAgentComesBeforeTheReviewsEachOldestFirst() throws {
        var s = busy()
        s.requests = [
            request(1, session: 2, tool: "Bash", input: .object(["command": .string("npm install x")]), minutes: 20),
            request(2, session: 5, tool: "AskUserQuestion", input: .object(["questions": .array([.object([
                "question": .string("Welke diensten?"), "options": .array([]),
            ])])]), minutes: 8),
        ]
        let workspace = Workspace(s)
        // The review is the oldest, but nothing stands still for it: the question and the approval come first.
        #expect(workspace.waiting.map(\.kind) == [.question, .approval, .review])
        #expect(workspace.waiting.map(\.detail) == ["Welke diensten?", "npm install x", "fix/delay"])
        #expect(workspace.waiting.map(\.nodeId) == ["feature-200", "feature-100", "feature-101"])
        #expect(workspace.waiting == workspace.blocking + workspace.reviews)
        #expect(workspace.waiting(projectId: 1).count == 2)
        #expect(workspace.waiting(projectId: 2).map(\.kind) == [.question])
    }

    @Test func whatBlocksAnAgentAndWhatIsReadyForReviewAreCountedApart() {
        var s = busy()
        s.requests = [
            request(1, session: 2, tool: "Bash", input: .object(["command": .string("npm install x")]), minutes: 20),
        ]
        s.sessions[3].status = .failed
        let workspace = Workspace(s)
        // One number for *Wacht op jou* everywhere: the approval and the failed agent. The review is apart.
        #expect(workspace.blocking.map(\.kind) == [.failed, .approval])
        #expect(workspace.reviews.map(\.kind) == [.review])
        #expect(workspace.failedCount == 1)
        #expect(workspace.waiting.count == workspace.blocking.count + workspace.reviews.count)
    }

    @Test func aFailedAgentWaits() {
        var s = busy()
        s.sessions[0].status = .failed
        s.sessions[0].lastError = "API Error: overloaded\nmeer"
        s.working = []
        let workspace = Workspace(s)
        let failed = workspace.waiting.filter { $0.kind == .failed }
        #expect(failed.map(\.nodeId) == ["feature-100"])
        #expect(failed.first?.detail == "API Error: overloaded")
    }

    @Test func nodesAreFoundBySessionAndWorktree() {
        let workspace = Workspace(busy())
        #expect(workspace.node(sessionId: 2)?.id == "feature-100")
        #expect(workspace.node(worktreeId: 101)?.id == "feature-101")
        #expect(workspace.node(id: "feature-200")?.projectId == 2)
        #expect(workspace.node(sessionId: 99) == nil)
    }

    @Test func aRemovedWorktreeOrOneWithoutAProjectIsNoAgent() {
        var s = busy()
        s.worktrees[1].status = .removed
        s.worktrees.append(worktree(300, repo: 9, branch: "elders", minutes: 0))
        let workspace = Workspace(s)
        #expect(workspace.node(worktreeId: 101) == nil)
        #expect(workspace.node(worktreeId: 300) == nil)
    }

    // MARK: New agents (fase 6, herzien, taak 3)

    @Test func aNewAgentIsOnTopOfItsProjectUntilItsFirstMessage() {
        var s = busy()
        var older = AgentDraft(projectId: 1, repoId: 1, model: .sonnet, createdAt: at(10))
        older.isStarting = true
        let newer = AgentDraft(projectId: 1, repoId: 1, name: "Export", model: .haiku, createdAt: at(11))
        s.drafts = [older, newer]
        let bus = Workspace(s).project(1)!
        #expect(bus.nodes.map(\.title).prefix(3) == ["Export", "Nieuwe agent", "Oud ding"])
        #expect(bus.nodes[0].state == .new && bus.nodes[0].model == .haiku && bus.nodes[0].sessionId == nil)
        #expect(bus.nodes[0].now == "wacht op je eerste bericht")
        #expect(bus.nodes[1].now == "maakt de worktree…")
        #expect(bus.nodes[0].id == AgentNode.Kind.draft(newer.id).nodeId)
        #expect(!AgentState.new.isQuiet)
        #expect(Workspace(s).waiting.allSatisfy { !$0.nodeId.hasPrefix("draft-") })
    }

    @Test func anAgentWithANameShowsItAndSaysWhenItsSetupRuns() {
        var s = busy()
        s.worktrees[1].name = "Vertraging"
        s.settingUp = [101]
        let node = Workspace(s).node(worktreeId: 101)!
        #expect(node.title == "Vertraging")
        #expect(node.now == "setup-script loopt")
        #expect(Workspace(s).node(worktreeId: 100)?.title == "Passkeys")
    }
}
