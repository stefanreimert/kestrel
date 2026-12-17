import Foundation
import Testing
@testable import KestrelCore

@Suite struct AgentTreeTests {
    private func tree(_ fixture: String) throws -> AgentTree {
        var tree = AgentTree()
        for line in try Fixtures.lines(fixture) {
            tree.apply(StreamEvent.decode(line).event)
        }
        return tree
    }

    @Test func nestedAgentsAndACommandFormATree() throws {
        let tree = try tree("agent-tree-stop.jsonl")
        #expect(tree.nodes.map(\.name) == ["outer", "Bash", "inner"])
        let outer = try #require(tree.nodes.first)
        #expect(outer.parentId == nil && outer.depth == 1 && outer.kind == .agent)
        #expect(outer.status == .done)
        #expect(outer.report?.contains("interrupted") == true)
        #expect(outer.model == "claude-haiku-5-5")
        #expect(outer.usage.total > 0)

        let command = tree.nodes[1]
        #expect(command.kind == .command && command.parentId == outer.id && command.depth == 2)
        #expect(command.isBackground)
        // A subagent's background command stops with it (NOTES, "Agentboom op 2.1.311").
        #expect(command.status == .stopped)

        let inner = tree.nodes[2]
        #expect(inner.kind == .agent && inner.parentId == outer.id && inner.depth == 2)
        #expect(inner.status == .stopped)
        #expect(inner.subject == "Run delayed echo command")
        #expect(inner.prompt?.contains("sleep 20") == true)
        #expect(inner.endedAt != nil && inner.activity == nil)

        #expect(tree.children(of: nil).map(\.id) == [outer.id])
        #expect(tree.children(of: outer.id).map(\.id) == [command.id, inner.id])
        #expect(tree.subtree(of: outer.id).count == 3)
        #expect(tree.running.isEmpty)
    }

    @Test func forwardedMessagesGiveModelAndTokensOfDeeperAgents() throws {
        let lines = try Fixtures.lines("agent-tree-nested.jsonl")
        var tree = AgentTree()
        for line in lines { tree.apply(StreamEvent.decode(line).event) }
        #expect(tree.nodes.map(\.name) == ["outer", "inner", "general-purpose"])
        let inner = tree.nodes[1]
        #expect(inner.depth == 2 && inner.status == .done)
        #expect(inner.model == "claude-haiku-5-5")
        #expect(inner.report == "DONE")
        // The model the call asked for: Sonnet.
        #expect(tree.nodes[2].model == "claude-sonnet-5-5")

        // Each API message counts once, although the CLI sends an event per content block.
        var seen = Set<String>()
        var expected = TokenUsage()
        for line in lines {
            guard case .assistant(_, let usage?, let parent, _, let id?) = StreamEvent.decode(line).event,
                  parent == inner.toolUseId, seen.insert(id).inserted else { continue }
            expected = expected + usage
        }
        #expect(expected.total > 0)
        #expect(inner.usage == expected)
    }

    @Test func aRefusedAgentCallStartsNothing() throws {
        let tree = try tree("agent-tree-deny-depth.jsonl")
        #expect(tree.nodes.map(\.name) == ["outer"])
        #expect(tree.nodes.first?.isBackground == true)
        #expect(tree.nodes.first?.status == .done)
    }

    @Test func aDeeperAgentWithoutForwardedMessagesStillShows() throws {
        let tree = try tree("agent-tree-async.jsonl")
        #expect(tree.nodes.map(\.name) == ["outer", "inner"])
        let inner = tree.nodes[1]
        #expect(inner.parentId == tree.nodes[0].id && inner.depth == 2)
        #expect(inner.status == .done)
        #expect(inner.usage.total == 0)
    }

    @Test func messagesBeforeTaskStartedJoinTheNode() {
        var tree = AgentTree()
        let usage = TokenUsage(input: 3, output: 7)
        tree.apply(.assistant(blocks: [.text("hi")], usage: usage, parentToolUseId: "toolu_A", model: "claude-haiku-5-5",
                              messageId: "msg_1"))
        tree.apply(.assistant(blocks: [.toolUse(id: "toolu_B", name: "Read", input: ["file_path": "a.ts"])], usage: usage,
                              parentToolUseId: "toolu_A", model: "claude-haiku-5-5", messageId: "msg_1"))
        #expect(tree.nodes.count == 1)
        tree.apply(TaskEvent(kind: .started, taskId: "t1", toolUseId: "toolu_A", taskType: "local_agent", depth: 1,
                             subagentType: "Explore", description: "Look around"))
        #expect(tree.nodes.count == 1)
        let node = try? #require(tree.node("t1"))
        #expect(node?.name == "Explore" && node?.subject == "Look around")
        #expect(node?.usage == usage)
        #expect(node?.activity == "Read a.ts")
        tree.apply(.assistant(blocks: [.text("more")], usage: usage, parentToolUseId: "toolu_A", model: nil, messageId: "msg_2"))
        #expect(tree.node("t1")?.usage == usage + usage)
    }

