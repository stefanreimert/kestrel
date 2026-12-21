import Foundation
import Testing
@testable import KestrelCore

/// What a main agent hears about an agent that did not finish: interrupted, stopped or paused (spec, *Hoofdagent en
/// uitbestede agents*, step 3), and that *Samenvatten* and a handover are no work. With the fake `claude`.
@MainActor
@Suite struct AgentReportsTests {
    /// A main agent's worktree and one of an agent it delegated to, "tests" on `feat-1`, with a change in it.
    struct Setup {
        let h: SessionHarness
        let events: AgentEvents
        var main: Int64 { h.worktrees[0].id! }
        var agent: Int64 { h.worktrees[1].id! }

        /// What waits to be told to the main agent.
        @MainActor var told: [String] {
            ((try? h.database.undeliveredAgentEvents(worktreeId: main)) ?? []).map(\.text)
        }
    }

    static let done = "Agent tests (feat-1): de beurt is klaar en zijn branch heeft wijzigingen."
    static let interrupted = "Agent tests (feat-1): de gebruiker heeft zijn beurt onderbroken; zijn werk is nog niet af."

    func setup(_ fixture: URL, lines: [String]? = nil) async throws -> Setup {
        let h = try await SessionHarness(fixture: fixture, worktreeCount: 2)
        if let lines {
            h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = try h.fixture("turns.jsonl", lines).path
            h.restart()
            h.manager.reload()
        }
        var agent = h.worktrees[1]
        agent.parentWorktreeId = h.worktrees[0].id
        agent.name = "tests"
        try h.database.update(agent)
        try "half\n".write(to: agent.url.appendingPathComponent("half.txt"), atomically: true, encoding: .utf8)
        // Nothing goes out during the test: it looks at what waits.
        var configuration = AgentEvents.Configuration()
        configuration.delay = .seconds(600)
        let events = AgentEvents(database: h.database, git: TestTools.gitService, sessions: h.manager, configuration: configuration)
        h.manager.onStatusChanged = { session, previous in events.sessionChanged(session, previous: previous) }
        return Setup(h: h, events: events)
    }

    /// Starts the delegated agent and waits until its turn stands still at a request for permission.
    func startUntilItAsks(_ s: Setup) async throws -> Int64 {
        let id = try s.h.manager.startSession(worktreeId: s.agent, prompt: "Schrijf de tests", model: .haiku).id!
        try await s.h.wait("request") { s.h.manager.runtime(id)?.pending.isEmpty == false }
        #expect(s.told.isEmpty, "a question is for the user")
        return id
    }

    @Test func anInterruptedAgentIsNotDone() async throws {
        let s = try await setup(Fixtures.cli("stdio-interrupt-pending.jsonl"))
        let id = try await startUntilItAsks(s)
        s.h.manager.interrupt(id)
        try await s.h.wait("end of the turn") { s.h.status(id) == .review }
        #expect(s.told == [Self.interrupted])
        await s.h.manager.shutdown()
    }

    @Test func anAgentTheUserStopsIsNotDone() async throws {
        let s = try await setup(Fixtures.cli("stdio-interrupt-pending.jsonl"))
        let id = try await startUntilItAsks(s)
        s.h.manager.stop(id)
        try await s.h.wait("process gone") { s.h.manager.runtime(id)?.hasProcess == false && s.h.status(id) == .review }
        #expect(s.told == [Self.interrupted])
        await s.h.manager.shutdown()
    }

    @Test func aPauseIsToldAndGoingOnIsNoFinishedTurn() async throws {
        let s = try await setup(Fixtures.cli("stdio-interrupt-pending.jsonl"))
        let id = try await startUntilItAsks(s)
        s.h.manager.pauseSession(id, SessionPause(reason: .stuck, text: "4 keer dezelfde fout zonder wijziging"), notify: false)
        try await s.h.wait("end of the turn") { s.h.manager.runtime(id)?.turnActive == false }
        try await Task.sleep(for: .milliseconds(300))
        // It waits for the user, also now that the request it stood still at is gone.
        #expect(s.h.status(id) == .waiting)
        #expect(s.told == ["Agent tests (feat-1) is gepauzeerd: 4 keer dezelfde fout zonder wijziging. De gebruiker beslist hoe hij verdergaat."])

        s.h.manager.resumeSession(id)
        #expect(!s.told.contains { $0.contains("de beurt is klaar") })
        await s.h.manager.shutdown()
    }

