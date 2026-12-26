import Foundation
import Testing
@testable import KestrelCore

/// A repo with worktrees in a temp folder, a database and a session manager that runs the fake `claude`.
@MainActor
final class SessionHarness {
    let dir: TempDir
    let database: AppDatabase
    let worktrees: [Worktree]
    let log: URL
    var configuration: SessionManager.Configuration
    var manager: SessionManager

    init(fixture: URL, environment: [String: String] = [:], maxParallel: Int = 3, worktreeCount: Int = 1,
         idleTimeout: Duration = .seconds(600)) async throws {
        dir = try TempDir()
        database = try AppDatabase.inMemory()
        log = dir.url.appendingPathComponent("fake.log")
        var settings = try database.settings()
        settings.claudePath = Fixtures.fakeClaude.path
        settings.maxParallel = maxParallel
        try database.save(settings)

        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir)
        let repo = try database.insert(Repo(
            name: "demo", path: checkout.path, remote: nil, defaultBranch: "main",
            worktreeRoot: dir.url.appendingPathComponent("wt").path, portRangeStart: 3001, portRangeEnd: 3010))
        let head = try await TestTools.git(["rev-parse", "HEAD"], in: checkout).trimmingCharacters(in: .whitespacesAndNewlines)
        var made: [Worktree] = []
        for index in 0..<worktreeCount {
            let path = dir.url.appendingPathComponent("wt/feat-\(index)", isDirectory: true)
            try await TestTools.git(["worktree", "add", "-q", "-b", "feat-\(index)", path.path, "origin/main"], in: checkout)
            made.append(try database.insert(Worktree(
                repoId: repo.id!, path: path.path, branch: "feat-\(index)", baseBranch: "origin/main",
                baseCommit: head, port: 3001 + index, setupState: .skipped)))
        }
        worktrees = made

