import Foundation
import Testing
@testable import KestrelCore

/// Approvals, questions and plans through SessionManager, with the fake `claude` replaying stdio recordings.
@MainActor
@Suite struct ApprovalFlowTests {
    func start(_ h: SessionHarness, worktree: Int = 0) throws -> Int64 {
        try h.manager.startSession(worktreeId: h.worktrees[worktree].id!, prompt: "Doe iets", model: .haiku).id!
    }

    func firstRequest(_ h: SessionHarness, _ id: Int64) async throws -> PendingRequest {
        try await h.wait("a request") { h.status(id) == .waiting }
        return try #require(h.manager.runtime(id)?.pending.first)
    }

    /// A safe command (fase 10): `echo hallo > a.txt` in the worktree needs no card.
    @Test func safeCommandsAreAllowedWithoutACard() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-deny.jsonl"))
        h.configuration.allowSafeCommands = true
        h.restart()
        var events: [Attention] = []
        h.manager.onAttention = { events.append($0) }
        let id = try start(h)
        try await h.wait("allowed") { h.sentLines.contains { $0.contains("control_response") } }
        let answer = try #require(h.sentLines.first { $0.contains("control_response") })
        #expect(answer.contains(#""behavior":"allow""#))
        #expect(events.isEmpty)
        #expect(try h.database.pendingRequests(sessionId: id).isEmpty)
        #expect(h.manager.runtime(id)?.log.entries.contains { $0.summary.contains("automatisch toegestaan (veilig commando)") } == true)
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

