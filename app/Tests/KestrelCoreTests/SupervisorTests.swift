import Foundation
import Testing
@testable import KestrelCore

/// Toezicht's own session in tests: answers in order and adds up a cost, like `total_cost_usd`.
actor FakeSupervisorRunner: SupervisorRunning {
    struct Call: Sendable {
        var prompt: String
        var model: ModelChoice
        var session: String
        var resume: Bool
    }

    private(set) var calls: [Call] = []
    private var answers: [String]
    private var total = 0.0

    init(answers: [String]) {
        self.answers = answers
    }

    func ask(_ prompt: String, model: ModelChoice, session: String, resume: Bool) async throws -> (text: String, totalCostUsd: Double) {
        calls.append(Call(prompt: prompt, model: model, session: session, resume: resume))
        total += 0.02
        return (answers.isEmpty ? "Niets." : answers.removeFirst(), total)
    }
}

@Suite struct StuckDetectorTests {
    private func call(_ id: String, _ command: String, agent: String? = nil) -> StreamEvent {
        .assistant(blocks: [.toolUse(id: id, name: "Bash", input: ["command": .string(command)])], usage: nil,
                   parentToolUseId: agent, model: "claude-haiku-5-5", messageId: "m-\(id)")
    }

    private func result(_ id: String, _ text: String, error: Bool = true, agent: String? = nil) -> StreamEvent {
        .user(blocks: [.toolResult(toolUseId: id, content: text, isError: error)], isReplay: false, parentToolUseId: agent)
    }

    private func edit(_ id: String) -> [StreamEvent] {
        [.assistant(blocks: [.toolUse(id: id, name: "Edit", input: ["file_path": "/tmp/a.swift"])], usage: nil,
                    parentToolUseId: nil, model: nil, messageId: nil),
         result(id, "ok", error: false)]
    }

    @Test func theSameErrorFourTimesIsStuckOnce() {
        var detector = StuckDetector(threshold: 4)
        var found: [StuckDetector.Stuck] = []
        for index in 1...6 {
            _ = detector.apply(call("t\(index)", "npm test"))
            // The numbers in the error differ (time, line): still the same error.
            if let stuck = detector.apply(result("t\(index)", "FAIL login.test.ts:\(index)\n  expected 3, got 2 (\(index)ms)")) {
                found.append(stuck)
            }
        }
        #expect(found.count == 1)
        #expect(found.first?.repeats == 4)
        #expect(found.first?.call == "npm test")
        #expect(found.first?.agent == nil)
    }

    @Test func anEditInBetweenStartsOver() {
        var detector = StuckDetector(threshold: 3)
        var found = 0
        for index in 1...5 {
            _ = detector.apply(call("t\(index)", "swift test"))
            if detector.apply(result("t\(index)", "error: 1 failed")) != nil { found += 1 }
            if index == 2 {
                for event in edit("e\(index)") { _ = detector.apply(event) }
                #expect(detector.progressed)
            }
        }
        // 1, 2 | edit | 3, 4, 5: stuck at the fifth.
        #expect(found == 1)
    }

    @Test func otherErrorsAndOtherAgentsCountApart() {
        var detector = StuckDetector(threshold: 2)
        _ = detector.apply(call("a", "make"))
        #expect(detector.apply(result("a", "error A")) == nil)
        _ = detector.apply(call("b", "make"))
        #expect(detector.apply(result("b", "error B")) == nil)
        _ = detector.apply(call("c", "make", agent: "sub"))
        #expect(detector.apply(result("c", "error A", agent: "sub")) == nil)
        _ = detector.apply(call("d", "make"))
        let stuck = detector.apply(result("d", "error A"))
        #expect(stuck?.agent == nil)
        #expect(stuck?.repeats == 2)
        // A successful call that changes nothing does not count as progress.
        _ = detector.apply(call("e", "ls"))
        _ = detector.apply(result("e", "a.txt", error: false))
        #expect(!detector.progressed)
    }
}

@MainActor
@Suite struct SupervisorTests {
    /// The stuck run, then two plain turns.
    private func stuckThenTwoTurns(_ h: SessionHarness) throws -> URL {
        let stuck = try String(contentsOf: Fixtures.cli("stuck-repeat.jsonl"), encoding: .utf8)
        let basic = try String(contentsOf: Fixtures.cli("basic-two-turns.jsonl"), encoding: .utf8)
        let lines = (stuck + basic).split(separator: "\n").map(String.init)
        return try h.fixture("stuck-then-more.jsonl", lines)
    }

