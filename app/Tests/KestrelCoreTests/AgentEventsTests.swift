import Foundation
import Testing
@testable import KestrelCore

/// Events for a main agent (PLAN, fase 6 herzien, taak 6): stored, bundled into one message, kept across a restart
/// and held while the limit is reached, with the fake `claude`.
@MainActor
@Suite struct AgentEventsTests {
    let basic = Fixtures.cli("basic-two-turns.jsonl")
    static let header = "Kestrel: er is iets gebeurd bij jou of je agents."

    func events(_ h: SessionHarness, delay: Duration = .seconds(10)) -> AgentEvents {
        var configuration = AgentEvents.Configuration()
        configuration.delay = delay
        return AgentEvents(database: h.database, git: TestTools.gitService, sessions: h.manager, configuration: configuration)
    }

    /// A delegated agent of `main` in the database only (no folder): enough for who-hears-what.
    func child(_ name: String, of main: Worktree, in h: SessionHarness) throws -> Worktree {
        var worktree = Worktree(repoId: main.repoId, path: main.path + "-" + name, branch: "\(main.branch)-\(name)",
                                baseBranch: main.branch, port: nil, setupState: .skipped)
        worktree.parentWorktreeId = main.id
        worktree.name = name
        return try h.database.insert(worktree)
    }

    func texts(_ h: SessionHarness, _ worktreeId: Int64) throws -> [String] {
        try h.database.undeliveredAgentEvents(worktreeId: worktreeId).map(\.text)
    }

    func messages(_ h: SessionHarness) -> [String] {
        h.sentLines.filter { $0.contains(Self.header) }
    }

    @Test func aTurnOfADelegatedAgentWakesItsMainAgent() async throws {
        let h = try await SessionHarness(fixture: basic)
        var worktrees = WorktreeService(database: h.database, git: TestTools.gitService)
        worktrees.ports = PortAllocator(isFree: { _ in true })
        let host = AgentHost(database: h.database, git: TestTools.gitService, worktrees: worktrees, sessions: h.manager)
        h.manager.host = host
        let events = events(h, delay: .milliseconds(200))
        h.manager.onStatusChanged = { session, previous in events.sessionChanged(session, previous: previous) }

        let main = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku).id!
        try await h.wait("main agent's turn") { h.status(main) == .idle }
        // His own turn is no event.
        #expect(try texts(h, h.worktreeId).isEmpty)

        let result = await host.call("delegate", ["name": "tests", "prompt": "Schrijf de tests"], sessionId: main)
        #expect(!result.isError, "\(result.text)")
        let agent = try #require(host.child(named: "tests", of: h.worktrees[0]))
        let agentSession = try #require(h.manager.sessions(worktreeId: agent.id!).first?.id)
        try await h.wait("delegated agent's turn") { h.status(agentSession) == .idle }
        try await h.wait("message to the main agent") { !messages(h).isEmpty }