    @Test func compactingAndAHandoverAreNoFinishedWork() async throws {
        let s = try await setup(Fixtures.cli("basic-two-turns.jsonl"),
                                lines: [FreshSessionTests.initLine, FreshSessionTests.result("Gebouwd.")]
                                    + FreshSessionTests.compactTurn + [FreshSessionTests.result(FreshSessionTests.handover)])
        let id = try s.h.manager.startSession(worktreeId: s.agent, prompt: "Schrijf de tests", model: .haiku).id!
        try await s.h.wait("first turn") { s.h.status(id) == .review && s.h.manager.runtime(id)?.isWorking == false }
        #expect(s.told == [Self.done])

        s.h.manager.compact(id)
        try await s.h.wait("compacted") { s.h.sentLines.count == 2 && s.h.status(id) == .review }
        let handoffs = Handoffs(database: s.h.database, git: TestTools.gitService, sessions: s.h.manager, restDelay: .milliseconds(10))
        handoffs.request(worktreeId: s.agent)
        try await s.h.wait("handover") { handoffs.state(worktreeId: s.agent)?.isBusy == false && s.h.status(id) == .review }
        #expect(handoffs.state(worktreeId: s.agent) == .ready(FreshSessionTests.handover))
        #expect(s.told == [Self.done])
        await s.h.manager.shutdown()
    }

    @Test func anEmptyStartIsNoFinishedWorkAndHalfWorkStaysHalf() async throws {
        let s = try await setup(Fixtures.cli("stdio-interrupt-pending.jsonl"))
        let id = try await startUntilItAsks(s)
        s.h.manager.interrupt(id)
        try await s.h.wait("end of the turn") { s.h.status(id) == .review }
        #expect(try s.h.database.session(id: id)?.cutShort == .user)

        let fresh = try #require(try s.h.manager.startAfresh(id)?.id)
        try await s.h.wait("empty session") { s.h.status(fresh) == .review && s.h.manager.runtime(fresh)?.hasProcess == true }
        #expect(s.told == [Self.interrupted])
        #expect(try s.h.database.session(id: fresh)?.cutShort == .user)

        // Its first turn is work again.
        s.h.manager.send("Ga door", to: fresh)
        #expect(s.h.manager.session(fresh)?.cutShort == nil)
        await s.h.manager.shutdown()
    }

    /// *Leeg beginnen* in the middle of a turn: what the old session did is not done.
    @Test func startingEmptyDuringATurnLeavesHalfWork() async throws {
        let s = try await setup(Fixtures.cli("stdio-interrupt-pending.jsonl"))
        let id = try await startUntilItAsks(s)
        let fresh = try #require(try s.h.manager.startAfresh(id)?.id)
        try await s.h.wait("empty session") { s.h.status(fresh) == .review && s.h.manager.runtime(fresh)?.hasProcess == true }
        #expect(try s.h.database.session(id: fresh)?.cutShort == .user)
        #expect(!s.told.contains(Self.done))
        await s.h.manager.shutdown()
    }

