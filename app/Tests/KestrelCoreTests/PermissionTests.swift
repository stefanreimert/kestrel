import Foundation
import Testing
@testable import KestrelCore

/// Requests and answers of `--permission-prompt-tool stdio`, against what the real CLI sent and accepted.
@Suite struct PermissionTests {
    /// The first `can_use_tool` request in a fixture.
    func request(in fixture: String, tool: String? = nil) throws -> PermissionRequest {
        for line in try Fixtures.lines(fixture) {
            guard case .controlRequest(let id, _, let request) = StreamEvent.decode(line).event,
                  let permission = PermissionRequest(requestId: id, request: request),
                  tool == nil || permission.toolName == tool else { continue }
            return permission
        }
        throw TestError("no can_use_tool in \(fixture)")
    }

    /// The `control_response` lines Kestrel's probe sent, as JSON.
    func sentResponses(_ fixture: String) throws -> [JSONValue] {
        try Fixtures.lines(fixture.replacingOccurrences(of: ".jsonl", with: ".stdin.jsonl"))
            .compactMap(JSONValue.parse)
            .filter { $0["type"]?.string == "control_response" }
    }

    func encoded(_ requestId: String, _ decision: Decision) -> JSONValue? {
        JSONValue.parse(StdinMessage.permission(requestId, decision))
    }

    @Test func readsABashRequest() throws {
        let request = try request(in: "stdio-deny.jsonl")
        #expect(request.kind == .tool)
        #expect(request.toolName == "Bash")
        #expect(request.command == "echo hallo > a.txt")
        #expect(request.summary == "echo hallo > a.txt")
        #expect(request.description == "Write \"hallo\" to a.txt")
        #expect(request.toolUseId == "toolu_01H855j9bbEfsdhRD7DAnKqf")
        #expect(request.suggestedRules == ["Bash(echo hallo *)"])
        #expect(!request.isClassifierBlock && request.decisionReason == nil)
    }

    @Test func readsAWriteRequest() throws {
        let request = try request(in: "stdio-write.jsonl")
        #expect(request.toolName == "Write")
        #expect(request.filePath == "/tmp/kestrel-probe/ws/w.txt")
        #expect(request.suggestedRules.isEmpty)
    }

    /// An ask rule that Kestrel gave the CLI: it sends no rule for *Altijd toestaan*, so Kestrel adds the one of the tool.
    @Test func anActionOfAConnectionGetsTheRuleTheCLILeftOut() throws {
        let asked = try request(in: "project-chat-reads.jsonl", tool: "mcp__jira__create_issue")
        #expect(asked.ruleSource == "flagSettings" && asked.suggestedRules.isEmpty)
        #expect(asked.withRuleForAlways().suggestedRules == ["mcp__jira__create_issue"])
        // Kept with the request, for the card.
        let record = PendingRequest(sessionId: 1, request: asked.withRuleForAlways())
        #expect(record.request.suggestedRules == ["mcp__jira__create_issue"] && record.request.connectionName == "jira")

        var other = asked
        // What the CLI does send stays.
        other.suggestions = [PermissionUpdate.addRules(["mcp__jira__create_issue(project:KES)"]).json]
        #expect(other.withRuleForAlways() == other)
        // The user's own rule says to ask every time, and a block of auto mode is no rule.
        for source in ["userSettings", "localSettings", "projectSettings", "policySettings"] {
            other = asked
            other.ruleSource = source
            #expect(other.withRuleForAlways().suggestedRules.isEmpty)
        }
        other = asked
        other.decisionReasonType = "classifier"
        #expect(other.withRuleForAlways().suggestedRules.isEmpty)
        // A command keeps what the CLI says of it.
        let command = PermissionRequest(requestId: "r", toolName: "Bash", input: ["command": "ls"], ruleSource: "flagSettings")
        #expect(command.withRuleForAlways() == command)

        let read = PermissionRequest(requestId: "r", toolName: "ReadMcpResourceTool", input: ["server": "notes", "uri": "note://1"])
        #expect(read.withRuleForAlways().suggestedRules == ["ReadMcpResourceTool(server:notes)"])
        let list = PermissionRequest(requestId: "r", toolName: "ListMcpResourcesTool", input: [:])
        #expect(list.withRuleForAlways().suggestedRules.isEmpty)
    }