        configuration = SessionManager.Configuration()
        configuration.idleTimeout = idleTimeout
        configuration.stopGrace = .seconds(5)
        configuration.home = dir.url.appendingPathComponent("home", isDirectory: true)
        configuration.extraEnvironment = ["FAKE_CLAUDE_FIXTURE": fixture.path, "FAKE_CLAUDE_LOG": log.path]
            .merging(environment) { _, new in new }
        // The recordings ask for safe commands; the tests are about the cards (allowing them has its own test).
        configuration.allowSafeCommands = false
        manager = SessionManager(database: database, git: TestTools.gitService, configuration: configuration)
        manager.reload()
    }

    var worktreeId: Int64 { worktrees[0].id! }

    /// A new manager on the same database, as after restarting the app.
    func restart() {
        manager = SessionManager(database: database, git: TestTools.gitService, configuration: configuration)
    }

    func status(_ id: Int64) -> SessionStatus? { manager.session(id)?.status }

    func wait(_ what: String, timeout: Duration = TestTools.patience, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TestError("timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func logLines() -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    var launches: [String] { logLines().filter { $0.hasPrefix("ARGS ") } }
    /// What Kestrel wrote to the CLI after the start: without the `initialize` every process begins with.
    var sentLines: [String] { logLines().filter { $0.hasPrefix("IN ") && !Self.isInitialize($0) } }
    /// The `initialize` of each process that started.
    var initializeLines: [String] { logLines().filter { $0.hasPrefix("IN ") && Self.isInitialize($0) } }

    private static func isInitialize(_ line: String) -> Bool { line.contains(#""subtype":"initialize""#) }

    /// Writes a fixture of its own (one JSON object per line) and returns its URL.
    func fixture(_ name: String, _ lines: [String]) throws -> URL {
        let url = dir.url.appendingPathComponent(name)
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }
}

@MainActor
@Suite struct SessionManagerTests {
    let basic = Fixtures.cli("basic-two-turns.jsonl")

    @Test func turnsRunOnOneProcessAndSettle() async throws {
        let h = try await SessionHarness(fixture: basic)
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Zeg hallo\nmeer tekst", model: .haiku)
        let id = try #require(session.id)
        #expect(session.title == "Zeg hallo")

        try await h.wait("first turn") { h.status(id) == .idle }
        let runtime = try #require(h.manager.runtime(id))
        #expect(h.manager.session(id)?.cliStarted == true)
        #expect(h.manager.session(id)?.pendingMessage == nil)
        #expect(runtime.hasProcess)
        #expect(runtime.reportedModel == "claude-haiku-5-5")
        #expect(runtime.conversation.items.map(\.kind).prefix(2) == [.user("Zeg hallo\nmeer tekst", images: []), .assistant("hallo")])

        h.manager.send("En nu?", to: id)
        #expect(h.status(id) == .running)
        try await h.wait("second turn") { h.status(id) == .idle && !runtime.turnActive }
        #expect(h.launches.count == 1)
        #expect(h.launches[0].contains("--session-id \(session.claudeSessionId)"))
        #expect(h.launches[0].contains("--model haiku --permission-mode auto"))
        #expect(h.sentLines.count == 2)

        // Usage per turn, cost as the difference of the cumulative total.
        let usage = try h.database.usage(sessionId: id)
        #expect(usage.map(\.outputTokens) == [5, 79])
        #expect(abs(usage[0].estimatedCostUsd - 0.00221766) < 1e-9)
        #expect(abs(usage[1].estimatedCostUsd - (0.00432149 - 0.00221766)) < 1e-9)
        #expect(runtime.totalUsage.output == 84)
        #expect(h.manager.session(id)?.contextWindow == 1_000_000)
        #expect((h.manager.session(id)?.contextTokens ?? 0) > 0)
        await h.manager.shutdown()
    }

    @Test func changesInTheWorktreeMeanReview() async throws {
        let h = try await SessionHarness(fixture: basic)
        try "nieuw\n".write(to: h.worktrees[0].url.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("review") { h.status(id) == .review }
        await h.manager.shutdown()
    }

    @Test func aReviewIsOnlyYoursAtAMainAgentWithNothingOut() async throws {
        let h = try await SessionHarness(fixture: basic, worktreeCount: 3)
        // feat-1 is an agent of feat-0; feat-2 stands on its own.
        var agent = h.worktrees[1]
        agent.parentWorktreeId = h.worktrees[0].id
        try h.database.update(agent)
        for worktree in h.worktrees {
            try "nieuw\n".write(to: worktree.url.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        }
        var reviews: [Int64] = []
        h.manager.onAttention = { if case .review(let id) = $0 { reviews.append(id) } }
        let main = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "hoi", model: .haiku).id!
        let delegated = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "hoi", model: .haiku).id!
        let alone = try h.manager.startSession(worktreeId: h.worktrees[2].id!, prompt: "hoi", model: .haiku).id!
        try await h.wait("review") { [main, delegated, alone].allSatisfy { h.status($0) == .review } }
        // All three have changes, but only the agent on its own is for you: the delegated agent hands in to its main
        // agent, and that one still has an agent out.
        #expect(reviews == [alone])
        await h.manager.shutdown()
    }

    @Test func queueRespectsMaxParallel() async throws {
        let h = try await SessionHarness(fixture: basic, environment: ["FAKE_CLAUDE_DELAY": "0.15"], maxParallel: 1, worktreeCount: 2)
        let first = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "een", model: .haiku).id!
        let second = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "twee", model: .haiku).id!
        #expect(h.status(first) == .running)
        #expect(h.status(second) == .queued)
        #expect(h.manager.queue.map(\.id) == [second])
        #expect(h.manager.isBusy)
        try await h.wait("second starts after the first") { h.status(second) == .running }
        #expect(h.status(first) == .idle)
        try await h.wait("second done") { h.status(second) == .idle }
        #expect(!h.manager.isBusy)

        // Ignoring the limit starts at once.
        h.manager.send("nog een", to: first)
        let third = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "drie", model: .haiku, waitForSlot: false).id!
        #expect(h.status(third) == .running)
        await h.manager.shutdown()
    }

    /// Effort: stored, given at every start and resume, and changed in a running process without a restart
    /// (spec, Besluiten *Effort*).
    @Test func effortIsKeptAndChangedWithoutARestart() async throws {
        let h = try await SessionHarness(fixture: basic)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "bouw", model: .haiku, effort: .low).id!
        try await h.wait("first turn") { h.status(id) == .idle }
        #expect(h.launches.first?.contains("--model haiku --effort low") == true)

        h.manager.setEffort(.max, for: id)
        #expect(h.manager.session(id)?.effort == .max)
        try await h.wait("effort sent") { h.sentLines.contains { $0.contains("apply_flag_settings") } }
        let line = try #require(h.sentLines.first { $0.contains("apply_flag_settings") })
        #expect(line.contains(#""effortLevel":"max""#))
        #expect(h.launches.count == 1, "no restart")

        h.manager.setEffort(nil, for: id)
        try await h.wait("back to the default") { h.sentLines.contains { $0.contains(#""effortLevel":null"#) } }
        #expect(h.manager.session(id)?.effort == nil)
        #expect(try h.database.session(id: id)?.effort == nil)

        // Resumed after a restart: the stored effort goes along again.
        h.manager.setEffort(.high, for: id)
        await h.manager.shutdown()
        h.restart()
        h.manager.reload()
        h.manager.send("En nu?", to: id)
        try await h.wait("resumed") { h.launches.count == 2 }
        #expect(h.launches[1].contains("--resume") && h.launches[1].contains("--effort high"))
        await h.manager.shutdown()
    }

    /// Every agent starts in auto mode (spec, *Toestemming*).
    @Test func sessionsStartInAutoMode() async throws {
        let h = try await SessionHarness(fixture: basic)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "bouw", model: .haiku).id!
        #expect(h.manager.session(id)?.permissionMode == .auto)
        try await h.wait("first turn") { h.status(id) == .idle }
        #expect(h.launches.first?.contains("--permission-mode auto") == true)
        await h.manager.shutdown()
    }

    @Test func quittingMidTurnContinuesAfterRestart() async throws {
        let h = try await SessionHarness(fixture: basic, environment: ["FAKE_CLAUDE_DELAY": "0.4"])
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "lang werk", model: .haiku)
        let id = session.id!
        try await h.wait("session known to the CLI") { h.manager.session(id)?.cliStarted == true }
        #expect(h.manager.runtime(id)?.turnActive == true)

        await h.manager.shutdown()
        #expect(h.manager.runtime(id)?.hasProcess == false)
        let saved = try #require(try h.database.session(id: id))
        #expect(saved.status == .running)
        #expect(saved.resumeTurn)

        h.restart()
        h.manager.restore()
        #expect(h.status(id) == .running)
        try await h.wait("resumed turn finished") { h.status(id) == .idle }
        #expect(h.launches.count == 2)
        #expect(h.launches[1].contains("--resume \(session.claudeSessionId)"))
        #expect(!h.launches[1].contains("--session-id"))
        #expect(h.sentLines.last?.contains("De vorige beurt is onderbroken") == true)
        #expect(h.manager.runtime(id)?.conversation.items.contains { $0.kind == .notice(.resumed) } == true)
        #expect(h.manager.session(id)?.resumeTurn == false)
        await h.manager.shutdown()
    }

    @Test func queuedFirstMessageSurvivesARestart() async throws {
        let h = try await SessionHarness(fixture: basic, maxParallel: 1, worktreeCount: 2)
        let busy = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "een", model: .haiku).id!
        let waiting = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "wacht", model: .haiku).id!
        #expect(h.status(waiting) == .queued)
        await h.manager.shutdown()
        _ = busy

        h.restart()
        h.manager.restore()
        try await h.wait("queued session ran") { h.status(waiting) == .idle }
        #expect(h.sentLines.contains { $0.contains("wacht") })
        await h.manager.shutdown()
    }

    @Test func idleProcessStopsAndTheNextMessageResumes() async throws {
        let h = try await SessionHarness(fixture: basic, idleTimeout: .milliseconds(300))
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku)
        let id = session.id!
        try await h.wait("turn done") { h.status(id) == .idle }
        let runtime = try #require(h.manager.runtime(id))
        try await h.wait("idle process stopped") { !runtime.hasProcess }
        #expect(h.status(id) == .idle)

        h.manager.send("weer verder", to: id)
        try await h.wait("resumed") { h.launches.count == 2 && h.status(id) == .idle }
        #expect(h.launches[1].contains("--resume \(session.claudeSessionId)"))
        #expect(h.sentLines.last?.contains("weer verder") == true)
        await h.manager.shutdown()
    }

    /// The recorded run with a subagent in the background; the first `result` pauses `pause` seconds before the CLI
    /// starts its own turn for the answer.
    private func backgroundRun(_ h: SessionHarness, pause: Double, recording: String = "background-agent.jsonl") throws -> URL {
        var lines = try Fixtures.lines(recording)
        let first = try #require(lines.firstIndex { $0.contains(#""type":"result""#) })
        lines[first] = #"{"fake_continue_after":\#(pause),"# + lines[first].dropFirst()
        return try h.fixture("background.jsonl", lines)
    }

    /// The idle stop leaves a process with work in the background alone (Besluiten, *Achtergrondtaken*). What Claude
    /// does with the result has its own tests: on a slow machine this short timeout can end before that turn starts.
    @Test(arguments: ["background-agent.jsonl", "background-command.jsonl"])
    func theIdleStopWaitsForBackgroundWork(recording: String) async throws {
        let h = try await SessionHarness(fixture: basic, idleTimeout: .milliseconds(200))
        let fixture = try backgroundRun(h, pause: 1, recording: recording)
        let goOn = fixture.deletingLastPathComponent().appendingPathComponent("continue-\(UUID().uuidString)")
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.configuration.extraEnvironment["FAKE_CLAUDE_CONTINUE_FILE"] = goOn.path
        h.restart()
        h.manager.reload()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "ga je gang", model: .haiku).id!
        let runtime = try #require(h.manager.runtime(id))

        try await h.wait("turn ended, work in the background") { !runtime.turnActive && !runtime.backgroundTasks.isEmpty }
        // Longer than the idle timeout and a settle: still Bezig, in a slot, with its process (and so the work).
        try await Task.sleep(for: .milliseconds(500))
        #expect(h.status(id) == .running)
        #expect(h.manager.isBusy)
        #expect(h.manager.activeCount == 1)
        #expect(runtime.hasProcess)

        try Data().write(to: goOn)
        try await h.wait("idle process stopped afterwards") { !runtime.hasProcess }
        #expect(h.manager.session(id)?.lastError == nil)
    }

    @Test func backgroundAgentKeepsTheSessionBusyUntilClaudeContinues() async throws {
        let h = try await SessionHarness(fixture: basic)
        let fixture = try backgroundRun(h, pause: 1)
        // The fake starts Claude's own turn only once the test has looked, however slow the machine is.
        let goOn = fixture.deletingLastPathComponent().appendingPathComponent("continue-\(UUID().uuidString)")
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.configuration.extraEnvironment["FAKE_CLAUDE_CONTINUE_FILE"] = goOn.path
        // That turn may take a while to start; the session must not settle before it.
        h.configuration.backgroundSettleDelay = TestTools.patience
        h.restart()
        h.manager.reload()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "zoek banaan", model: .haiku).id!
        let runtime = try #require(h.manager.runtime(id))

        try await h.wait("turn ended, agent still at work") { !runtime.turnActive && !runtime.backgroundAgents.isEmpty }
        #expect(runtime.isWorking)
        #expect(runtime.backgroundAgents.map(\.subagentType) == ["zoeker"])
        #expect(h.status(id) == .running)
        #expect(h.manager.isBusy)
        #expect(runtime.hasProcess)
        #expect(await h.manager.ask("tekst?", sessionId: id) == nil)

        try Data().write(to: goOn)
        try await h.wait("Claude's own turn ended") { h.status(id) == .idle && !runtime.isWorking }
        #expect(runtime.backgroundTasks.isEmpty)
        #expect(runtime.conversation.items.contains { $0.kind == .assistant("geel.txt") })
        #expect(runtime.conversation.items.contains {
            if case .notice(.info) = $0.kind { true } else { false }
        })
        #expect(try h.database.usage(sessionId: id).count == 2)
        #expect(h.sentLines.count == 1)
        #expect(h.manager.session(id)?.lastError == nil)
        await h.manager.shutdown()
    }

    @Test func sessionSettlesWhenTheCLIDoesNotContinueAfterItsAgents() async throws {
        let h = try await SessionHarness(fixture: basic)
        let fixture = try h.fixture("background-quiet.jsonl", [
            #"{"type":"system","subtype":"init","session_id":"x","model":"claude-haiku-5-5"}"#,
            #"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"t1","task_type":"local_agent","subagent_type":"zoeker"}]}"#,
            #"{"fake_continue_after":1.0,"type":"result","subtype":"success","is_error":false,"result":"gestart","usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0}"#,
            #"{"type":"system","subtype":"background_tasks_changed","tasks":[]}"#,
            #"{"type":"system","subtype":"task_notification","task_id":"t1","status":"completed"}"#,
        ])
        // The agent stays in the background until the test has looked, however slow the machine is.
        let goOn = fixture.deletingLastPathComponent().appendingPathComponent("continue-\(UUID().uuidString)")
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.configuration.extraEnvironment["FAKE_CLAUDE_CONTINUE_FILE"] = goOn.path
        h.configuration.backgroundSettleDelay = .milliseconds(200)
        h.restart()
        h.manager.reload()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "zoek", model: .haiku).id!
        let runtime = try #require(h.manager.runtime(id))
        try await h.wait("agent in the background") { !runtime.turnActive && !runtime.backgroundAgents.isEmpty }
        #expect(h.status(id) == .running)
        try Data().write(to: goOn)
        try await h.wait("settled without a turn of its own") { h.status(id) == .idle }
        #expect(h.manager.session(id)?.lastError == nil)
        await h.manager.shutdown()
    }

    @Test func backgroundCommandKeepsTheSessionBusyAndItsProcess() async throws {
        let h = try await SessionHarness(fixture: basic)
        let fixture = try backgroundRun(h, pause: 1, recording: "background-command.jsonl")
        let goOn = fixture.deletingLastPathComponent().appendingPathComponent("continue-\(UUID().uuidString)")
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.configuration.extraEnvironment["FAKE_CLAUDE_CONTINUE_FILE"] = goOn.path
        h.configuration.backgroundSettleDelay = TestTools.patience
        h.restart()
        h.manager.reload()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "draai de tests", model: .haiku).id!
        let runtime = try #require(h.manager.runtime(id))

        try await h.wait("turn ended, command still running") { !runtime.turnActive && !runtime.backgroundTasks.isEmpty }
        #expect(runtime.backgroundTasks.map(\.type) == ["local_bash"])
        #expect(runtime.backgroundAgents.isEmpty)
        #expect(runtime.isWorking)
        #expect(runtime.backgroundActivity == "Op de achtergrond: Run sleep-and-marker command in background")
        // Still Bezig, not Review (Besluiten, *Achtergrondtaken*).
        #expect(h.status(id) == .running)
        #expect(h.manager.isBusy)
        #expect(h.manager.activeCount == 1)
        #expect(runtime.hasProcess)
        #expect(await h.manager.ask("tekst?", sessionId: id) == nil)

        try Data().write(to: goOn)
        try await h.wait("Claude's own turn ended") { h.status(id) == .idle && !runtime.isWorking }
        #expect(runtime.backgroundTasks.isEmpty)
        #expect(runtime.backgroundActivity == nil)
        #expect(runtime.conversation.items.contains {
            if case .assistant(let text) = $0.kind { text.hasPrefix("The background command finished") } else { false }
        })
        #expect(runtime.agentTree.nodes.first?.status == .done)
        #expect(try h.database.usage(sessionId: id).count == 2)
        #expect(h.sentLines.count == 1)
        #expect(h.manager.session(id)?.lastError == nil)
        await h.manager.shutdown()
    }

    @Test func sessionSettlesWhenACommandEndsWithoutAListOfTasks() async throws {
        let h = try await SessionHarness(fixture: basic)
        let fixture = try h.fixture("command-quiet.jsonl", [
            #"{"type":"system","subtype":"init","session_id":"x","model":"claude-haiku-5-5"}"#,
            #"{"type":"system","subtype":"background_tasks_changed","tasks":[{"task_id":"b1","task_type":"local_bash","description":"tests"}]}"#,
            #"{"fake_continue_after":1.0,"type":"result","subtype":"success","is_error":false,"result":"gestart","usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0}"#,
            #"{"type":"system","subtype":"task_notification","task_id":"b1","status":"completed"}"#,
        ])
        let goOn = fixture.deletingLastPathComponent().appendingPathComponent("continue-\(UUID().uuidString)")
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.configuration.extraEnvironment["FAKE_CLAUDE_CONTINUE_FILE"] = goOn.path
        h.configuration.backgroundSettleDelay = .milliseconds(200)
        h.restart()
        h.manager.reload()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "test", model: .haiku).id!
        let runtime = try #require(h.manager.runtime(id))
        try await h.wait("command in the background") { !runtime.turnActive && !runtime.backgroundTasks.isEmpty }
        #expect(h.status(id) == .running)
        try Data().write(to: goOn)
        // Only the `task_notification` says it ended; that is enough.
        try await h.wait("settled") { h.status(id) == .idle }
        #expect(runtime.backgroundTasks.isEmpty)
        #expect(h.manager.session(id)?.lastError == nil)
        await h.manager.shutdown()
    }

    @Test func stopDuringATurnSettlesWithoutError() async throws {
        let h = try await SessionHarness(fixture: basic, environment: ["FAKE_CLAUDE_DELAY": "0.4"])
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "lang", model: .haiku).id!
        try await h.wait("turn running") { h.manager.runtime(id)?.turnActive == true && h.manager.session(id)?.cliStarted == true }
        h.manager.stop(id)
        try await h.wait("stopped") { h.manager.runtime(id)?.hasProcess == false && h.status(id) == .idle }
        #expect(h.manager.session(id)?.lastError == nil)
    }

    @Test func interruptIsWrittenAsControlRequest() async throws {
        let h = try await SessionHarness(fixture: basic, environment: ["FAKE_CLAUDE_DELAY": "0.2"])
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "lang", model: .haiku).id!
        try await h.wait("turn running") { h.manager.runtime(id)?.turnActive == true }
        h.manager.interrupt(id)
        try await h.wait("control response") {
            h.manager.runtime(id)?.log.entries.contains { $0.kind == .control && $0.summary.hasPrefix("antwoord interrupt-") } == true
        }
        #expect(h.manager.runtime(id)?.hasProcess == true)
        await h.manager.shutdown()
    }

    @Test func unexpectedExitIsAFailureWithStderr() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("resume.jsonl"),
                                         environment: ["FAKE_CLAUDE_EXIT": "3", "FAKE_CLAUDE_STDERR": "Er ging iets mis"])
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "een", model: .haiku).id!
        try await h.wait("first turn") { h.status(id) == .idle }
        h.manager.send("twee", to: id)
        try await h.wait("failed") { h.status(id) == .failed }
        #expect(h.manager.session(id)?.lastError == "Er ging iets mis")
        #expect(h.manager.runtime(id)?.conversation.items.last?.kind == .notice(.error("Er ging iets mis")))

        // A new message resumes a failed session.
        h.manager.send("opnieuw", to: id)
        try await h.wait("relaunched") { h.launches.count == 2 }
        await h.manager.shutdown()
    }

    @Test func loginErrorFails() async throws {
        let h = try await SessionHarness(fixture: basic)
        let fixture = try h.fixture("auth.jsonl", [
            #"{"type":"system","subtype":"init","session_id":"x","model":"claude-haiku-5-5"}"#,
            #"{"type":"result","subtype":"success","is_error":true,"result":"Not logged in · Please run /login","usage":{"input_tokens":0,"output_tokens":0},"total_cost_usd":0}"#,
        ])
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.restart()
        h.manager.reload()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("failed") { h.status(id) == .failed && h.manager.runtime(id)?.hasProcess == false }
        #expect(h.manager.session(id)?.lastError == "Not logged in · Please run /login")
    }

    @Test func rateLimitPutsTheSessionBackInTheQueue() async throws {
        let h = try await SessionHarness(fixture: basic)
        let reset = Int(Date().timeIntervalSince1970) + 3600
        let fixture = try h.fixture("limit.jsonl", [
            #"{"type":"system","subtype":"init","session_id":"x","model":"claude-haiku-5-5"}"#,
            #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":\#(reset),"unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":\#(reset)}}}}"#,
            #"{"type":"result","subtype":"success","is_error":true,"result":"Claude usage limit reached","usage":{"input_tokens":1,"output_tokens":0},"total_cost_usd":0}"#,
        ])
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.restart()
        h.manager.reload()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("back in the queue") { h.status(id) == .queued && h.manager.runtime(id)?.hasProcess == false }
        #expect(h.manager.session(id)?.resumeTurn == true)
        #expect(h.manager.pausedUntil == Date(timeIntervalSince1970: TimeInterval(reset)))
        #expect(h.manager.rateLimit?.isRejected == true)
        #expect(try h.database.usage(sessionId: id).first?.rateLimited == true)
        // The queue waits: nothing starts while paused.
        h.manager.pump()
        #expect(h.status(id) == .queued)
        await h.manager.shutdown()
    }

    /// The agent that was busy when Kestrel quit goes on first; an agent that waited for a slot waits on.
    @Test func afterARestartTheBusyAgentGoesBeforeTheQueue() async throws {
        let h = try await SessionHarness(fixture: basic, maxParallel: 1, worktreeCount: 2)
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = try h.fixture("busy.jsonl", [
            #"{"type":"system","subtype":"init","session_id":"x","model":"claude-haiku-5-5"}"#,
            #"{"type":"fake_wait_stdin"}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"klaar","usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0}"#,
        ]).path
        h.restart()
        h.manager.reload()
        let busy = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "lang werk", model: .haiku).id!
        let waiting = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "wacht", model: .haiku).id!
        try await h.wait("busy") { h.manager.session(busy)?.cliStarted == true && h.manager.runtime(busy)?.turnActive == true }
        #expect(h.manager.queue.map(\.id) == [waiting])
        await h.manager.shutdown()

        h.restart()
        h.manager.restore()
        #expect(h.status(busy) == .running)
        #expect(h.status(waiting) == .queued)
        let claudeSessionId = try #require(h.manager.session(busy)?.claudeSessionId)
        try await h.wait("busy agent resumed") { h.launches.count == 2 }
        #expect(h.launches[1].contains("--resume \(claudeSessionId)"))
        await h.manager.shutdown()
    }

    /// Kestrel quit within a second of an agent's start, before Claude Code confirmed it: it had a slot too. After the
    /// restart it goes on first, as a new session with its first message, and not with "go on" to a session that has
    /// nothing to go on with.
    @Test func afterARestartAnAgentThatWasStartingGoesBeforeTheQueue() async throws {
        let h = try await SessionHarness(fixture: basic, maxParallel: 1, worktreeCount: 2)
        // No `init`: the fake waits before Claude Code would confirm the session.
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = try h.fixture("starting.jsonl", [
            #"{"type":"fake_wait_stdin"}"#,
        ]).path
        h.restart()
        h.manager.reload()
        let starting = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "eerste opdracht", model: .haiku).id!
        let waiting = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "wacht", model: .haiku).id!
        try await h.wait("first message sent") { h.sentLines.contains { $0.contains("eerste opdracht") } }
        #expect(h.manager.session(starting)?.cliStarted == false)
        #expect(h.manager.queue.map(\.id) == [waiting])
        await h.manager.shutdown()

        h.restart()
        h.manager.restore()
        #expect(h.status(starting) == .running)
        #expect(h.status(waiting) == .queued)
        try await h.wait("starting agent launched again") { h.launches.count == 2 }
        #expect(!h.launches[1].contains("--resume"))
        try await h.wait("first message sent again") { h.sentLines.filter { $0.contains("eerste opdracht") }.count == 2 }
        let continuation = Conversation.continuationMessage(language: "nl")
        #expect(!h.sentLines.contains { $0.contains(continuation) })
        await h.manager.shutdown()
    }

    /// Kestrel stopped without quitting (a crash, a forced quit) while an agent was starting: its session is still
    /// running in the database. It goes before an agent that waited for a slot all along.
    @Test func afterACrashAnAgentThatWasStartingGoesBeforeTheQueue() async throws {
        let h = try await SessionHarness(fixture: basic, maxParallel: 1, worktreeCount: 2)
        let waiting = try h.database.insert(Session(
            worktreeId: h.worktrees[1].id!, title: "wacht", model: .haiku, permissionMode: .default, status: .queued,
            pendingMessage: "wacht", queuedAt: Date().addingTimeInterval(-60))).id!
        let starting = try h.database.insert(Session(
            worktreeId: h.worktrees[0].id!, title: "eerste opdracht", model: .haiku, permissionMode: .default,
            status: .running, pendingMessage: "eerste opdracht")).id!

        h.restart()
        h.manager.restore()
        #expect(h.status(starting) == .running)
        #expect(h.status(waiting) == .queued)
        try await h.wait("first message sent") { h.sentLines.contains { $0.contains("eerste opdracht") } }
        #expect(!h.launches[0].contains("--resume"))
        await h.manager.shutdown()
    }

    /// At the limit the queue waits for the reset, also after a restart; then the agent the limit cut off goes first.
    @Test func theWaitAtTheLimitSurvivesARestart() async throws {
        let h = try await SessionHarness(fixture: basic, maxParallel: 1, worktreeCount: 2)
        let reset = Int(Date().timeIntervalSince1970) + 3600
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = try h.fixture("limit.jsonl", [
            #"{"type":"system","subtype":"init","session_id":"x","model":"claude-haiku-5-5"}"#,
            #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":\#(reset),"unifiedWindows":{"five_hour":{"utilization":1.0,"resetsAt":\#(reset)}}}}"#,
            #"{"type":"result","subtype":"success","is_error":true,"result":"Claude usage limit reached","usage":{"input_tokens":1,"output_tokens":0},"total_cost_usd":0}"#,
        ]).path
        h.restart()
        h.manager.reload()
        let cut = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "een", model: .haiku).id!
        // Waits for the slot, from before the limit.
        let waiting = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "twee", model: .haiku).id!
        try await h.wait("back in the queue") { h.status(cut) == .queued && h.manager.runtime(cut)?.hasProcess == false }
        #expect(h.manager.queue.map(\.id) == [cut, waiting])
        await h.manager.shutdown()

        h.restart()
        h.manager.restore()
        let until = Date(timeIntervalSince1970: TimeInterval(reset))
        #expect(h.manager.pausedUntil == until)
        #expect(h.manager.queueReason(cut) == .limitReached(until: until))
        #expect(h.status(cut) == .queued && h.status(waiting) == .queued)
        #expect(h.launches.count == 1)

        // The reset.
        h.manager.pausedUntil = nil
        h.manager.pump()
        #expect(h.status(cut) == .running)
        #expect(h.status(waiting) == .queued)
        let claudeSessionId = try #require(h.manager.session(cut)?.claudeSessionId)
        try await h.wait("cut-off agent resumed") { h.launches.count == 2 }
        #expect(h.launches[1].contains("--resume \(claudeSessionId)"))
        await h.manager.shutdown()
    }

    /// Its first message is what it is for (a handover, say): it stays, and *Starten* sends it after all.
    @Test func stoppingAQueuedSessionThatNeverRanKeepsItsFirstMessage() async throws {
        let h = try await SessionHarness(fixture: basic, maxParallel: 1, worktreeCount: 2)
        let first = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "een", model: .haiku).id!
        let waiting = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "twee", model: .haiku).id!
        #expect(h.manager.queueReason(waiting) == .slots)
        #expect(!h.manager.waitsForStart(waiting))
        h.manager.stop(waiting)
        #expect(h.status(waiting) == .idle)
        #expect(h.manager.queue.isEmpty)
        #expect(h.manager.queueReason(waiting) == nil)
        #expect(h.manager.session(waiting)?.pendingMessage == "twee")
        #expect(h.manager.waitsForStart(waiting))

        try await h.wait("first done") { h.status(first) == .idle && h.manager.runtime(first)?.isWorking == false }
        h.manager.startWaiting(waiting)
        try await h.wait("started") { h.manager.session(waiting)?.cliStarted == true }
        #expect(h.sentLines.contains { $0.contains("twee") })
        #expect(!h.manager.waitsForStart(waiting))
        await h.manager.shutdown()
    }

    /// *Nu starten* goes past the slots.
    @Test func startNowTakesAQueuedSessionPastTheSlots() async throws {
        let h = try await SessionHarness(fixture: basic, environment: ["FAKE_CLAUDE_DELAY": "0.3"], maxParallel: 1,
                                         worktreeCount: 2)
        let first = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "een", model: .haiku).id!
        let waiting = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "twee", model: .haiku).id!
        #expect(h.status(first) == .running && h.status(waiting) == .queued)
        h.manager.startNow(waiting)
        #expect(h.status(waiting) == .running)
        try await h.wait("second process") { h.launches.count == 2 }

        // Not at the limit itself: Claude Code would refuse the turn.
        let third = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "drie", model: .haiku).id!
        h.manager.pausedUntil = Date().addingTimeInterval(3600)
        h.manager.startNow(third)
        #expect(h.status(third) == .queued)
        guard case .limitReached? = h.manager.queueReason(third) else {
            Issue.record("expected the limit as the reason")
            return
        }
        h.manager.pausedUntil = nil
        await h.manager.shutdown()
    }

    @Test func missingClaudeFails() async throws {
        let h = try await SessionHarness(fixture: basic)
        var settings = try h.database.settings()
        settings.claudePath = h.dir.url.appendingPathComponent("geen-claude").path
        try h.database.save(settings)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        #expect(h.status(id) == .failed)
        #expect(h.manager.session(id)?.lastError?.contains("niet gevonden") == true)
    }
}

