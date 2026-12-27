import Foundation
import Testing
@testable import KestrelCore

/// A pull request the agent made itself with `gh` (Besluiten, *PR van de agent zelf*).
@MainActor @Suite struct PullRequestDiscoveryTests {
    struct Setup {
        let db: AppDatabase
        let gh: FakeGh
        let monitor: PullRequestMonitor
        let checkout: URL
        var worktree: Worktree
        /// The last commit of `feat/login`.
        let head: String

        var id: Int64 { worktree.id! }

        func stored() throws -> Worktree { try #require(try db.worktree(id: id)) }

        var listCalls: [String] { gh.calls.filter { $0.hasPrefix("gh [pr] [list]") } }
    }

    static let made = ISO8601DateFormatter().date(from: "2026-12-01T10:00:00Z")!

    /// A worktree of a main agent on `feat/login`, made at 10:00, with one commit of its own and no pull request.
    private func setup(_ dir: TempDir) async throws -> Setup {
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir)
        try await TestTools.git(["checkout", "-q", "-b", "feat/login"], in: checkout)
        try await TestTools.git(["config", "user.name", "Test"], in: checkout)
        try await TestTools.git(["config", "user.email", "test@example.invalid"], in: checkout)
        let head = try await commit("login.txt", in: checkout)
        let db = try AppDatabase.inMemory()
        let gh = try FakeGh(in: dir)
        let repo = try db.insert(Repo(
            name: "demo", path: checkout.path, remote: nil, defaultBranch: "main", worktreeRoot: dir.url.path,
            portRangeStart: 3000, portRangeEnd: 3010))
        let worktree = try db.insert(Worktree(
            repoId: repo.id!, path: checkout.path, branch: "feat/login", baseBranch: "origin/main", port: nil,
            createdAt: Self.made, setupState: .skipped))
        let monitor = PullRequestMonitor(database: db, service: PullRequestService(git: TestTools.gitService, gh: gh.service))
        return Setup(db: db, gh: gh, monitor: monitor, checkout: checkout, worktree: worktree, head: head)
    }

    @discardableResult
    private func commit(_ file: String, in checkout: URL) async throws -> String {
        try "x\n".write(to: checkout.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "-A"], in: checkout)
        try await TestTools.git(["commit", "-q", "-m", "Add \(file)"], in: checkout)
        return try await TestTools.git(["rev-parse", "HEAD"], in: checkout).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// One entry of `gh pr list --json`, opened five minutes after the worktree was made unless said otherwise.
    private func listed(
        _ number: Int, _ state: String, head: String, branch: String = "feat/login", createdAt: String = "2026-12-01T10:05:00Z",
        fork: Bool = false
    ) -> String {
        let merged = state == "MERGED" ? "\"2026-12-01T10:20:00Z\"" : "null"
        return """
        {"createdAt":"\(createdAt)","headRefName":"\(branch)","headRefOid":"\(head)","isCrossRepository":\(fork),\
        "isDraft":false,"mergedAt":\(merged),"number":\(number),"state":"\(state)","title":"Add login",\
        "url":"https://github.com/example/demo/pull/\(number)"}
        """
    }

    private func list(_ entries: String..., in s: Setup) throws {
        try s.gh.pullRequests("[\(entries.joined(separator: ","))]", state: "all")
    }