    /// You interrupt an agent to steer it: once it works on, its main agent has nothing to hear about that.
    @Test func anAgentThatWentOnIsNotToldAsInterrupted() async throws {
        let s = try await setup(Fixtures.cli("basic-two-turns.jsonl"), lines: [
            FreshSessionTests.initLine,
            #"{"type":"result","subtype":"error_during_execution","is_error":true,"terminal_reason":"aborted_streaming","usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0}"#,
            FreshSessionTests.result("Alsnog klaar."), FreshSessionTests.result("Goed."),
        ])
        let main = try s.h.manager.startSession(worktreeId: s.main, prompt: "Bouw het", model: .haiku, held: true).id!
        let id = try s.h.manager.startSession(worktreeId: s.agent, prompt: "Schrijf de tests", model: .haiku).id!
        try await s.h.wait("interrupted turn") { s.told == [Self.interrupted] }
        s.h.manager.send("Doe het zo", to: id)
        try await s.h.wait("second turn") { s.told.count == 2 && s.h.status(id) == .review }
        s.events.flush()
        #expect(s.told.isEmpty)
        let message = s.h.manager.session(main)?.pendingMessage ?? ""
        #expect(message.contains(Self.done) && !message.contains("onderbroken"), "\(message)")
        await s.h.manager.shutdown()
    }

    @Test func aMainAgentSeesWhatHoldsHisAgentUpAndHearsNothingOfHisOwnStop() async throws {
        let s = try await setup(Fixtures.cli("stdio-interrupt-pending.jsonl"))
        let host = AgentHost(database: s.h.database, git: TestTools.gitService,
                             worktrees: WorktreeService(database: s.h.database, git: TestTools.gitService), sessions: s.h.manager)
        let main = try s.h.manager.startSession(worktreeId: s.main, prompt: "Bouw het", model: .haiku, held: true).id!
        func row() async throws -> JSONValue {
            try #require(JSONValue.parse(await host.call("agents", [:], sessionId: main).text)?.array?.first)
        }
        let id = try await startUntilItAsks(s)
        let asking = try await row()
        #expect(asking["status"]?.string == "waiting" && asking["model"]?.string == "Haiku")
        #expect(asking["waiting_for_user"]?.array?.first?.string?.hasPrefix("Toestemming: ") == true, "\(asking)")
        #expect(asking["interrupted_by"] == nil)

        #expect(!(await host.call("stop_agent", ["name": "tests"], sessionId: main)).isError)
        try await s.h.wait("stopped") { s.h.status(id) == .review && s.h.manager.runtime(id)?.hasProcess == false }
        #expect(s.told.isEmpty)
        #expect(try await row()["interrupted_by"]?.string == "you")

        s.h.manager.pauseSession(id, SessionPause(reason: .user, text: "even wachten"), notify: false)
        #expect(try await row()["waiting_for_user"]?.array == ["Gepauzeerd: even wachten"])
        let sent = await host.call("send_to_agent", ["name": "tests", "message": "En nu?"], sessionId: main)
        #expect(sent.text == "tests is gepauzeerd: hij leest je bericht pas als de gebruiker hem laat verdergaan.")
        await s.h.manager.shutdown()
    }

    @Test func agentsShowsTheLastAnswerAfterARestart() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), worktreeCount: 2)
        var agent = h.worktrees[1]
        agent.parentWorktreeId = h.worktrees[0].id
        agent.name = "tests"
        try h.database.update(agent)
        let main = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "Bouw het", model: .haiku).id!
        let session = try h.manager.startSession(worktreeId: agent.id!, prompt: "Schrijf de tests", model: .haiku)
        try await h.wait("turns") { h.status(main) == .idle && h.status(session.id!) == .idle }
        await h.manager.shutdown()

        // The transcript Claude Code keeps; the fake writes none.
        let folder = h.configuration.home.appendingPathComponent(".claude/projects/x", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let answer = #"{"type":"assistant","message":{"model":"claude-haiku-5-5","role":"assistant","content":[{"type":"text","text":"De tests staan er."}]}}"#
        try (answer + "\n").write(to: folder.appendingPathComponent("\(session.claudeSessionId).jsonl"), atomically: true, encoding: .utf8)
        h.restart()
        h.manager.reload()
        let host = AgentHost(database: h.database, git: TestTools.gitService,
                             worktrees: WorktreeService(database: h.database, git: TestTools.gitService), sessions: h.manager)
        let rows = JSONValue.parse(await host.call("agents", [:], sessionId: main).text)?.array
        #expect(rows?.first?["last_answer"]?.string == "De tests staan er.")
    }
}