@Suite struct ConversationTests {
    @Test func liveEventsBuildToolCallsAndNotices() throws {
        var conversation = Conversation()
        conversation.appendUser("Voer het commando uit")
        for line in try Fixtures.lines("interrupt-control.jsonl") {
            conversation.apply(StreamEvent.decode(line).event)
        }
        let kinds = conversation.items.map(\.kind)
        #expect(kinds.first == .user("Voer het commando uit", images: []))
        let tools = kinds.compactMap { if case .tool(let call) = $0 { call } else { nil } }
        #expect(tools.first?.name == "Bash")
        #expect(tools.first?.isError == true)
        #expect(tools.first?.summary.contains("python3") == true)
        #expect(kinds.filter { $0 == .notice(.interrupted) }.count == 1)
        #expect(kinds.contains { if case .assistant = $0 { true } else { false } })
    }

    @Test func currentActivityIsTheRunningToolCall() throws {
        var conversation = Conversation()
        #expect(conversation.currentActivity == nil)
        for line in try Fixtures.lines("interrupt-control.jsonl") {
            conversation.apply(StreamEvent.decode(line).event)
        }
        // The last call finished: it is still what the session did last.
        let activity = try #require(conversation.currentActivity)
        #expect(activity.hasPrefix("Bash("))
        #expect(activity.contains("python3"))
        let call = ToolCall(id: "t", name: "mcp__kestrel__status", input: .object([:]))
        #expect(call.activity == "status")
        let long = ToolCall(id: "u", name: "Read", input: .object(["file_path": .string(String(repeating: "a", count: 100))]))
        #expect(long.activity.count == "Read()".count + 80)
    }

