import Foundation
import Testing
@testable import KestrelCore

/// A message sent during a turn goes to the CLI at once and Claude takes it in at its next step; a waiting message has
/// *Nu sturen* and *Intrekken* (Besluiten, *Berichten tijdens een beurt*). The `queue-*` recordings wait for that
/// message where it came in the real run (NOTES, same section).
@MainActor
@Suite struct MessagesDuringTurnTests {
    static let extra = UserMessage(text: "Zet ook PINEAPPLE in je antwoord.")

    /// Starts a session and waits until Claude runs its command; the recording then waits for stdin.
    func startAndWaitForTheCommand(_ h: SessionHarness) async throws -> (Int64, SessionRuntime) {
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Draai het commando", model: .haiku).id!
        try await h.wait("the command runs") {
            h.manager.runtime(id)?.conversation.items.contains { if case .tool = $0.kind { true } else { false } } == true
        }
        return (id, try #require(h.manager.runtime(id)))
    }

    func contains(_ runtime: SessionRuntime, _ message: UserMessage) -> Bool {
        runtime.conversation.items.contains { $0.kind == .user(message.text, images: message.images) }
    }

    @Test func aMessageDuringATurnJoinsIt() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("queue-next.jsonl"))
        let (id, runtime) = try await startAndWaitForTheCommand(h)
        h.manager.send(Self.extra, to: id, delivery: .duringTurn)
        #expect(runtime.queued.map(\.message) == [Self.extra])
        #expect(runtime.outbox.isEmpty)
        #expect(!contains(runtime, Self.extra), "waits below the conversation until a turn takes it in")

        try await h.wait("answered in the same turn") { h.status(id) == .idle && !runtime.turnActive }
        #expect(runtime.queued.isEmpty)
        let kinds = runtime.conversation.items.map(\.kind)
        let message = try #require(kinds.firstIndex(of: .user(Self.extra.text, images: [])))
        let command = try #require(kinds.firstIndex { if case .tool = $0 { true } else { false } })
        #expect(command < message)
        #expect(kinds.last == .assistant("42\nPINEAPPLE"))
        #expect(try h.database.usage(sessionId: id).count == 1, "one turn")

