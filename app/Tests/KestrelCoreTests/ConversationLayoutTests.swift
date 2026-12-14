import Foundation
import Testing
@testable import KestrelCore

/// The *Claude* tab folds quiet steps, and the side column says what happened (PLAN, fase 7 herzien, task 2).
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
                                  model: "haiku", status: .done, startedAt: at(5))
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
        let haiku = ModelChoice.haiku.displayName
        #expect(history.events.map(\.text) == ["Gestart door jou", "Hulpagent Xcode nalopen (\(haiku)) klaar",
                                               "Stelt 2 vragen en wacht"])
        #expect(history.events.last?.tone == .waiting)
    }

    @Test func historyOfADelegatedAgentThatFailed() {
        let history = AgentHistory(session: session(status: .failed), delegatedBy: "Valuta", helpers: [], requests: [])
        #expect(history.events.map(\.text) == ["Opdracht van Valuta", "Fout: Build faalt"])
        #expect(history.events.map(\.tone) == [.plain, .failed])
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

/// The line under a step: what it changed, read or printed.
struct ToolOutcomeTests {
    func call(_ name: String, _ input: [String: JSONValue] = [:], result: String? = "ok", error: Bool = false) -> ToolCall {
        ToolCall(id: "1", name: name, input: .object(input), result: result, isError: error)
    }

    @Test func editsSayHowManyLinesChanged() {
        #expect(call("Edit", ["old_string": "a", "new_string": "a\nb\nc"]).outcome == "+3 −1 regels")
        let edits: JSONValue = .array([.object(["old_string": "x", "new_string": "y\nz"]),
                                       .object(["old_string": "p\nq", "new_string": ""])])
        #expect(call("MultiEdit", ["edits": edits]).outcome == "+2 −3 regels")
        #expect(call("Write", ["content": "1\n2\n3\n4"]).outcome == "4 regels")
    }

    @Test func readsAndSearchesCount() {
        #expect(call("Read", result: "1\tone\n2\ttwo\n").outcome == "2 regels gelezen")
        #expect(call("Grep", result: "a.ts\nb.ts\nc.ts").outcome == "3 treffers")
        #expect(call("Glob", result: "No files found").outcome == "niets gevonden")
    }

    @Test func commandsShowTheirLastLineAndErrorsTheirFirst() {
        #expect(call("Bash", result: "running\n\nTests: 12 passed\n").outcome == "Tests: 12 passed")
        #expect(call("Bash", result: "").outcome == "klaar, zonder uitvoer")
        #expect(call("Bash", result: "error: no cert\n** FAILED **", error: true).outcome == "error: no cert")
        #expect(call("Bash", result: nil).outcome == nil)
    }

    @Test func theProjectChatsAgentsCallNamesTheAgents() {
        let tool = "mcp__kestrel__agents"
        let two = #"{"agents": [{"name": "login", "state": "Bezig"}, {"name": "tests"}], "now": "x"}"#
        #expect(call(tool, result: two).outcome == "2 agents: login (Bezig), tests")
        #expect(call(tool, result: #"{"agents": [{"name": "a", "state": "Review"}]}"#).outcome == "1 agent: a (Review)")
        #expect(call(tool, result: "Dit project heeft geen agents.").outcome == "Dit project heeft geen agents.")
    }
}