        let message = try #require(messages(h).first)
        #expect(message.contains("Agent tests (feat-0-tests): de beurt is klaar, zonder wijzigingen."))
        #expect(try h.database.undeliveredAgentEvents().isEmpty)
        // The delegated agent hears nothing about itself.
        try await h.wait("main agent answered") { h.status(main) == .idle }
        #expect(messages(h).count == 1)
        await h.manager.shutdown()
    }

    @Test func eventsCloseTogetherBecomeOneMessage() async throws {
        let h = try await SessionHarness(fixture: basic)
        let events = events(h, delay: .milliseconds(400))
        let main = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku).id!
        try await h.wait("main agent's turn") { h.status(main) == .idle }

        events.record(.turnDone, "eerste", for: h.worktreeId)
        try await Task.sleep(for: .milliseconds(250))
        events.record(.failed, "tweede", for: h.worktreeId)
        try await Task.sleep(for: .milliseconds(250))
        // 500 ms after the first, but only 250 after the second: still waiting.
        #expect(try texts(h, h.worktreeId) == ["eerste", "tweede"])
        try await h.wait("one message") { !messages(h).isEmpty }
        try await Task.sleep(for: .milliseconds(300))
        #expect(messages(h).count == 1)
        #expect(messages(h)[0].contains("- eerste") && messages(h)[0].contains("- tweede"))
        #expect(try texts(h, h.worktreeId).isEmpty)
        await h.manager.shutdown()
    }

    @Test func whatWasNotToldBeforeARestartGoesAfterIt() async throws {
        let h = try await SessionHarness(fixture: basic)
        let main = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku).id!
        try await h.wait("main agent's turn") { h.status(main) == .idle }
        try h.database.insert(AgentEventRecord(worktreeId: h.worktreeId, kind: .ci, text: "De CI is rood."))

        let events = events(h, delay: .milliseconds(100))
        events.start()
        try await h.wait("message after the restart") { !messages(h).isEmpty }
        #expect(messages(h)[0].contains("De CI is rood."))
        #expect(try h.database.undeliveredAgentEvents().isEmpty)
        await h.manager.shutdown()
    }

    @Test func nothingGoesWhileTheLimitIsReached() async throws {
        let h = try await SessionHarness(fixture: basic, worktreeCount: 2)
        let reset = Int(Date().timeIntervalSince1970) + 3600
        let fixture = try h.fixture("limit.jsonl", [
            #"{"type":"system","subtype":"init","session_id":"x","model":"claude-haiku-5-5"}"#,
            #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":\#(reset),"unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":\#(reset)}}}}"#,
            #"{"type":"result","subtype":"success","is_error":true,"result":"Claude usage limit reached","usage":{"input_tokens":1,"output_tokens":0},"total_cost_usd":0}"#,
        ])
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.restart()
        h.manager.reload()
        let events = events(h)
        let main = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku, held: true).id!
        let other = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "hoi", model: .haiku).id!
        try await h.wait("limit reached") { h.manager.pausedUntil != nil && h.status(other) == .queued }

        events.record(.turnDone, "klaar", for: h.worktreeId)
        events.flush()
        #expect(try texts(h, h.worktreeId) == ["klaar"])
        let waiting = h.manager.session(main)?.pendingMessage ?? ""
        #expect(!waiting.contains(Self.header), "\(waiting)")
        await h.manager.shutdown()
    }

    @Test func conflictsReachTheMainAgentOfEachSideOnce() async throws {
        let h = try await SessionHarness(fixture: basic, worktreeCount: 2)
        let events = events(h)
        let (main, otherMain) = (h.worktrees[0], h.worktrees[1])
        let tests = try child("tests", of: main, in: h)
        let docs = try child("docs", of: main, in: h)
        var signals = RepoSignals(repoId: main.repoId, base: "origin/main")
        signals.worktrees = [WorktreeSignals(worktreeId: tests.id!, branch: tests.branch, baseConflicts: ["a.swift"])]
        signals.overlaps = [
            WorktreeOverlap(first: tests.id!, second: docs.id!, files: ["b.swift"], conflicts: ["b.swift"]),
            WorktreeOverlap(first: main.id!, second: otherMain.id!, files: ["c.swift"], conflicts: ["c.swift"]),
        ]

        events.conflict(.base(worktreeId: tests.id!), signals: signals)
        events.conflict(.pair(tests.id!, docs.id!), signals: signals)
        events.conflict(.pair(main.id!, otherMain.id!), signals: signals)

        #expect(try texts(h, main.id!) == [
            "Agent tests (feat-0-tests) botst met main in a.swift.",
            "Agent tests (feat-0-tests) botst met agent docs (feat-0-docs) in b.swift.",
            "Jouw branch (feat-0) botst met feat-1 in c.swift.",
        ])
        #expect(try texts(h, otherMain.id!) == ["Jouw branch (feat-1) botst met feat-0 in c.swift."])
    }

    @Test func aNewMainIsToldOnlyWhenItTouchesTheirWork() async throws {
        let h = try await SessionHarness(fixture: basic, worktreeCount: 2)
        let events = events(h)
        let (main, otherMain) = (h.worktrees[0], h.worktrees[1])
        let tests = try child("tests", of: main, in: h)
        let repo = try #require(try h.database.repo(id: main.repoId))
        let from = try await TestTools.gitService.headCommit(repo.url)
        for file in ["shared.swift", "elsewhere.swift"] {
            try "\(file)\n".write(to: repo.url.appendingPathComponent(file), atomically: true, encoding: .utf8)
            try await TestTools.git(["add", "-A"], in: repo.url)
            try await TestTools.git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-q", "-m", file],
                                    in: repo.url)
        }
        let to = try await TestTools.gitService.headCommit(repo.url)
        var signals = RepoSignals(repoId: repo.id!, base: "origin/main")
        signals.worktrees = [
            WorktreeSignals(worktreeId: main.id!, branch: main.branch, files: [ChangedFile(path: "own.swift", additions: 1, deletions: 0)]),
            WorktreeSignals(worktreeId: tests.id!, branch: tests.branch, files: [ChangedFile(path: "shared.swift", additions: 1, deletions: 0)]),
            WorktreeSignals(worktreeId: otherMain.id!, branch: otherMain.branch, files: [ChangedFile(path: "untouched.swift", additions: 1, deletions: 0)]),
        ]

        await events.baseMoved(repo: repo, from: from, to: to, signals: signals)

        #expect(try texts(h, main.id!) == [
            "main heeft 2 nieuwe commits die bestanden raken waar aan gewerkt wordt. agent tests (feat-0-tests): shared.swift. Werk bij wanneer het jou uitkomt.",
        ])
        #expect(try texts(h, otherMain.id!).isEmpty)
    }

    @Test func ciAndAMergedPullRequestAreForTheMainAgentOnly() async throws {
        let h = try await SessionHarness(fixture: basic)
        let events = events(h)
        var main = h.worktrees[0]
        main.prNumber = 12
        let tests = try child("tests", of: main, in: h)
        let red = CheckRun(name: "build", state: "FAILURE", bucket: .fail)

        events.checksFailed(main, checks: [red, CheckRun(name: "lint", state: "SUCCESS", bucket: .pass)])
        events.checksFailed(tests, checks: [red])
        events.merged(main, info: PullRequestInfo(number: 12, url: "https://example.invalid/pr/12", state: .merged))

        #expect(try texts(h, main.id!) == ["De CI van je pull request #12 is rood (build).", "Je pull request #12 is gemerged."])
        #expect(try texts(h, tests.id!).isEmpty)
        // No open session for him: dropped, there is no one to tell.
        events.flush()
        #expect(try h.database.undeliveredAgentEvents().isEmpty)
        #expect(messages(h).isEmpty)
        #expect(AgentEvents.list(["a", "b", "c", "d", "e", "f", "g"]) == "a, b, c, d, e en nog 2")
    }
}
