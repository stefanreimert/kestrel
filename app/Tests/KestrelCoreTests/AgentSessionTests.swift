import Foundation
import Testing
@testable import KestrelCore

/// The agent tree in a running session: an `Agent` call as an ordinary card, one subagent stopped, and the tree back
/// after a restart (Besluiten, *Boom bewaren*).
@MainActor
@Suite struct AgentSessionTests {
    private func controlResponses(_ h: SessionHarness) -> [String] {
        h.sentLines.filter { $0.contains(#""type":"control_response""#) }
    }

    @Test func agentCallsAreOrdinaryCardsAndTheTreeSurvivesARestart() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("agent-tree-stop.jsonl"))
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Start outer", model: .haiku)
        let id = try #require(session.id)
        let runtime = try #require(h.manager.runtime(id))
        // The fixture was recorded with an ask rule for `Agent` (layer 1 from the main agent, layer 2 from outer).
        // Kestrel no longer sets that rule; when Claude Code asks anyway, it is a card like any other.
        for layer in 1...2 {
            try await h.wait("Agent card \(layer)") { !runtime.pending.isEmpty }
            let card = runtime.pending[0]
            #expect(card.request.toolName == "Agent")
            #expect(h.manager.answer(try #require(card.id), .allow()))
        }
        try await h.wait("turn") { h.status(id) == .idle }

        #expect(h.launches[0].contains("--permission-prompt-tool stdio --forward-subagent-text"))
        #expect(!h.launches[0].contains(#""Agent"#), "no rule for `Agent` in --settings")
        let answers = controlResponses(h)
        #expect(answers.count == 2)
        #expect(answers.allSatisfy { $0.contains(#""behavior":"allow""#) })
        #expect(runtime.pending.isEmpty)

        let tree = runtime.agentTree
        #expect(tree.nodes.map(\.name) == ["outer", "Bash", "inner"])
        #expect(tree.nodes.map(\.status) == [.done, .stopped, .stopped])
        #expect(try h.database.agentRuns(sessionId: id).map(\.taskId) == tree.nodes.map(\.id))

        // The output of a subagent comes from its transcript beside the session's.
        let projects = TranscriptReader.projectsDirectory(home: h.configuration.home)
            .appendingPathComponent(TranscriptReader.folderName(for: h.worktrees[0].path))
        let folder = projects.appendingPathComponent(session.claudeSessionId, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: projects.appendingPathComponent("\(session.claudeSessionId).jsonl"))
        try FileManager.default.copyItem(at: Fixtures.cli("agent-tree-stop.subagents"),
                                         to: folder.appendingPathComponent("subagents"))
        let inner = try #require(tree.node("a8342cb56da25d891"))
        let transcript = try #require(h.manager.subagentTranscriptURL(of: inner.id, in: id))
        #expect(SubagentConversation.read(transcript, of: inner).conversation.items.first?.toolCall?.name == "Bash")
        #expect(h.manager.subagentTranscriptURL(of: "unknown", in: id) == nil)
        // A command has no transcript, only its output.
        #expect(h.manager.subagentTranscriptURL(of: "buxbrq8br", in: id) == nil)

        await h.manager.shutdown()
        h.restart()
        h.manager.restore()
        h.manager.prepare(id)
        let restored = try #require(h.manager.runtime(id)).agentTree
        #expect(restored.nodes.map(\.id) == tree.nodes.map(\.id))
        #expect(restored.nodes.map(\.parentId) == tree.nodes.map(\.parentId))
        #expect(restored.nodes.map(\.status) == tree.nodes.map(\.status))
        #expect(restored.nodes.map(\.report) == tree.nodes.map(\.report))
        #expect(restored.nodes.map(\.usage) == tree.nodes.map(\.usage))
        #expect(restored.nodes[2].prompt == tree.nodes[2].prompt)

        // A message about a subagent goes to the main agent, saying who it is about.
        h.manager.send(UserMessage(text: "Waarom gestopt?"), to: id, about: tree.nodes[2].id)
        try await h.wait("message sent") { h.sentLines.contains { $0.contains("Waarom gestopt?") } }
        let sent = try #require(h.sentLines.last { $0.contains("Waarom gestopt?") })
        #expect(sent.contains(#"Over de hulpagent inner (Run delayed echo command):\n\nWaarom gestopt?"#))
        await h.manager.shutdown()
    }

    @Test func oneSubagentStopsWhileTheRestGoesOn() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("agent-tree-nested.jsonl"))
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Start outer", model: .haiku)
        let id = try #require(session.id)
        let runtime = try #require(h.manager.runtime(id))
        // The fake waits at inner's Bash request, so inner is running.
        try await h.wait("request of inner") { runtime.pending.count == 1 }
        let inner = "abe3db8aaa169c382"
        #expect(runtime.pending[0].agentId == inner)
        #expect(runtime.agentTree.node(inner)?.isRunning == true)

        h.manager.stopSubagent(id, taskId: inner)
        try await h.wait("stop_task sent") { h.sentLines.contains { $0.contains(#""subtype":"stop_task""#) } }
        #expect(h.sentLines.contains { $0.contains(#""task_id":"\#(inner)""#) })
        #expect(runtime.agentTree.node(inner)?.stopRequested == true)
        #expect(runtime.agentTree.node("aa27b65a3c621d15a")?.stopRequested == false)
        // A finished or unknown task gets no stop_task.
        h.manager.stopSubagent(id, taskId: "unknown")
        #expect(h.sentLines.filter { $0.contains(#""subtype":"stop_task""#) }.count == 1)

        #expect(h.manager.answer(try #require(runtime.pending[0].id), .allow()))
        try await h.wait("turn") { h.status(id) == .idle }
        #expect(runtime.agentTree.node(inner)?.status == .done)
        #expect(runtime.agentTree.node(inner)?.stopRequested == false)
        await h.manager.shutdown()
    }
}