    @Test func aToolIsShownWithItsConnection() {
        func shown(_ tool: String, _ server: String?) -> String {
            PermissionRequest(requestId: "r", toolName: tool, input: [:], server: server).summary
        }
        #expect(shown("mcp__claude_ai_Example_Mail_EU__send_mail", "claude.ai Example Mail (EU)") == "Example Mail (EU) · send_mail")
        #expect(shown("mcp__claude_ai_Example_Mail__EU___send_mail", "claude.ai Example Mail (EU)") == "Example Mail (EU) · send_mail")
        #expect(shown("mcp__my__server__open_page", "my__server") == "my__server · open_page")
        #expect(shown("mcp__jira__get__all", "jira") == "jira · get__all")
        // An older CLI names no server.
        #expect(shown("mcp__jira__create_issue", nil) == "jira · create_issue")
    }

    @Test func denyMatchesWhatTheCLIAccepted() throws {
        let request = try request(in: "stdio-deny.jsonl")
        #expect(encoded(request.requestId, .deny(message: "Niet nu, dank je.")) == (try sentResponses("stdio-deny.jsonl")).first)
    }

    @Test func allowWithSessionRule() throws {
        let request = try request(in: "stdio-session-rule.jsonl")
        let decision = Decision.allow(updatedInput: request.input, updates: [.addRules(["Bash(touch *)"])])
        #expect(encoded(request.requestId, decision) == (try sentResponses("stdio-session-rule.jsonl")).first)
    }

    @Test func plainAllowHasOnlyTheBehavior() {
        #expect(Decision.allow().json == ["behavior": "allow"])
    }

