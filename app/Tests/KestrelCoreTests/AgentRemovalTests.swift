import Foundation
import Testing
@testable import KestrelCore

/// *Verwijderen…* of an agent (Besluiten, *Agent verwijderen*): archive its sessions, then remove its worktree and
/// branch; uncommitted changes only after a second confirmation.
@MainActor
@Suite struct AgentRemovalTests {
    let basic = Fixtures.cli("basic-two-turns.jsonl")

    private func cleanup(_ h: SessionHarness) -> AgentCleanup {
        var cleanup = AgentCleanup(
            database: h.database, sessions: h.manager, worktrees: WorktreeService(database: h.database, git: TestTools.gitService),
            git: TestTools.gitService)
        cleanup.stopTimeout = .seconds(10)
        return cleanup
    }

    private func repo(_ h: SessionHarness) throws -> Repo {
        try #require(try h.database.repo(id: h.worktrees[0].repoId))
    }

    private func commit(_ name: String, in dir: URL) async throws {
        try name.write(to: dir.appendingPathComponent("\(name).txt"), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "-A"], in: dir)
        try await TestTools.git(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", name], in: dir)
    }

    /// An agent that is not archived yet: its session is archived and its process stopped, then the worktree and its
    /// unmerged branch go.
    @Test func archivesTheAgentAndRemovesWorktreeAndBranch() async throws {
        let h = try await SessionHarness(fixture: basic)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("idle") { h.status(id) == .idle && h.manager.runtime(id)?.hasProcess == true }
        try await commit("werk", in: h.worktrees[0].url)
        let repo = try repo(h)

        #expect(await cleanup(h).removal(of: h.worktrees[0], repo: repo) == .init(lostCommits: 1, uncommitted: 0))
        let result = try await cleanup(h).remove(h.worktrees[0], repo: repo)
        #expect(result.branchDeleted)
        #expect(h.status(id) == .done)
        #expect(h.manager.runtime(id)?.hasProcess != true)
        #expect(!FileManager.default.fileExists(atPath: h.worktrees[0].path))
        #expect(try await !TestTools.gitService.branchExists("feat-0", in: repo.url))
        #expect(try h.database.worktree(id: h.worktreeId)?.status == .removed)
        await h.manager.shutdown()
    }

    /// Uncommitted changes stop the first confirmation before anything is touched; the second lets them go.
    @Test func uncommittedChangesGoOnlyWhenDiscarded() async throws {
        let h = try await SessionHarness(fixture: basic)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("idle") { h.status(id) == .idle }
        try await commit("werk", in: h.worktrees[0].url)
        try "los\n".write(to: h.worktrees[0].url.appendingPathComponent("los.txt"), atomically: true, encoding: .utf8)
        let repo = try repo(h)

        #expect(await cleanup(h).removal(of: h.worktrees[0], repo: repo) == .init(lostCommits: 1, uncommitted: 1))
        await #expect(throws: WorktreeError.uncommittedChanges(1)) { try await cleanup(h).remove(h.worktrees[0], repo: repo) }
        #expect(h.status(id) == .idle, "nothing is touched")
        #expect(FileManager.default.fileExists(atPath: h.worktrees[0].url.appendingPathComponent("los.txt").path))

        let result = try await cleanup(h).remove(h.worktrees[0], repo: repo, discardingChanges: true)
        #expect(result.branchDeleted)
        #expect(h.status(id) == .done)
        #expect(!FileManager.default.fileExists(atPath: h.worktrees[0].path))
        #expect(try await !TestTools.gitService.branchExists("feat-0", in: repo.url))
        #expect(try h.database.worktree(id: h.worktreeId)?.status == .removed)
        await h.manager.shutdown()
    }

    /// Not while the agent waits for you or is in a turn.
    @Test func refusesWhileTheAgentIsBusy() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-deny.jsonl"))
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Doe iets", model: .haiku).id!
        try await h.wait("a request") { h.status(id) == .waiting }

