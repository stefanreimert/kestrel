import Foundation
import Testing
@testable import KestrelCore

/// A repo with an origin, a database and worktrees in a temp folder, for the signal monitor.
@MainActor
final class SignalRepo {
    let dir: TempDir
    let database: AppDatabase
    let checkout: URL
    let origin: URL
    var repo: Repo
    private(set) var worktrees: [String: Worktree] = [:]
    let git = TestTools.gitService

    static let lines = (1...10).map { "regel \($0)" }.joined(separator: "\n") + "\n"

    init(files: [String: String] = [:]) async throws {
        dir = try TempDir()
        database = try AppDatabase.inMemory()
        var all = ["a.txt": Self.lines, "b.txt": Self.lines, "c.txt": Self.lines]
        all.merge(files) { _, new in new }
        (checkout, origin) = try await TestTools.makeRepoWithRemote(in: dir, files: all)
        try await TestTools.git(["config", "user.name", "Test"], in: checkout)
        try await TestTools.git(["config", "user.email", "test@example.invalid"], in: checkout)
        repo = try database.insert(Repo(
            name: "demo", path: checkout.path, remote: origin.path, defaultBranch: "main",
            worktreeRoot: dir.url.appendingPathComponent("wt").path, portRangeStart: 3001, portRangeEnd: 3010))
    }

    var repoId: Int64 { repo.id! }

    @discardableResult
    func add(_ branch: String, status: WorktreeState = .active, pr: Int? = nil) async throws -> Worktree {
        let path = dir.url.appendingPathComponent("wt/\(branch)", isDirectory: true)
        try await TestTools.git(["worktree", "add", "-q", "-b", branch, path.path, "origin/main"], in: checkout)
        var worktree = Worktree(repoId: repoId, path: path.path, branch: branch, baseBranch: "origin/main",
                                port: nil, status: status, setupState: .skipped)
        worktree.prNumber = pr
        worktree = try database.insert(worktree)
        worktrees[branch] = worktree
        return worktree
    }

    func id(_ branch: String) -> Int64 { worktrees[branch]!.id! }
    func url(_ branch: String) -> URL { worktrees[branch]!.url }

    /// Replaces line `line` (1-based) of `file` in the worktree (or the checkout for `nil`).
    func edit(_ branch: String?, _ file: String, line: Int, to text: String) throws {
        let folder = branch.map(url) ?? checkout
        let target = folder.appendingPathComponent(file)
        var lines = (try? String(contentsOf: target, encoding: .utf8))?.components(separatedBy: "\n") ?? []
        while lines.count < line { lines.append("") }
        lines[line - 1] = text
        try lines.joined(separator: "\n").write(to: target, atomically: true, encoding: .utf8)
    }

    func write(_ branch: String?, _ file: String, _ contents: String) throws {
        let folder = branch.map(url) ?? checkout
        let target = folder.appendingPathComponent(file)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: target, atomically: true, encoding: .utf8)
    }

    func commit(_ branch: String?, _ message: String = "work") async throws {
        let folder = branch.map(url) ?? checkout
        try await TestTools.git(["add", "-A"], in: folder)
        try await TestTools.git(["commit", "-q", "-m", message], in: folder)
    }

    /// Commits on main in the checkout and pushes, then fetches so `origin/main` moves.
    func advanceMain(_ change: () throws -> Void) async throws {
        try change()
        try await commit(nil, "main moves on")
        try await TestTools.git(["push", "-q", "origin", "main"], in: checkout)
        try await TestTools.git(["fetch", "-q", "origin"], in: checkout)
    }

    func scan() async -> RepoSignals {
        await SignalScanner(git: git).scan(repo: repo, worktrees: Array(worktrees.values))
    }

    func status(_ branch: String) async throws -> String {
        try await TestTools.git(["status", "--porcelain"], in: url(branch))
    }
}

@Suite struct GitMergeTests {
    let git = TestTools.gitService

