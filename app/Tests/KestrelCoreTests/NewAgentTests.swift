import Foundation
import Testing
@testable import KestrelCore

/// A new agent: an empty chat until the first message, then worktree, branch, port, setup script and a session in
/// auto mode (spec, *Hoofdagent en uitbestede agents*, step 1).
@MainActor
@Suite struct NewAgentTests {
    let basic = Fixtures.cli("basic-two-turns.jsonl")

    func launcher(_ h: SessionHarness) -> AgentLauncher {
        var worktrees = WorktreeService(database: h.database, git: TestTools.gitService)
        worktrees.ports = PortAllocator(isFree: { _ in true })
        return AgentLauncher(worktrees: worktrees, sessions: h.manager)
    }

    @Test func theFirstMessageMakesTheWorktreeAndAHeldSession() async throws {
        let h = try await SessionHarness(fixture: basic)
        let repo = try #require(try h.database.repos().first)
        var draft = AgentDraft(projectId: 1, repoId: repo.id!, name: "  Valuta-omrekening ", model: .haiku, effort: .high)
        #expect(draft.title == "Valuta-omrekening")

        let prepared = try await launcher(h).prepare(draft, message: UserMessage(text: "Zeg hallo"), repo: repo)
        #expect(prepared.worktree.branch == "feat/valuta-omrekening")
        #expect(prepared.worktree.name == "Valuta-omrekening")
        #expect(prepared.worktree.baseBranch == "origin/main")
        #expect(prepared.worktree.port != nil)
        #expect(try h.database.worktree(id: prepared.worktree.id!)?.name == "Valuta-omrekening")

        let id = try #require(prepared.session.id)
        #expect(prepared.session.permissionMode == .auto && prepared.session.model == .haiku && prepared.session.effort == .high)
        #expect(prepared.session.title == "Zeg hallo")
        #expect(h.manager.held.contains(id))
        h.manager.pump()
        try await Task.sleep(for: .milliseconds(200))
        #expect(h.status(id) == .queued)
        #expect(h.launches.isEmpty)

        h.manager.release(id)
        try await h.wait("first turn") { h.status(id) == .idle }
        #expect(h.launches.count == 1)
        #expect(h.launches[0].contains("--model haiku --effort high --permission-mode auto"))
        #expect(!h.manager.held.contains(id))

        // Without a name the branch comes from the message.
        draft = AgentDraft(projectId: 1, repoId: repo.id!, model: .haiku)
        #expect(draft.title == "Nieuwe agent")
        let second = try await launcher(h).prepare(draft, message: UserMessage(text: "Zeg hallo"), repo: repo)
        #expect(second.worktree.branch == "feat/zeg-hallo")
        #expect(second.worktree.name.isEmpty)
        h.manager.release(second.session.id!)
        try await h.wait("second agent") { h.status(second.session.id!) == .idle }
        await h.manager.shutdown()
    }

    @Test func aHeldSessionKeepsItsPlaceAfterARestart() async throws {
        let h = try await SessionHarness(fixture: basic)
        let repo = try #require(try h.database.repos().first)
        let draft = AgentDraft(projectId: 1, repoId: repo.id!, model: .haiku)
        let prepared = try await launcher(h).prepare(draft, message: UserMessage(text: "Zeg hallo"), repo: repo)
        #expect(h.launches.isEmpty)

        // Quitting during the setup script: the next start lets the session go (the setup is marked failed).
        h.restart()
        h.manager.restore()
        try await h.wait("launch after restart") { h.status(prepared.session.id!) == .idle }
        await h.manager.shutdown()
    }

    @Test func aBaseReadsWithoutOrigin() {
        #expect(AgentDraft.baseName("origin/main") == "main")
        #expect(AgentDraft.baseName("origin/feat/x") == "feat/x")
        #expect(AgentDraft.baseName("lokaal") == "lokaal")
        let draft = AgentDraft(projectId: 1, repoId: 1, name: "Export", model: .sonnet)
        #expect(draft.branchSource(message: "Maak een export") == "Export")
        #expect(AgentDraft(projectId: 1, repoId: 1, model: .sonnet).branchSource(message: "Maak een export") == "Maak een export")
    }

    // MARK: Which repo (Besluiten, *Repo's in de boom*)

    @Test func theRepoIsTheOneAskedForThenTheSelectedThenTheFirst() {
        let repos: [Int64] = [3, 1, 4]
        // The plus behind a repo.
        #expect(AgentDraft.repo(asked: 4, selected: 1, in: repos) == 4)
        // ⌘N and the plus behind the project: the repo of what is selected.
        #expect(AgentDraft.repo(asked: nil, selected: 1, in: repos) == 1)
        // Nothing selected, or something of another project.
        #expect(AgentDraft.repo(asked: nil, selected: nil, in: repos) == 3)
        #expect(AgentDraft.repo(asked: 9, selected: 8, in: repos) == 3)
        #expect(AgentDraft.repo(asked: nil, selected: nil, in: []) == nil)
    }

    @Test func anEmptyNewAgentIsReusedPerRepo() {
        let api = AgentDraft(projectId: 1, repoId: 3, model: .sonnet)
        var named = AgentDraft(projectId: 1, repoId: 1, name: "Export", model: .sonnet)
        var starting = AgentDraft(projectId: 1, repoId: 1, model: .sonnet)
        starting.isStarting = true
        let drafts = [api, named, starting]
        #expect(AgentDraft.reusable(in: drafts, projectId: 1, repoId: 3)?.id == api.id)
        // Another repo of the same project gets its own.
        #expect(AgentDraft.reusable(in: drafts, projectId: 1, repoId: 1) == nil)
        #expect(AgentDraft.reusable(in: drafts, projectId: 2, repoId: 3) == nil)
        named.name = " "
        #expect(AgentDraft.reusable(in: [named], projectId: 1, repoId: 1)?.id == named.id)
    }
}
