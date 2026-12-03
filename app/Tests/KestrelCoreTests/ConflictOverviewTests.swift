import Foundation
import Testing
@testable import KestrelCore

/// A repo with an origin, a database and worktrees in a temp folder, for the conflict overview.
@MainActor
final class ConflictOverviewRepo {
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

    func scan(series: [NumberSeries] = []) async -> RepoSignals {
        await SignalScanner(git: git).scan(repo: repo, worktrees: Array(worktrees.values), series: series)
    }

    func status(_ branch: String) async throws -> String {
        try await TestTools.git(["status", "--porcelain"], in: url(branch))
    }
}

@Suite struct GitMergeTests {
    let git = TestTools.gitService

    @Test @MainActor func mergeTreeIsCleanOrListsTheConflicts() async throws {
        let r = try await ConflictOverviewRepo()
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
        let r = try await ConflictOverviewRepo()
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
        let r = try await ConflictOverviewRepo()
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
        let r = try await ConflictOverviewRepo()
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
        let r = try await ConflictOverviewRepo()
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
        let r = try await ConflictOverviewRepo()
        try await r.add("feat-a")
        try await r.add("feat-b")
        try r.edit("feat-a", "a.txt", line: 1, to: "A")
        try r.edit("feat-b", "a.txt", line: 9, to: "B")
        let signals = await r.scan()
        #expect(signals.overlaps == [WorktreeOverlap(first: r.id("feat-a"), second: r.id("feat-b"), files: ["a.txt"])])
        #expect(signals.conflictKeys.isEmpty)
    }

    @Test @MainActor func skipsMergedAndMissingWorktrees() async throws {
        let r = try await ConflictOverviewRepo()
        try await r.add("feat-a")
        try await r.add("feat-b", status: .merged)
        let gone = try await r.add("feat-c")
        try FileManager.default.removeItem(at: gone.url)
        let signals = await r.scan()
        #expect(signals.worktrees.map(\.worktreeId) == [r.id("feat-a")])
    }

    @Test @MainActor func mergeOrderPutsTheLeastConflictingPullRequestFirst() async throws {
        let r = try await ConflictOverviewRepo()
        try await r.add("feat-a", status: .prOpen, pr: 11)
        try await r.add("feat-b", status: .prOpen, pr: 12)
        try await r.add("feat-c", status: .prOpen, pr: 13)
        try await r.add("feat-d")
        // a and b conflict with each other; c conflicts with nobody; d has no PR.
        try r.edit("feat-a", "a.txt", line: 4, to: "A")
        try r.edit("feat-b", "a.txt", line: 4, to: "B")
        try r.edit("feat-c", "c.txt", line: 4, to: "C")
        try r.edit("feat-d", "a.txt", line: 4, to: "D")
        let signals = await r.scan()
        #expect(signals.mergeOrder.first == r.id("feat-c"))
        #expect(Set(signals.mergeOrder.dropFirst()) == [r.id("feat-a"), r.id("feat-b")])
        #expect(!signals.mergeOrder.contains(r.id("feat-d")))
    }

    // MARK: Numbers

    static let bugs = "# Bugs\n\n## B-1: Inloggen faalt\n## B-2: Export traag\n\nZie ook B-1.\n"