    @Test @MainActor func mergeTreeIsCleanOrListsTheConflicts() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try await r.add("feat-b")
        try r.edit("feat-a", "a.txt", line: 2, to: "A")
        try await r.commit("feat-a")
        try r.edit("feat-b", "a.txt", line: 2, to: "B")
        try r.edit("feat-b", "c.txt", line: 9, to: "B")
        try await r.commit("feat-b")

        #expect(try await git.mergeTree(base: "origin/main", branch: "feat-a", in: r.checkout) == .clean)
        #expect(try await git.mergeTree(base: "feat-a", branch: "feat-b", in: r.checkout) == .conflicts(["a.txt"]))
        await #expect(throws: GitError.self) { _ = try await git.mergeTree(base: "origin/main", branch: "nope", in: r.checkout) }
        // Only objects were written: the worktrees are as they were.
        #expect(try await r.status("feat-a").isEmpty)
        #expect(try await r.status("feat-b").isEmpty)
    }

    @Test @MainActor func snapshotHoldsUncommittedWorkWithoutTouchingTheWorktree() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        let head = try await git.headCommit(r.url("feat-a"))
        #expect(try await git.snapshot(r.url("feat-a")) == head)

        try r.edit("feat-a", "a.txt", line: 1, to: "gewijzigd")
        try r.write("feat-a", "nieuw.txt", "nieuw\n")
        try r.write("feat-a", "staged.txt", "staged\n")
        try await TestTools.git(["add", "staged.txt"], in: r.url("feat-a"))
        let before = try await r.status("feat-a")

        let snapshot = try #require(try await git.snapshot(r.url("feat-a")))
        #expect(snapshot != head)
        let files = try await git.changedFiles(base: "origin/main", commit: snapshot, in: r.checkout)
        #expect(files.map(\.path) == ["a.txt", "nieuw.txt", "staged.txt"])
        #expect(files.first { $0.path == "a.txt" } == ChangedFile(path: "a.txt", additions: 1, deletions: 1))
        // Index, files and branch are untouched.
        #expect(try await r.status("feat-a") == before)
        #expect(try await git.headCommit(r.url("feat-a")) == head)
    }

    @Test @MainActor func behindAndFetchOfOneBranch() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        #expect(try await git.behind(branch: "feat-a", base: "origin/main", in: r.checkout) == 0)
        // Another clone pushes to main; a fetch of main alone brings it in.
        let other = r.dir.url.appendingPathComponent("other", isDirectory: true)
        try await TestTools.git(["clone", "-q", r.origin.path, other.path], in: r.dir.url)
        try "x\n".write(to: other.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "-A"], in: other)
        try await TestTools.git(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "x"], in: other)
        try await TestTools.git(["push", "-q", "origin", "main"], in: other)

        try await git.fetch(r.checkout, branch: "main")
        #expect(try await git.behind(branch: "feat-a", base: "origin/main", in: r.checkout) == 1)
    }

    @Test @MainActor func mergeIsCleanUpToDateOrAborted() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try await r.add("feat-b")
        #expect(try await git.merge("origin/main", in: r.url("feat-a")) == .upToDate)

        try r.edit("feat-a", "a.txt", line: 3, to: "A")
        try await r.commit("feat-a")
        try r.edit("feat-b", "b.txt", line: 3, to: "B")
        try await r.commit("feat-b")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 3, to: "main") }

        #expect(try await git.merge("origin/main", in: r.url("feat-b")) == .merged)
        #expect(try await git.behind(branch: "HEAD", base: "origin/main", in: r.url("feat-b")) == 0)

        let headA = try await git.headCommit(r.url("feat-a"))
        #expect(try await git.merge("origin/main", in: r.url("feat-a")) == .conflicted(["a.txt"]))
        #expect(try await git.headCommit(r.url("feat-a")) == headA)
        #expect(try await r.status("feat-a").isEmpty)
        #expect(try await !git.refExists("MERGE_HEAD", in: r.url("feat-a")))
    }

    @Test @MainActor func rebaseIsCleanUpToDateOrAborted() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try await r.add("feat-b")
        #expect(try await git.rebase(onto: "origin/main", in: r.url("feat-a")) == .upToDate)

        try r.edit("feat-a", "a.txt", line: 3, to: "A")
        try await r.commit("feat-a")
        try r.edit("feat-b", "b.txt", line: 3, to: "B")
        try await r.commit("feat-b")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 3, to: "main") }

        #expect(try await git.ahead(branch: "HEAD", base: "origin/main", in: r.url("feat-b")) == 1)
        #expect(try await git.rebase(onto: "origin/main", in: r.url("feat-b")) == .merged)
        #expect(try await git.behind(branch: "HEAD", base: "origin/main", in: r.url("feat-b")) == 0)
        // No merge commit: the branch's own commit sits on top of main.
        let parents = try await TestTools.git(["rev-list", "--parents", "-n", "1", "HEAD"], in: r.url("feat-b"))
        #expect(parents.split(separator: " ").count == 2)

        let headA = try await git.headCommit(r.url("feat-a"))
        #expect(try await git.rebase(onto: "origin/main", in: r.url("feat-a")) == .conflicted(["a.txt"]))
        #expect(try await git.headCommit(r.url("feat-a")) == headA)
        #expect(try await r.status("feat-a").isEmpty)
        #expect(try await !git.isRebasing(r.url("feat-a")))
    }

    @Test func parsesNumstat() {
        let text = "1\t2\ta.txt\0-\t-\tbeeld.png\05\t0\tmap/met spatie.txt\0"
        #expect(GitService.parseNumstat(text) == [
            ChangedFile(path: "a.txt", additions: 1, deletions: 2),
            ChangedFile(path: "beeld.png", additions: 0, deletions: 0),
            ChangedFile(path: "map/met spatie.txt", additions: 5, deletions: 0),
        ])
    }
}