        await #expect(throws: AgentCleanup.RemovalError.busy) { try await cleanup(h).remove(h.worktrees[0], repo: try repo(h)) }
        #expect(h.status(id) == .waiting)
        #expect(FileManager.default.fileExists(atPath: h.worktrees[0].path))
        await h.manager.shutdown()
    }

    /// A removal that failed halfway left a folder git no longer knows. The confirmation counts its files, and they go
    /// only with the second confirmation.
    @Test func aHalfRemovedFolderAsksBeforeItsFilesGo() async throws {
        let h = try await SessionHarness(fixture: basic)
        let repo = try repo(h)
        let folder = h.worktrees[0].url
        try await TestTools.git(["worktree", "remove", folder.path], in: repo.url)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "x".write(to: folder.appendingPathComponent("dev.log"), atomically: true, encoding: .utf8)

        #expect(await cleanup(h).removal(of: h.worktrees[0], repo: repo) == .init(lostCommits: 0, uncommitted: 1, isLeftover: true))
        await #expect(throws: WorktreeError.leftoverFiles(1, path: folder.path)) {
            try await cleanup(h).remove(h.worktrees[0], repo: repo)
        }
        #expect(FileManager.default.fileExists(atPath: folder.appendingPathComponent("dev.log").path))

        try await cleanup(h).remove(h.worktrees[0], repo: repo, discardingChanges: true)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(try await !TestTools.gitService.branchExists("feat-0", in: repo.url))
        #expect(try h.database.worktree(id: h.worktreeId)?.status == .removed)
    }

    /// *Opruimen*: the sessions are archived and what else runs in the folder is closed before the folder goes. A
    /// branch that is not merged stays; one whose tip GitHub merged (a squash merge) goes.
    @Test func cleaningUpArchivesTheSessionsFirst() async throws {
        final class Closed { var ids: [Int64] = [] }
        let h = try await SessionHarness(fixture: basic, worktreeCount: 2)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("idle") { h.status(id) == .idle && h.manager.runtime(id)?.hasProcess == true }
        for worktree in h.worktrees { try await commit("werk", in: worktree.url) }
        let repo = try repo(h)
        let closed = Closed()
        var subject = cleanup(h)
        subject.onRemoving = { closed.ids.append($0) }

        let result = try await subject.cleanUp(h.worktrees[0], repo: repo)
        #expect(result == RemovalResult(branchDeleted: false))
        #expect(closed.ids == [h.worktreeId])
        #expect(h.status(id) == .done)
        #expect(h.manager.runtime(id)?.hasProcess != true)
        #expect(!FileManager.default.fileExists(atPath: h.worktrees[0].path))
        #expect(try await TestTools.gitService.branchExists("feat-0", in: repo.url))
        #expect(try h.database.worktree(id: h.worktreeId)?.status == .removed)

        let tip = try await TestTools.gitService.headCommit(h.worktrees[1].url)
        #expect(try await subject.cleanUp(h.worktrees[1], repo: repo, mergedHead: tip).branchDeleted)
        #expect(try await !TestTools.gitService.branchExists("feat-1", in: repo.url))

        // A second click on the first one finds it gone and touches nothing.
        #expect(try await subject.cleanUp(h.worktrees[0], repo: repo) == RemovalResult(branchDeleted: false))
        await h.manager.shutdown()
    }

    /// A worktree whose folder is gone, without sessions, still loses its branch and its record.
    @Test func removesAWorktreeWhoseFolderIsGone() async throws {
        let h = try await SessionHarness(fixture: basic)
        try FileManager.default.removeItem(at: h.worktrees[0].url)
        let repo = try repo(h)

        #expect(await cleanup(h).removal(of: h.worktrees[0], repo: repo) == .init(lostCommits: 0, uncommitted: 0))
        try await cleanup(h).remove(h.worktrees[0], repo: repo)
        #expect(try await !TestTools.gitService.branchExists("feat-0", in: repo.url))
        #expect(try h.database.worktree(id: h.worktreeId)?.status == .removed)
    }
}