    @Test @MainActor func sameNumberWithAnotherTitleInTwoBranches() async throws {
        let r = try await ConflictOverviewRepo(files: ["docs/BUGS.md": Self.bugs])
        try await r.add("feat-a")
        try await r.add("feat-b")
        try await r.add("feat-c")
        try r.write("feat-a", "docs/BUGS.md", Self.bugs + "## B-3: Knop verdwijnt\n")
        try await r.commit("feat-a")
        try r.write("feat-b", "docs/BUGS.md", Self.bugs + "## B-3: Datum verkeerd\n")
        // The same item in two branches is not a clash.
        try r.write("feat-c", "docs/BUGS.md", Self.bugs + "## B-3 · knop verdwijnt\n")
        let series = NumberSeries(repoId: r.repoId, name: "Bugs", path: "docs/BUGS.md", pattern: #"B-(\d+)"#)

        let signals = await r.scan(series: [series])
        #expect(signals.numbers.count == 2)
        let a = r.id("feat-a"), b = r.id("feat-b"), c = r.id("feat-c")
        let pairs = Set(signals.numbers.map { [$0.worktreeId, { if case .worktree(let o) = $0.other { o } else { -1 } }($0)].sorted() })
        #expect(pairs == [[a, b].sorted(), [b, c].sorted()])
        #expect(signals.numbers.allSatisfy { $0.number == "3" && $0.series == "Bugs" })
        #expect(signals.numbers(of: c).count == 1)
        // All three append to the same list, so their work also conflicts: three worktrees plus two numbers.
        #expect(signals.attentionCount == 5)
    }

    @Test @MainActor func numberThatMainUsesForSomethingElse() async throws {
        let r = try await ConflictOverviewRepo(files: ["docs/BUGS.md": Self.bugs])
        try await r.add("feat-a")
        try await r.add("feat-b")
        try r.write("feat-a", "docs/BUGS.md", Self.bugs + "## B-3: Knop verdwijnt\n")
        // feat-b renames an existing item: not a new number, so no clash.
        try r.write("feat-b", "docs/BUGS.md", Self.bugs.replacingOccurrences(of: "Export traag", with: "Export erg traag"))
        try await r.advanceMain { try r.write(nil, "docs/BUGS.md", Self.bugs + "## B-3: Crash bij starten\n") }

        let signals = await r.scan(series: [NumberSeries(repoId: r.repoId, name: "Bugs", path: "docs/BUGS.md", pattern: #"B-(\d+)"#)])
        #expect(signals.numbers == [NumberClash(series: "Bugs", number: "3", label: "B-3", worktreeId: r.id("feat-a"),
                                                title: "Knop verdwijnt", other: .base, otherTitle: "Crash bij starten")])
    }

    @Test @MainActor func numbersInAFolderWithOneFilePerItem() async throws {
        let r = try await ConflictOverviewRepo(files: ["docs/bugs/0001-inloggen.md": "x\n"])
        try await r.add("feat-a")
        try await r.add("feat-b")
        try r.write("feat-a", "docs/bugs/0002-knop.md", "a\n")
        try r.write("feat-b", "docs/bugs/0002-datum.md", "b\n")
        let series = NumberSeries(repoId: r.repoId, name: "Bugs", path: "docs/bugs/", pattern: #"^(\d+)-"#)
        let signals = await r.scan(series: [series])
        #expect(signals.numbers.count == 1)
        #expect(signals.numbers.first?.number == "0002")
        #expect(signals.numbers.first?.label == "0002")
        #expect(Set([signals.numbers.first?.title, signals.numbers.first?.otherTitle]) == ["knop", "datum"])
    }

    @Test @MainActor func invalidPatternIsReported() async throws {
        let r = try await ConflictOverviewRepo()
        try await r.add("feat-a")
        let signals = await r.scan(series: [NumberSeries(repoId: r.repoId, name: "Kapot", path: "x.md", pattern: "B-(")])
        #expect(signals.seriesProblems["Kapot"] != nil)
    }

    @Test func numberedItemsTakeTheFirstLineAsDefinition() throws {
        let pattern = try NSRegularExpression(pattern: #"B-(\d+)"#)
        let items = NumberedItems.parse(lines: "- [ ] B-7: Iets **kapot**\nZie B-7 hierboven\n| B-8 | Tabel |\n", pattern: pattern)
        #expect(items.titles == ["7": "Iets **kapot", "8": "Tabel"])
        #expect(items.labels == ["7": "B-7", "8": "B-8"])
        #expect(NumberedItems.sameTitle("Iets kapot!", "iets   KAPOT"))
        #expect(!NumberedItems.sameTitle("Iets kapot", "Iets anders"))
        let whole = try NSRegularExpression(pattern: #"PLAN-\d+"#)
        #expect(NumberedItems.parse(lines: "PLAN-3 doel", pattern: whole).titles == ["PLAN-3": "doel"])
    }
}

@Suite @MainActor struct ConflictOverviewMonitorTests {
    func monitor(_ r: ConflictOverviewRepo, sessions: SessionManager? = nil) -> ConflictOverviewMonitor {
        var configuration = ConflictOverviewMonitor.Configuration()
        configuration.scanDelay = .milliseconds(10)
        return ConflictOverviewMonitor(database: r.database, git: TestTools.gitService, sessions: sessions, configuration: configuration)
    }

    @Test func updatesAWorktreeWithOneCall() async throws {
        let r = try await ConflictOverviewRepo()
        try await r.add("feat-a")
        try r.edit("feat-a", "b.txt", line: 2, to: "A")
        try await r.commit("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        let conflictOverview = monitor(r)
        await conflictOverview.scan(repoId: r.repoId)
        #expect(conflictOverview.signals[r.repoId]?.worktree(r.id("feat-a"))?.behind == 1)
        #expect(conflictOverview.blocker(worktreeId: r.id("feat-a")) == nil)
        #expect(conflictOverview.updatable(repoId: r.repoId) == [r.id("feat-a")])

        let result = try await conflictOverview.update(worktreeId: r.id("feat-a"))
        #expect(result == UpdateResult(outcome: .merged, base: "origin/main", commits: 1))
        await conflictOverview.scan(repoId: r.repoId)
        #expect(conflictOverview.signals[r.repoId]?.worktree(r.id("feat-a"))?.behind == 0)
        #expect(try String(contentsOf: r.url("feat-a").appendingPathComponent("a.txt"), encoding: .utf8).contains("main"))
    }

    @Test func refusesWithUncommittedChanges() async throws {
        let r = try await ConflictOverviewRepo()
        try await r.add("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        try r.edit("feat-a", "b.txt", line: 2, to: "nog niet gecommit")
        let conflictOverview = monitor(r)
        await conflictOverview.scan(repoId: r.repoId)
        #expect(conflictOverview.blocker(worktreeId: r.id("feat-a")) == .uncommittedChanges)
        #expect(conflictOverview.updatable(repoId: r.repoId).isEmpty)
        await #expect(throws: UpdateRefusal.uncommittedChanges) { try await conflictOverview.update(worktreeId: r.id("feat-a")) }
        #expect(try await r.status("feat-a") == " M b.txt\n")
    }

    @Test func refusesWhenAConflictIsPredicted() async throws {
        let r = try await ConflictOverviewRepo()
        try await r.add("feat-a")
        try r.edit("feat-a", "a.txt", line: 2, to: "A")
        try await r.commit("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        let conflictOverview = monitor(r)
        await conflictOverview.scan(repoId: r.repoId)
        #expect(conflictOverview.blocker(worktreeId: r.id("feat-a")) == .conflictPredicted(["a.txt"]))
        await #expect(throws: UpdateRefusal.conflictPredicted(["a.txt"])) { try await conflictOverview.update(worktreeId: r.id("feat-a")) }
        let results = await conflictOverview.updateAll(repoId: r.repoId)
        #expect(results.isEmpty)
    }

    @Test func refusesDuringATurn() async throws {
        let r = try await ConflictOverviewRepo()
        try await r.add("feat-a")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        try r.database.insert(Session(worktreeId: r.id("feat-a"), title: "Bezig", model: .haiku, permissionMode: .acceptEdits,
                                      status: .running, startedAt: Date()))
        let sessions = SessionManager(database: r.database, git: TestTools.gitService)
        sessions.reload()
        let conflictOverview = monitor(r, sessions: sessions)
        await conflictOverview.scan(repoId: r.repoId)
        #expect(conflictOverview.blocker(worktreeId: r.id("feat-a")) == .busy)
        await #expect(throws: UpdateRefusal.busy) { try await conflictOverview.update(worktreeId: r.id("feat-a")) }
    }

    @Test func notifiesOncePerNewConflict() async throws {
        let r = try await ConflictOverviewRepo()
        try await r.add("feat-a")
        try await r.add("feat-b")
        try r.edit("feat-a", "a.txt", line: 2, to: "A")
        let conflictOverview = monitor(r)
        var seen: [ConflictKey] = []
        conflictOverview.onNewConflict = { _, key, _ in seen.append(key) }
        await conflictOverview.scan(repoId: r.repoId)
        #expect(seen.isEmpty)

        try r.edit("feat-b", "a.txt", line: 2, to: "B")
        await conflictOverview.scan(repoId: r.repoId)
        #expect(seen == [.pair(r.id("feat-a"), r.id("feat-b"))])
        await conflictOverview.scan(repoId: r.repoId)
        #expect(seen.count == 1)
    }

    @Test func scansAgainAfterAMergeOnMain() async throws {
        let r = try await ConflictOverviewRepo()
        try await r.add("feat-a")
        let conflictOverview = monitor(r)
        await conflictOverview.scan(repoId: r.repoId)
        #expect(conflictOverview.signals[r.repoId]?.worktree(r.id("feat-a"))?.behind == 0)
        // Main moves on GitHub (here: pushed from the checkout without fetching).
        try r.edit(nil, "c.txt", line: 1, to: "main")
        try await r.commit(nil)
        try await TestTools.git(["push", "-q", "origin", "main"], in: r.checkout)
        try await TestTools.git(["update-ref", "refs/remotes/origin/main", "HEAD~1"], in: r.checkout)

        await conflictOverview.afterMerge(repoId: r.repoId)
        #expect(conflictOverview.fetchErrors[r.repoId] == nil)
        #expect(conflictOverview.signals[r.repoId]?.worktree(r.id("feat-a"))?.behind == 1)
    }

    @Test func updatesByItselfWhenTheRepoAsks() async throws {
        let r = try await ConflictOverviewRepo()
        try await r.add("feat-a")
        try await r.add("feat-b")
        try r.edit("feat-b", "b.txt", line: 1, to: "nog niet gecommit")
        try await r.advanceMain { try r.edit(nil, "a.txt", line: 2, to: "main") }
        try r.database.save(ConflictOverviewSettings(repoId: r.repoId, autoUpdate: true))
        let conflictOverview = monitor(r)
        var updated: [Int64] = []
        conflictOverview.onAutoUpdated = { worktree, _ in updated.append(worktree.id!) }
        await conflictOverview.scan(repoId: r.repoId)
        #expect(updated == [r.id("feat-a")])
        #expect(try await TestTools.gitService.behind(branch: "HEAD", base: "origin/main", in: r.url("feat-a")) == 0)
        #expect(try await TestTools.gitService.behind(branch: "HEAD", base: "origin/main", in: r.url("feat-b")) == 1)
    }

    @Test func resolveMessageNamesTheFiles() {
        let text = ConflictOverviewMonitor.resolveMessage(base: "origin/main", conflicts: ["a.swift", "b.swift"], uncommitted: true)
        #expect(text.contains("git merge origin/main"))
        #expect(text.contains("a.swift, b.swift"))
        #expect(text.contains("Commit eerst"))
    }
}

@Suite @MainActor struct ConflictOverviewSessionTests {
    @Test func askClaudeStartsASessionOrMessagesTheWriter() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let conflictOverview = ConflictOverviewMonitor(database: h.database, git: TestTools.gitService, sessions: h.manager)
        let started = try #require(try conflictOverview.askClaudeToUpdate(worktreeId: h.worktreeId))
        #expect(started.worktreeId == h.worktreeId)
        #expect(started.title.hasPrefix("Werk deze branch bij met origin/main"))
        try await h.wait("first turn") { h.status(started.id!) == .idle || h.status(started.id!) == .review }

        try conflictOverview.askClaudeToUpdate(worktreeId: h.worktreeId)
        #expect(h.manager.sessions(worktreeId: h.worktreeId).count == 1)
        try await h.wait("second message") { h.sentLines.count == 2 }
        #expect(h.sentLines.last?.contains("git merge origin/main") == true)
    }

    @Test func sessionsGetTheNumberingAgreement() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let repoId = h.worktrees[0].repoId
        try h.database.save(ConflictOverviewSettings(repoId: repoId, numberingRule: "Gebruik issues."))
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku, mode: .acceptEdits)
        try await h.wait("launch") { !h.launches.isEmpty }
        #expect(h.launches[0].contains("--append-system-prompt Afspraak over nummers in deze repo (van Kestrel):"))
        // The fake logs the arguments on one line, so the second line of the prompt is on the next.
        #expect(h.logLines().dropFirst().first?.hasPrefix("Gebruik issues.") == true)
        h.manager.stop(session.id!)
    }

    @Test func numberingAgreementDefaultsAndCanBeEmptied() {
        #expect(ConflictOverviewSettings(repoId: 1).effectiveNumberingRule == ConflictOverviewSettings.standardNumberingRule)
        #expect(ConflictOverviewSettings.standardNumberingRule.contains("gh issue create"))
        #expect(ConflictOverviewSettings(repoId: 1, numberingRule: "  ").systemPrompt == nil)
        let options = LaunchConfig.Options(sessionId: "x", resume: true, model: .haiku, mode: .plan, trusted: true,
                                           appendSystemPrompt: "Regel")
        let args = LaunchConfig.make(claude: URL(fileURLWithPath: "/bin/claude"), worktree: URL(fileURLWithPath: "/tmp"), options: options).arguments
        #expect(args.contains("--resume"))
        #expect(args.firstIndex(of: "--append-system-prompt").map { args[$0 + 1] } == "Regel")
        let none = LaunchConfig.make(claude: URL(fileURLWithPath: "/bin/claude"), worktree: URL(fileURLWithPath: "/tmp"),
                                     options: .init(sessionId: "x", resume: false, model: .haiku, mode: .plan, trusted: true)).arguments
        #expect(!none.contains("--append-system-prompt"))
    }

    @Test func settingsAndSeriesAreStored() throws {
        let database = try AppDatabase.inMemory()
        let repo = try database.insert(Repo(name: "r", path: "/tmp/r", remote: nil, defaultBranch: "main",
                                            worktreeRoot: "/tmp/wt", portRangeStart: 1, portRangeEnd: 2))
        #expect(try database.seinhuisSettings(repoId: repo.id!) == ConflictOverviewSettings(repoId: repo.id!))
        try database.save(ConflictOverviewSettings(repoId: repo.id!, autoUpdate: true, numberingRule: ""))
        #expect(try database.seinhuisSettings(repoId: repo.id!).autoUpdate)
        #expect(try database.seinhuisSettings(repoId: repo.id!).numberingRule == "")
        try database.replaceNumberSeries([NumberSeries(repoId: 0, name: "Bugs", path: "BUGS.md", pattern: #"B-(\d+)"#)], repoId: repo.id!)
        try database.replaceNumberSeries([NumberSeries(repoId: 0, name: "Plan", path: "PLAN.md", pattern: #"P(\d+)"#)], repoId: repo.id!)
        #expect(try database.numberSeries(repoId: repo.id!).map(\.name) == ["Plan"])
        try database.deleteRepo(id: repo.id!)
        #expect(try database.numberSeries(repoId: repo.id!).isEmpty)
    }
}
