import Foundation
import Testing
@testable import KestrelCore

@Suite struct GitServiceTests {
    let git = TestTools.gitService

    @Test func readsRepositoryFacts() async throws {
        let dir = try TempDir()
        let (checkout, origin) = try await TestTools.makeRepoWithRemote(in: dir)
        let sub = checkout.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        #expect(try await git.repoRoot(of: sub).path == checkout.path)
        #expect(try await git.remoteURL(checkout) == origin.path)
        #expect(try await git.defaultBranch(checkout) == "main")
        #expect(try await git.refExists("origin/main", in: checkout))
        #expect(try await !git.refExists("origin/nope", in: checkout))
    }

    @Test func repoRootFailsOutsideARepository() async throws {
        let dir = try TempDir()
        await #expect(throws: GitError.self) { _ = try await git.repoRoot(of: dir.url) }
    }

    @Test func defaultBranchWithoutRemote() async throws {
        let dir = try TempDir()
        try await TestTools.git(["init", "-q", "-b", "trunk"], in: dir.url)
        #expect(try await git.defaultBranch(dir.url) == "trunk")
        #expect(try await git.remoteURL(dir.url) == nil)
    }

    @Test func validatesBranchNames() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir)
        #expect(try await git.isValidBranchName("feat/apple-pay", in: checkout))
        #expect(try await !git.isValidBranchName("bad name", in: checkout))
        #expect(try await !git.isValidBranchName("-x", in: checkout))
        #expect(try await !git.isValidBranchName("", in: checkout))
        #expect(try await git.branchExists("main", in: checkout))
    }

    @Test func worktreeLifecycle() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir)
        try await git.fetch(checkout)
        let path = dir.url.appendingPathComponent("worktrees/feat-x", isDirectory: true)

        try await git.addWorktree(repo: checkout, path: path, newBranch: "feat/x", startPoint: "origin/main")
        let entries = try await git.listWorktrees(checkout)
        #expect(entries.count == 2)
        #expect(entries.contains { $0.path == path.path && $0.branch == "feat/x" })

        var status = try await git.status(path, compareRef: "origin/main")
        #expect(status.isClean)
        #expect(status.ahead == 0)

        // A change blocks removal.
        try "nieuw".write(to: path.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        status = try await git.status(path, compareRef: "origin/main")
        #expect(status.changedFiles == 1)
        #expect(status.untrackedFiles == 1)
        #expect(try await git.hasUncommittedChanges(path))
        await #expect(throws: GitError.self) { try await git.removeWorktree(repo: checkout, path: path) }
        #expect(FileManager.default.fileExists(atPath: path.path))

        // Committed work counts as ahead; then it is clean and removable.
        try await TestTools.git(["add", "-A"], in: path)
        try await TestTools.git(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "x"], in: path)
        status = try await git.status(path, compareRef: "origin/main")
        #expect(status.isClean)
        #expect(status.ahead == 1)

        try await git.removeWorktree(repo: checkout, path: path)
        #expect(!FileManager.default.fileExists(atPath: path.path))
        // The branch has an unmerged commit, so `branch -d` keeps it.
        #expect(try await !git.deleteMergedBranch("feat/x", in: checkout))
        #expect(try await git.branchExists("feat/x", in: checkout))
    }

    @Test func parsesWorktreeList() {
        let text = """
        worktree /repo
        HEAD 1111
        branch refs/heads/main

        worktree /wt/a
        HEAD 2222
        detached

        worktree /wt/b
        HEAD 3333
        branch refs/heads/feat/b
        locked reason
        prunable gitdir file points to non-existent location

        """
        let entries = GitService.parseWorktreeList(text)
        #expect(entries.count == 3)
        #expect(entries[0].branch == "main")
        #expect(entries[1].isDetached && entries[1].branch == nil)
        #expect(entries[2].branch == "feat/b" && entries[2].isLocked && entries[2].isPrunable)
    }

    @Test func countsStatusLines() {
        let text = """
        # branch.oid 1111
        # branch.head main
        1 .M N... 100644 100644 100644 aaa bbb src/a.swift
        2 R. N... 100644 100644 100644 aaa bbb R100 new.swift\told.swift
        u UU N... 100644 100644 100644 100644 aaa bbb ccc conflict.swift
        ? notes.txt
        ! ignored.log
        """
        let counts = GitService.countStatus(text)
        #expect(counts.changed == 4)
        #expect(counts.untracked == 1)
        #expect(GitService.parseLeftRight("2\t5\n") == (2, 5))
        #expect(GitService.parseLeftRight("") == (0, 0))
    }
}
