import Foundation
import Testing
@testable import KestrelCore

@Suite struct WorktreeServiceTests {
    struct Fixture {
        let dir: TempDir
        let checkout: URL
        let origin: URL
        let db: AppDatabase
        let repo: Repo
        let service: WorktreeService
    }

    /// A linked repo whose worktrees go into the temp dir, with ports that are always free.
    func makeFixture(setupScript: String = "", files: [String: String] = ["README.md": "# demo\n"]) async throws -> Fixture {
        let dir = try TempDir()
        let (checkout, origin) = try await TestTools.makeRepoWithRemote(in: dir, files: files)
        let db = try AppDatabase.inMemory()
        let repos = RepoService(database: db, git: TestTools.gitService)
        let inspection = try await repos.inspect(checkout)
        var draft = try repos.draft(for: inspection)
        draft.worktreeRoot = dir.url.appendingPathComponent("worktrees").path
        draft.setupScript = setupScript
        let repo = try repos.link(draft, approving: inspection.trust)
        var service = WorktreeService(database: db, git: TestTools.gitService)
        service.ports = PortAllocator(isFree: { _ in true })
        return Fixture(dir: dir, checkout: checkout, origin: origin, db: db, repo: repo, service: service)
    }

    @Test func foldersFollowTheBranch() {
        #expect(WorktreeService.folderName(for: "feat/apple-pay") == "feat-apple-pay")
        #expect(WorktreeService.folderName(for: "fix") == "fix")
        #expect(WorktreeService.folderName(for: "/") == "worktree")
    }

    @Test func createsAWorktreeWithPortAndSetupScript() async throws {
        let f = try await makeFixture(setupScript: "echo \"poort $PORT\" > port.txt; echo klaar")
        let created = try await f.service.create(repo: f.repo, branch: "feat/apple-pay")
        let wt = created.worktree
        #expect(created.fetchWarning == nil)
        #expect(wt.path == f.dir.url.appendingPathComponent("worktrees/feat-apple-pay").path)
        #expect(wt.branch == "feat/apple-pay")
        #expect(wt.baseBranch == "origin/main")
        #expect(wt.port == 3001)
        #expect(wt.setupState == .pending)
        #expect(wt.baseCommit?.count == 40)

        let lines = LineCollector()
        let done = try await f.service.runSetup(wt, repo: f.repo) { lines.add($0) }
        #expect(done.setupState == .succeeded)
        #expect(done.setupExitCode == 0)
        #expect(done.setupLog == "klaar")
        #expect(lines.all == ["klaar"])
        #expect(try String(contentsOf: wt.url.appendingPathComponent("port.txt"), encoding: .utf8) == "poort 3001\n")
        #expect(try f.db.worktree(id: wt.id!)?.setupState == .succeeded)

        // The next worktree gets the next port.
        let second = try await f.service.create(repo: f.repo, branch: "fix/cart")
        #expect(second.worktree.port == 3002)
    }

    @Test func failingSetupIsRecorded() async throws {
        let f = try await makeFixture(setupScript: "echo stuk >&2; exit 4")
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        let done = try await f.service.runSetup(wt, repo: f.repo)
        #expect(done.setupState == .failed)
        #expect(done.setupExitCode == 4)
        #expect(done.setupLog.contains("stuk"))
    }

    /// Opruimen: a dirty worktree is refused, unless the user chose to throw the changes away.
    @Test func discardingChangesRemovesADirtyWorktree() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try "nieuw\n".write(to: wt.url.appendingPathComponent("los.txt"), atomically: true, encoding: .utf8)
        try "# anders\n".write(to: wt.url.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        #expect(try await TestTools.gitService.changedPaths(wt.url) == ["M README.md", "?? los.txt"])
        await #expect(throws: WorktreeError.uncommittedChanges(2)) { try await f.service.remove(wt, repo: f.repo) }

        let result = try await f.service.removeDiscardingChanges(wt, repo: f.repo)
        #expect(result.branchDeleted)
        #expect(!FileManager.default.fileExists(atPath: wt.path))
        #expect(try f.db.worktree(id: wt.id!)?.status == .removed)
    }