    @Test func anOpenPullRequestOfTheBranchIsLinkedAndFollowed() async throws {
        let dir = try TempDir()
        let s = try await setup(dir)
        var linked: [Worktree] = []
        var merged: [PullRequestInfo] = []
        s.monitor.onLinked = { linked.append($0) }
        s.monitor.onMerged = { _, info in
            merged.append(info)
            return nil
        }
        try list(listed(12, "OPEN", head: s.head), in: s)
        try s.gh.view(state: "OPEN", number: 12)
        try s.gh.checks(#"[{"bucket":"pass","name":"test","state":"SUCCESS","workflow":"CI"}]"#)

        await s.monitor.discover(s.id)
        #expect(s.listCalls == ["gh [pr] [list] [--head] [feat/login] [--state] [all] [--limit] [20] [--json] [number,url,state,isDraft,mergedAt,title,headRefOid,headRefName,isCrossRepository,createdAt]"])
        #expect(try s.stored().status == .prOpen)
        #expect(try s.stored().prNumber == 12)
        #expect(try s.stored().prUrl == "https://github.com/example/demo/pull/12")
        #expect(linked.map(\.prNumber) == [12])
        #expect(s.monitor.statuses[s.id]?.summary == .passed(1), "its checks are read at once")

        // From here on it is a pull request like any other: not looked up again, and its merge is noticed.
        await s.monitor.discover(s.id)
        #expect(s.listCalls.count == 1)
        try s.gh.view(state: "MERGED", number: 12)
        await s.monitor.refreshAll()
        #expect(try s.stored().status == .merged)
        #expect(merged.map(\.number) == [12])
    }

    @Test func aPullRequestTheAgentMergedItselfCountsAsMerged() async throws {
        let dir = try TempDir()
        let s = try await setup(dir)
        var merged: [(Worktree, PullRequestInfo)] = []
        s.monitor.onMerged = { worktree, info in
            merged.append((worktree, info))
            return "Opgeruimd"
        }
        try list(listed(12, "MERGED", head: s.head), in: s)

        await s.monitor.discover(s.id)
        #expect(try s.stored().status == .merged)
        #expect(try s.stored().prNumber == 12)
        #expect(merged.map(\.0.prNumber) == [12])
        #expect(merged.first?.1.headRefOid == s.head, "the cleanup needs the merged commit after a squash merge")
        #expect(s.monitor.mergeNotes[s.id] == "Opgeruimd")
        #expect(s.gh.calls.count == 1, "the list said enough")

        await s.monitor.discover(s.id)
        #expect(merged.count == 1)
    }

    /// The agent went on after its pull request was merged: that work is not merged, so the worktree stays as it is
    /// and the cleanup after a merge does not take it away.
    @Test func commitsAfterTheMergeKeepTheWorktreeAsItIs() async throws {
        let dir = try TempDir()
        let s = try await setup(dir)
        var merged = 0
        s.monitor.onMerged = { _, _ in
            merged += 1
            return nil
        }
        try list(listed(12, "MERGED", head: s.head), in: s)
        try await commit("more.txt", in: s.checkout)

        await s.monitor.discover(s.id)
        #expect(try s.stored().status == .active)
        #expect(try s.stored().prNumber == nil)
        #expect(merged == 0)
    }

    @Test func pullRequestsThatAreNotTheAgentsAreLeftAlone() async throws {
        let dir = try TempDir()
        let s = try await setup(dir)
        try list(
            // Earlier work on a branch of the same name.
            listed(3, "MERGED", head: s.head, createdAt: "2026-11-20T09:00:00Z"),
            listed(4, "OPEN", head: s.head, createdAt: "2026-12-01T09:59:59Z"),
            // From a fork, and of another branch.
            listed(13, "OPEN", head: s.head, fork: true),
            listed(14, "OPEN", head: s.head, branch: "feat/login-2"),
            // Closed without merging.
            listed(15, "CLOSED", head: s.head),
            in: s)

        await s.monitor.discover(s.id)
        #expect(s.listCalls.count == 1)
        #expect(try s.stored().status == .active)
        #expect(try s.stored().prNumber == nil)
        #expect(s.monitor.statuses[s.id] == nil)
    }

    @Test func theOpenOneWinsFromOneThatWasMerged() async throws {
        let dir = try TempDir()
        let s = try await setup(dir)
        try list(listed(12, "MERGED", head: s.head), listed(16, "OPEN", head: s.head), in: s)
        try s.gh.view(state: "OPEN", number: 16)

        await s.monitor.discover(s.id)
        #expect(try s.stored().status == .prOpen)
        #expect(try s.stored().prNumber == 16)
    }

    /// The worktree stayed after its pull request was merged (uncommitted work, or no cleanup asked) and the agent
    /// opened a new one: that one is linked. The merged one alone changes nothing.
    @Test func aWorktreeThatOutlivedItsMergeGetsTheNewPullRequest() async throws {
        let dir = try TempDir()
        var s = try await setup(dir)
        s.worktree.status = .merged
        s.worktree.prNumber = 12
        try s.db.update(s.worktree)
        var merged = 0
        s.monitor.onMerged = { _, _ in
            merged += 1
            return nil
        }

        try list(listed(12, "MERGED", head: s.head), in: s)
        await s.monitor.discover(s.id)
        #expect(try s.stored().status == .merged)
        #expect(try s.stored().prNumber == 12)

        try list(listed(12, "MERGED", head: s.head), listed(16, "OPEN", head: s.head), in: s)
        try s.gh.view(state: "OPEN", number: 16)
        await s.monitor.discover(s.id)
        #expect(try s.stored().status == .prOpen)
        #expect(try s.stored().prNumber == 16)
        #expect(merged == 0)
    }

    /// A pull request that was closed and opened again is older than nothing: it is the worktree's own.
    @Test func theWorktreesOwnPullRequestCountsWhenItIsOpenAgain() async throws {
        let dir = try TempDir()
        var s = try await setup(dir)
        s.worktree.prNumber = 4
        try s.db.update(s.worktree)
        try list(listed(4, "OPEN", head: s.head, createdAt: "2026-11-30T09:00:00Z"), in: s)
        try s.gh.view(state: "OPEN", number: 4)

        await s.monitor.discover(s.id)
        #expect(try s.stored().status == .prOpen)
        #expect(try s.stored().prNumber == 4)
    }

    @Test func aDelegatedAgentAndAWorktreeWithAnOpenPullRequestAreNotAsked() async throws {
        let dir = try TempDir()
        let s = try await setup(dir)
        var agent = Worktree(
            repoId: s.worktree.repoId, path: s.checkout.path, branch: "feat/login-form", baseBranch: "feat/login", port: nil,
            createdAt: Self.made, setupState: .skipped)
        agent.parentWorktreeId = s.id
        agent = try s.db.insert(agent)
        let open = try s.db.insert(Worktree(
            repoId: s.worktree.repoId, path: s.checkout.path, branch: "feat/search", baseBranch: "origin/main", port: nil,
            createdAt: Self.made, prNumber: 7, status: .prOpen, setupState: .skipped))
        try list(
            listed(12, "OPEN", head: s.head), listed(17, "OPEN", head: s.head, branch: "feat/login-form"),
            listed(18, "OPEN", head: s.head, branch: "feat/search"), in: s)
        try s.gh.view(state: "OPEN", number: 12)

        await s.monitor.discover(agent.id!)
        await s.monitor.discover(open.id!)
        #expect(s.listCalls.isEmpty)

        // At the start every worktree that can get one is asked about, and only those.
        await s.monitor.discoverAll()
        #expect(s.listCalls.count == 1)
        #expect(s.listCalls.first?.contains("[--head] [feat/login] ") == true)
        #expect(try s.stored().prNumber == 12)
        #expect(try s.db.worktree(id: agent.id!)?.prNumber == nil)
        #expect(try s.db.worktree(id: open.id!)?.prNumber == 7)
    }

    @Test func noAnswerFromGhChangesNothingAndTheNextTurnAsksAgain() async throws {
        let dir = try TempDir()
        let s = try await setup(dir)
        try s.gh.failList("could not connect to api.github.com", state: "all")

        await s.monitor.discover(s.id)
        #expect(try s.stored().status == .active)
        #expect(try s.stored().prNumber == nil)
        #expect(s.monitor.statuses[s.id] == nil)

        for file in ["list-all.err", "list-all.exit"] {
            try FileManager.default.removeItem(at: s.gh.dir.appendingPathComponent(file))
        }
        try list(listed(12, "OPEN", head: s.head), in: s)
        try s.gh.view(state: "OPEN", number: 12)
        await s.monitor.discover(s.id)
        #expect(try s.stored().prNumber == 12)
    }

    /// What `gh pr list --head` prints (gh 2.103.3), with an entry that is no pull request in between.
    @Test func readsTheListOfGh() async throws {
        let dir = try TempDir()
        let gh = try FakeGh(in: dir)
        try gh.pullRequests(
            """
            [{"createdAt":"2026-12-01T10:05:00Z","headRefName":"feat/login","headRefOid":"0123abc","isCrossRepository":false,\
            "isDraft":true,"mergedAt":null,"number":12,"state":"OPEN","title":"Add login","url":"https://github.com/example/demo/pull/12"},
            {"state":"SOMETHING NEW"},
            {"headRefName":"feat/login","number":9,"state":"MERGED","url":"https://github.com/example/demo/pull/9","mergedAt":"2026-11-20T09:30:00Z"}]
            """, state: "all")
        let service = PullRequestService(git: TestTools.gitService, gh: gh.service)

        let found = try await service.pullRequests(head: "feat/login", in: dir.url)
        #expect(found.map(\.number) == [12, 9])
        #expect(found[0].state == .open)
        #expect(found[0].isDraft == true)
        #expect(found[0].headRefOid == "0123abc")
        #expect(found[0].createdAt == ISO8601DateFormatter().date(from: "2026-12-01T10:05:00Z"))
        #expect(found[1].state == .merged)
        #expect(found[1].createdAt == nil)

        try gh.failList("gh: not logged in", state: "all")
        await #expect(throws: GhError.self) { try await service.pullRequests(head: "feat/login", in: dir.url) }
    }
}