    @Test func unknownTasksAndStatusesAreTolerated() {
        var tree = AgentTree()
        tree.apply(TaskEvent(kind: .progress, taskId: "t9", description: "Running tests", toolUses: 2))
        #expect(tree.node("t9")?.activity == "Running tests")
        tree.apply(TaskEvent(kind: .updated, taskId: "t9", status: "something-new"))
        #expect(tree.node("t9")?.status == .running)
        tree.apply(TaskEvent(kind: .notification, taskId: "t9", status: "completed", summary: "All green"))
        #expect(tree.node("t9")?.status == .done)
        #expect(tree.node("t9")?.report == "All green")
    }

    @Test func anInterruptStopsForegroundAgentsOnly() {
        var tree = AgentTree()
        tree.apply(TaskEvent(kind: .started, taskId: "front", toolUseId: "a", taskType: "local_agent", depth: 1,
                             isBackgrounded: false))
        tree.apply(TaskEvent(kind: .started, taskId: "back", toolUseId: "b", taskType: "local_agent", depth: 1,
                             isBackgrounded: true))
        tree.markStopRequested("front")
        #expect(tree.node("front")?.stopRequested == true)
        let interrupted = ResultInfo(subtype: "error_during_execution", isError: true, terminalReason: "aborted_tools",
                                     sessionId: nil, usage: TokenUsage(), numTurns: nil, durationMs: nil, totalCostUsd: nil,
                                     permissionDenials: 0, resultText: nil, contextWindow: nil)
        tree.apply(.result(interrupted))
        #expect(tree.node("front")?.status == .stopped)
        #expect(tree.node("front")?.stopRequested == false)
        #expect(tree.node("back")?.status == .running)
        tree.stopRunning()
        #expect(tree.running.isEmpty)
    }

    @Test func aMessageAboutASubagentSaysWhoItIsAbout() {
        let node = SubagentNode(id: "t", kind: .agent, depth: 1, name: "Explore", subject: "Zoek de tests", startedAt: Date())
        #expect(node.messageAbout("Kijk ook in app/") == "Over de hulpagent Explore (Zoek de tests):\n\nKijk ook in app/")
        var bare = node
        bare.subject = ""
        #expect(bare.messageAbout("Stop maar") == "Over de hulpagent Explore:\n\nStop maar")
    }

    @Test func rowsNestAndLeaveOutOldFinishedAgents() throws {
        var tree = try tree("agent-tree-stop.jsonl")
        #expect(tree.rows().rows.map(\.level) == [0, 1, 1])
        #expect(tree.rows().hidden == 0)
        #expect(tree.rows(onlyRunning: true).rows.isEmpty)

        let start = Date()
        for index in 0..<7 {
            tree.apply(TaskEvent(kind: .started, taskId: "e\(index)", toolUseId: "toolu_e\(index)", taskType: "local_agent",
                                 depth: 1, subagentType: "Explore"), at: start)
            if index < 6 { tree.apply(TaskEvent(kind: .notification, taskId: "e\(index)", status: "completed"), at: start) }
        }
        // 7 finished at the top (outer and e0…e5) plus e6 that runs: the 5 latest finished stay.
        let (rows, hidden) = tree.rows(keepFinished: 5)
        #expect(hidden == 2)
        #expect(rows.map(\.node.id) == ["e1", "e2", "e3", "e4", "e5", "e6"])
        #expect(tree.rows(onlyRunning: true).rows.map(\.node.id) == ["e6"])
    }

    @Test func titlesModelsAndStates() throws {
        let tree = try tree("agent-tree-stop.jsonl")
        #expect(tree.nodes.map(\.title) == ["outer", "Achtergrond", "inner"])
        #expect(tree.nodes.map(\.role) == ["subagent", "achtergrondtaak", "subagent"])
        #expect(tree.nodes[0].modelChoice == .haiku)
        var node = tree.nodes[2]
        node.model = "sonnet"
        #expect(node.modelChoice == .sonnet)
        node.status = .running
        #expect(node.state(waiting: true) == .waiting && node.state(waiting: false) == .running)
        #expect(tree.nodes[1].state(waiting: false) == .stopped)
    }