    @Test func transcriptRebuildsTheConversation() throws {
        let entries = TranscriptReader.parse(try Fixtures.lines("transcript-interrupted-resumed.jsonl"))
        #expect(entries.count == 10)
        #expect(entries.filter(\.isSynthetic).count == 1)
        let kinds = Conversation.from(transcript: entries).items.map(\.kind)
        guard case .user(let prompt, _)? = kinds.first else {
            Issue.record("first item is not the prompt")
            return
        }
        #expect(prompt.hasPrefix("Voer precies dit commando uit"))
        let tools = kinds.compactMap { if case .tool(let call) = $0 { call } else { nil } }
        #expect(tools.count == 2)
        #expect(tools[0].isError)
        #expect(tools[1].result?.contains("klaar met") == true)
        #expect(kinds.contains(.notice(.interrupted)))
        #expect(kinds.contains(.notice(.resumed)))
        #expect(!kinds.contains(.assistant("No response requested.")))
        guard case .assistant(let last)? = kinds.last else {
            Issue.record("last item is not Claude's answer")
            return
        }
        #expect(last.hasPrefix("Het commando is uitgevoerd"))
    }

    @Test func transcriptIsFoundByCwdOrBySearching() throws {
        let home = try TempDir()
        let projects = TranscriptReader.projectsDirectory(home: home.url)
        #expect(TranscriptReader.folderName(for: "/tmp/kestrel-probe/ws") == "-tmp-kestrel-probe-ws")
        #expect(TranscriptReader.folderName(for: "/Users/a.b/feat_x") == "-Users-a-b-feat-x")
        try home.file(".claude/projects/-tmp-a/s1.jsonl", "{}\n")
        try home.file(".claude/projects/-elsewhere/s2.jsonl", "{}\n")
        #expect(TranscriptReader.locate(sessionId: "s1", cwd: "/tmp/a", home: home.url) == projects.appendingPathComponent("-tmp-a/s1.jsonl"))
        #expect(TranscriptReader.locate(sessionId: "s2", cwd: "/tmp/a", home: home.url)?.lastPathComponent == "s2.jsonl")
        #expect(TranscriptReader.locate(sessionId: "s3", cwd: nil, home: home.url) == nil)
    }