@Suite struct SignalScannerTests {
    /// Three worktrees: feat-a and feat-b change the same line of a.txt (feat-b only uncommitted), feat-c changes
    /// c.txt; main changes a.txt elsewhere in a way that conflicts with feat-a.
    @Test @MainActor func overlapConflictsAndBehind() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try await r.add("feat-b")
        try await r.add("feat-c")
        try r.edit("feat-a", "a.txt", line: 5, to: "A")
        try r.edit("feat-a", "a.txt", line: 1, to: "A1")
        try await r.commit("feat-a")
        try r.edit("feat-b", "a.txt", line: 5, to: "B")
        try r.edit("feat-c", "c.txt", line: 2, to: "C")
        try await r.commit("feat-c")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 1, to: "main") }

        let signals = await r.scan()
        #expect(signals.base == "origin/main")
        let a = try #require(signals.worktree(r.id("feat-a")))
        let b = try #require(signals.worktree(r.id("feat-b")))
        let c = try #require(signals.worktree(r.id("feat-c")))
        #expect(a.files.map(\.path) == ["a.txt"])
        #expect(b.files.map(\.path) == ["a.txt"])
        #expect(b.hasUncommittedChanges)
        #expect(!a.hasUncommittedChanges)
        #expect(a.behind == 1 && b.behind == 1 && c.behind == 1)
        #expect(a.baseConflicts == ["a.txt"])
        #expect(b.baseConflicts.isEmpty)
        #expect(c.baseConflicts.isEmpty)

        #expect(signals.overlaps.count == 1)
        let pair = try #require(signals.overlaps.first)
        #expect(Set([pair.first, pair.second]) == Set([r.id("feat-a"), r.id("feat-b")]))
        #expect(pair.files == ["a.txt"])
        #expect(pair.conflicts == ["a.txt"])
        #expect(signals.overlaps(of: r.id("feat-c")).isEmpty)
        #expect(signals.hasConflict(r.id("feat-b")))
        #expect(!signals.hasConflict(r.id("feat-c")))
        let expected: Set<ConflictKey> = [.base(worktreeId: r.id("feat-a")), .pair(pair.first, pair.second)]
        #expect(signals.conflictKeys == expected)
        #expect(signals.attentionCount == 2)
    }

    @Test @MainActor func overlapWithoutConflict() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try await r.add("feat-b")
        try r.edit("feat-a", "a.txt", line: 1, to: "A")
        try r.edit("feat-b", "a.txt", line: 9, to: "B")
        let signals = await r.scan()
        #expect(signals.overlaps == [WorktreeOverlap(first: r.id("feat-a"), second: r.id("feat-b"), files: ["a.txt"])])
        #expect(signals.conflictKeys.isEmpty)
    }

    @Test @MainActor func knowsWhichOfItsFilesMainTouchesAndHowFarAhead() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try r.edit("feat-a", "a.txt", line: 2, to: "A")
        try await r.commit("feat-a")
        try r.edit("feat-a", "b.txt", line: 2, to: "nog niet gecommit")
        try await r.advanceMain {
            try r.edit(nil, "b.txt", line: 9, to: "main")
            try r.edit(nil, "c.txt", line: 9, to: "main")
        }
        let item = try #require(await r.scan().worktree(r.id("feat-a")))
        #expect(item.behind == 1)
        #expect(item.ahead == 1)
        // c.txt is not part of its work; b.txt is, uncommitted.
        #expect(item.baseTouches == ["b.txt"])
        #expect(item.baseConflicts.isEmpty)
    }

    @Test @MainActor func skipsMergedAndMissingWorktrees() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try await r.add("feat-b", status: .merged)
        let gone = try await r.add("feat-c")
        try FileManager.default.removeItem(at: gone.url)
        let signals = await r.scan()
        #expect(signals.worktrees.map(\.worktreeId) == [r.id("feat-a")])
    }
}