        let sent = try #require(h.sentLines.last)
        let uuid = try #require(runtime.log.entries.last { $0.kind == .user }?.json?["uuid"]?.string)
        #expect(sent.contains(#""priority":"next""#) && sent.contains(#""uuid":"\#(uuid)""#))
        await h.manager.shutdown()
    }

    @Test func sendNowStopsTheTurnForTheMessage() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("queue-send-now.jsonl"))
        let (id, runtime) = try await startAndWaitForTheCommand(h)
        let message = UserMessage(text: "Laat het getal maar. Antwoord alleen PINEAPPLE.")
        h.manager.send(message, to: id, delivery: .duringTurn)
        let waiting = try #require(runtime.queued.first)
        h.manager.sendNow(waiting.id, in: id)
        #expect(runtime.queued.first?.isHandled == true)

        try await h.wait("answered in a turn of its own") {
            h.status(id) == .idle && !runtime.turnActive && runtime.queued.isEmpty
        }
        let kinds = runtime.conversation.items.map(\.kind)
        let stopped = try #require(kinds.firstIndex(of: .notice(.interrupted)))
        let asked = try #require(kinds.firstIndex(of: .user(message.text, images: [])))
        #expect(stopped < asked)
        #expect(kinds.last == .assistant("PINEAPPLE"))
        #expect(try h.database.usage(sessionId: id).count == 2)
        let control = try #require(h.sentLines.first { $0.contains(#""send_now":true"#) })
        #expect(control.contains(#""subtype":"interrupt""#) && control.contains(#""message_uuid":"\#(waiting.id)""#))
        await h.manager.shutdown()
    }

    /// Starts a session whose main agent waits for the subagent `slow` in the foreground, and sends a message.
    func waitForTheSubagent(_ h: SessionHarness) async throws -> (Int64, SessionRuntime, QueuedMessage) {
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Laat slow het script draaien", model: .haiku).id!
        let runtime = try #require(h.manager.runtime(id))
        try await h.wait("the subagent runs in the foreground") { runtime.foregroundTasks.map(\.name) == ["slow"] }
        h.manager.send(UserMessage(text: "Hoe staat het ervoor?"), to: id, delivery: .duringTurn)
        return (id, runtime, try #require(runtime.queued.first))
    }

    /// The turn waits for a subagent in the foreground: *Nu sturen* moves it to the background (`background_tasks` for
    /// its call), Claude answers in the same turn and the subagent works on. When it is done, the CLI starts a turn
    /// with its report (NOTES, "Als de beurt op een subagent of commando wacht").
    @Test func sendNowMovesAForegroundSubagentToTheBackground() async throws {
        let goOn = FileManager.default.temporaryDirectory.appendingPathComponent("continue-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: goOn) }
        let h = try await SessionHarness(fixture: Fixtures.cli("queue-background-agent.jsonl"),
                                         environment: ["FAKE_CLAUDE_CONTINUE_FILE": goOn.path])
        let (id, runtime, waiting) = try await waitForTheSubagent(h)
        h.manager.sendNow(waiting.id, in: id)
        #expect(runtime.queued.first?.isHandled == true)

        try await h.wait("answered in the same turn") { !runtime.turnActive && runtime.queued.isEmpty }
        let subagent = try #require(runtime.agentTree.nodes.first { $0.name == "slow" })
        #expect(subagent.isRunning && subagent.isBackground)
        #expect(runtime.backgroundAgents.map(\.subagentType) == ["slow"])
        #expect(h.status(id) == .running)
        let kinds = runtime.conversation.items.map(\.kind)
        #expect(!kinds.contains(.notice(.interrupted)))
        #expect(kinds.contains(.user(waiting.message.text, images: [])))
        let sent = h.sentLines
        let move = try #require(sent.first { $0.contains(#""subtype":"background_tasks""#) })
        #expect(move.contains(#""tool_use_id":"toolu_01QLGaKvjqL4pzw1sXpdyTPv""#))
        #expect(!sent.contains { $0.contains(#""send_now""#) })

        try Data().write(to: goOn)
        try await h.wait("Claude's own turn with the report") { h.status(id) == .idle && !runtime.isWorking }
        #expect(runtime.agentTree.nodes.first { $0.name == "slow" }?.status == .done)
        #expect(try h.database.usage(sessionId: id).count == 2)
        await h.manager.shutdown()
    }

    /// A CLI that does not move the task (here: one that cannot): *Nu sturen* stops the turn after all, as before.
    @Test func sendNowStopsTheTurnWhenTheTaskDoesNotMove() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("queue-background-refused.jsonl"))
        let (id, runtime, waiting) = try await waitForTheSubagent(h)
        h.manager.sendNow(waiting.id, in: id)

        try await h.wait("answered in a turn of its own") {
            h.status(id) == .idle && !runtime.turnActive && runtime.queued.isEmpty
        }
        let kinds = runtime.conversation.items.map(\.kind)
        let stopped = try #require(kinds.firstIndex(of: .notice(.interrupted)))
        let asked = try #require(kinds.firstIndex(of: .user(waiting.message.text, images: [])))
        #expect(stopped < asked)
        #expect(runtime.agentTree.nodes.first { $0.name == "slow" }?.status == .stopped)
        let sent = h.sentLines
        let move = try #require(sent.firstIndex { $0.contains(#""subtype":"background_tasks""#) })
        let stop = try #require(sent.firstIndex { $0.contains(#""send_now":true"#) })
        #expect(move < stop)
        #expect(sent[stop].contains(#""message_uuid":"\#(waiting.id)""#))
        #expect(try h.database.usage(sessionId: id).count == 2)
        await h.manager.shutdown()
    }

    @Test func withdrawingGivesTheMessageBack() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("queue-withdraw.jsonl"))
        let (id, runtime) = try await startAndWaitForTheCommand(h)
        h.manager.send(Self.extra, to: id, delivery: .duringTurn)
        let waiting = try #require(runtime.queued.first)

        let back = await h.manager.withdraw(waiting.id, from: id)
        #expect(back == Self.extra)
        #expect(runtime.queued.isEmpty && runtime.outbox.isEmpty)
        try await h.wait("the turn goes on without it") { h.status(id) == .idle && !runtime.turnActive }
        #expect(!contains(runtime, Self.extra))
        #expect(runtime.conversation.items.last?.kind == .assistant("42"))
        let control = try #require(h.sentLines.first { $0.contains("cancel_async_message") })
        #expect(control.contains(#""message_uuid":"\#(waiting.id)""#))
        await h.manager.shutdown()
    }

    @Test func aPauseLetsNoWaitingMessageThrough() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("queue-withdraw.jsonl"))
        let (id, runtime) = try await startAndWaitForTheCommand(h)
        h.manager.send(Self.extra, to: id, delivery: .duringTurn)
        h.manager.pauseSession(id, SessionPause(reason: .user, text: "even wachten"), notify: false)

        try await h.wait("Kestrel keeps it") { runtime.queued.isEmpty && runtime.outbox == [Self.extra] }
        try await h.wait("the turn is over") { !runtime.turnActive }
        #expect(h.manager.session(id)?.pause != nil)
        #expect(!contains(runtime, Self.extra))
        // Kestrel writes both lines at once, but the fake ends the turn after the first and only then reads the second.
        try await h.wait("the CLI read the interrupt") { h.sentLines.contains { $0.contains(#""subtype":"interrupt""#) } }
        let lines = h.sentLines
        let withdraw = try #require(lines.firstIndex { $0.contains("cancel_async_message") })
        let interrupt = try #require(lines.firstIndex { $0.contains(#""subtype":"interrupt""#) })
        #expect(withdraw < interrupt, "withdrawn first, so the interrupt does not run it")
        await h.manager.shutdown()
    }

    /// A message that comes as the turn ends: the CLI starts a turn for it itself, after the `result`.
    @Test func aMessageAtTheEndOfATurnGetsATurnOfItsOwn() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), environment: ["FAKE_CLAUDE_DELAY": "0.2"])
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Zeg hallo", model: .haiku).id!
        let runtime = try #require(h.manager.runtime(id))
        try await h.wait("the CLI said what it can") { runtime.takesMessagesDuringTurn && runtime.turnActive }
        h.manager.send("En nu?", to: id, delivery: .duringTurn)
        #expect(runtime.queued.count == 1)

        try await h.wait("second turn done") { h.status(id) == .idle && !runtime.turnActive && runtime.queued.isEmpty }
        #expect(try h.database.usage(sessionId: id).count == 2)
        let kinds = runtime.conversation.items.map(\.kind)
        #expect(kinds.prefix(3) == [.user("Zeg hallo", images: []), .assistant("hallo"), .user("En nu?", images: [])])
        await h.manager.shutdown()
    }

    /// Kestrel's own messages, and every message for a CLI that cannot take one during a turn, wait for the `result`.
    @Test func otherMessagesWaitForTheEndOfTheTurn() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), environment: ["FAKE_CLAUDE_DELAY": "0.2"])
        let old = try Fixtures.lines("basic-two-turns.jsonl").map {
            $0.replacingOccurrences(of: #""msg_lifecycle_v1","#, with: "")
        }
        let oldCLI = try h.fixture("old-cli.jsonl", old)
        for (fixture, delivery) in [(oldCLI, Delivery.duringTurn), (Fixtures.cli("basic-two-turns.jsonl"), .afterTurn)] {
            h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
            h.restart()
            let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Zeg hallo", model: .haiku).id!
            let runtime = try #require(h.manager.runtime(id))
            try await h.wait("first turn runs") { runtime.capabilities.contains("interrupt_send_now_v1") && runtime.turnActive }
            h.manager.send("En nu?", to: id, delivery: delivery)
            #expect(runtime.queued.isEmpty)
            #expect(runtime.outbox == [UserMessage(text: "En nu?")])
            try await h.wait("second turn done") { h.status(id) == .idle && !runtime.turnActive && runtime.outbox.isEmpty }
            #expect(try h.database.usage(sessionId: id).count == 2)
            #expect(!(h.sentLines.last ?? "").contains(#""uuid""#))
            h.manager.archive(id)
            try await h.wait("archived") { runtime.hasProcess == false }
        }
    }

    @Test func aMessageTakenInMidTurnComesBackFromTheTranscript() throws {
        let entries = TranscriptReader.parse(try Fixtures.lines("transcript-queued-command.jsonl"))
        let kinds = Conversation.from(transcript: entries).items.map(\.kind)
        let message = try #require(kinds.firstIndex(of: .user("Also put the word PINEAPPLE in your reply.", images: [])))
        let command = try #require(kinds.firstIndex { if case .tool(let call) = $0 { call.result == "42" } else { false } })
        #expect(command < message)
        #expect(kinds.last == .assistant("42\nPINEAPPLE"))
        // The notice that a background task finished is queued the same way, but is not the user's.
        let notice = #"{"type":"attachment","attachment":{"type":"queued_command","prompt":"<task-notification>klaar</task-notification>","commandMode":"task-notification"}}"#
        #expect(TranscriptReader.parse([notice]).isEmpty)
    }

    @Test func linesForTheCLI() {
        let line = StdinMessage.user(UserMessage(text: "hoi"), uuid: "abc")
        #expect(line == #"{"message":{"content":[{"text":"hoi","type":"text"}],"role":"user"},"priority":"next","type":"user","uuid":"abc"}"# + "\n")
        #expect(!StdinMessage.user(UserMessage(text: "hoi")).contains("uuid"))
        #expect(StdinMessage.sendNow("r1", messageUUID: "abc")
            == #"{"request":{"message_uuid":"abc","send_now":true,"subtype":"interrupt"},"request_id":"r1","type":"control_request"}"# + "\n")
        #expect(StdinMessage.backgroundTask("r3", toolUseId: "toolu_1")
            == #"{"request":{"subtype":"background_tasks","tool_use_id":"toolu_1"},"request_id":"r3","type":"control_request"}"# + "\n")
        #expect(StdinMessage.withdraw("r2", messageUUID: "abc")
            == #"{"request":{"message_uuid":"abc","subtype":"cancel_async_message"},"request_id":"r2","type":"control_request"}"# + "\n")
    }

    @Test func lifecycleAndCapabilitiesDecode() throws {
        let events = try Fixtures.lines("queue-next.jsonl").map { StreamEvent.decode($0).event }
        guard case .systemInit(let info)? = events.first else {
            Issue.record("first event is not init")
            return
        }
        #expect(info.capabilities.contains("msg_lifecycle_v1"))
        let states = events.compactMap { event -> String? in
            if case .commandLifecycle(let uuid, let state) = event, uuid == "11111111-2222-4333-8444-555555555555" { return state }
            return nil
        }
        #expect(states == ["queued", "started", "completed"])
    }
}