    @Test func titleFromPrompt() {
        #expect(Session.title(for: "  Fix de bug\nmet details") == "Fix de bug")
        #expect(Session.title(for: "") == "Nieuwe sessie")
        let long = Session.title(for: String(repeating: "woord ", count: 30))
        #expect(long.hasSuffix("…"))
        #expect(long.count <= 61)
    }

    @Test func logDescribesEvents() throws {
        var log = SessionLog(limit: 5)
        for line in try Fixtures.lines("basic-two-turns.jsonl") {
            let (event, json) = StreamEvent.decode(line)
            log.add(event, json: json)
        }
        #expect(log.entries.count == 5)
        #expect(log.entries.last?.kind == .result)
        #expect(LogEntry.Filter.messages.matches(LogEntry(id: 0, time: Date(), kind: .claude, summary: "")))
        #expect(!LogEntry.Filter.tools.matches(LogEntry(id: 0, time: Date(), kind: .claude, summary: "")))
        #expect(LogEntry.Filter.errors.matches(LogEntry(id: 0, time: Date(), kind: .tool, summary: "", isError: true)))
    }
}

@Suite struct MarkdownTests {
    @Test func blocks() {
        let text = """
        # Plan

        Eerst **dit**, dan
        - een
        - twee
        ```swift
        let x = 1

        print(x)
        ```
        ---
        Klaar.
        """
        #expect(MarkdownBlock.parse(text) == [
            .heading(level: 1, text: "Plan"),
            .paragraph("Eerst **dit**, dan"),
            .list([MarkdownListItem(text: "een"), MarkdownListItem(text: "twee")]),
            .code(language: "swift", text: "let x = 1\n\nprint(x)"),
            .rule,
            .paragraph("Klaar."),
        ])
        #expect(MarkdownBlock.parse("```\nhalf") == [.code(language: nil, text: "half")])
        #expect(MarkdownBlock.parse("#geen kop") == [.paragraph("#geen kop")])
        #expect(MarkdownBlock.parse("") == [])
    }

    @Test func tables() {
        // As Claude writes one: text right above it, a row too short and one too long.
        let text = """
        Stand om 19:36:
        | Run | Geslaagd | Mislukt |
        |---|:-:|--:|
        | 1 | **201** | 0 |
        | 2 | 176 |
        | 0 | `a || b` | nog \\| bezig<br>even wachten | extra |

        Klaar.
        """
        #expect(MarkdownBlock.parse(text) == [
            .paragraph("Stand om 19:36:"),
            .table(MarkdownTable(alignments: [.leading, .center, .trailing, .leading], header: ["Run", "Geslaagd", "Mislukt", ""], rows: [
                ["1", "**201**", "0", ""],
                ["2", "176", "", ""],
                ["0", "`a || b`", "nog | bezig\neven wachten", "extra"],
            ])),
            .paragraph("Klaar."),
        ])
        // Without the outer pipes, with an empty cell, and ended by a line without a pipe.
        #expect(MarkdownBlock.parse("a | b\n--- | ---\n1 |\nverder") == [
            .table(MarkdownTable(alignments: [.leading, .leading], header: ["a", "b"], rows: [["1", ""]])),
            .paragraph("verder"),
        ])
        #expect(MarkdownBlock.parse("| a | | c |\n|-|-|-|") == [
            .table(MarkdownTable(alignments: [.leading, .leading, .leading], header: ["a", "", "c"], rows: [])),
        ])
        // Not tables: no line under the header (yet), a pipe in text, a rule.
        #expect(MarkdownBlock.parse("| a | b |") == [.paragraph("| a | b |")])
        #expect(MarkdownBlock.parse("ls | wc\nklaar") == [.paragraph("ls | wc\nklaar")])
        #expect(MarkdownBlock.parse("tekst\n---\nmeer") == [.paragraph("tekst"), .rule, .paragraph("meer")])
        #expect(MarkdownBlock.parse("```\n| a |\n|---|\n```") == [.code(language: nil, text: "| a |\n|---|")])
    }

    @Test func tableColumns() {
        func widths(_ natural: [Double], in width: Double) -> [Double] {
            MarkdownTable.columnWidths(natural: natural, minimum: 90, width: width)
        }
        #expect(widths([50, 100, 200], in: 400) == [50, 100, 200])
        #expect(widths([50, 100, 200], in: 350) == [50, 100, 200])
        // The narrow one keeps its width, the wide ones share the rest.
        #expect(widths([300, 900, 50], in: 450) == [200, 200, 50])
        #expect(widths([150, 900, 50], in: 450) == [150, 250, 50])
        // Too narrow for all: the least that can be read, also when asked again with that width.
        #expect(widths([300, 900, 50], in: 100) == [90, 90, 50])
        #expect(widths([300, 900, 50], in: 230) == [90, 90, 50])
        #expect(widths([], in: 100) == [])
    }

    @Test func lists() {
        let text = """
        1. Eerst
          - onder één
            met meer tekst
            - dieper
        2. Dan

           nog een alinea

        10) Laatst
        - [x] klaar
        - [ ] open
        Daarna
        """
        #expect(MarkdownBlock.parse(text) == [
            .list([
                MarkdownListItem(marker: .number("1."), text: "Eerst"),
                MarkdownListItem(level: 1, text: "onder één\nmet meer tekst"),
                MarkdownListItem(level: 2, text: "dieper"),
                MarkdownListItem(marker: .number("2."), text: "Dan\n\nnog een alinea"),
                MarkdownListItem(marker: .number("10)"), text: "Laatst"),
                MarkdownListItem(marker: .task(done: true), text: "klaar"),
                MarkdownListItem(marker: .task(done: false), text: "open"),
            ]),
            .paragraph("Daarna"),
        ])
        // A code block or a table in a list interrupts it; the numbers go on.
        #expect(MarkdownBlock.parse("1. a\n   ```sh\n   ls\n     -l\n   ```\n2. b\n   | x | y |\n   |---|---|") == [
            .list([MarkdownListItem(marker: .number("1."), text: "a")]),
            .code(language: "sh", text: "ls\n  -l"),
            .list([MarkdownListItem(marker: .number("2."), text: "b")]),
            .table(MarkdownTable(alignments: [.leading, .leading], header: ["x", "y"], rows: [])),
        ])
        // After a blank line another kind of mark is another list, on the first level only.
        #expect(MarkdownBlock.parse("- a\n\n  1. b\n\n1. c") == [
            .list([MarkdownListItem(text: "a"), MarkdownListItem(level: 1, marker: .number("1."), text: "b")]),
            .list([MarkdownListItem(marker: .number("1."), text: "c")]),
        ])
        // Not lists.
        #expect(MarkdownBlock.parse("**vet** en -5\n-x\n3.5 uur") == [.paragraph("**vet** en -5\n-x\n3.5 uur")])
    }

    @Test func quotesAndFences() {
        #expect(MarkdownBlock.parse("> een\n>\n> - twee\nna") == [
            .quote([.paragraph("een"), .list([MarkdownListItem(text: "twee")])]),
            .paragraph("na"),
        ])
        #expect(MarkdownBlock.parse(">= 5 stuks") == [.paragraph(">= 5 stuks")])
        // Any depth is read without trouble, and the text stays.
        let deep = String(repeating: ">", count: 20_000) + " x"
        #expect(!MarkdownBlock.parse(deep).isEmpty)
        // A longer fence holds a shorter one; code on one line with three backticks is inline.
        #expect(MarkdownBlock.parse("````md\n```\nx\n```\n````") == [.code(language: "md", text: "```\nx\n```")])
        #expect(MarkdownBlock.parse("```ls```\nna") == [.paragraph("```ls```\nna")])
    }

    @Test func branchSuggestion() {
        #expect(BranchName.suggest(from: "Voeg Apple Pay toe als betaalmethode in de checkout") == "feat/voeg-apple-pay-toe-als")
        #expect(BranchName.suggest(from: "Café-menu: één fix!") == "feat/cafe-menu-een-fix")
        #expect(BranchName.suggest(from: "  ") == "")
        #expect(BranchName.suggest(from: String(repeating: "a", count: 40)) == "")
    }
}