@Suite @MainActor struct SignalMonitorTests {
    func monitor(_ r: SignalRepo, sessions: SessionManager? = nil) -> SignalMonitor {
        var configuration = SignalMonitor.Configuration()
        configuration.scanDelay = .milliseconds(10)
        return SignalMonitor(database: r.database, git: TestTools.gitService, sessions: sessions, configuration: configuration)
    }

    @Test func updatesAWorktreeWithOneCall() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try r.edit("feat-a", "b.txt", line: 2, to: "A")
        try await r.commit("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        let signalMonitor = monitor(r)
        await signalMonitor.scan(repoId: r.repoId)
        #expect(signalMonitor.signals[r.repoId]?.worktree(r.id("feat-a"))?.behind == 1)
        #expect(signalMonitor.blocker(worktreeId: r.id("feat-a")) == nil)
        #expect(signalMonitor.updatable(repoId: r.repoId) == [r.id("feat-a")])

        let result = try await signalMonitor.update(worktreeId: r.id("feat-a"))
        #expect(result == UpdateResult(outcome: .merged, base: "origin/main", commits: 1))
        await signalMonitor.scan(repoId: r.repoId)
        #expect(signalMonitor.signals[r.repoId]?.worktree(r.id("feat-a"))?.behind == 0)
        #expect(try String(contentsOf: r.url("feat-a").appendingPathComponent("a.txt"), encoding: .utf8).contains("main"))
        // The line is for *Wat er gebeurde*, told already, so it never goes to the agent.
        let records = try r.database.agentEvents(worktreeId: r.id("feat-a"))
        #expect(records.map(\.kind) == [.mainChanged])
        #expect(records.first?.text == "Kestrel heeft origin/main in deze branch gemerged (1 commit).")
        #expect(records.allSatisfy { $0.deliveredAt != nil })
    }

    @Test func rebasesAWorktreeWhenYouChooseIt() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try r.edit("feat-a", "b.txt", line: 2, to: "A")
        try await r.commit("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        let signalMonitor = monitor(r)
        await signalMonitor.scan(repoId: r.repoId)
        #expect(signalMonitor.blocker(worktreeId: r.id("feat-a"), method: .rebase) == nil)

        let result = try await signalMonitor.update(worktreeId: r.id("feat-a"), method: .rebase)
        #expect(result == UpdateResult(outcome: .merged, base: "origin/main", commits: 1, method: .rebase))
        #expect(result.notice == "Kestrel heeft deze branch op origin/main gerebaset (1 nieuwe commit).")
        let parents = try await TestTools.git(["rev-list", "--parents", "-n", "1", "HEAD"], in: r.url("feat-a"))
        #expect(parents.split(separator: " ").count == 2)
        #expect(try await TestTools.gitService.behind(branch: "HEAD", base: "origin/main", in: r.url("feat-a")) == 0)
    }