    @Test func aSubagentTranscriptGivesItsOutput() throws {
        let url = Fixtures.cli("agent-tree-stop.subagents/agent-a8342cb56da25d891.jsonl")
        // In the main transcript sidechain lines are skipped; a subagent's own transcript has only those.
        #expect(TranscriptReader.read(url).isEmpty)
        let lines = SubagentOutput.lines(TranscriptReader.read(url, sidechain: true))
        #expect(lines.first?.kind == .tool)
        #expect(lines.first?.text.hasPrefix("Bash") == true)
        // Stopped while its command ran.
        #expect(lines.contains { $0.kind == .error && $0.text.contains("rejected") })
        // Its instructions are not output.
        #expect(!lines.contains { $0.text.contains("report its output") })

        let main = URL(fileURLWithPath: "/tmp/p/-tmp-repo/abc.jsonl")
        #expect(TranscriptReader.subagentTranscript(main: main, taskId: "a1").path == "/tmp/p/-tmp-repo/abc/subagents/agent-a1.jsonl")
    }

    @Test func longResultsShowTheirFirstLines() {
        #expect(SubagentOutput.firstLines("a\nb") == "a\nb")
        #expect(SubagentOutput.firstLines("1\n2\n3\n4\n5\n6") == "1\n2\n3\n4\n… nog 2 regels")
        #expect(SubagentOutput.lines(commandOutput: "x\ny", limit: 1).map(\.text) == ["y"])
        // A running command's file ends with a newline: no empty line after it.
        #expect(SubagentOutput.lines(commandOutput: "x\n\ny\n").map(\.text) == ["x", "", "y"])
    }

    @Test func aBackgroundCommandOfTheMainAgentKnowsItsOutputFileAtOnce() throws {
        let lines = try Fixtures.lines("background-command.jsonl")
        let result = try #require(lines.firstIndex { $0.contains(#""type":"result""#) })
        var tree = AgentTree()
        for line in lines[...result] { tree.apply(StreamEvent.decode(line).event) }
        let command = try #require(tree.nodes.first)
        #expect(tree.nodes.count == 1)
        #expect(command.kind == .command && command.parentId == nil && command.isBackground && command.isRunning)
        #expect(command.subject == "Run sleep-and-marker command in background")
        // Before the command ends: the file named in the `tool_result`, so the focus pane can show it live.
        let file = "/tmp/kestrel-probe/tasks/586ef116-c7d2-41e3-a22f-2b9375c04352/tasks/ba9nztegv.output"
        #expect(command.outputFile == file)

        for line in lines[(result + 1)...] { tree.apply(StreamEvent.decode(line).event) }
        #expect(tree.nodes.first?.status == .done)
        #expect(tree.nodes.first?.outputFile == file)
    }

    @Test func aStoppedCommandKeepsItsOutputFile() {
        var tree = AgentTree()
        tree.apply(TaskEvent(kind: .started, taskId: "b1", toolUseId: "tu1", taskType: "local_bash", isBackgrounded: true))
        tree.apply(.user(blocks: [.toolResult(toolUseId: "tu1", content: "Command running in background with ID: b1. "
                                              + "Output is being written to: /tmp/t/tasks/b1.output. You will be notified when it completes.",
                                              isError: false)], isReplay: false, parentToolUseId: nil))
        // Stopped with the process: the CLI sends an empty `output_file` (NOTES, "Achtergrondcommando's").
        tree.apply(TaskEvent(kind: .notification, taskId: "b1", status: "stopped", outputFile: ""))
        #expect(tree.node("b1")?.status == .stopped)
        #expect(tree.node("b1")?.outputFile == "/tmp/t/tasks/b1.output")
        #expect(AgentTree.outputFile(inToolResult: "klaar") == nil)
    }

    @Test func theTailOfALongOutputFileStartsAtAWholeLine() throws {
        let dir = try TempDir()
        let file = dir.url.appendingPathComponent("out.output")
        try (1...1000).map { "regel \($0)" }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let tail = try #require(SubagentOutput.tail(ofFile: file.path, bytes: 100))
        #expect(tail.hasPrefix("regel "))
        #expect(tail.hasSuffix("regel 1000"))
        #expect(tail.utf8.count <= 100)
        #expect(SubagentOutput.tail(ofFile: file.path)?.hasPrefix("regel 1\n") == true)
        #expect(SubagentOutput.tail(ofFile: dir.url.appendingPathComponent("weg").path) == nil)
    }

    @Test func taskEventsDecode() throws {
        let tasks = try Fixtures.lines("agent-tree-stop.jsonl").compactMap { line -> TaskEvent? in
            if case .task(let task) = StreamEvent.decode(line).event { return task }
            return nil
        }
        let started = tasks.filter { $0.kind == .started }
        #expect(started.map(\.depth) == [1, nil, 2])
        #expect(started.map(\.taskType) == ["local_agent", "local_bash", "local_agent"])
        #expect(started[2].parentTaskId == started[0].taskId)
        #expect(tasks.contains { $0.kind == .updated && $0.status == "killed" && $0.endTime != nil })
        #expect(tasks.contains { $0.kind == .notification && $0.status == "stopped" })
    }
}
