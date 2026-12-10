import Foundation
import Testing
@testable import KestrelCore

/// *Ophalen van GitHub* (PLAN, patch v0.10.1): open pull requests and pushed branches become worktrees, with a fake
/// gh and a local `origin`.
@Suite struct RemoteWorkTests {
    struct Harness {
        let dir: TempDir
        let checkout: URL
        let origin: URL
        let db: AppDatabase
        let repo: Repo
        let gh: FakeGh
        let service: RemoteWorkService
        let areaId: Int64
    }

    /// `origin` with `main` and these branches, each pushed from a second clone (another Mac) and unknown here:
    /// `feat/pr` (has PR #12), `feat/loose` (no PR), `feat/stacked` (PR #13 into `feat/pr`), `old` (merged into
    /// main), `squashed` (its PR #9 was squash-merged).
    private func setup() async throws -> Harness {
        let dir = try TempDir()
        let (checkout, origin) = try await TestTools.makeRepoWithRemote(in: dir)
        let other = dir.url.appendingPathComponent("other-mac", isDirectory: true)
        try await TestTools.git(["clone", "-q", origin.path, other.path], in: dir.url)
        try await TestTools.git(["config", "user.name", "Test"], in: other)
        try await TestTools.git(["config", "user.email", "test@example.invalid"], in: other)
        for (branch, from) in [("feat/pr", "main"), ("feat/loose", "main"), ("feat/stacked", "feat/pr"), ("squashed", "main")] {
            try await TestTools.git(["checkout", "-q", "-b", branch, from], in: other)
            try "\(branch)\n".write(to: other.appendingPathComponent(WorktreeService.folderName(for: branch) + ".txt"), atomically: true, encoding: .utf8)
            try await TestTools.git(["add", "-A"], in: other)
            try await TestTools.git(["commit", "-q", "-m", "Work on \(branch)"], in: other)
            try await TestTools.git(["push", "-q", "origin", branch], in: other)
        }
        try await TestTools.git(["push", "-q", "origin", "main:old"], in: other)
        let squashedTip = try await TestTools.git(["rev-parse", "squashed"], in: other).trimmingCharacters(in: .whitespacesAndNewlines)

        let db = try AppDatabase.inMemory()
        let repo = try db.insert(Repo(
            name: "demo", path: checkout.path, remote: origin.path, defaultBranch: "main",
            worktreeRoot: dir.url.appendingPathComponent("worktrees").path, portRangeStart: 3000, portRangeEnd: 3010))
        let project = try db.createProject(name: "Demo", color: .blue, repoIds: [repo.id!])
        let area = try db.insert(Area(projectId: project.id!, name: "Users"))

        let gh = try FakeGh(in: dir)
        try gh.pullRequests("""
            [{"number":13,"title":"Stacked","headRefName":"feat/stacked","baseRefName":"feat/pr","isDraft":true,
              "url":"https://github.com/example/demo/pull/13","isCrossRepository":false,
              "author":{"id":"x","is_bot":false,"login":"tester","name":"Test"},"updatedAt":"2026-12-10T10:00:00Z"},
             {"number":12,"title":"Add login","headRefName":"feat/pr","baseRefName":"main","isDraft":false,
              "url":"https://github.com/example/demo/pull/12","isCrossRepository":false,"author":{"login":"tester"}},
             {"number":11,"title":"From a fork","headRefName":"patch-1","baseRefName":"main","isDraft":false,
              "url":"https://github.com/example/demo/pull/11","isCrossRepository":true},
             {"number":10,"title":"Gone","headRefName":"feat/deleted","baseRefName":"main","isDraft":false,
              "url":"https://github.com/example/demo/pull/10","isCrossRepository":false},
             {"title":"broken entry without a number"}]
            """)
        try gh.pullRequests(#"[{"number":9,"headRefName":"squashed","headRefOid":"\#(squashedTip)"}]"#, state: "merged")
        let service = RemoteWorkService(database: db, git: TestTools.gitService, gh: gh.service)
        return Harness(dir: dir, checkout: checkout, origin: origin, db: db, repo: repo, gh: gh, service: service, areaId: area.id!)
    }

    private func item(_ list: [FetchableItem], _ branch: String) throws -> FetchableItem {
        try #require(list.first { $0.branch == branch })
    }

    @Test func listsOpenPullRequestsAndBranchesWithoutAWorktree() async throws {
        let h = try await setup()
        let list = try await h.service.list(repo: h.repo)
        #expect(list.fetchWarning == nil)
        #expect(list.pullRequestError == nil)
        // The broken entry is skipped, the rest keeps gh's order.
        #expect(list.pullRequests.map(\.pullRequest?.number) == [13, 12, 11, 10])
        #expect(try item(list.pullRequests, "feat/pr").state == .available)
        #expect(try item(list.pullRequests, "feat/stacked").pullRequest?.isDraft == true)
        #expect(try item(list.pullRequests, "feat/stacked").pullRequest?.author?.login == "tester")
        #expect(try item(list.pullRequests, "patch-1").state == .fork)
        #expect(try item(list.pullRequests, "feat/deleted").state == .missing)
        #expect(!(try item(list.pullRequests, "patch-1").canFetch))
        // Branches: not merged, no open PR, not squash-merged.
        #expect(list.branches.map(\.branch) == ["feat/loose"])
        #expect(list.branches.first?.state == .available)
        if case .branch(let branch) = list.branches.first?.kind {
            #expect(branch.subject == "Work on feat/loose")
            #expect(branch.date != nil)
        } else {
            Issue.record("expected a branch")
        }
    }

    @Test func fetchingAPullRequestMakesAWorktreeThatKestrelFollows() async throws {
        let h = try await setup()
        let list = try await h.service.list(repo: h.repo)
        let outcomes = await h.service.fetch([try item(list.pullRequests, "feat/pr")], repo: h.repo, areaId: h.areaId)
        let outcome = try #require(outcomes.first)
        #expect(outcome.error == nil)
        #expect(outcome.created)
        let worktreeId = try #require(outcome.worktree?.id)
        let worktree = try #require(try h.db.worktree(id: worktreeId))
        #expect(worktree.branch == "feat/pr")
        #expect(worktree.prNumber == 12)
        #expect(worktree.prUrl == "https://github.com/example/demo/pull/12")
        #expect(worktree.status == .prOpen)
        #expect(worktree.areaId == h.areaId)
        #expect(worktree.baseBranch == "origin/main")
        // The work from the other Mac is there, and the branch tracks origin.
        #expect(FileManager.default.fileExists(atPath: worktree.url.appendingPathComponent("feat-pr.txt").path))
        let upstream = try await TestTools.git(["rev-parse", "--abbrev-ref", "@{upstream}"], in: worktree.url)
        #expect(upstream.trimmingCharacters(in: .whitespacesAndNewlines) == "origin/feat/pr")

        // Listed again, it is in Kestrel and no longer fetchable.
        let again = try await h.service.list(repo: h.repo, fetch: false)
        #expect(try item(again.pullRequests, "feat/pr").state == .inKestrel(worktreeId: worktree.id!))
        #expect(again.branches.map(\.branch) == ["feat/loose"])
    }

    @Test func aPullRequestIntoAnotherBranchComparesWithThatBranch() async throws {
        let h = try await setup()
        let list = try await h.service.list(repo: h.repo)
        let outcome = try #require(await h.service.fetch([try item(list.pullRequests, "feat/stacked")], repo: h.repo, areaId: nil).first)
        #expect(outcome.error == nil)
        let worktree = try #require(outcome.worktree)
        #expect(worktree.baseBranch == "origin/feat/pr")
        #expect(worktree.areaId == nil)
        let status = try await TestTools.gitService.status(worktree.url, compareRef: worktree.baseBranch)
        #expect(status.ahead == 1)
        #expect(status.behind == 0)
    }

    @Test func fetchingABranchMakesAnActiveWorktree() async throws {
        let h = try await setup()
        let list = try await h.service.list(repo: h.repo)
        let outcome = try #require(await h.service.fetch(list.branches, repo: h.repo, areaId: h.areaId).first)
        #expect(outcome.error == nil)
        let worktree = try #require(outcome.worktree)
        #expect(worktree.branch == "feat/loose")
        #expect(worktree.prNumber == nil)
        #expect(worktree.status == .active)
        #expect(worktree.baseBranch == "origin/main")
        let again = try await h.service.list(repo: h.repo, fetch: false)
        #expect(again.branches.isEmpty)
    }

    @Test func aWorktreeOnTheBranchGetsThePullRequestLinked() async throws {
        let h = try await setup()
        try await TestTools.git(["fetch", "-q", "origin"], in: h.checkout)
        let made = try await WorktreeService(database: h.db, git: TestTools.gitService).create(repo: h.repo, branch: "feat/pr", fetch: false)
        let list = try await h.service.list(repo: h.repo, fetch: false)
        let pr = try item(list.pullRequests, "feat/pr")
        #expect(pr.state == .link(worktreeId: made.worktree.id!))
        #expect(pr.canFetch)
        let outcome = try #require(await h.service.fetch([pr], repo: h.repo, areaId: h.areaId).first)
        #expect(outcome.error == nil)
        #expect(!outcome.created)
        let stored = try #require(try h.db.worktree(id: made.worktree.id!))
        #expect(stored.prNumber == 12)
        #expect(stored.status == .prOpen)
        #expect(stored.areaId == nil, "linking keeps the worktree where it is")
        #expect(try h.db.worktrees(repoId: h.repo.id!).count == 1)
    }

    @Test func aBranchCheckedOutElsewhereIsNotFetched() async throws {
        let h = try await setup()
        try await TestTools.git(["fetch", "-q", "origin"], in: h.checkout)
        try await TestTools.git(["checkout", "-q", "feat/pr"], in: h.checkout)
        try await TestTools.git(["checkout", "-q", "feat/loose"], in: h.checkout)
        let list = try await h.service.list(repo: h.repo, fetch: false)
        // feat/pr has a local branch, but it is not checked out: still available.
        #expect(try item(list.pullRequests, "feat/pr").state == .available)
        #expect(list.branches.isEmpty, "feat/loose is checked out in the main checkout")
        try await TestTools.git(["checkout", "-q", "feat/pr"], in: h.checkout)
        let again = try await h.service.list(repo: h.repo, fetch: false)
        #expect(try item(again.pullRequests, "feat/pr").state == .checkedOut(path: h.checkout.path))
        #expect(try item(again.pullRequests, "feat/pr").note?.isEmpty == false)
    }

    @Test func aLocalBranchBehindOriginIsMovedUp() async throws {
        let h = try await setup()
        try await TestTools.git(["fetch", "-q", "origin"], in: h.checkout)
        // An old local copy of feat/loose, from before the other Mac pushed: it points at main.
        try await TestTools.git(["branch", "feat/loose", "main"], in: h.checkout)
        let list = try await h.service.list(repo: h.repo, fetch: false)
        let outcome = try #require(await h.service.fetch(list.branches, repo: h.repo, areaId: nil).first)
        #expect(outcome.error == nil)
        #expect(outcome.note == nil)
        let worktree = try #require(outcome.worktree)
        #expect(FileManager.default.fileExists(atPath: worktree.url.appendingPathComponent("feat-loose.txt").path))
    }

    @Test func aLocalBranchWithItsOwnCommitsIsKept() async throws {
        let h = try await setup()
        try await TestTools.git(["fetch", "-q", "origin"], in: h.checkout)
        try await TestTools.git(["config", "user.name", "Test"], in: h.checkout)
        try await TestTools.git(["config", "user.email", "test@example.invalid"], in: h.checkout)
        try await TestTools.git(["checkout", "-q", "-b", "feat/loose", "main"], in: h.checkout)
        try await TestTools.git(["commit", "-q", "--allow-empty", "-m", "Local only"], in: h.checkout)
        try await TestTools.git(["checkout", "-q", "main"], in: h.checkout)
        let localTip = try await TestTools.git(["rev-parse", "feat/loose"], in: h.checkout)
        let list = try await h.service.list(repo: h.repo, fetch: false)
        let outcome = try #require(await h.service.fetch(list.branches, repo: h.repo, areaId: nil).first)
        #expect(outcome.error == nil)
        #expect(outcome.note?.contains("feat/loose") == true)
        let head = try await TestTools.git(["rev-parse", "HEAD"], in: try #require(outcome.worktree).url)
        #expect(head == localTip)
    }

    @Test func withoutPullRequestsTheBranchesStillShow() async throws {
        let h = try await setup()
        try h.gh.failList("none of the git remotes configured for this repository point to a known GitHub host.")
        let list = try await h.service.list(repo: h.repo)
        #expect(list.pullRequests.isEmpty)
        #expect(list.pullRequestError?.contains("known GitHub host") == true)
        // Without the PR list, feat/pr and feat/stacked are plain branches; squashed is unknown, so it shows too.
        #expect(Set(list.branches.map(\.branch)) == ["feat/pr", "feat/loose", "feat/stacked", "squashed"])

        let noGh = RemoteWorkService(database: h.db, git: TestTools.gitService, gh: nil)
        let plain = try await noGh.list(repo: h.repo, fetch: false)
        #expect(plain.pullRequestError != nil)
        #expect(plain.branches.count == 4)
    }

    @Test func aFailingFetchStillLists() async throws {
        let h = try await setup()
        try await TestTools.git(["fetch", "-q", "origin"], in: h.checkout)
        try FileManager.default.removeItem(at: h.origin)
        let list = try await h.service.list(repo: h.repo)
        #expect(list.fetchWarning != nil)
        #expect(list.branches.map(\.branch) == ["feat/loose"])
    }

    @Test func remoteBranchesParse() {
        let text = "refs/remotes/origin/HEAD\0abc\02026-12-10T10:00:00+01:00\0init\n"
            + "refs/remotes/origin/feat/x\0def\02026-12-10T11:00:00+01:00\0Work: on x\n"
            + "refs/remotes/upstream/y\0ghi\0\0\n"
        let branches = GitService.parseRemoteBranches(text)
        #expect(branches.map(\.name) == ["feat/x"])
        #expect(branches.first?.commit == "def")
        #expect(branches.first?.subject == "Work: on x")
        #expect(branches.first?.date == ISO8601DateFormatter().date(from: "2026-12-10T10:00:00Z"))
    }
}
