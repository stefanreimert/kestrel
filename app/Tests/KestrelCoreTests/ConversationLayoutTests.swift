import Foundation
import Testing
@testable import KestrelCore

/// The *Claude* tab folds quiet steps, and the side column says what happened (Besluiten, *Tijdlijn bij elke agent*).
struct ConversationLayoutTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    func tool(_ id: Int, _ name: String, result: String? = "ok", error: Bool = false) -> ConversationItem {
        ConversationItem(id: id, kind: .tool(ToolCall(id: "t\(id)", name: name, input: .object([:]), result: result,
                                                       isError: error)))
    }

    func text(_ id: Int, _ text: String) -> ConversationItem {
        ConversationItem(id: id, kind: .assistant(text))
    }

    func shape(_ blocks: [ConversationBlock]) -> [String] {
        blocks.map { block in
            switch block {
            case .folded(let calls, _): "⋯ " + ConversationLayout.names(calls)
            case .tasks(let list, _, _): "☐ " + list.map(\.subject).joined(separator: ", ")
            case .item(let item):
                switch item.kind {
                case .tool(let call): call.name
                case .assistant(let text): text
                default: "?"
                }
            }
        }
    }

    @Test func quietStepsInARowFold() {
        let items = [tool(1, "Read"), tool(2, "Grep"), tool(3, "Read"), text(4, "Drie stukken."),
                     tool(5, "Edit"), tool(6, "Read"), tool(7, "Bash"), tool(8, "Glob"), tool(9, "WebFetch")]
        #expect(shape(ConversationLayout.blocks(items)) == [
            "⋯ Read, Grep, Read", "Drie stukken.", "Edit", "Read", "Bash", "⋯ Glob, WebFetch",
        ])
        #expect(ConversationLayout.blocks(items).first?.id == "folded-1")
    }

    @Test func aRunningOrFailedStepStaysInView() {
        let items = [tool(1, "Read"), tool(2, "Grep", result: nil), tool(3, "Read"), tool(4, "Grep", error: true),
                     tool(5, "Read")]
        #expect(shape(ConversationLayout.blocks(items)) == ["Read", "Grep", "Read", "Grep", "Read"])
    }

    @Test func aFoldedRunSaysWhatItDidInWords() {
        let calls = ["Read", "Grep", "Read", "Glob", "TaskList", "WebFetch"].enumerated().map { index, name in
            ToolCall(id: "t\(index)", name: name, input: .object([:]), result: "ok")
        }
        #expect(ConversationLayout.summary(calls) == "2 bestanden gelezen, 2 keer gezocht, takenlijst bekeken, 1 pagina opgehaald")
    }

    func task(_ id: Int, _ name: String, _ input: [String: JSONValue], result: String = "ok") -> ConversationItem {
        ConversationItem(id: id, kind: .tool(ToolCall(id: "t\(id)", name: name, input: .object(input), result: result)))
    }

    @Test func stepsThatChangeTheTaskListShowTheList() {
        let items = [text(1, "Eerst de lijst."),
                     task(2, "TaskCreate", ["subject": "Omzetten"], result: "Task #1 created successfully: Omzetten"),
                     task(3, "TaskCreate", ["subject": "Testen"], result: "Task #2 created successfully: Testen"),
                     tool(4, "Bash"),
                     task(5, "TaskUpdate", ["taskId": "1", "status": "completed"]),
                     tool(6, "Read"), tool(7, "Grep")]
        let blocks = ConversationLayout.blocks(items)
        #expect(shape(blocks) == ["Eerst de lijst.", "☐ Omzetten, Testen", "Bash", "☐ Omzetten, Testen", "⋯ Read, Grep"])
        guard case .tasks(let list, let calls, _) = blocks[3] else { Issue.record("no task list"); return }
        #expect(list.map(\.status) == [.completed, .pending])
        #expect(calls.map(\.name) == ["TaskUpdate"])
        #expect(blocks[1].id == "tasks-2")
    }

    @Test func taskStepsWithoutAListFold() {
        let items = [task(1, "TaskUpdate", ["taskId": "9", "status": "completed"]), tool(2, "Bash")]
        #expect(shape(ConversationLayout.blocks(items)) == ["⋯ TaskUpdate", "Bash"])
    }

    @Test func manyNamesAreShortened() {
        let calls = (1...7).map { ToolCall(id: "\($0)", name: $0 % 2 == 0 ? "Grep" : "Read", input: .object([:])) }
        #expect(ConversationLayout.names(calls) == "Read, Grep, Read, Grep en nog 3")
    }

    // MARK: Wat er gebeurde

    func session(status: SessionStatus) -> Session {
        var session = Session(id: 1, worktreeId: 1, title: "Fix", model: .sonnet, permissionMode: .default,
                              status: status, startedAt: at(0), lastActivityAt: at(20))
        session.lastError = "Build faalt\nmeer"
        return session
    }

    @Test func historySaysWhoStartedItItsHelpersAndWhatItAsks() {
        var helper = SubagentNode(id: "a", kind: .agent, depth: 1, name: "Explore", subject: "Xcode nalopen",
                                  model: "claude-haiku-5-5", status: .done, startedAt: at(5))
        helper.endedAt = at(7)
        let nested = SubagentNode(id: "b", kind: .agent, parentId: "a", depth: 2, name: "Explore", subject: "Diep",
                                  startedAt: at(6))
        let input: JSONValue = .object(["questions": .array([
            .object(["question": .string("Welke?"), "options": .array([])]),
            .object(["question": .string("Hoe?"), "options": .array([])]),
        ])])
        let request = PendingRequest(sessionId: 1, request: PermissionRequest(requestId: "r", toolName: "AskUserQuestion",
                                                                            input: input), createdAt: at(9))
        let history = AgentHistory(session: session(status: .waiting), delegatedBy: nil, helpers: [helper, nested],
                                   requests: [request])
        #expect(history.events.map(\.text) == ["Gestart door jou", "Hulpagent Xcode nalopen (Haiku 5.5) klaar",
                                               "Stelt 2 vragen en wacht"])
        #expect(history.events.last?.tone == .waiting)
    }

    @Test func historyOfADelegatedAgentThatFailed() {
        let history = AgentHistory(session: session(status: .failed), delegatedBy: "Valuta", helpers: [], requests: [])
        #expect(history.events.map(\.text) == ["Opdracht van Valuta", "Fout: Build faalt"])
        #expect(history.events.map(\.tone) == [.plain, .failed])
    }

    /// Work that was cut short is not told as done, nor is a helper that failed or stopped.
    @Test func historyOfWorkThatWasCutShort() {
        for status in [SessionStatus.review, .idle] {
            var interrupted = session(status: status)
            interrupted.cutShort = .user
            let history = AgentHistory(session: interrupted, delegatedBy: "Valuta", helpers: [], requests: [], handover: .delegated)
            #expect(history.events.last?.text == "Onderbroken, nog niet af" && history.events.last?.tone == .plain)
        }
        let helpers = [SubagentNode.Status.failed, .stopped].map {
            SubagentNode(id: "\($0)", kind: .agent, depth: 1, name: "Explore", subject: "Zoeken", status: $0, startedAt: at(1))
        }
        #expect(AgentHistory(session: session(status: .running), delegatedBy: nil, helpers: helpers, requests: [])
            .events.dropFirst().map(\.text) == ["Hulpagent Zoeken mislukt", "Hulpagent Zoeken gestopt"])
    }

    @Test func historyKeepsTheStartAndTheLatest() {
        let helpers = (1...10).map {
            SubagentNode(id: "h\($0)", kind: .agent, depth: 1, name: "Explore", subject: "Stap \($0)", startedAt: at(Double($0)))
        }
        let history = AgentHistory(session: session(status: .running), delegatedBy: nil, helpers: helpers, requests: [],
                                   limit: 4)
        #expect(history.events.map(\.text) == ["Gestart door jou", "Hulpagent Stap 8 gestart", "Hulpagent Stap 9 gestart",
                                               "Hulpagent Stap 10 gestart"])
    }
}