    @Test func neverRebasesADelegatedAgentOrAMainAgentWithOpenAgents() async throws {
        let r = try await SignalRepo()
        let main = try await r.add("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        var tests = try await r.add("feat-a-tests")
        tests.parentWorktreeId = main.id
        tests.name = "tests"
        try r.database.update(tests)
        var repo = try #require(try r.database.repo(id: r.repoId))
        repo.updateMethod = .rebase
        try r.database.update(repo)
        let signalMonitor = monitor(r)
        await signalMonitor.scan(repoId: r.repoId)

        #expect(signalMonitor.rebaseBlocker(worktreeId: r.id("feat-a-tests")) == .delegatedAgent)
        #expect(signalMonitor.blocker(worktreeId: main.id!, method: .rebase) == .agentsNotMerged(["tests"]))
        #expect(signalMonitor.blocker(worktreeId: main.id!, method: .merge) == nil)
        // The repo says rebase, but these two can only merge.
        #expect(signalMonitor.preferredMethod(worktreeId: main.id!) == .merge)
        await #expect(throws: UpdateRefusal.agentsNotMerged(["tests"])) {
            try await signalMonitor.update(worktreeId: main.id!, method: .rebase)
        }
        #expect(throws: UpdateRefusal.delegatedAgent) {
            try signalMonitor.askClaudeToUpdate(worktreeId: r.id("feat-a-tests"), method: .rebase)
        }