    /// A plan approval sends no mode: the CLI goes back to auto mode itself and says so in `system/status` (spec,
    /// *Plan-akkoord in auto mode*). The recording is from before auto mode; its status line says `auto` here.
    @Test func planApprovalLeavesTheModeToTheCLI() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-plan-setmode.jsonl"))
        // Claude goes into plan mode itself (`EnterPlanMode`); the CLI says so in a `system/status`.
        var lines = try Fixtures.lines("stdio-plan-setmode.jsonl").map {
            $0.replacingOccurrences(of: #""permissionMode":"acceptEdits""#, with: #""permissionMode":"auto""#)
        }
        lines.insert(#"{"type":"system","subtype":"status","status":null,"permissionMode":"plan"}"#, at: 1)
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = try h.fixture("plan-auto.jsonl", lines).path
        h.restart()
        let id = try start(h)
        let record = try await firstRequest(h, id)
        #expect(record.kind == .plan)
        #expect(h.manager.session(id)?.permissionMode == .plan)
        #expect(record.request.plan?.contains("plan.txt") == true)
        #expect(h.manager.answer(record.id!, record.request.approvingPlan(), summary: "Plan akkoord"))
        try await h.wait("turn ends") { h.status(id) == .idle }
        #expect(h.launches.first?.contains("--permission-mode auto --permission-prompt-tool stdio") == true)
        let answer = try #require(h.sentLines.first { $0.contains("control_response") })
        #expect(answer.contains(#""behavior":"allow""#) && answer.contains("updatedInput"))
        #expect(!answer.contains("setMode") && !answer.contains("updatedPermissions"))
        #expect(h.manager.session(id)?.permissionMode == .auto)
        await h.manager.shutdown()
    }

    /// Auto mode blocks a call: a notice in the chat and a line in Logs, no card. After 3 blocks in a row the CLI
    /// asks; that is a card with the reason, even for a command Kestrel would allow by itself (NOTES, *Tools van
    /// Kestrel in auto mode*).
    @Test func autoModeBlocksAreANoticeAndThenACard() async throws {
        let session = #""session_id":"s1""#
        let reason = #"3 consecutive actions were blocked. Please review the transcript before continuing.\n\nLatest blocked action: [Undermining Oversight]"#
        let lines = [
            #"{"type":"system","subtype":"init","cwd":"/tmp/ws","model":"claude-haiku-5-5","permissionMode":"auto","tools":["Bash"],"#
                + session + "}",
            #"{"type":"assistant","message":{"model":"claude-haiku-5-5","id":"m1","role":"assistant","content":[{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"rm -rf build"}}]},"parent_tool_use_id":null,"#
                + session + "}",
            #"{"type":"system","subtype":"permission_denied","tool_name":"Bash","tool_use_id":"t1","decision_reason_type":"classifier","decision_reason":"[Undermining Oversight]","message":"Permission for this action has been denied.","#
                + session + "}",
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","content":"Permission for this action has been denied.","is_error":true}]},"parent_tool_use_id":null,"#
                + session + "}",
            #"{"type":"assistant","message":{"model":"claude-haiku-5-5","id":"m2","role":"assistant","content":[{"type":"tool_use","id":"t2","name":"Bash","input":{"command":"ls"}}]},"parent_tool_use_id":null,"#
                + session + "}",
            #"{"type":"control_request","request_id":"r1","request":{"subtype":"can_use_tool","tool_name":"Bash","input":{"command":"ls"},"tool_use_id":"t2","decision_reason_type":"classifier","decision_reason":""#
                + reason + #"","permission_suggestions":[{"type":"addRules","rules":[{"toolName":"Bash","ruleContent":"ls"}],"behavior":"allow","destination":"session"}]}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t2","content":"a.txt"}]},"parent_tool_use_id":null,"#
                + session + "}",
            #"{"type":"assistant","message":{"model":"claude-haiku-5-5","id":"m3","role":"assistant","content":[{"type":"text","text":"klaar"}]},"parent_tool_use_id":null,"#
                + session + "}",
            #"{"type":"result","subtype":"success","is_error":false,"result":"klaar","num_turns":3,"total_cost_usd":0.001,"#
                + session + "}",
        ]
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-deny.jsonl"))
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = try h.fixture("blocked.jsonl", lines).path
        h.configuration.allowSafeCommands = true
        h.restart()
        var repo = try #require(try h.database.repos().first)
        repo.allowRules = ["Bash(ls)"]
        try h.database.update(repo)

        let id = try start(h)
        let record = try await firstRequest(h, id)
        let runtime = try #require(h.manager.runtime(id))
        #expect(runtime.conversation.items.contains { $0.kind == .notice(.blocked(action: "Bash(rm -rf build)", reason: "[Undermining Oversight]")) })
        #expect(runtime.log.entries.contains { $0.kind == .permission && $0.summary.contains("auto mode blokkeerde") && $0.summary.contains("[Undermining Oversight]") })

        #expect(record.request.isClassifierBlock)
        #expect(record.reason?.hasSuffix("[Undermining Oversight]") == true)
        let stored = try #require(try h.database.pendingRequests(sessionId: id).first)
        #expect(stored.request.isClassifierBlock && stored.request.decisionReason == record.reason)

        #expect(h.manager.answer(record.id!, .allow(), summary: "Toegestaan"))
        try await h.wait("turn ends") { h.status(id) == .idle }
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

    /// In the app every session has a host, an agent too. Its card keeps the rule the CLI suggests, so *Altijd toestaan
    /// in deze repo* is there; Kestrel's own rule for a command is for the project chat alone.
    @Test func allowAlwaysWorksForAnAgentWithAHost() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-session-rule.jsonl"), worktreeCount: 2)
        let host = AgentHost(database: h.database, git: TestTools.gitService,
                             worktrees: WorktreeService(database: h.database, git: TestTools.gitService), sessions: h.manager)
        h.manager.host = host
        let first = try start(h)
        let record = try await firstRequest(h, first)
        #expect(h.manager.runtime(first)?.hosted == true)
        #expect(record.request.suggestedRules == ["Bash(touch a.txt)"])
        #expect(h.manager.allowAlways(record.id!))
        #expect(try h.database.repo(id: h.worktrees[0].repoId)?.allowRules == ["Bash(touch a.txt)"])
        try await h.wait("first done") { h.status(first) == .idle }
        #expect(try h.database.pendingRequests(sessionId: first).first?.answer == "Altijd toegestaan in deze repo")

        // The CLI still asks the next agent in the repo; the rule answers that without a card.
        let second = try start(h, worktree: 1)
        try await h.wait("second done") { h.status(second) == .idle }
        #expect(try h.database.pendingRequests(sessionId: second).isEmpty)
        #expect(h.manager.runtime(second)?.log.entries.contains {
            $0.summary.contains("automatisch toegestaan (altijd toestaan in deze repo)")
        } == true)
        withExtendedLifetime(host) {}
        await h.manager.shutdown()
    }
}