/// What the *Claude* tab shows under a step, as the CLI does: the change, what was printed, or how much was read.
struct StepOutputTests {
    func call(_ name: String, _ input: [String: JSONValue] = [:], result: String? = "ok", error: Bool = false,
              details: ToolDetails? = nil) -> ToolCall {
        ToolCall(id: "1", name: name, input: .object(input), result: result, isError: error, details: details)
    }

    /// The `tool_use_result` of an edit, as `claude` 2.1.332 sends it (NOTES, "Gegevens bij een toolresultaat").
    let editDetails = ToolDetails(JSONValue.parse(#"""
        {"filePath": "/w/app.js", "oldString": "old", "newString": "new", "originalFile": "…",
         "structuredPatch": [{"oldStart": 1, "oldLines": 5, "newStart": 1, "newLines": 5,
           "lines": [" line one", " line two", "-const word = \"old\"", "+const word = \"new\"", " line four"]}],
         "userModified": false, "replaceAll": false}
        """#))

    @Test func anEditShowsItsChangeWithLineNumbers() throws {
        let output = try #require(call("Edit", ["old_string": "old", "new_string": "new"], details: editDetails).output)
        #expect(output.summary == "1 regel erbij, 1 eraf")
        let lines = try #require(output.hunks.first).lines
        #expect(lines.map(\.kind) == [.context, .context, .removed, .added, .context])
        #expect(lines.map(\.number) == [1, 2, 3, 3, 4])
        #expect(lines[2].text == #"const word = "old""#)
    }

    @Test func anEditWithoutAPatchShowsWhatItReplaced() throws {
        let output = try #require(call("Edit", ["old_string": "a", "new_string": "a\nb\nc"]).output)
        #expect(output.summary == "3 regels erbij, 1 eraf")
        #expect(output.hunks.first?.lines.map(\.kind) == [.removed, .added, .added, .added])
        #expect(output.hunks.first?.lines.first?.number == nil)
        let edits: JSONValue = .array([.object(["old_string": "x", "new_string": "y\nz"]),
                                       .object(["old_string": "p\nq", "new_string": ""])])
        #expect(call("MultiEdit", ["edits": edits]).output?.summary == "2 regels erbij, 3 eraf")
        #expect(call("MultiEdit", ["edits": edits]).output?.hunks.count == 2)
    }

    @Test func aNewFileShowsWhatWasWritten() throws {
        let created = ToolDetails(JSONValue.parse(#"{"type": "create", "filePath": "/w/n.txt", "content": "x", "structuredPatch": []}"#))
        #expect(created?.createdFile == true)
        let output = try #require(call("Write", ["content": "hello\nworld\n"], details: created).output)
        #expect(output.summary == "2 regels geschreven")
        #expect(output.lines == ["hello", "world"])
        #expect(call("Write", ["content": "1"]).output?.summary == "1 regel geschreven")
    }

    @Test func aWriteOverAFileShowsItsChange() {
        let updated = ToolDetails(JSONValue.parse(#"{"type": "update", "structuredPatch": [{"oldStart": 4, "newStart": 4, "lines": ["-a", "-b"]}]}"#))
        let output = call("Write", ["content": ""], details: updated).output
        #expect(output?.summary == "2 regels eraf")
        #expect(output?.hunks.first?.lines.map(\.number) == [4, 5])
    }

    @Test func readsAndSearchesCount() {
        #expect(call("Read", result: "1\tone\n2\ttwo\n").output?.summary == "2 regels gelezen")
        #expect(call("Grep", result: "a.ts\nb.ts\nc.ts").output?.summary == "3 treffers")
        #expect(call("Glob", result: "No files found").output?.summary == "niets gevonden")
    }

    @Test func commandsShowWhatTheyPrinted() {
        let output = call("Bash", result: "\n  \n> test\n\n✓ 12 passed\n\n").output
        #expect(output?.lines == ["> test", "", "✓ 12 passed"])
        #expect(output?.summary == nil)
        #expect(call("Bash", result: "").output?.summary == "klaar, zonder uitvoer")
        #expect(call("Bash", result: nil).output == nil)
        let long = (1...500).map(String.init).joined(separator: "\n")
        #expect(call("Bash", result: long).output?.lines.count == StepOutput.keptLines)
        #expect(call("Bash", result: long).output?.omitted == 100)
    }

    @Test func errorsShowTheirLines() {
        let output = call("Bash", result: "error: no cert\n** FAILED **", error: true).output
        #expect(output?.isError == true)
        #expect(output?.lines == ["error: no cert", "** FAILED **"])
    }

    @Test func theProjectChatsAgentsCallNamesTheAgents() {
        let tool = "mcp__kestrel__agents"
        let two = #"{"agents": [{"name": "login", "state": "Bezig"}, {"name": "tests"}], "now": "x"}"#
        #expect(call(tool, result: two).output?.summary == "2 agents: login (Bezig), tests")
        #expect(call(tool, result: #"{"agents": [{"name": "a", "state": "Review"}]}"#).output?.summary == "1 agent: a (Review)")
        #expect(call(tool, result: "Dit project heeft geen agents.").output?.summary == "Dit project heeft geen agents.")
    }

    @Test func stepsUseTheNamesOfTheCLI() {
        #expect(call("Edit").displayName == "Update")
        #expect(call("Grep").displayName == "Search")
        #expect(call("Bash").displayName == "Bash")
        #expect(call("mcp__kestrel__agents").displayName == "agents")
        let grep = call("Grep", ["pattern": "useHistory", "path": "/w/tree/src"])
        #expect(grep.arguments(relativeTo: "/w/tree") == #"pattern: "useHistory", path: "src""#)
        #expect(call("Read", ["file_path": "/w/tree/src/a.ts"]).arguments(relativeTo: "/w/tree/") == "src/a.ts")
    }

    @Test func detailsWithNothingToShowAreLeftOut() {
        #expect(ToolDetails(JSONValue.parse(#"{"stdout": "x", "stderr": ""}"#)) == nil)
        #expect(ToolDetails(.string("Error: blocked")) == nil)
        #expect(ToolDetails(nil) == nil)
    }
}

/// The details come along with a tool result, live and from a transcript, but only when a message has one result.
struct ToolDetailsInConversationTests {
    let use = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"Edit","input":{"old_string":"a","new_string":"b"}}]}}"#
    let result = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"updated"}]},"tool_use_result":{"structuredPatch":[{"oldStart":7,"newStart":7,"lines":["-a","+b"]}]}}"#

    func editCall(_ conversation: Conversation) -> ToolCall? {
        conversation.items.compactMap { if case .tool(let call) = $0.kind { call } else { nil } }.first
    }

    @Test func liveEvents() {
        var conversation = Conversation()
        conversation.apply(StreamEvent.decode(use).event)
        conversation.apply(StreamEvent.decode(result).event)
        #expect(editCall(conversation)?.output?.hunks.first?.lines.map(\.number) == [7, 7])
    }

    @Test func transcript() {
        let lines = [use, result.replacingOccurrences(of: "tool_use_result", with: "toolUseResult")]
        let conversation = Conversation.from(transcript: TranscriptReader.parse(lines))
        #expect(editCall(conversation)?.details?.hunks.count == 1)
    }

    @Test func twoResultsInOneMessageGetNoDetails() {
        let two = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":"a"},{"type":"tool_result","tool_use_id":"t2","content":"b"}]},"tool_use_result":{"structuredPatch":[{"oldStart":1,"newStart":1,"lines":["+x"]}]}}"#
        var conversation = Conversation()
        conversation.apply(StreamEvent.decode(use).event)
        conversation.apply(StreamEvent.decode(two).event)
        #expect(editCall(conversation)?.details == nil)
        #expect(editCall(conversation)?.output?.hunks.first?.lines.map(\.kind) == [.removed, .added])
    }
}