    @Test func aStuckAgentIsPausedAndGoesOnWithAHintThenAfterAWaitThenAfresh() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = try stuckThenTwoTurns(h).path
        h.restart()
        h.manager.reload()
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        var attention: [Attention] = []
        h.manager.onAttention = { attention.append($0) }
        var raised: [SignalRecord] = []
        supervisor.onSignal = { raised.append($0) }
        supervisor.start(every: .seconds(3600))
        defer { supervisor.stop() }

        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Voer het commando vier keer uit",
                                                 model: .haiku)
        let id = try #require(session.id)
        try await h.wait("first request") { !h.manager.openRequests.isEmpty }
        // The rule also answers the three calls that follow.
        #expect(h.manager.allowAlways(try #require(h.manager.openRequests.first?.id)))
        try await h.wait("paused") { h.manager.session(id)?.pause != nil }
        try await h.wait("turn over") { h.manager.runtime(id)?.turnActive == false }

        let pause = try #require(h.manager.session(id)?.pause)
        #expect(pause.reason == .stuck)
        #expect(pause.text.hasPrefix("4 keer dezelfde fout"))
        #expect(h.status(id) == .waiting)
        #expect(attention.contains(.paused(sessionId: id)))
        // The fake reads stdin only after it printed the rest of the turn, so the interrupt reaches its log later.
        try await h.wait("interrupt sent") { h.sentLines.contains { $0.contains(#""subtype":"interrupt""#) } }
        let signal = try #require(raised.first)
        #expect(signal.kind == .stuck)
        #expect(signal.tone == .warn)
        #expect(signal.sessionId == id)
        #expect(signal.title == "Gepauzeerd: Voer het commando vier keer uit")
        #expect(signal.text.contains("AssertionError"))
        #expect(supervisor.attentionCount == 1)

        // A message while paused waits.
        h.manager.send("Hoe gaat het?", to: id)
        try await Task.sleep(for: .milliseconds(200))
        #expect(!h.sentLines.contains { $0.contains("Hoe gaat het?") })

        // Bijsturen: the hint goes first, and the waiting message after it.
        supervisor.resume(sessionId: id, with: "Kijk eerst naar de aanhalingstekens")
        #expect(h.manager.session(id)?.pause == nil)
        try await h.wait("hint sent") { h.sentLines.contains { $0.contains("Kijk eerst naar de aanhalingstekens") } }
        try await h.wait("waiting message sent") { h.sentLines.contains { $0.contains("Hoe gaat het?") } }
        try await h.wait("idle") { h.status(id) == .idle && h.manager.runtime(id)?.turnActive == false }
        #expect(supervisor.openSignals.allSatisfy { $0.kind != .stuck })
        #expect(supervisor.signals.contains { $0.kind == .resumed && $0.sessionId == id })
        #expect(supervisor.attentionCount == 0)

        // Fris beginnen: a new session in the same worktree, with the same work and the hint.
        supervisor.pause(sessionId: id)
        #expect(h.manager.session(id)?.pause?.reason == .user)
        let fresh = try #require(try supervisor.freshStart(sessionId: id, hint: "Gebruik enkele aanhalingstekens"))
        let freshId = try #require(fresh.id)
        #expect(fresh.worktreeId == h.worktreeId)
        #expect(h.status(id) == .done)
        try await h.wait("fresh prompt sent") { h.sentLines.contains { $0.contains("Gebruik enkele aanhalingstekens") } }
        let prompt = try #require(h.sentLines.last { $0.contains("Gebruik enkele aanhalingstekens") })
        #expect(prompt.contains("Voer het commando vier keer uit"))
        #expect(prompt.contains("git status en git diff"))
        #expect(supervisor.signals.contains { $0.kind == .resumed && $0.sessionId == freshId })
        await h.manager.shutdown()
    }

    @Test func aCollisionFromAnOlderVersionIsNotShown() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        _ = try h.database.insert(SignalRecord(kind: .overlap, tone: .info, subject: "conflict:1-2", title: "Botsing: a en b", text: ""))
        _ = try h.database.insert(SignalRecord(kind: .quiet, tone: .info, subject: "quiet:session:1:0", title: "Lang stil: a", text: ""))
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        supervisor.reload()
        #expect(supervisor.signals.map(\.kind) == [.quiet])
    }

    /// *Mag pauzeren* and *Vastloper* (Instellingen › Toezicht): without the first only the signal, without the second
    /// nothing.
    @Test(arguments: [(true, true), (true, false), (false, true)])
    func aStuckAgentIsOnlyPausedWhenToezichtMay(reports: Bool, mayPause: Bool) async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        var settings = try h.database.settings()
        settings.supervision.reportStuck = reports
        settings.supervision.mayPause = mayPause
        try h.database.save(settings)
        let session = try h.database.insert(Session(worktreeId: h.worktreeId, title: "Login", model: .haiku,
                                                    permissionMode: .default, status: .idle, cliStarted: true))
        let id = try #require(session.id)
        h.manager.reload()
        let supervisor = Supervisor(database: h.database, sessions: h.manager)

        for index in 1...4 {
            // At the fourth time, not after it.
            #expect(supervisor.openSignals.isEmpty)
            supervisor.observe(.assistant(blocks: [.toolUse(id: "t\(index)", name: "Bash", input: ["command": "npm test"])],
                                          usage: nil, parentToolUseId: nil, model: nil, messageId: "m\(index)"), sessionId: id)
            supervisor.observe(.user(blocks: [.toolResult(toolUseId: "t\(index)", content: "1 failed", isError: true)],
                                     isReplay: false, parentToolUseId: nil), sessionId: id)
        }
        #expect(supervisor.openSignals.map(\.title) == (reports ? [mayPause ? "Gepauzeerd: Login" : "Loopt vast: Login"] : []))
        #expect((h.manager.session(id)?.pause != nil) == (reports && mayPause))
    }

    /// The thresholds of *Context bijna vol* and *Lang stil*, and *Wakker worden*, were settings up to `v0.34.0`: what an
    /// older version stored no longer counts, the other settings stay.
    @Test func storedThresholdsOfAnOlderVersionNoLongerCount() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let stored = #"{"model":"haiku","wake":"everyTenMinutes","contextPercent":60,"quietMinutes":120,"stuckRepeats":6,"mayPause":false,"dailyReportHour":9}"#
        try await h.database.writer.write { try $0.execute(sql: "UPDATE settings SET supervision = ?", arguments: [stored]) }
        var expected = SupervisionSettings()
        expected.model = .haiku
        expected.stuckRepeats = 6
        expected.mayPause = false
        expected.dailyReportHour = 9
        #expect(try h.database.settings().supervision == expected)

        let session = try h.database.insert(Session(worktreeId: h.worktreeId, title: "Login", model: .haiku,
                                                    permissionMode: .default, status: .idle, cliStarted: true))
        let id = try #require(session.id)
        h.manager.reload()
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        supervisor.observe(ContextUsage(totalTokens: 178_000, maxTokens: 200_000), sessionId: id)
        #expect(supervisor.openSignals.isEmpty)   // 89%
        supervisor.observe(ContextUsage(totalTokens: 180_000, maxTokens: 200_000), sessionId: id)
        #expect(supervisor.openSignals.map(\.kind) == [.contextFull])
    }

    @Test func contextAndQuietSignals() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), environment: ["FAKE_CLAUDE_DELAY": "0.4"])
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Zeg hallo", model: .haiku)
        let id = try #require(session.id)

        supervisor.observe(ContextUsage(totalTokens: 185_000, maxTokens: 200_000), sessionId: id)
        let context = try #require(supervisor.openSignals.first { $0.kind == .contextFull })
        #expect(context.title == "Context 93%: Zeg hallo")
        supervisor.observe(ContextUsage(totalTokens: 186_000, maxTokens: 200_000), sessionId: id)
        #expect(supervisor.openSignals.filter { $0.kind == .contextFull }.count == 1)
        supervisor.observe(ContextUsage(totalTokens: 30_000, maxTokens: 200_000), sessionId: id)
        #expect(supervisor.openSignals.allSatisfy { $0.kind != .contextFull })

        try await h.wait("turn started") { h.manager.runtime(id)?.turnActive == true }
        // Under the 15 minutes: nothing yet.
        supervisor.now = { Date().addingTimeInterval(14 * 60) }
        await supervisor.check()
        #expect(supervisor.openSignals.allSatisfy { $0.kind != .quiet })
        supervisor.now = { Date().addingTimeInterval(16 * 60) }
        await supervisor.check()
        let quiet = try #require(supervisor.openSignals.first { $0.kind == .quiet })
        #expect(quiet.title == "Lang stil: Zeg hallo")
        await supervisor.check()
        #expect(supervisor.openSignals.filter { $0.kind == .quiet }.count == 1)
        await h.manager.shutdown()
    }

    /// A window of 1M never gets near 90%, so a context counts as large from 200k tokens on, whatever the window.
    @Test func contextSizeCountsTokensAndTheShareOfTheLimit() {
        #expect(ContextSize(tokens: 199_999, limit: 1_000_000) == .normal)
        #expect(ContextSize(tokens: 200_000, limit: 1_000_000) == .large)
        #expect(ContextSize(tokens: 340_000, limit: nil) == .large)
        #expect(ContextSize(tokens: 340_000, limit: 0) == .large)
        #expect(ContextSize(tokens: 178_000, limit: 200_000) == .normal)   // 89%
        #expect(ContextSize(tokens: 180_000, limit: 200_000) == .nearlyFull(percent: 90))
        // Nearly full says more than large.
        #expect(ContextSize(tokens: 950_000, limit: 1_000_000) == .nearlyFull(percent: 95))
        #expect(ContextSize(tokens: 110_000, limit: 120_000) == .nearlyFull(percent: 92))
    }

    private func idleSession(_ h: SessionHarness, title: String, contextTokens: Int? = nil) throws -> Int64 {
        let session = try h.database.insert(Session(worktreeId: h.worktreeId, title: title, model: .haiku,
                                                    permissionMode: .default, status: .idle, cliStarted: true,
                                                    contextTokens: contextTokens))
        h.manager.reload()
        return try #require(session.id)
    }

    private func message(_ contextTokens: Int, agent: String? = nil) -> StreamEvent {
        .assistant(blocks: [.text("ok")], usage: TokenUsage(input: 10, output: 5, cacheRead: contextTokens - 10),
                   parentToolUseId: agent, model: "claude-haiku-5-5", messageId: "m-\(contextTokens)")
    }

    @Test func aLargeContextIsReportedDuringATurnAndOnceUntilItShrinks() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let id = try idleSession(h, title: "Export")
        let supervisor = Supervisor(database: h.database, sessions: h.manager)

        supervisor.observe(message(199_000), sessionId: id)
        // An agent it delegated to has a context of its own.
        supervisor.observe(message(250_000, agent: "toolu_1"), sessionId: id)
        #expect(supervisor.openSignals.isEmpty)
        supervisor.observe(message(200_000), sessionId: id)
        let signal = try #require(supervisor.openSignals.first)
        #expect(signal.kind == .contextFull && signal.tone == .info)
        #expect(signal.title == "Grote context: Export")
        #expect(signal.text.hasPrefix("Meer dan 200k tokens"))
        // It informs: nothing is paused.
        #expect(h.manager.session(id)?.pause == nil)

        // Seen: it stays away while the context stays large, also after the turn.
        supervisor.dismiss(signal)
        supervisor.observe(message(240_000), sessionId: id)
        supervisor.observe(ContextUsage(totalTokens: 241_000, maxTokens: 1_000_000), sessionId: id)
        #expect(supervisor.openSignals.isEmpty)

        // Compacted, by Claude Code itself or with *Samenvatten*, and large again later: a new signal, gone at the next compaction.
        supervisor.observe(.compacted(Compaction(trigger: "auto", before: 367_000, after: 21_000)), sessionId: id)
        supervisor.observe(message(205_000), sessionId: id)
        #expect(supervisor.openSignals.map(\.title) == ["Grote context: Export"])
        supervisor.observe(.compacted(Compaction(trigger: "manual", before: 205_000, after: 20_000)), sessionId: id)
        #expect(supervisor.openSignals.isEmpty)
    }

    @Test func aLargeContextAfterATurnAndSwitchedOff() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let id = try idleSession(h, title: "Export")
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        supervisor.observe(ContextUsage(totalTokens: 230_000, maxTokens: 1_000_000), sessionId: id)
        #expect(supervisor.openSignals.map(\.title) == ["Grote context: Export"])

        // *Grote context* off in Instellingen › Toezicht: the open one goes, and none comes.
        var settings = try h.database.settings()
        settings.supervision.reportContext = false
        try h.database.save(settings)
        supervisor.observe(message(231_000), sessionId: id)
        #expect(supervisor.openSignals.isEmpty)
        supervisor.observe(ContextUsage(totalTokens: 232_000, maxTokens: 1_000_000), sessionId: id)
        #expect(supervisor.openSignals.isEmpty)
    }

    /// The latest message counts 201k and Claude Code, after the turn, 199k: the signal stays.
    @Test func aLargeContextDoesNotGoAwayAroundTheThreshold() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let id = try idleSession(h, title: "Export", contextTokens: 201_000)
        h.manager.prepare(id)
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        supervisor.observe(message(201_000), sessionId: id)
        supervisor.observe(ContextUsage(totalTokens: 199_000, maxTokens: 1_000_000), sessionId: id)
        #expect(supervisor.openSignals.map(\.kind) == [.contextFull])
    }

    /// After *Fris verder met overdracht* the old session is in the archive: its signal must not stay on the agent.
    @Test func theContextSignalGoesWithTheSessionIntoTheArchive() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let id = try idleSession(h, title: "Export")
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        supervisor.start(every: .seconds(3600))
        defer { supervisor.stop() }
        supervisor.observe(message(210_000), sessionId: id)
        #expect(supervisor.openSignals.map(\.kind) == [.contextFull])
        h.manager.archive(id)
        #expect(supervisor.openSignals.isEmpty)
    }

    /// Session 1 and session 10: what goes for the one leaves the other alone.
    @Test func aSignalThatGoesLeavesASessionWithAnIdThatStartsAlikeAlone() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        let ids = try (1...12).map { try idleSession(h, title: "Agent \($0)") }
        let short = try #require(ids.first { id in ids.contains { $0 != id && "\($0)".hasPrefix("\(id)") } })
        let long = try #require(ids.first { $0 != short && "\($0)".hasPrefix("\(short)") })
        supervisor.observe(message(210_000), sessionId: short)
        supervisor.observe(message(220_000), sessionId: long)
        #expect(supervisor.openSignals.count == 2)
        supervisor.observe(.compacted(Compaction(trigger: "auto", before: 210_000, after: 20_000)), sessionId: short)
        #expect(supervisor.openSignals.map(\.sessionId) == [long])
    }

    @Test func nearTheLimitNewAgentsWaitAndAboveTheWeeklyLimitNothingStarts() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        var warned: [Int] = []
        supervisor.onLimitWarning = { warned.append($0) }
        let fresh = Session(worktreeId: h.worktreeId, title: "nieuw", model: .haiku, permissionMode: .default, status: .queued)
        var started = fresh
        started.cliStarted = true

        #expect(supervisor.mayLaunch(fresh))
        let reset = Date().addingTimeInterval(3600)
        h.manager.rateLimit = RateLimitInfo(status: "allowed_warning", fiveHourUtilization: 0.96, fiveHourResetsAt: reset)
        #expect(!supervisor.mayLaunch(fresh))
        #expect(supervisor.mayLaunch(started))
        supervisor.checkLimits(supervisor.settings)
        supervisor.checkLimits(supervisor.settings)
        #expect(warned == [96])

        // Once per window: a new window warns again.
        h.manager.rateLimit = RateLimitInfo(status: "allowed_warning", fiveHourUtilization: 0.97,
                                            fiveHourResetsAt: reset.addingTimeInterval(3600))
        supervisor.checkLimits(supervisor.settings)
        #expect(warned == [96, 97])

        h.manager.rateLimit = RateLimitInfo(status: "allowed", fiveHourUtilization: 0.2, sevenDayUtilization: 0.93)
        let own = try h.database.insert(Session(worktreeId: h.worktreeId, title: "eigen", model: .haiku,
                                                permissionMode: .default, status: .queued, cliStarted: true))
        #expect(!supervisor.mayLaunch(own))
    }

    /// A new session of an agent that ran before (*Fris verder met overdracht*) is no new agent: near the 5-hour limit
    /// it starts, and the queue says why another one waits.
    @Test func nearTheLimitAnAgentGoesOnAfterAHandover() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), worktreeCount: 2)
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        h.manager.launchHold = { supervisor.hold(for: $0) }
        let old = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "een", model: .haiku).id!
        try await h.wait("first turn") { h.status(old) == .idle && h.manager.runtime(old)?.isWorking == false }
        h.manager.rateLimit = RateLimitInfo(status: "allowed_warning", fiveHourUtilization: 0.96,
                                            fiveHourResetsAt: Date().addingTimeInterval(3600))

        let fresh = try #require(try h.manager.startAfresh(old, prompt: "Overdracht")?.id)
        #expect(h.status(fresh) == .running)
        let new = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "twee", model: .haiku).id!
        #expect(h.status(new) == .queued)
        #expect(h.manager.queueReason(new) == .hold(.fiveHour(percent: 95)))

        // Above the weekly limit nothing starts, and that is the reason it gives.
        h.manager.rateLimit = RateLimitInfo(status: "allowed", fiveHourUtilization: 0.96, sevenDayUtilization: 0.93)
        #expect(h.manager.queueReason(new) == .hold(.week(percent: 90)))
        #expect(supervisor.hold(for: try #require(h.manager.session(fresh))) == .week(percent: 90))
        // *Nu starten* is your call, past the hold.
        h.manager.startNow(new)
        #expect(h.status(new) == .running)
        await h.manager.shutdown()
    }

    /// At the limit agents wait for the reset and go on by themselves: nothing is paused for you to resume.
    @Test func atTheLimitAgentsWaitForTheReset() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), maxParallel: 1, worktreeCount: 2)
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        let first = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "een", model: .haiku).id!
        let second = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "twee", model: .haiku).id!
        h.manager.pausedUntil = Date().addingTimeInterval(3600)

        supervisor.checkLimits(supervisor.settings)
        #expect(h.manager.session(first)?.pause == nil)
        #expect(h.manager.session(second)?.pause == nil)
        h.manager.pausedUntil = nil
        await h.manager.shutdown()
    }

    /// A Supervisor that holds the queue of the harness's current manager back.
    private func supervise(_ h: SessionHarness) -> Supervisor {
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        h.manager.launchHold = { [weak supervisor] in supervisor?.hold(for: $0) }
        return supervisor
    }

    /// After a restart the limits of the last run still hold: a new agent that Toezicht held back stays in the queue,
    /// and the agent that was busy goes on.
    @Test func aRestartNearTheLimitKeepsANewAgentWaitingAndResumesTheBusyOne() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), worktreeCount: 2)
        let reset = Int(Date().timeIntervalSince1970) + 3600
        // A turn that reports 96% of the 5-hour limit and keeps going.
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = try h.fixture("busy-near-limit.jsonl", [
            #"{"type":"system","subtype":"init","session_id":"x","model":"claude-haiku-5-5"}"#,
            #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","resetsAt":\#(reset),"unifiedWindows":{"five_hour":{"utilization":0.96,"resetsAt":\#(reset)},"seven_day":{"utilization":0.4,"resetsAt":\#(reset + 86_400)}}}}"#,
            #"{"type":"fake_wait_stdin"}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"klaar","usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0}"#,
        ]).path
        h.restart()
        h.manager.reload()
        var supervisor = supervise(h)
        let busy = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "lang werk", model: .haiku).id!
        try await h.wait("limit reported") {
            h.manager.rateLimit?.fiveHourUtilization == 0.96 && h.manager.runtime(busy)?.turnActive == true
        }
        let fresh = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "nieuw werk", model: .haiku).id!
        #expect(h.manager.queueReason(fresh) == .hold(.fiveHour(percent: 95)))
        await h.manager.shutdown()

        h.restart()
        supervisor = supervise(h)
        h.manager.restore()
        #expect(h.manager.rateLimit?.fiveHourUtilization == 0.96)
        #expect(h.status(busy) == .running)
        #expect(h.status(fresh) == .queued)
        #expect(h.manager.queueReason(fresh) == .hold(.fiveHour(percent: 95)))
        let claudeSessionId = try #require(h.manager.session(busy)?.claudeSessionId)
        try await h.wait("busy agent resumed") { h.launches.count == 2 }
        #expect(h.launches[1].contains("--resume \(claudeSessionId)"))
        // Toezicht's check lets it wait too.
        supervisor.checkLimits(supervisor.settings)
        #expect(h.status(fresh) == .queued)
        #expect(h.launches.count == 2)
        await h.manager.shutdown()
    }

    /// A window counts until its reset: then a held agent starts at the next check, though no agent reported the new
    /// window.
    @Test func aHoldLiftsWhenItsWindowResets() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let supervisor = supervise(h)
        h.manager.rateLimit = RateLimitInfo(status: "allowed_warning", fiveHourUtilization: 0.96,
                                            fiveHourResetsAt: Date().addingTimeInterval(3600))
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "nieuw", model: .haiku).id!
        #expect(h.status(id) == .queued)

        // The same report after its reset.
        h.manager.rateLimit = RateLimitInfo(status: "allowed_warning", fiveHourUtilization: 0.96,
                                            fiveHourResetsAt: Date().addingTimeInterval(-1))
        #expect(h.manager.rateLimit?.fiveHourUtilization == nil)
        supervisor.checkLimits(supervisor.settings)
        #expect(h.status(id) == .running)
        await h.manager.shutdown()
    }

    /// The warning at 80% comes once per window, also when Kestrel restarts in that window; a new window warns again.
    @Test func theLimitWarningComesOncePerWindowAlsoOverARestart() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        var warned: [Int] = []
        var supervisor = Supervisor(database: h.database, sessions: h.manager)
        supervisor.onLimitWarning = { warned.append($0) }
        // Claude Code may report the reset with milliseconds; the database keeps them, not finer.
        let reset = Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 3600).rounded() + 0.4567)
        h.manager.rateLimit = RateLimitInfo(status: "allowed_warning", fiveHourUtilization: 0.85, fiveHourResetsAt: reset)
        supervisor.checkLimits(supervisor.settings)
        #expect(warned == [85])

        h.restart()
        h.manager.restore()
        supervisor = Supervisor(database: h.database, sessions: h.manager)
        supervisor.onLimitWarning = { warned.append($0) }
        #expect(h.manager.rateLimit?.fiveHourUtilization == 0.85)
        supervisor.checkLimits(supervisor.settings)
        #expect(warned == [85])
        // The same window reported again by an agent after the restart.
        h.manager.rateLimit = RateLimitInfo(status: "allowed_warning", fiveHourUtilization: 0.88, fiveHourResetsAt: reset)
        supervisor.checkLimits(supervisor.settings)
        #expect(warned == [85])

        h.manager.rateLimit = RateLimitInfo(status: "allowed_warning", fiveHourUtilization: 0.82,
                                            fiveHourResetsAt: reset.addingTimeInterval(5 * 3600))
        supervisor.checkLimits(supervisor.settings)
        #expect(warned == [85, 82])
        await h.manager.shutdown()
    }

    /// The limits are kept for a restart, but not a window without a reset: nothing would say when it stops counting.
    @Test func limitsAreKeptButNotAWindowWithoutAReset() throws {
        let database = try AppDatabase.inMemory()
        #expect(try database.limitState() == nil)
        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        let until = reset.addingTimeInterval(-600)
        try database.save(LimitState(rateLimit: RateLimitInfo(status: "allowed_warning", fiveHourUtilization: 0.96,
                                                              fiveHourResetsAt: reset, sevenDayUtilization: 0.93),
                                     pausedUntil: until))
        let saved = try #require(try database.limitState())
        #expect(saved.pausedUntil == until)
        #expect(saved.rateLimit == RateLimitInfo(status: "allowed_warning", fiveHourUtilization: 0.96,
                                                 fiveHourResetsAt: reset))
        try database.save(LimitState(rateLimit: nil, pausedUntil: nil))
        #expect(try database.limitState()?.rateLimit == nil)
    }

    @Test func toezichtAnswersInOneSessionPerDayAndExplainsSignals() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let runner = FakeSupervisorRunner(answers: ["Alles loopt.", "Niets bijzonders.", "De test faalt op een typfout."])
        let supervisor = Supervisor(database: h.database, sessions: h.manager, runner: runner)

        await supervisor.ask("Waar staan we?")
        await supervisor.ask("En wat kost het meest?")
        #expect(supervisor.messages.map(\.role) == [.user, .supervisor, .user, .supervisor])
        #expect(supervisor.messages.map(\.text) == ["Waar staan we?", "Alles loopt.", "En wat kost het meest?", "Niets bijzonders."])
        #expect(supervisor.messages.map { ($0.costUsd * 100).rounded() } == [0, 2, 0, 2])
        let calls = await runner.calls
        #expect(calls.map(\.resume) == [false, true])
        #expect(Set(calls.map(\.session)).count == 1)
        #expect(calls.allSatisfy { $0.model == .sonnet })
        #expect(calls[0].prompt.hasPrefix("Je bent Toezicht in Kestrel"))
        #expect(!calls[1].prompt.contains("Je bent Toezicht"))
        #expect(calls[1].prompt.contains("Stand van zaken:\nVandaag geschat $0"))
        #expect(calls[1].prompt.hasSuffix("Vraag van de gebruiker: En wat kost het meest?"))

        let signal = try #require(supervisor.raise(.stuck, .warn, subject: "stuck:test", title: "Loopt vast", text: "npm test"))
        try await h.wait("explained") { supervisor.signals.first { $0.id == signal.id }?.explanation != nil }
        #expect(supervisor.signals.first { $0.id == signal.id }?.explanation == "De test faalt op een typfout.")
        // The same subject again: no second signal.
        #expect(supervisor.raise(.stuck, .warn, subject: "stuck:test", title: "Loopt vast", text: "npm test") == nil)
    }

    @Test func theDailyReportComesOnceAfterTheHourWhenSomethingHappened() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let runner = FakeSupervisorRunner(answers: ["Klaar: niets. Wacht: niets. Kosten: $0,05."])
        let supervisor = Supervisor(database: h.database, sessions: h.manager, runner: runner)
        var reports: [SupervisorMessage] = []
        supervisor.onReport = { reports.append($0) }
        let calendar = Calendar.current
        let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
        let evening = calendar.date(bySettingHour: 17, minute: 30, second: 0, of: Date())!

        supervisor.now = { evening }
        await supervisor.dailyReportIfDue(supervisor.settings)
        #expect(reports.isEmpty)   // nothing happened today

        let session = try h.database.insert(Session(worktreeId: h.worktreeId, title: "x", model: .haiku,
                                                    permissionMode: .default, status: .idle, cliStarted: true))
        try h.database.insert([TurnCostRecord(sessionId: session.id!, at: morning,
                                              share: CostShare(taskId: nil, model: "claude-haiku-5-5", costUsd: 0.05, tokens: TokenUsage()))])
        supervisor.now = { morning }
        await supervisor.dailyReportIfDue(supervisor.settings)
        #expect(reports.isEmpty)   // before 17:00

        supervisor.now = { evening }
        await supervisor.dailyReportIfDue(supervisor.settings)
        await supervisor.dailyReportIfDue(supervisor.settings)
        #expect(reports.count == 1)
        #expect(reports.first?.role == .report)
        #expect(await runner.calls.count == 1)
    }
}