    @Test func answersAQuestion() throws {
        let request = try request(in: "stdio-ask.jsonl")
        #expect(request.kind == .question)
        let question = try #require(request.questions.first)
        #expect(question.question == "Welke kleur wil je?")
        #expect(question.header == "Kleur")
        #expect(question.options.map(\.label) == ["Rood", "Blauw"])
        #expect(question.options.first?.description == "Kies de kleur rood")
        #expect(!question.multiSelect)
        #expect(request.suggestions.isEmpty)
        #expect(encoded(request.requestId, request.answering([question.question: "blauw"]))
                == (try sentResponses("stdio-ask.jsonl")).first)
    }

    @Test func answersAMultipleChoiceQuestion() throws {
        let request = try request(in: "stdio-ask-multi.jsonl")
        let question = try #require(request.questions.first)
        #expect(question.multiSelect)
        let answer = Question.join(["appel", " kiwi ", ""])
        #expect(answer == "appel, kiwi")
        #expect(encoded(request.requestId, request.answering([question.question: answer]))
                == (try sentResponses("stdio-ask-multi.jsonl")).first)
    }

    /// Only `allow` with the plan as input: no mode (spec, *Plan-akkoord in auto mode*).
    @Test func approvesAPlanWithoutAMode() throws {
        let request = try request(in: "stdio-plan-setmode.jsonl", tool: "ExitPlanMode")
        #expect(request.kind == .plan)
        #expect(request.plan?.contains("plan.txt") == true)
        let response = try #require(encoded(request.requestId, request.approvingPlan())?["response"]?["response"])
        #expect(response["behavior"]?.string == "allow")
        #expect(response["updatedInput"] == request.input)
        #expect(response["updatedPermissions"] == nil)
    }

    @Test func readsWhyAutoModeAsks() throws {
        let json = try #require(JSONValue.parse(#"{"subtype":"can_use_tool","tool_name":"mcp__kestrel__stop_agent","input":{},"decision_reason_type":"classifier","decision_reason":"3 consecutive actions were blocked."}"#))
        let request = try #require(PermissionRequest(requestId: "r1", request: json))
        #expect(request.isClassifierBlock && request.decisionReason == "3 consecutive actions were blocked.")
        let record = PendingRequest(sessionId: 1, request: request)
        #expect(record.reason == "3 consecutive actions were blocked.")
        #expect(record.request.isClassifierBlock)
        #expect(PendingRequest(sessionId: 1, request: try self.request(in: "stdio-deny.jsonl")).reason == nil)
    }

    @Test func readsABlockOfAutoMode() throws {
        let line = #"{"type":"system","subtype":"permission_denied","tool_name":"Bash","tool_use_id":"t1","decision_reason_type":"classifier","decision_reason":"[Undermining Oversight]","message":"Denied.","session_id":"s"}"#
        #expect(StreamEvent.decode(line).event == .permissionDenied(PermissionDenial(
            toolName: "Bash", toolUseId: "t1", reasonType: "classifier", reason: "[Undermining Oversight]", message: "Denied.")))
        // Without a tool call it was about, the tool's name.
        var conversation = Conversation()
        conversation.apply(StreamEvent.decode(line).event)
        #expect(conversation.items.map(\.kind) == [.notice(.blocked(action: "Bash", reason: "[Undermining Oversight]"))])
    }

    @Test func cancelRequestIsDecoded() throws {
        let request = try request(in: "stdio-interrupt-pending.jsonl")
        let cancels = try Fixtures.lines("stdio-interrupt-pending.jsonl").compactMap { line -> String? in
            if case .controlCancel(let id) = StreamEvent.decode(line).event { return id }
            return nil
        }
        #expect(cancels == [request.requestId])
    }

    @Test func rulesRoundTrip() {
        for rule in ["Bash(npm test *)", "Write", "Bash(git status:*)", "WebFetch(domain:example.com)"] {
            #expect(PermissionRule.string(from: PermissionRule.json(from: rule)) == rule)
        }
        #expect(PermissionRule.json(from: "Bash(echo hallo *)") == ["toolName": "Bash", "ruleContent": "echo hallo *"])
        #expect(PermissionRule.string(from: ["ruleContent": "x"]) == nil)
    }

    @Test func otherControlRequestsAreNoPermissionRequests() {
        #expect(PermissionRequest(requestId: "1", request: ["subtype": "hook_callback"]) == nil)
        #expect(PermissionRequest(requestId: "1", request: ["subtype": "can_use_tool"]) == nil)
    }
}

@Suite struct AnsweredQuestionTests {
    func calls(in fixture: String) throws -> [ToolCall] {
        var conversation = Conversation()
        for line in try Fixtures.lines(fixture) {
            conversation.apply(StreamEvent.decode(line).event)
        }
        return conversation.items.compactMap { if case .tool(let call) = $0.kind { call } else { nil } }
    }

    @Test func readsTheAnswerFromTheToolResult() throws {
        let call = try #require(try calls(in: "stdio-ask.jsonl").first { $0.name == "AskUserQuestion" })
        let answers = call.answeredQuestions
        #expect(answers.count == 1)
        #expect(answers.first?.question == "Welke kleur wil je?")
        #expect(answers.first?.answer == "blauw")
    }

    @Test func severalChoicesStayOneAnswer() throws {
        let call = try #require(try calls(in: "stdio-ask-multi.jsonl").first { $0.name == "AskUserQuestion" })
        #expect(call.answeredQuestions.map(\.answer) == ["appel, kiwi"])
    }

    @Test func otherToolsHaveNoAnswers() {
        let call = ToolCall(id: "t", name: "Bash", input: ["command": "ls"], result: "\"a\"=\"b\"")
        #expect(call.answeredQuestions.isEmpty)
    }
}