        // Merged in: the main agent may rebase again.
        tests.mergedIntoParentAt = Date()
        try r.database.update(tests)
        #expect(signalMonitor.rebaseBlocker(worktreeId: main.id!) == nil)
        #expect(signalMonitor.preferredMethod(worktreeId: main.id!) == .rebase)
    }

    @Test func updatesAfterTheTurnWhenYouChoseThat() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try r.edit("feat-a", "b.txt", line: 2, to: "A")
        try await r.commit("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        let session = try r.database.insert(Session(worktreeId: r.id("feat-a"), title: "Bezig", model: .haiku,
                                                    permissionMode: .acceptEdits, status: .running, startedAt: Date()))
        let sessions = SessionManager(database: r.database, git: TestTools.gitService)
        sessions.reload()
        let signalMonitor = monitor(r, sessions: sessions)
        var done: [Result<UpdateResult, Error>] = []
        signalMonitor.onUpdatedAfterTurn = { _, result in done.append(result) }
        await signalMonitor.scan(repoId: r.repoId)

        signalMonitor.updateAfterTurn(worktreeId: r.id("feat-a"), method: .rebase)
        #expect(signalMonitor.afterTurn[r.id("feat-a")] == .rebase)
        // Still working: nothing happens yet.
        await signalMonitor.runAfterTurn(worktreeId: r.id("feat-a"))
        #expect(done.isEmpty)
        #expect(try await TestTools.gitService.behind(branch: "HEAD", base: "origin/main", in: r.url("feat-a")) == 1)

        var finished = session
        finished.status = .idle
        try r.database.update(finished)
        sessions.reload()
        await signalMonitor.runAfterTurn(worktreeId: r.id("feat-a"))
        #expect(signalMonitor.afterTurn.isEmpty)
        #expect(done.count == 1)
        #expect((try? done.first?.get())?.method == .rebase)
        #expect(try await TestTools.gitService.behind(branch: "HEAD", base: "origin/main", in: r.url("feat-a")) == 0)
    }

    @Test func withdrawsAnUpdateAfterTheTurn() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        try r.database.insert(Session(worktreeId: r.id("feat-a"), title: "Bezig", model: .haiku, permissionMode: .acceptEdits,
                                      status: .running, startedAt: Date()))
        let sessions = SessionManager(database: r.database, git: TestTools.gitService)
        sessions.reload()
        let signalMonitor = monitor(r, sessions: sessions)
        signalMonitor.updateAfterTurn(worktreeId: r.id("feat-a"), method: .merge)
        signalMonitor.cancelUpdateAfterTurn(worktreeId: r.id("feat-a"))
        #expect(signalMonitor.afterTurn.isEmpty)
    }

    @Test func refusesWithUncommittedChanges() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        try r.edit("feat-a", "b.txt", line: 2, to: "nog niet gecommit")
        let signalMonitor = monitor(r)
        await signalMonitor.scan(repoId: r.repoId)
        #expect(signalMonitor.blocker(worktreeId: r.id("feat-a")) == .uncommittedChanges)
        #expect(signalMonitor.updatable(repoId: r.repoId).isEmpty)
        await #expect(throws: UpdateRefusal.uncommittedChanges) { try await signalMonitor.update(worktreeId: r.id("feat-a")) }
        #expect(try await r.status("feat-a") == " M b.txt\n")
    }

    @Test func refusesWhenAConflictIsPredicted() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try r.edit("feat-a", "a.txt", line: 2, to: "A")
        try await r.commit("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        let signalMonitor = monitor(r)
        await signalMonitor.scan(repoId: r.repoId)
        #expect(signalMonitor.blocker(worktreeId: r.id("feat-a")) == .conflictPredicted(["a.txt"]))
        await #expect(throws: UpdateRefusal.conflictPredicted(["a.txt"])) { try await signalMonitor.update(worktreeId: r.id("feat-a")) }
        let results = await signalMonitor.updateAll(repoId: r.repoId)
        #expect(results.isEmpty)
    }

    @Test func refusesDuringATurn() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        try r.database.insert(Session(worktreeId: r.id("feat-a"), title: "Bezig", model: .haiku, permissionMode: .acceptEdits,
                                      status: .running, startedAt: Date()))
        let sessions = SessionManager(database: r.database, git: TestTools.gitService)
        sessions.reload()
        let signalMonitor = monitor(r, sessions: sessions)
        await signalMonitor.scan(repoId: r.repoId)
        #expect(signalMonitor.blocker(worktreeId: r.id("feat-a")) == .busy)
        await #expect(throws: UpdateRefusal.busy) { try await signalMonitor.update(worktreeId: r.id("feat-a")) }
    }

    @Test func notifiesOncePerNewConflict() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try await r.add("feat-b")
        try r.edit("feat-a", "a.txt", line: 2, to: "A")
        let signalMonitor = monitor(r)
        var seen: [ConflictKey] = []
        signalMonitor.onNewConflict = { _, key, _ in seen.append(key) }
        await signalMonitor.scan(repoId: r.repoId)
        #expect(seen.isEmpty)

        try r.edit("feat-b", "a.txt", line: 2, to: "B")
        await signalMonitor.scan(repoId: r.repoId)
        #expect(seen == [.pair(r.id("feat-a"), r.id("feat-b"))])
        await signalMonitor.scan(repoId: r.repoId)
        #expect(seen.count == 1)
    }

    @Test func scansAgainAfterAMergeOnMain() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        let signalMonitor = monitor(r)
        await signalMonitor.scan(repoId: r.repoId)
        #expect(signalMonitor.signals[r.repoId]?.worktree(r.id("feat-a"))?.behind == 0)
        // Main moves on GitHub (here: pushed from the checkout without fetching).
        try r.edit(nil, "c.txt", line: 1, to: "main")
        try await r.commit(nil)
        try await TestTools.git(["push", "-q", "origin", "main"], in: r.checkout)
        try await TestTools.git(["update-ref", "refs/remotes/origin/main", "HEAD~1"], in: r.checkout)

        await signalMonitor.afterMerge(repoId: r.repoId)
        #expect(signalMonitor.fetchErrors[r.repoId] == nil)
        #expect(signalMonitor.signals[r.repoId]?.worktree(r.id("feat-a"))?.behind == 1)
    }

    @Test func neverUpdatesByItself() async throws {
        let r = try await SignalRepo()
        try await r.add("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        // The column of the time Kestrel did it by itself is still there; it does nothing.
        try await r.database.writer.write { try $0.execute(sql: "UPDATE repo SET autoUpdate = 1") }
        let signalMonitor = monitor(r)
        await signalMonitor.scan(repoId: r.repoId)
        await signalMonitor.refresh(repoId: r.repoId)
        #expect(signalMonitor.signals[r.repoId]?.worktree(r.id("feat-a"))?.behind == 1)
        #expect(try await TestTools.gitService.behind(branch: "HEAD", base: "origin/main", in: r.url("feat-a")) == 1)
    }

    @Test func resolveMessageNamesTheFiles() {
        let text = SignalMonitor.resolveMessage(base: "origin/main", conflicts: ["a.swift", "b.swift"], uncommitted: true)
        #expect(text.contains("git merge origin/main"))
        #expect(text.contains("a.swift, b.swift"))
        #expect(text.contains("Commit eerst"))
        let rebase = SignalMonitor.resolveMessage(base: "origin/main", conflicts: [], uncommitted: false, method: .rebase)
        #expect(rebase.contains("git rebase origin/main"))
        #expect(rebase.contains("Push de branch niet zelf"))
        #expect(!rebase.contains("git merge"))
    }
}