/// *Alle agents pauzeren* and *Alles hervatten* from the menu bar (spec, *Menubalk en meldingen*).
@MainActor
@Suite struct PauseAllTests {
    @Test func pausesWhatRunsAndWaitsAndResumesOnlyYourPauses() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), environment: ["FAKE_CLAUDE_DELAY": "0.4"],
                                         maxParallel: 1, worktreeCount: 2)
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        var attention: [Attention] = []
        h.manager.onAttention = { attention.append($0) }
        let first = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "een", model: .haiku).id!
        let second = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "twee", model: .haiku).id!
        #expect(h.status(second) == .queued)

        #expect(supervisor.pauseAll() == 2)
        #expect(h.manager.session(first)?.pause?.reason == .user)
        #expect(h.manager.session(second)?.pause?.reason == .user)
        #expect(supervisor.pausedByUserCount == 2)
        // One action, no notification per agent.
        #expect(!attention.contains { if case .paused = $0 { true } else { false } })
        // Nothing left to pause.
        #expect(supervisor.pauseAll() == 0)
        try await h.wait("first turn interrupted") { h.manager.runtime(first)?.turnActive == false }

        #expect(supervisor.resumeAllPausedByUser() == 2)
        #expect(h.manager.session(first)?.pause == nil)
        #expect(h.manager.session(second)?.pause == nil)
        #expect(supervisor.pausedByUserCount == 0)
        try await h.wait("both went on") { h.status(first) != .waiting && h.status(second) != .waiting }
        await h.manager.shutdown()
    }
}