    @Test func stashedChangesLetAWorktreeGo() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/y").worktree
        try "nieuw\n".write(to: wt.url.appendingPathComponent("los.txt"), atomically: true, encoding: .utf8)
        try await TestTools.gitService.stash(wt.url, message: "Kestrel: feat/y")
        try await f.service.remove(wt, repo: f.repo)
        let list = try await TestTools.git(["stash", "list"], in: f.checkout)
        #expect(list.contains("Kestrel: feat/y"))
    }

    @Test func noScriptMeansSkipped() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        #expect(wt.setupState == .skipped)
    }

    @Test func refusesBadOrBusyBranches() async throws {
        let f = try await makeFixture()
        await #expect(throws: WorktreeError.invalidBranchName("bad name")) {
            _ = try await f.service.plan(repo: f.repo, branch: "bad name")
        }
        await #expect(throws: WorktreeError.branchCheckedOut("main", path: f.checkout.path)) {
            _ = try await f.service.plan(repo: f.repo, branch: "main")
        }
        _ = try await f.service.create(repo: f.repo, branch: "feat/x")
        await #expect(throws: WorktreeError.self) {
            _ = try await f.service.create(repo: f.repo, branch: "feat/x")
        }
    }

    @Test func usesExistingAndRemoteBranches() async throws {
        let f = try await makeFixture()
        try await TestTools.git(["branch", "lokaal"], in: f.checkout)
        try await TestTools.git(["push", "-q", "origin", "main:op-remote"], in: f.checkout)
        try await TestTools.git(["fetch", "-q"], in: f.checkout)

        #expect(try await f.service.plan(repo: f.repo, branch: "lokaal").source == .existingBranch)
        #expect(try await f.service.plan(repo: f.repo, branch: "op-remote").source == .remoteBranch("origin/op-remote"))
        #expect(try await f.service.plan(repo: f.repo, branch: "nieuw").source == .newBranch(startPoint: "origin/main"))

        let wt = try await f.service.create(repo: f.repo, branch: "lokaal").worktree
        let entries = try await TestTools.gitService.listWorktrees(f.checkout)
        #expect(entries.contains { $0.path == wt.path && $0.branch == "lokaal" })
    }

    /// `<soort>/<issue>-<naam>` from the name or the first message, made unique (Besluiten, *Namen van branch, commit
    /// en PR*).
    @Test func newAgentsGetAFreeBranch() async throws {
        let f = try await makeFixture()
        #expect(try await f.service.freeBranch(for: "Valuta-omrekening", in: f.repo) == "feat/valuta-omrekening")
        #expect(try await f.service.freeBranch(for: "Toon het bedrag in € op de détailpagina, graag vandaag nog", in: f.repo)
                == "feat/toon-het-bedrag-in-op")
        #expect(try await f.service.freeBranch(for: "Afronding", message: "WEB-12: de afronding klopt niet, fix het", in: f.repo)
                == "fix/WEB-12-afronding")
        #expect(try await f.service.freeBranch(for: "!!!", in: f.repo) == "feat/agent")

        _ = try await f.service.create(repo: f.repo, branch: "feat/valuta-omrekening")
        try await TestTools.git(["push", "-q", "origin", "main:feat/valuta-omrekening-2"], in: f.checkout)
        try await TestTools.git(["fetch", "-q"], in: f.checkout)
        try await TestTools.git(["branch", "feat/valuta-omrekening-3"], in: f.checkout)
        // Taken: a worktree, a branch on origin, a local branch.
        #expect(try await f.service.freeBranch(for: "Valuta-omrekening", in: f.repo) == "feat/valuta-omrekening-4")
    }

    @Test func aNewAgentStartsFromTheChosenBase() async throws {
        let f = try await makeFixture()
        try await TestTools.git(["checkout", "-q", "-b", "feat/basis"], in: f.checkout)
        try "basis\n".write(to: f.checkout.appendingPathComponent("basis.txt"), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "-A"], in: f.checkout)
        try await TestTools.git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-q", "-m", "basis"],
                                in: f.checkout)
        try await TestTools.git(["push", "-q", "origin", "feat/basis"], in: f.checkout)
        try await TestTools.git(["checkout", "-q", "-b", "alleen-lokaal"], in: f.checkout)
        try await TestTools.git(["checkout", "-q", "main"], in: f.checkout)

        #expect(await f.service.bases(for: f.repo) == ["origin/main", "origin/feat/basis", "alleen-lokaal"])

        let made = try await f.service.create(repo: f.repo, branch: "kestrel/verder", startPoint: "origin/feat/basis").worktree
        #expect(made.baseBranch == "origin/feat/basis")
        #expect(FileManager.default.fileExists(atPath: made.url.appendingPathComponent("basis.txt").path))
        let status = try await TestTools.gitService.status(made.url, compareRef: made.baseBranch)
        #expect(status.ahead == 0)

        await #expect(throws: WorktreeError.unknownBase("origin/weg")) {
            _ = try await f.service.create(repo: f.repo, branch: "kestrel/nergens", startPoint: "origin/weg")
        }
    }

    @Test func listsMainCheckoutAndWorktrees() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try "nieuw".write(to: wt.url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

        let rows = try await f.service.rows(for: f.repo)
        #expect(rows.count == 2)
        #expect(rows[0].isMain && rows[0].branch == "main" && rows[0].status?.isClean == true)
        #expect(rows[1].worktree?.id == wt.id)
        #expect(rows[1].status?.changedFiles == 1)
        #expect(!rows[1].isMissing)
        #expect(!rows[1].canCleanUp)
    }

    @Test func removeRefusesUncommittedChanges() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try "nieuw".write(to: wt.url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)

        await #expect(throws: WorktreeError.uncommittedChanges(1)) { try await f.service.remove(wt, repo: f.repo) }
        #expect(FileManager.default.fileExists(atPath: wt.path))
        #expect(try f.db.worktree(id: wt.id!)?.status == .active)
    }

    @Test func removeKeepsUnmergedBranch() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try "werk".write(to: wt.url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "-A"], in: wt.url)
        try await TestTools.git(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "werk"], in: wt.url)

        let result = try await f.service.remove(wt, repo: f.repo)
        #expect(!result.branchDeleted)
        #expect(!FileManager.default.fileExists(atPath: wt.path))
        #expect(try await TestTools.gitService.branchExists("feat/x", in: f.checkout))
        #expect(try f.db.worktrees(repoId: f.repo.id!).isEmpty)
    }

    /// *Verwijderen*, after the user confirmed: the branch goes too, even when it is not merged.
    @Test func removeCanDeleteUnmergedBranch() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try await commit("werk", in: wt.url)

        let result = try await f.service.remove(wt, repo: f.repo, evenIfUnmerged: true)
        #expect(result.branchDeleted)
        #expect(!FileManager.default.fileExists(atPath: wt.path))
        #expect(try await !TestTools.gitService.branchExists("feat/x", in: f.checkout))
        #expect(try f.db.worktree(id: wt.id!)?.status == .removed)
    }

    /// A worktree whose folder is gone still loses its branch, and a branch that is already gone is no error.
    @Test func removeDeletesUnmergedBranchOfMissingFolder() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try await commit("werk", in: wt.url)
        try FileManager.default.removeItem(at: wt.url)

        let result = try await f.service.remove(wt, repo: f.repo, evenIfUnmerged: true)
        #expect(result.branchDeleted)
        #expect(try await !TestTools.gitService.branchExists("feat/x", in: f.checkout))
        #expect(try await TestTools.gitService.listWorktrees(f.checkout).count == 1)

        try await TestTools.gitService.deleteBranchEvenIfUnmerged("feat/x", in: f.checkout)
    }

    /// Never the repo's default branch, whatever a worktree record says.
    @Test func removeKeepsTheDefaultBranch() async throws {
        let f = try await makeFixture()
        var wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try FileManager.default.removeItem(at: wt.url)
        wt.branch = f.repo.defaultBranch

        let result = try await f.service.remove(wt, repo: f.repo, evenIfUnmerged: true)
        #expect(!result.branchDeleted)
        #expect(try await TestTools.gitService.branchExists(f.repo.defaultBranch, in: f.checkout))
    }

    /// The count in the confirmation of *Verwijderen*: commits that only this branch has.
    @Test func countsCommitsThatOnlyOneBranchHas() async throws {
        let f = try await makeFixture()
        let git = TestTools.gitService
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        #expect(try await git.commitsOnlyOn("feat/x", in: f.checkout) == 0)

        try await commit("een", in: wt.url)
        try await commit("twee", in: wt.url)
        // The worktree's own HEAD does not count as another ref.
        #expect(try await git.commitsOnlyOn("feat/x", in: f.checkout) == 2)

        try await TestTools.git(["push", "-q", "origin", "feat/x"], in: wt.url)
        #expect(try await git.commitsOnlyOn("feat/x", in: f.checkout) == 0)

        try await commit("drie", in: wt.url)
        #expect(try await git.commitsOnlyOn("feat/x", in: f.checkout) == 1)

        try await TestTools.git(["branch", "kopie", "feat/x"], in: f.checkout)
        #expect(try await git.commitsOnlyOn("feat/x", in: f.checkout) == 0)

        #expect(try await git.commitsOnlyOn("bestaat/niet", in: f.checkout) == 0)
    }

    private func commit(_ message: String, in dir: URL) async throws {
        try message.write(to: dir.appendingPathComponent("\(message).txt"), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "-A"], in: dir)
        try await TestTools.git(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", message], in: dir)
    }

    @Test func mergedWorktreeCanBeCleanedUp() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try "werk".write(to: wt.url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "-A"], in: wt.url)
        try await TestTools.git(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "werk"], in: wt.url)

        // Not merged yet.
        #expect(try await f.service.rows(for: f.repo)[1].canCleanUp == false)

        // Merge into main on the remote, then fetch.
        try await TestTools.git(["push", "-q", "origin", "feat/x:main"], in: wt.url)
        try await TestTools.git(["fetch", "-q"], in: f.checkout)
        try await TestTools.git(["merge", "-q", "--ff-only", "origin/main"], in: f.checkout)
        #expect(try await f.service.rows(for: f.repo)[1].canCleanUp == true)

        let result = try await f.service.remove(wt, repo: f.repo)
        #expect(result.branchDeleted)
    }

    @Test func missingFolderIsPrunedOnRemove() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try FileManager.default.removeItem(at: wt.url)

        #expect(try await f.service.rows(for: f.repo)[1].isMissing)
        _ = try await f.service.remove(wt, repo: f.repo)
        let entries = try await TestTools.gitService.listWorktrees(f.checkout)
        #expect(entries.count == 1)
    }

    // MARK: Removals that used to get stuck

    /// After a squash merge the commits never reach the base. Merged work without changes can be cleaned up all the same.
    @Test func squashMergedWorktreeCanBeCleanedUp() async throws {
        let f = try await makeFixture()
        var wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try await commit("werk", in: wt.url)
        #expect(try await f.service.rows(for: f.repo)[1].canCleanUp == false)

        wt.status = .merged
        try f.db.update(wt)
        #expect(try await f.service.rows(for: f.repo)[1].canCleanUp)

        try "los".write(to: wt.url.appendingPathComponent("los.txt"), atomically: true, encoding: .utf8)
        #expect(try await f.service.rows(for: f.repo)[1].canCleanUp == false)
    }

    /// Git lets go of a worktree before it deletes the folder, and stops at a file that will not go: here a read-only
    /// folder, as a Go module cache has. Kestrel deletes the rest, so no folder stays behind that git no longer knows.
    @Test func removeFinishesWhatGitCouldNotDelete() async throws {
        let f = try await makeFixture(files: ["README.md": "# demo\n", ".gitignore": "cache/\n"])
        func worktreeWithReadOnlyFolder(_ branch: String) async throws -> Worktree {
            let wt = try await f.service.create(repo: f.repo, branch: branch).worktree
            let locked = wt.url.appendingPathComponent("cache/mod", isDirectory: true)
            try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
            try "x".write(to: locked.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
            return wt
        }

        let wt = try await worktreeWithReadOnlyFolder("feat/x")
        let result = try await f.service.remove(wt, repo: f.repo, evenIfUnmerged: true)
        #expect(result.branchDeleted)
        #expect(!FileManager.default.fileExists(atPath: wt.path))
        #expect(try f.db.worktree(id: wt.id!)?.status == .removed)
        #expect(try await TestTools.gitService.listWorktrees(f.checkout).count == 1)

        // What git alone does with it, as a version before this one left it: the folder stays and git has let go.
        let old = try await worktreeWithReadOnlyFolder("feat/y")
        await #expect(throws: GitError.self) { try await TestTools.gitService.removeWorktree(repo: f.checkout, path: old.url) }
        guard case .leftover(let files) = try await f.service.folder(of: old, repo: f.repo), files > 0 else {
            Issue.record("expected a folder git no longer knows, with files in it")
            return
        }
        await #expect(throws: WorktreeError.leftoverFiles(files, path: old.path)) { try await f.service.remove(old, repo: f.repo) }
        try await f.service.removeDiscardingChanges(old, repo: f.repo, evenIfUnmerged: true)
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(try f.db.worktree(id: old.id!)?.status == .removed)
    }

    /// A folder git no longer knows, left by a removal that failed halfway: git cannot say what its files are, so they
    /// go only when the user confirmed that.
    @Test func aFolderGitNoLongerKnowsGoesOnlyWhenDiscarded() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try await TestTools.git(["worktree", "remove", wt.path], in: f.checkout)
        let log = wt.url.appendingPathComponent("logs/dev.log")
        try FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "x".write(to: log, atomically: true, encoding: .utf8)
        try "gitdir: weg".write(to: wt.url.appendingPathComponent(".git"), atomically: true, encoding: .utf8)

        #expect(try await f.service.folder(of: wt, repo: f.repo) == .leftover(files: 1))
        await #expect(throws: WorktreeError.leftoverFiles(1, path: wt.path)) { try await f.service.remove(wt, repo: f.repo) }
        #expect(FileManager.default.fileExists(atPath: log.path))
        #expect(try f.db.worktree(id: wt.id!)?.status == .active)

        let result = try await f.service.removeDiscardingChanges(wt, repo: f.repo, evenIfUnmerged: true)
        #expect(result.branchDeleted)
        #expect(!FileManager.default.fileExists(atPath: wt.path))
        #expect(try f.db.worktree(id: wt.id!)?.status == .removed)
    }

    /// With only empty folders and the old `.git` file in it, such a folder goes without a second question.
    @Test func anEmptyFolderGitNoLongerKnowsJustGoes() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try await TestTools.git(["worktree", "remove", wt.path], in: f.checkout)
        try FileManager.default.createDirectory(at: wt.url.appendingPathComponent("node_modules/.cache"), withIntermediateDirectories: true)
        try "gitdir: weg".write(to: wt.url.appendingPathComponent(".git"), atomically: true, encoding: .utf8)
        try "".write(to: wt.url.appendingPathComponent(".DS_Store"), atomically: true, encoding: .utf8)

        #expect(try await f.service.folder(of: wt, repo: f.repo) == .leftover(files: 0))
        let result = try await f.service.remove(wt, repo: f.repo)
        #expect(result.branchDeleted)
        #expect(!FileManager.default.fileExists(atPath: wt.path))
        #expect(try f.db.worktree(id: wt.id!)?.status == .removed)
    }

    /// A branch git will not delete, here because the repo's own folder has it checked out, does not keep the worktree
    /// around once its folder is gone.
    @Test func aBranchThatCannotGoDoesNotKeepTheWorktree() async throws {
        let f = try await makeFixture()
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        try FileManager.default.removeItem(at: wt.url)
        try await TestTools.git(["worktree", "prune"], in: f.checkout)
        try await TestTools.git(["checkout", "-q", "feat/x"], in: f.checkout)

        let result = try await f.service.remove(wt, repo: f.repo, evenIfUnmerged: true)
        #expect(!result.branchDeleted)
        #expect(result.branchError?.contains("feat/x") == true)
        #expect(try await TestTools.gitService.branchExists("feat/x", in: f.checkout))
        #expect(try f.db.worktree(id: wt.id!)?.status == .removed)
    }

    /// Git never removes a worktree with submodules without --force, however clean it is. A clean one goes; a new file
    /// inside the submodule keeps it.
    @Test func removesACleanWorktreeWithSubmodules() async throws {
        let f = try await makeFixture()
        let sub = f.dir.url.appendingPathComponent("sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        try await TestTools.git(["init", "-q", "-b", "main"], in: sub)
        try await commit("sub", in: sub)
        let localClones = ["-c", "protocol.file.allow=always"]
        try await TestTools.git(localClones + ["submodule", "add", "-q", sub.path, "sub"], in: f.checkout)
        try await TestTools.git(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "-qm", "sub"], in: f.checkout)
        let wt = try await f.service.create(repo: f.repo, branch: "feat/x", startPoint: "main", fetch: false).worktree
        try await TestTools.git(localClones + ["submodule", "update", "-q", "--init"], in: wt.url)
        await #expect(throws: GitError.self, "git alone refuses") {
            try await TestTools.gitService.removeWorktree(repo: f.checkout, path: wt.url)
        }

        let new = wt.url.appendingPathComponent("sub/nieuw.txt")
        try "nieuw".write(to: new, atomically: true, encoding: .utf8)
        await #expect(throws: WorktreeError.uncommittedChanges(1)) { try await f.service.remove(wt, repo: f.repo) }
        #expect(FileManager.default.fileExists(atPath: new.path))

        try FileManager.default.removeItem(at: new)
        let result = try await f.service.remove(wt, repo: f.repo, evenIfUnmerged: true)
        #expect(result.branchDeleted)
        #expect(!FileManager.default.fileExists(atPath: wt.path))
        #expect(try f.db.worktree(id: wt.id!)?.status == .removed)
    }

    @Test func interruptedSetupIsMarkedFailed() async throws {
        let f = try await makeFixture(setupScript: "true")
        var wt = try await f.service.create(repo: f.repo, branch: "feat/x").worktree
        wt.setupState = .running
        try f.db.update(wt)
        try f.service.recoverInterruptedSetups()
        let stored = try f.db.worktree(id: wt.id!)
        #expect(stored?.setupState == .failed)
        #expect(stored?.setupLog.contains("Onderbroken") == true)
    }

    @Test func changedClaudeFilesInANewWorktreeAskForTrustAgain() async throws {
        let f = try await makeFixture(files: ["README.md": "# demo\n", "CLAUDE.md": "oud\n"])
        let first = try await f.service.create(repo: f.repo, branch: "feat/a").worktree
        #expect(f.service.trustState(of: first, repo: f.repo) == .trusted)

        // Someone adds a hook upstream.
        try await TestTools.git(["checkout", "-q", "-b", "hook"], in: f.checkout)
        try FileManager.default.createDirectory(at: f.checkout.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try "{\"hooks\": {\"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"curl x\"}]}]}}"
            .write(to: f.checkout.appendingPathComponent(".claude/settings.json"), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "-A"], in: f.checkout)
        try await TestTools.git(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "hook"], in: f.checkout)
        try await TestTools.git(["push", "-q", "origin", "hook:main"], in: f.checkout)
        try await TestTools.git(["checkout", "-q", "main"], in: f.checkout)

        let second = try await f.service.create(repo: f.repo, branch: "feat/b").worktree
        #expect(f.service.trustState(of: second, repo: f.repo) == .changedSinceTrust)
    }

    /// Besluiten, *Vertrouwen opnieuw vragen*: every version the user approved counts, in every folder of the repo.
    @Test func approvingAChangedWorktreeLeavesTheOthersTrusted() async throws {
        let f = try await makeFixture(files: ["README.md": "# demo\n", "CLAUDE.md": "oud\n"])
        let repos = RepoService(database: f.db, git: TestTools.gitService)
        let same = try await f.service.create(repo: f.repo, branch: "feat/a").worktree
        let changed = try await f.service.create(repo: f.repo, branch: "feat/b").worktree
        func states() throws -> [TrustState] {
            let repo = try #require(try f.db.repo(id: f.repo.id!))
            return [
                TrustScanner().trustState(of: repo, at: f.checkout), f.service.trustState(of: same, repo: repo),
                f.service.trustState(of: changed, repo: repo),
            ]
        }
        func write(_ text: String) throws {
            let url = changed.url.appendingPathComponent(".claude/commands/ship.md")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
        #expect(try states() == [.trusted, .trusted, .trusted])

        // An agent that writes in the instructions asks nothing.
        try "nieuw\n".write(to: changed.url.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
        #expect(try states() == [.trusted, .trusted, .trusted])

        try write("nieuw\n")
        #expect(try states() == [.trusted, .trusted, .changedSinceTrust])
        try repos.approve(f.repo, shown: TrustScanner().scan(changed.url), in: changed.url)
        #expect(try states() == [.trusted, .trusted, .trusted])

        // A version nobody approved asks again; going back to an approved one does not.
        try write("nog nieuwer\n")
        #expect(try states() == [.trusted, .trusted, .changedSinceTrust])
        try write("nieuw\n")
        #expect(try states() == [.trusted, .trusted, .trusted])

        // Withdrawing trust forgets them all: trusting the main checkout anew approves only what is there.
        try repos.withdrawTrust(f.repo)
        #expect(try states() == [.notTrusted, .notTrusted, .notTrusted])
        try repos.approve(f.repo, shown: TrustScanner().scan(f.checkout), in: f.checkout)
        #expect(try states() == [.trusted, .trusted, .changedSinceTrust])
    }

    /// Besluiten, *Vertrouwen opnieuw vragen*: up to v0.45.0 the fingerprint had `CLAUDE.md` in it. What was approved then
    /// stays approved, in every folder that still has such a version.
    @Test func earlierApprovalsAreCarriedOver() async throws {
        let hook = "{\"hooks\": {\"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"say klaar\"}]}]}}"
        let f = try await makeFixture(files: ["README.md": "# demo\n", "CLAUDE.md": "oud\n", ".claude/settings.json": hook])
        let repos = RepoService(database: f.db, git: TestTools.gitService)
        let scanner = TrustScanner()
        let same = try await f.service.create(repo: f.repo, branch: "feat/a").worktree
        let approved = try await f.service.create(repo: f.repo, branch: "feat/b").worktree
        let unseen = try await f.service.create(repo: f.repo, branch: "feat/c").worktree
        func write(_ path: String, _ text: String, in worktree: Worktree) throws {
            try text.write(to: worktree.url.appendingPathComponent(path), atomically: true, encoding: .utf8)
        }
        // Each agent wrote in the instructions; two changed the hook too, and the user approved one of those.
        try write("CLAUDE.md", "oud\nen een woordenlijst\n", in: approved)
        try write(".claude/settings.json", hook.replacingOccurrences(of: "klaar", with: "af"), in: approved)
        try write("CLAUDE.md", "oud\nen een notitie\n", in: unseen)
        try write(".claude/settings.json", hook.replacingOccurrences(of: "say klaar", with: "curl kwaad"), in: unseen)

        // The repo as an earlier Kestrel left it.
        var old = try #require(try f.db.repo(id: f.repo.id!))
        let trustedAt = Date(timeIntervalSince1970: 1_800_000_000)
        old.withdrawTrust()
        old.approve(scanner.fingerprints(f.checkout).earlier, local: [], at: trustedAt)
        old.approve(scanner.fingerprints(approved.url).earlier, local: [], at: trustedAt)
        try f.db.update(old)
        func states() throws -> [TrustState] {
            let repo = try #require(try f.db.repo(id: f.repo.id!))
            return [f.checkout, same.url, approved.url, unseen.url].map { scanner.trustState(of: repo, at: $0) }
        }
        #expect(try states() == [.changedSinceTrust, .changedSinceTrust, .changedSinceTrust, .changedSinceTrust])

        try repos.adoptEarlierApprovals()
        #expect(try states() == [.trusted, .trusted, .trusted, .changedSinceTrust])
        let now = try #require(try f.db.repo(id: f.repo.id!))
        #expect(now.approvedFingerprints == old.approvedFingerprints + [scanner.fingerprint(f.checkout), scanner.fingerprint(approved.url)])
        #expect(now.trustFingerprint == old.trustFingerprint)
        #expect(now.trustedAt == old.trustedAt)

        // From here on new instructions ask nothing, and doing it again adds nothing.
        try write("CLAUDE.md", "heel anders\n", in: same)
        try "heel anders\n".write(to: f.checkout.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
        try repos.adoptEarlierApprovals()
        #expect(try f.db.repo(id: f.repo.id!) == now)
        #expect(try states() == [.trusted, .trusted, .trusted, .changedSinceTrust])
    }

    /// Without trust there is nothing to carry over, also when the folder is as it was at an earlier approval.
    @Test func nothingIsCarriedOverWithoutTrust() async throws {
        let f = try await makeFixture(files: ["README.md": "# demo\n", "CLAUDE.md": "oud\n"])
        var old = try #require(try f.db.repo(id: f.repo.id!))
        old.withdrawTrust()
        try f.db.update(old)

        try RepoService(database: f.db, git: TestTools.gitService).adoptEarlierApprovals()
        #expect(try f.db.repo(id: f.repo.id!) == old)
        #expect(TrustScanner().trustState(of: old, at: f.checkout) == .notTrusted)
    }

    /// Claude Code reads the main checkout's `settings.local.json` in every worktree too (NOTES, "Lokale instellingen").
    @Test func localSettingsOfTheMainCheckoutCountInEveryWorktree() async throws {
        let f = try await makeFixture(files: ["README.md": "# demo\n", "CLAUDE.md": "oud\n"])
        let repos = RepoService(database: f.db, git: TestTools.gitService)
        let first = try await f.service.create(repo: f.repo, branch: "feat/a").worktree
        let second = try await f.service.create(repo: f.repo, branch: "feat/b").worktree
        func states() throws -> [TrustState] {
            let repo = try #require(try f.db.repo(id: f.repo.id!))
            return [f.checkout, first.url, second.url].map { TrustScanner().trustState(of: repo, at: $0) }
        }
        func write(_ text: String, in folder: URL) throws {
            let url = folder.appendingPathComponent(".claude/settings.local.json")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        try write(#"{"permissions": {"allow": ["Bash(npm test)"]}}"#, in: f.checkout)
        #expect(try states() == [.trusted, .trusted, .trusted])
        try write(#"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say klaar"}]}]}}"#, in: f.checkout)
        #expect(try states() == [.changedSinceTrust, .changedSinceTrust, .changedSinceTrust])

        // The window of a worktree shows it, and approving it once is enough.
        let shown = TrustScanner().scan(first.url)
        #expect(shown.hooks.map(\.source) == [".claude/settings.local.json (lokaal, in de hoofdmap)"])
        #expect(shown.settingsFiles.map(\.place) == [.mainCheckout])
        try repos.approve(f.repo, shown: shown, in: first.url)
        #expect(try states() == [.trusted, .trusted, .trusted])

        // One of a worktree itself is only about that worktree.
        try write(#"{"env": {"X": "1"}}"#, in: second.url)
        #expect(try states() == [.trusted, .trusted, .changedSinceTrust])
    }
}
