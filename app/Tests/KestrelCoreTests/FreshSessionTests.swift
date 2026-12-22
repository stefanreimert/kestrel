import Foundation
import Testing
@testable import KestrelCore

/// Besluiten, *Schone sessie*: *Samenvatten*, *Fris verder met overdracht* and *Leeg beginnen*, with the fake `claude`.
@MainActor
@Suite struct FreshSessionTests {
    static let initLine = #"{"type":"system","subtype":"init","session_id":"x","model":"claude-haiku-5-5"}"#

    static func result(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "\n", with: "\\n")
        return #"{"type":"result","subtype":"success","is_error":false,"num_turns":1,"result":"\#(escaped)","terminal_reason":"completed","usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0}"#
    }

    /// `/compact` as CLI 2.1.332 answers it over stream-json (NOTES, "Context en compacteren").
    static let compactTurn = [
        #"{"type":"system","subtype":"status","status":"compacting","session_id":"x"}"#,
        #"{"type":"system","subtype":"status","status":null,"compact_result":"success","session_id":"x"}"#,
        initLine,
        #"{"type":"system","subtype":"compact_boundary","session_id":"x","compact_metadata":{"trigger":"manual","pre_tokens":20964,"post_tokens":6281,"cumulative_dropped_tokens":14683,"duration_ms":2983}}"#,
        #"{"type":"user","message":{"role":"user","content":"This session is being continued from a previous conversation that ran out of context. Summary: the user said hoi."},"parent_tool_use_id":null,"session_id":"x"}"#,
        #"{"type":"user","message":{"role":"user","content":"<local-command-stdout>Compacted </local-command-stdout>"},"parent_tool_use_id":null,"session_id":"x","isReplay":true}"#,
        result(""),
    ]

    static let handover = "## Doel\nDe kassa rekent korting.\n\n## Wat nog moet\nDe tests."

    func harness(_ turns: [String], delay: String? = nil) async throws -> SessionHarness {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"),
                                         environment: delay.map { ["FAKE_CLAUDE_DELAY": $0] } ?? [:])
        let fixture = try h.fixture("fresh.jsonl", [Self.initLine, Self.result("Gebouwd.")] + turns)
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.restart()
        h.manager.reload()
        return h
    }

    private func messages(_ h: SessionHarness) -> [String] {
        h.sentLines.filter { !$0.contains(#""type":"control_request""#) && !$0.contains(#""type":"control_response""#) }
    }

    /// The text of a message line on stdin.
    private func text(_ line: String) throws -> String {
        let json = try #require(JSONValue.parse(String(line.dropFirst("IN ".count))))
        return try #require(json["message"]?["content"]?.array?.first?["text"]?.string)
    }

    @Test func handoverStartsAFreshSessionInTheSameWorktree() async throws {
        let h = try await harness([Self.result(Self.handover)])
        let old = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw de kassa", model: .haiku, effort: .high)
        let id = try #require(old.id)
        try await h.wait("first turn") { h.status(id) == .idle && h.manager.runtime(id)?.isWorking == false }

        // A commit above the base and a change that is not committed.
        let worktree = h.worktrees[0].url
        try "korting\n".write(to: worktree.appendingPathComponent("kassa.txt"), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "kassa.txt"], in: worktree)
        try await TestTools.git(["-c", "user.name=t", "-c", "user.email=t@example.com", "commit", "-qm", "Reken korting"], in: worktree)
        try "nieuw\n".write(to: worktree.appendingPathComponent("nieuw.txt"), atomically: true, encoding: .utf8)

        let handoffs = Handoffs(database: h.database, git: TestTools.gitService, sessions: h.manager, restDelay: .milliseconds(10))
        handoffs.request(worktreeId: h.worktreeId)
        try await h.wait("handover") { handoffs.state(worktreeId: h.worktreeId)?.isBusy == false }
        #expect(handoffs.state(worktreeId: h.worktreeId) == .ready(Self.handover))
        let request = try text(messages(h)[1])
        #expect(MessageSender.split(request).sender == .kestrel)
        #expect(request.contains("## Wat nog moet"))
        // The old session is still the agent's until you start.
        #expect(h.status(id) != .done)

        let fresh = try #require(try await handoffs.start(worktreeId: h.worktreeId, handover: "## Doel\nDe kassa, aangepast.",
                                                          next: "Schrijf de tests."))
        let freshId = try #require(fresh.id)
        #expect(h.status(id) == .done)
        #expect(fresh.worktreeId == h.worktreeId)
        #expect(fresh.title == "Bouw de kassa")
        #expect(fresh.model == .haiku && fresh.effort == .high)
        #expect(fresh.claudeSessionId != old.claudeSessionId)
        #expect(h.manager.writer(worktreeId: h.worktreeId)?.id == freshId)
        #expect(handoffs.state(worktreeId: h.worktreeId) == nil)

        try await h.wait("fresh session") {
            h.launches.count == 2 && messages(h).count == 3 && h.manager.session(freshId)?.cliStarted == true
                && h.manager.runtime(freshId)?.isWorking == false
        }
        #expect(h.launches[1].contains("--session-id \(fresh.claudeSessionId)"))
        #expect(!h.launches[1].contains("--resume"))
        let first = try text(try #require(messages(h).last))
        let (sender, body) = MessageSender.split(first)
        #expect(sender == .handoff)
        #expect(body.hasPrefix("## Doel\nDe kassa, aangepast."))
        #expect(body.contains("- Branch `feat-0`, afgesplitst van `origin/main`."))
        #expect(body.contains("- Commits boven de basis (1), de nieuwste eerst:\n  - Reken korting"))
        #expect(body.contains("- Niet-gecommitte wijzigingen:\n  - `?? nieuw.txt`"))
        #expect(body.contains("## Volgende stap\nSchrijf de tests."))
        #expect(body.contains("git status en git diff"))
        // The conversation shows it under *Overdracht*.
        let firstItem = try #require(h.manager.runtime(freshId)?.conversation.items.first)
        #expect(firstItem.kind == .user(first, images: []))
        await h.manager.shutdown()
    }

    /// The agent may have switched branches in its worktree: the handover names the one git has checked out.
    @Test func handoverNamesTheBranchThatIsCheckedOut() async throws {
        let h = try await harness([])
        let handoffs = Handoffs(database: h.database, git: TestTools.gitService, sessions: h.manager)
        #expect(await handoffs.facts(worktreeId: h.worktreeId, sessionId: 0)?.branch == "feat-0")
        try await TestTools.git(["switch", "-qc", "kassa-korting"], in: h.worktrees[0].url)
        #expect(await handoffs.facts(worktreeId: h.worktreeId, sessionId: 0)?.branch == "kassa-korting")
        await h.manager.shutdown()
    }

    /// The new session of a main agent does not know whom the old one delegated to.
    @Test func handoverNamesTheAgentsThatAreStillOut() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), worktreeCount: 3)
        for (index, name) in [(1, "tests"), (2, "docs")] {
            var agent = h.worktrees[index]
            agent.parentWorktreeId = h.worktreeId
            agent.name = name
            if name == "docs" { agent.status = .removed }
            try h.database.update(agent)
        }
        _ = try h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "Schrijf de tests", model: .haiku, held: true)
        let handoffs = Handoffs(database: h.database, git: TestTools.gitService, sessions: h.manager)
        let facts = try #require(await handoffs.facts(worktreeId: h.worktreeId, sessionId: 0))
        #expect(facts.agents == ["tests (`feat-1`): In wachtrij"])
        #expect(Handoffs.describe(facts).contains("""
            - Uitbestede agents die nog niet zijn samengevoegd (volg ze met de tool agents):
              - tests (`feat-1`): In wachtrij
            """))
        await h.manager.shutdown()
    }

    /// The handover of a session that is no longer the agent's (*Leeg beginnen* came in between) does not come back.
    @Test func aHandoverGoesWithItsSession() async throws {
        let h = try await harness([Self.result(Self.handover)])
        let handoffs = Handoffs(database: h.database, git: TestTools.gitService, sessions: h.manager, restDelay: .milliseconds(10))
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku).id!
        try await h.wait("first turn") { h.status(id) == .idle && h.manager.runtime(id)?.isWorking == false }
        handoffs.request(worktreeId: h.worktreeId)
        try await h.wait("handover") { handoffs.state(worktreeId: h.worktreeId) == .ready(Self.handover) }
        // Asked again for the same session, it is still there.
        handoffs.request(worktreeId: h.worktreeId)
        #expect(handoffs.state(worktreeId: h.worktreeId) == .ready(Self.handover))

        let fresh = try #require(try h.manager.startAfresh(id)?.id)
        try await h.wait("empty session") { h.status(fresh) == .idle && h.manager.runtime(fresh)?.hasProcess == true }
        #expect(handoffs.state(worktreeId: h.worktreeId) == nil)
        handoffs.request(worktreeId: h.worktreeId)
        #expect(handoffs.state(worktreeId: h.worktreeId) != .ready(Self.handover))
        handoffs.cancel(worktreeId: h.worktreeId)
        await h.manager.shutdown()
    }

    @Test func handoverWaitsForTheEndOfTheTurnAndCanBeCancelled() async throws {
        let h = try await harness([Self.result(Self.handover)], delay: "0.3")
        let handoffs = Handoffs(database: h.database, git: TestTools.gitService, sessions: h.manager, restDelay: .milliseconds(10))
        h.manager.onTurnEnded = { handoffs.turnEnded(worktreeId: $0) }
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku).id!
        try await h.wait("working") { h.manager.runtime(id)?.isWorking == true }

        handoffs.request(worktreeId: h.worktreeId)
        #expect(handoffs.state(worktreeId: h.worktreeId) == .waiting)
        try await h.wait("handover") { handoffs.state(worktreeId: h.worktreeId)?.isBusy == false }
        #expect(handoffs.state(worktreeId: h.worktreeId) == .ready(Self.handover))

        // *Annuleren*: nothing changes for the agent.
        handoffs.cancel(worktreeId: h.worktreeId)
        #expect(handoffs.state(worktreeId: h.worktreeId) == nil)
        #expect(h.manager.writer(worktreeId: h.worktreeId)?.id == id)
        await h.manager.shutdown()
    }

    @Test func handoverWithoutASessionSaysSo() async throws {
        let h = try await harness([])
        let handoffs = Handoffs(database: h.database, git: TestTools.gitService, sessions: h.manager)
        handoffs.request(worktreeId: h.worktreeId)
        #expect(handoffs.state(worktreeId: h.worktreeId) == .failed("Deze agent heeft geen open sessie."))
    }

    @Test func aPausedAgentGetsNoRequest() async throws {
        let h = try await harness([Self.result(Self.handover)])
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku).id!
        try await h.wait("first turn") { h.status(id) == .idle && h.manager.runtime(id)?.isWorking == false }
        h.manager.pauseSession(id, SessionPause(reason: .user, text: "even wachten"), notify: false)

        let handoffs = Handoffs(database: h.database, git: TestTools.gitService, sessions: h.manager, restDelay: .milliseconds(10))
        handoffs.request(worktreeId: h.worktreeId)
        #expect(handoffs.state(worktreeId: h.worktreeId)
                == .failed("De agent is gepauzeerd. Hervat hem eerst, of kies Leeg beginnen."))
        try await Task.sleep(for: .milliseconds(100))
        #expect(messages(h).count == 1)
        await h.manager.shutdown()
    }

    @Test func emptyStartWaitsForYourMessage() async throws {
        let h = try await harness([Self.result("Hallo opnieuw.")])
        let old = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw de kassa", model: .haiku)
        let id = try #require(old.id)
        try await h.wait("first turn") { h.status(id) == .idle && h.manager.runtime(id)?.isWorking == false }

        let fresh = try #require(try h.manager.startAfresh(id))
        let freshId = try #require(fresh.id)
        #expect(h.status(id) == .done)
        #expect(fresh.title == "Bouw de kassa")
        try await h.wait("empty session") { h.status(freshId) == .idle && h.launches.count == 2 }
        #expect(messages(h).count == 1)

        h.manager.send("Begin opnieuw", to: freshId)
        try await h.wait("your message") { messages(h).count == 2 && h.status(freshId) == .idle }
        #expect(try text(messages(h)[1]) == "Begin opnieuw")
        #expect(h.launches[1].contains("--session-id \(fresh.claudeSessionId)"))
        await h.manager.shutdown()
    }

    @Test func aProjectChatDoesNotStartAfresh() async throws {
        let h = try await harness([])
        let project = try h.database.createProject(name: "Demo", color: .blue, repoIds: [h.worktrees[0].repoId])
        let chat = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Wat is dit?", model: .haiku,
                                              projectId: project.id)
        #expect(try h.manager.startAfresh(try #require(chat.id)) == nil)
        await h.manager.shutdown()
    }

    @Test func compactSendsTheCommandAndShowsANotice() async throws {
        let h = try await harness(Self.compactTurn)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Zeg alleen: hoi", model: .haiku).id!
        try await h.wait("first turn") { h.status(id) == .idle && h.manager.runtime(id)?.isWorking == false }

        h.manager.compact(id)
        try await h.wait("compacted") {
            h.manager.runtime(id)?.conversation.items.contains { $0.kind == .notice(.compacted(Compaction(trigger: "manual", before: 20964, after: 6281))) } == true
        }
        #expect(try text(messages(h)[1]) == "/compact")
        // The summary is no message of yours.
        let users = h.manager.runtime(id)?.conversation.items.filter { if case .user = $0.kind { true } else { false } }
        #expect(users?.count == 2)
        await h.manager.shutdown()
    }

    @Test func compactionInTheTranscript() {
        // As CLI 2.1.332 writes it (NOTES, "Context en compacteren"), shortened.
        let lines = [
            #"{"type":"user","message":{"role":"user","content":"Zeg alleen: hoi"},"timestamp":"2026-12-18T06:36:01.000Z"}"#,
            #"{"type":"assistant","message":{"model":"claude-haiku-5-5","role":"assistant","content":[{"type":"text","text":"hoi"}]},"timestamp":"2026-12-18T06:36:02.000Z"}"#,
            #"{"type":"system","subtype":"compact_boundary","isMeta":false,"timestamp":"2026-12-18T06:36:06.000Z","compactMetadata":{"trigger":"manual","preTokens":20964,"durationMs":2983,"postTokens":6281,"cumulativeDroppedTokens":14683}}"#,
            #"{"type":"user","message":{"role":"user","content":"This session is being continued from a previous conversation that ran out of context."},"isCompactSummary":true,"isVisibleInTranscriptOnly":true,"timestamp":"2026-12-18T06:36:06.100Z"}"#,
            #"{"type":"user","message":{"role":"user","content":"<local-command-caveat>The command below was run directly in Claude Code.</local-command-caveat>"},"isMeta":true,"timestamp":"2026-12-18T06:36:06.200Z"}"#,
            #"{"type":"user","message":{"role":"user","content":"<command-name>/compact</command-name>\n<command-message>compact</command-message>\n<command-args></command-args>"},"timestamp":"2026-12-18T06:36:06.300Z"}"#,
            #"{"type":"user","message":{"role":"user","content":"<local-command-stdout>Compacted </local-command-stdout>"},"timestamp":"2026-12-18T06:36:06.400Z"}"#,
        ]
        let conversation = Conversation.from(transcript: TranscriptReader.parse(lines))
        #expect(conversation.items.map(\.kind) == [
            .user("Zeg alleen: hoi", images: []),
            .assistant("hoi"),
            .notice(.compacted(Compaction(trigger: "manual", before: 20964, after: 6281))),
        ])
    }

    @Test func compactBoundaryEvent() {
        let line = #"{"type":"system","subtype":"compact_boundary","session_id":"x","compact_metadata":{"trigger":"auto","pre_tokens":167000,"post_tokens":31000}}"#
        #expect(StreamEvent.decode(line).event == .compacted(Compaction(trigger: "auto", before: 167000, after: 31000)))
        // Without metadata it still counts.
        #expect(StreamEvent.decode(#"{"type":"system","subtype":"compact_boundary"}"#).event == .compacted(Compaction()))
    }

    @Test func handoverMessages() {
        let facts = Handoffs.Facts(branch: "feat/kassa", base: "origin/main", commits: ["Twee", "Een"], commitCount: 25,
                                   changes: [], pullRequest: "#12 (https://github.com/o/r/pull/12)", openTasks: ["Tests schrijven"])
        let message = Handoffs.firstMessage(handover: "  ## Doel\nKorting.\n", facts: facts, next: " ")
        #expect(MessageSender.split(message) == (.handoff, """
            ## Doel
            Korting.

            ## Wat Kestrel weet
            - Branch `feat/kassa`, afgesplitst van `origin/main`.
            - Commits boven de basis (25), de nieuwste eerst:
              - Twee
              - Een
              - en nog 23
            - Geen niet-gecommitte wijzigingen.
            - Pull request #12 (https://github.com/o/r/pull/12) staat open.
            - Open taken van de vorige sessie:
              - Tests schrijven

            ## Volgende stap
            Ga verder met wat onder Wat nog moet staat.

            De wijzigingen van de vorige sessie staan al in de worktree. Bekijk ze met git status en git diff voordat je verdergaat.
            """))
        #expect(MessageSender.split(Handoffs.request()).sender == .kestrel)
        #expect(MessageSender.handoff.displayName == "Overdracht")
    }
}
