import Foundation
import Testing
@testable import KestrelCore

/// *Ander model* (PLAN, fase 9 task 9): a subagent that wants a heavier model while the budget runs low waits for
/// the user, who picks the model; Kestrel rewrites the call's `model`.
@MainActor
@Suite struct ModelChoiceCardTests {
    /// A plain turn that costs something, then a turn with an `Agent` call that asks for Opus.
    private func fixture(_ h: SessionHarness) throws -> URL {
        let basic = try String(contentsOf: Fixtures.cli("basic-two-turns.jsonl"), encoding: .utf8)
            .split(separator: "\n").map(String.init)
        let first = Array(basic.prefix { !$0.contains(#""type":"result""#) }) + [basic.first { $0.contains(#""type":"result""#) }!]
        let agent: [String] = [
            #"{"type":"system","subtype":"init","session_id":"s","model":"claude-haiku-5-5","tools":["Agent"]}"#,
            #"{"type":"assistant","message":{"id":"m-agent","model":"claude-haiku-5-5","role":"assistant","content":[{"type":"tool_use","id":"toolu_agent","name":"Agent","input":{"description":"Reconnect-logica","prompt":"Bouw de reconnect","subagent_type":"general-purpose","model":"opus"}}]}}"#,
            #"{"type":"control_request","request_id":"req-agent","request":{"subtype":"can_use_tool","tool_name":"Agent","display_name":"Agent","input":{"description":"Reconnect-logica","prompt":"Bouw de reconnect","subagent_type":"general-purpose","model":"opus"},"tool_use_id":"toolu_agent"}}"#,
            #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_agent","content":"klaar"}]}}"#,
            #"{"type":"assistant","message":{"id":"m-done","model":"claude-haiku-5-5","role":"assistant","content":[{"type":"text","text":"klaar"}]}}"#,
            #"{"type":"result","subtype":"success","is_error":false,"result":"klaar","usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0.003}"#,
        ]
        return try h.fixture("model-card.jsonl", first + agent)
    }

    private func harness(featureBudget: Double) async throws -> SessionHarness {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = try fixture(h).path
        h.restart()
        h.manager.reload()
        var settings = try h.database.settings()
        settings.featureBudgetUsd = featureBudget
        try h.database.save(settings)
        return h
    }

    @Test func aHeavierModelNearTheBudgetWaitsForTheUser() async throws {
        let h = try await harness(featureBudget: 0.0025)
        var attention: [Attention] = []
        h.manager.onAttention = { attention.append($0) }
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Zeg hallo", model: .haiku, mode: .acceptEdits)
        let id = try #require(session.id)
        try await h.wait("first turn") { h.status(id) == .idle && h.manager.runtime(id)?.turnActive == false }
        h.manager.send("Bouw de reconnect", to: id)
        try await h.wait("model card") { !h.manager.openRequests.isEmpty }

        let record = try #require(h.manager.openRequests.first)
        #expect(record.kind == .model)
        #expect(record.details?.hasPrefix("Budget 88%: ") == true, "\(record.details ?? "nil")")
        #expect(h.status(id) == .waiting)
        #expect(attention.contains(.request(sessionId: id, requestId: record.id!)))
        let options = try #require(h.manager.modelOptions(record))
        #expect(options.requested == .opus)
        #expect(options.current == .haiku)
        #expect(options.options == [.opus, .sonnet, .haiku])

        #expect(h.manager.chooseModel(record.id!, .sonnet))
        try await h.wait("answered") { h.sentLines.contains { $0.contains("req-agent") } }
        let answer = try #require(h.sentLines.first { $0.contains("req-agent") })
        #expect(answer.contains(#""behavior":"allow""#))
        #expect(answer.contains(#""model":"sonnet""#))
        #expect(try h.database.pendingRequests(sessionId: id).first?.answer == "hulpagent op Sonnet")
        try await h.wait("idle") { h.status(id) == .idle && h.manager.runtime(id)?.turnActive == false }
        await h.manager.shutdown()
    }

    /// *Altijd aan jou vragen* (Instellingen › Agents, fase 10): a card even with budget left.
    @Test func alwaysAskMakesACardWithBudgetLeft() async throws {
        let h = try await harness(featureBudget: 10)
        var settings = try h.database.settings()
        settings.preferences.escalation = .alwaysAsk
        try h.database.save(settings)
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Zeg hallo", model: .haiku, mode: .acceptEdits)
        let id = try #require(session.id)
        try await h.wait("first turn") { h.status(id) == .idle && h.manager.runtime(id)?.turnActive == false }
        h.manager.send("Bouw de reconnect", to: id)
        try await h.wait("model card") { !h.manager.openRequests.isEmpty }
        let record = try #require(h.manager.openRequests.first)
        #expect(record.kind == .model)
        #expect(record.details?.hasPrefix("Budget 0%: ") == true, "\(record.details ?? "nil")")
        #expect(h.manager.chooseModel(record.id!, .opus))
        try await h.wait("idle") { h.status(id) == .idle && h.manager.runtime(id)?.turnActive == false }
        await h.manager.shutdown()
    }

    @Test func withBudgetLeftTheCallGoesThrough() async throws {
        let h = try await harness(featureBudget: 10)
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Zeg hallo", model: .haiku, mode: .acceptEdits)
        let id = try #require(session.id)
        try await h.wait("first turn") { h.status(id) == .idle && h.manager.runtime(id)?.turnActive == false }
        h.manager.send("Bouw de reconnect", to: id)
        try await h.wait("allowed") { h.sentLines.contains { $0.contains("req-agent") } }
        #expect(h.manager.openRequests.isEmpty)
        let answer = try #require(h.sentLines.first { $0.contains("req-agent") })
        #expect(answer.contains(#""behavior":"allow""#))
        #expect(!answer.contains(#""model":"#))
        await h.manager.shutdown()
    }
}