@Suite @MainActor struct SignalMonitorSessionTests {
    @Test func askClaudeStartsASessionOrMessagesTheWriter() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        var settings = try h.database.settings()
        settings.preferences.featureModel = .haiku
        try h.database.save(settings)
        let signalMonitor = SignalMonitor(database: h.database, git: TestTools.gitService, sessions: h.manager)
        let started = try #require(try signalMonitor.askClaudeToUpdate(worktreeId: h.worktreeId))
        #expect(started.worktreeId == h.worktreeId)
        // The model of a new agent, not the repo's (Besluiten, *Geen model per repo*).
        #expect(started.model == .haiku)
        #expect(started.title.hasPrefix("Werk deze branch bij met origin/main"))
        try await h.wait("first turn") { h.status(started.id!) == .idle || h.status(started.id!) == .review }

        try signalMonitor.askClaudeToUpdate(worktreeId: h.worktreeId)
        #expect(h.manager.sessions(worktreeId: h.worktreeId).count == 1)
        try await h.wait("second message") { h.sentLines.count == 2 }
        #expect(h.sentLines.last?.contains("git merge origin/main") == true)
    }

    @Test func sessionsGetNoSystemPromptFromKestrel() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku)
        try await h.wait("launch") { !h.launches.isEmpty }
        #expect(!h.launches[0].contains("--append-system-prompt"))
        h.manager.stop(session.id!)
    }

    @Test func launchConfigCanStillAppendASystemPrompt() {
        // Kept for the main agent's role (PLAN, fase 6, revised); ordinary sessions do not use it.
        let options = LaunchConfig.Options(sessionId: "x", resume: true, model: .haiku, mode: .plan, trusted: true,
                                           appendSystemPrompt: "Regel")
        let args = LaunchConfig.make(claude: URL(fileURLWithPath: "/bin/claude"), worktree: URL(fileURLWithPath: "/tmp"), options: options).arguments
        #expect(args.contains("--resume"))
        #expect(args.firstIndex(of: "--append-system-prompt").map { args[$0 + 1] } == "Regel")
        let none = LaunchConfig.make(claude: URL(fileURLWithPath: "/bin/claude"), worktree: URL(fileURLWithPath: "/tmp"),
                                     options: .init(sessionId: "x", resume: false, model: .haiku, mode: .plan, trusted: true)).arguments
        #expect(!none.contains("--append-system-prompt"))
    }

    @Test func updateMethodIsStoredOnTheRepo() throws {
        let database = try AppDatabase.inMemory()
        var repo = try database.insert(Repo(name: "r", path: "/tmp/r", remote: nil, defaultBranch: "main",
                                            worktreeRoot: "/tmp/wt", portRangeStart: 1, portRangeEnd: 2))
        #expect(try database.repo(id: repo.id!)?.updateMethod == .merge)
        repo.updateMethod = .rebase
        try database.update(repo)
        #expect(try database.repo(id: repo.id!)?.updateMethod == .rebase)
    }
}
