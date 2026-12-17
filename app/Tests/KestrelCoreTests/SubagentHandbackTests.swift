import Foundation
import Testing
@testable import KestrelCore

/// A helper that ends with `SubagentHandback` hands its report over in that call; `summary` and the result text of
/// its `Agent` call then only point to it (NOTES, "`SubagentHandback`"). Kestrel shows the report itself, in the tree,
/// under the step in the conversation and in the focus pane.
@Suite struct SubagentHandbackTests {
    /// What the helper in `agent-handback.jsonl` reported.
    let report = "Het bestand kleuren.txt staat direct in de werkmap, dus geen submap nodig.\n\nAantal regels: 4\n\n"
        + "Volledig pad: /tmp/kestrel-probe/handback/kleuren.txt\n\nEr is niets gewijzigd."
    let firstLine = "Het bestand kleuren.txt staat direct in de werkmap, dus geen submap nodig."

    func agentCall(_ conversation: Conversation) -> ToolCall? {
        conversation.items.compactMap { if case .tool(let call) = $0.kind { call } else { nil } }.first { $0.name == "Agent" }
    }

    // MARK: The tree and its rows

    @Test func theTreeKeepsTheReportNotThePointer() throws {
        var tree = AgentTree()
        for line in try Fixtures.lines("agent-handback.jsonl") {
            tree.apply(StreamEvent.decode(line).event)
        }
        let helper = try #require(tree.nodes.first)
        #expect(tree.nodes.count == 1)
        #expect(helper.status == .done)
        #expect(helper.subject == "Tel regels in kleuren.txt")
        #expect(helper.report == report)
        // The row Kestrel stores keeps it too.
        #expect(AgentRunRecord(sessionId: 1, node: helper).report == report)
    }

    @Test func withoutAHandbackTheSummaryIsTheReport() {
        func summary(_ extra: String) -> String? {
            let line = #"{"type":"system","subtype":"task_notification","task_id":"a1","status":"completed","summary":"DONE""#
                + extra + "}"
            guard case .task(let task) = StreamEvent.decode(line).event else { return nil }
            return task.summary
        }
        #expect(summary("") == "DONE")
        #expect(summary(#","handback_report":{"text":"Het verslag"}"#) == "Het verslag")
        #expect(summary(#","handback_report":{"text":"  \n"}"#) == "DONE")
        #expect(summary(#","handback_report":"x""#) == "DONE")
    }

    // MARK: The step in the conversation

    @Test func theAgentStepShowsTheReportLive() throws {
        var conversation = Conversation()
        for line in try Fixtures.lines("agent-handback.jsonl") {
            conversation.apply(StreamEvent.decode(line).event)
        }
        let call = try #require(agentCall(conversation))
        #expect(call.details?.handbackReport == report)
        #expect(call.output?.summary == firstLine)
    }

    @Test func theAgentStepShowsTheReportFromTheTranscript() throws {
        let entries = TranscriptReader.parse(try Fixtures.lines("transcript-agent-handback.jsonl"))
        let call = try #require(agentCall(Conversation.from(transcript: entries)))
        #expect(call.details?.handbackReport == report)
        #expect(call.output?.summary == firstLine)
    }

    @Test func onlyAgentStepsUseTheReport() {
        let details = ToolDetails(handbackReport: "\nVerslag\nmet twee regels")
        let agent = ToolCall(id: "1", name: "Agent", input: .object([:]), result: "Zie elders", details: details)
        #expect(agent.output?.summary == "Verslag")
        #expect(ToolCall(id: "1", name: "Task", input: .object([:]), result: "x", details: details).output?.summary == "Verslag")
        // Without a handback the result text is the report, as before.
        #expect(ToolCall(id: "1", name: "Agent", input: .object([:]), result: "DONE\nagentId: a1").output?.summary == "DONE")
        #expect(ToolCall(id: "1", name: "Bash", input: .object([:]), result: "x", details: details).output?.lines == ["x"])
        #expect(ToolDetails(JSONValue.parse(#"{"handbackReport": {"text": ""}, "status": "completed"}"#)) == nil)
    }

    // MARK: The focus pane

    @Test func theFocusPaneShowsTheReportAsText() throws {
        let url = Fixtures.cli("agent-handback.subagents/agent-ae30898da5acf1b69.jsonl")
        let lines = SubagentOutput.lines(TranscriptReader.read(url, sidechain: true))
        // Two commands with their output, then the report; the reminder about the handback is not output.
        #expect(lines.map(\.kind) == [.tool, .result, .tool, .result, .text])
        #expect(lines.last?.text == report)
    }

    @Test func aFailedHandbackStillShowsItsError() {
        let lines = [
            #"{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"tool_use","id":"h1","name":"SubagentHandback","input":{"message":"Klaar"}}]}}"#,
            #"{"type":"user","isSidechain":true,"message":{"content":[{"type":"tool_result","tool_use_id":"h1","content":"Error: no caller","is_error":true}]}}"#,
            #"{"type":"assistant","isSidechain":true,"message":{"content":[{"type":"tool_use","id":"h2","name":"SubagentHandback","input":{}}]}}"#,
        ]
        let output = SubagentOutput.lines(TranscriptReader.parse(lines, sidechain: true))
        #expect(output.map(\.kind) == [.text, .error, .tool])
        #expect(output.first?.text == "Klaar")
    }
}
