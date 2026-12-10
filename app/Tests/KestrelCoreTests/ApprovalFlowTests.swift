import Foundation
import Testing
@testable import KestrelCore

/// Approvals, questions and plans through SessionManager, with the fake `claude` replaying stdio recordings.
@MainActor
@Suite struct ApprovalFlowTests {
    func start(_ h: SessionHarness, mode: PermissionMode = .default, worktree: Int = 0) throws -> Int64 {
        try h.manager.startSession(worktreeId: h.worktrees[worktree].id!, prompt: "Doe iets", model: .haiku, mode: mode).id!
    }

    func firstRequest(_ h: SessionHarness, _ id: Int64) async throws -> PendingRequest {
        try await h.wait("a request") { h.status(id) == .waiting }
        return try #require(h.manager.runtime(id)?.pending.first)
    }

    /// *Veilige commando's vanzelf toestaan* (fase 10): `echo hallo > a.txt` in the worktree needs no card…
    @Test func safeCommandsAreAllowedWithoutACard() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-deny.jsonl"))
        var settings = try h.database.settings()
        settings.preferences.autoAllowSafe = true
        try h.database.save(settings)
        var events: [Attention] = []
        h.manager.onAttention = { events.append($0) }
        let id = try start(h, mode: .acceptEdits)
        try await h.wait("allowed") { h.sentLines.contains { $0.contains("control_response") } }
        let answer = try #require(h.sentLines.first { $0.contains("control_response") })
        #expect(answer.contains(#""behavior":"allow""#))
        #expect(events.isEmpty)
        #expect(try h.database.pendingRequests(sessionId: id).isEmpty)
        #expect(h.manager.runtime(id)?.log.entries.contains { $0.summary.contains("automatisch toegestaan (veilig commando)") } == true)
        await h.manager.shutdown()
    }

    /// …but *Handmatig* keeps asking.
    @Test func manualModeStillAsksForSafeCommands() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-deny.jsonl"))
        var settings = try h.database.settings()
        settings.preferences.autoAllowSafe = true
        try h.database.save(settings)
        let id = try start(h, mode: .default)
        let record = try await firstRequest(h, id)
        #expect(record.request.command == "echo hallo > a.txt")
        await h.manager.shutdown()
    }

    @Test func denyWithReason() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-deny.jsonl"))
        var events: [Attention] = []
        h.manager.onAttention = { events.append($0) }
        let id = try start(h)
        let record = try await firstRequest(h, id)
        let runtime = try #require(h.manager.runtime(id))
        #expect(record.kind == .tool)
        #expect(record.tool == "Bash")
        #expect(record.request.command == "echo hallo > a.txt")
        #expect(h.manager.openRequests.map(\.id) == [record.id])
        #expect(h.manager.request(record.id!) == record)
        #expect(h.manager.safety(of: record) == .safe)
        #expect(events == [.request(sessionId: id, requestId: record.id!)])

        #expect(h.manager.answer(record.id!, .deny(message: "Niet nu, dank je.")))
        #expect(h.status(id) == .running)
        try await h.wait("turn ends") { h.status(id) == .idle && !runtime.turnActive }
        #expect(runtime.pending.isEmpty)
        let stored = try h.database.pendingRequests(sessionId: id)
        #expect(stored.map(\.state) == [.denied])
        #expect(stored.first?.answer == "Geweigerd: Niet nu, dank je.")
        #expect(stored.first?.answeredAt != nil)
        let sent = h.sentLines.filter { $0.contains("control_response") }
        #expect(sent.count == 1)
        #expect(sent.first?.contains(#""behavior":"deny","message":"Niet nu, dank je.""#) == true)
        #expect(events.contains(.requestClosed(requestId: record.id!)))
        // Answered once; a second answer (say from a notification) does nothing.
        #expect(!h.manager.answer(record.id!, .allow()))
        await h.manager.shutdown()
    }

    @Test func answersAQuestion() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-ask.jsonl"))
        let id = try start(h)
        let record = try await firstRequest(h, id)
        #expect(record.kind == .question)
        #expect(h.manager.safety(of: record) == .unsafe(SafeCommandClassifier.conversation))
        let question = try #require(record.request.questions.first)
        #expect(h.manager.answer(record.id!, record.request.answering([question.question: "blauw"]), summary: "blauw"))
        try await h.wait("turn ends") { h.status(id) == .idle }
        let stored = try h.database.pendingRequests(sessionId: id)
        #expect(stored.first?.state == .answered)
        #expect(stored.first?.answer == "blauw")
        #expect(h.sentLines.contains { $0.contains(#""answers":{"Welke kleur wil je?":"blauw"}"#) })
        await h.manager.shutdown()
    }

    @Test func planApprovalSwitchesTheMode() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-plan-setmode.jsonl"))
        let id = try start(h, mode: .plan)
        let record = try await firstRequest(h, id)
        #expect(record.kind == .plan)
        #expect(record.request.plan?.contains("plan.txt") == true)
        #expect(h.manager.answer(record.id!, record.request.approvingPlan(mode: .acceptEdits), summary: "Plan akkoord"))
        #expect(h.manager.session(id)?.permissionMode == .acceptEdits)
        try await h.wait("turn ends") { h.status(id) == .idle }
        #expect(h.launches.first?.contains("--permission-mode plan --permission-prompt-tool stdio") == true)
        #expect(h.sentLines.contains { $0.contains(#""mode":"acceptEdits","type":"setMode""#) })
        #expect(h.manager.session(id)?.permissionMode == .acceptEdits)
        await h.manager.shutdown()
    }

    @Test func interruptExpiresTheRequestAndKeepsTheProcess() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-interrupt-pending.jsonl"))
        let id = try start(h)
        let record = try await firstRequest(h, id)
        let runtime = try #require(h.manager.runtime(id))
        h.manager.interrupt(id)
        try await h.wait("expired") { runtime.pending.isEmpty && !runtime.turnActive && h.status(id) == .idle }
        #expect(try h.database.pendingRequests(sessionId: id).first?.state == .expired)
        #expect(runtime.hasProcess)
        #expect(!h.manager.answer(record.id!, .allow()))

        h.manager.send("Zeg alleen: nog hier", to: id)
        try await h.wait("follow-up") { h.status(id) == .idle && !runtime.turnActive && runtime.conversation.items.count > 3 }
        #expect(runtime.conversation.items.contains { $0.kind == .assistant("nog hier") })
        await h.manager.shutdown()
    }

    @Test func stoppingExpiresTheRequest() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-deny.jsonl"))
        var events: [Attention] = []
        h.manager.onAttention = { events.append($0) }
        let id = try start(h)
        let record = try await firstRequest(h, id)
        h.manager.stop(id)
        try await h.wait("stopped") { h.manager.runtime(id)?.hasProcess == false && h.status(id) == .idle }
        #expect(try h.database.pendingRequests(sessionId: id).first?.state == .expired)
        #expect(events.last == .requestClosed(requestId: record.id!))
        #expect(h.manager.openRequests.isEmpty)
    }

    @Test func openRequestsExpireAtLaunch() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let session = try h.database.insert(Session(worktreeId: h.worktreeId, title: "x", model: .haiku,
                                                    permissionMode: .default, status: .idle, cliStarted: true))
        let request = PermissionRequest(requestId: "r1", toolName: "Bash", input: ["command": "ls"])
        try h.database.insert(PendingRequest(sessionId: session.id!, request: request))
        #expect(try h.database.openRequests().count == 1)
        h.restart()
        h.manager.restore()
        #expect(try h.database.openRequests().isEmpty)
        #expect(try h.database.pendingRequests(sessionId: session.id!).first?.state == .expired)
    }

    @Test func allowAlwaysStoresTheRuleAndCoversTheNextSession() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-session-rule.jsonl"), worktreeCount: 2)
        var events: [Attention] = []
        h.manager.onAttention = { events.append($0) }
        let first = try start(h)
        let record = try await firstRequest(h, first)
        #expect(record.request.suggestedRules == ["Bash(touch a.txt)"])
        #expect(h.manager.allowAlways(record.id!))
        let repo = try #require(try h.database.repo(id: h.worktrees[0].repoId))
        #expect(repo.allowRules == ["Bash(touch a.txt)"])
        try await h.wait("first done") { h.status(first) == .idle }
        #expect(h.sentLines.contains {
            $0.contains(#""updatedPermissions":[{"behavior":"allow","destination":"session","rules":[{"ruleContent":"touch a.txt","toolName":"Bash"}],"type":"addRules"}]"#)
        })
        #expect(try h.database.pendingRequests(sessionId: first).first?.answer == "Altijd toegestaan in deze repo")

        // A new session in the repo gets the rule with --allowedTools, and a request the rule covers is answered at once.
        let requestsBefore = events.filter { if case .request = $0 { return true } else { return false } }.count
        let second = try start(h, worktree: 1)
        try await h.wait("second done") { h.status(second) == .idle }
        #expect(h.launches.count == 2)
        #expect(h.launches[1].contains("--allowedTools Bash(touch a.txt)"))
        #expect(try h.database.pendingRequests(sessionId: second).isEmpty)
        #expect(events.filter { if case .request = $0 { return true } else { return false } }.count == requestsBefore)
        #expect(h.manager.runtime(second)?.log.entries.contains { $0.summary.contains("automatisch toegestaan") } == true)
        await h.manager.shutdown()
    }
}
