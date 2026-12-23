import Foundation
import Testing
@testable import KestrelCore

/// An MCP server that asks the user something (Besluiten, *Vraag van een MCP-server*).
@Suite struct ServerQuestionTests {
    /// As recorded from CLI 2.1.352.
    static let form = #"""
        {"subtype":"elicitation","mcp_server_name":"browser","message":"Which page?","mode":"form","requested_schema":{"type":"object","properties":{"page":{"type":"string","title":"Page","description":"The name","minLength":1},"count":{"type":"integer","minimum":1,"maximum":9,"default":2},"draft":{"type":"boolean","default":true},"size":{"type":"string","enum":["s","m"],"enumNames":["Small","Medium"]}},"required":["page"]},"property_order":["page","count","draft","size"]}
        """#
    static let web = #"""
        {"subtype":"elicitation","mcp_server_name":"browser","message":"Approve this in your browser","mode":"url","url":"https://example.com/approve?id=1","elicitation_id":"el-1"}
        """#

    func question(_ json: String) throws -> ServerQuestion {
        let request = try #require(JSONValue.parse(json))
        return try #require(ServerQuestion(request))
    }

    /// A form with one field.
    func field(_ schema: String, required: Bool = true) throws -> ServerForm {
        ServerForm(try question("""
            {"subtype":"elicitation","message":"?","mode":"form","requested_schema":{"properties":{"a":\(schema)},"required":\(required ? #"["a"]"# : "[]")}}
            """))
    }

    func problem(_ schema: String, _ text: String) throws -> String? {
        var form = try field(schema)
        form.items[0].text = text
        #expect(form.isComplete == (form.items[0].problem == nil))
        return form.items[0].problem
    }

    // MARK: Reading

    @Test func readsTheFieldsInTheirOrder() throws {
        let question = try question(Self.form)
        #expect(question.message == "Which page?" && question.address == nil && question.page == nil)
        #expect(question.fields.map(\.title) == ["Page", "count", "draft", "size"])
        #expect(question.fields.map(\.kind) == [.text, .number(whole: true), .yesNo, .choice])
        #expect(question.fields.map(\.isRequired) == [true, false, false, false])
        #expect(question.fields[0].details == "The name")
        #expect(question.fields[1].minimum == 1 && question.fields[1].maximum == 9)
        #expect(question.fields[3].options.map(\.label) == ["Small", "Medium"])
        #expect(question.fields[3].options.map(\.value) == ["s", "m"])
    }

    @Test func readsEveryKindOfChoice() throws {
        let one = try field(#"{"type":"string","oneOf":[{"const":"r","title":"Rood"},{"const":"b"}]}"#).items[0].field
        #expect(one.kind == .choice && one.options.map(\.label) == ["Rood", "b"])
        let plain = try field(#"{"type":"array","items":{"type":"string","enum":["x","y"]},"minItems":1,"maxItems":1}"#).items[0].field
        #expect(plain.kind == .choices && plain.options.map(\.value) == ["x", "y"])
        let titled = try field(#"{"type":"array","items":{"anyOf":[{"const":"x","title":"Een"}]}}"#).items[0].field
        #expect(titled.kind == .choices && titled.options.map(\.label) == ["Een"])
        // What Kestrel does not know is a field to type in.
        #expect(try field(#"{"type":"object"}"#).items[0].field.kind == .text)
        #expect(try field("7").items[0].field.kind == .text)
    }

    @Test func opensOnlyARealWebPage() throws {
        #expect(try question(Self.web).page?.host() == "example.com")
        for address in ["file:///etc/passwd", "kestrel://x", "http://example.com/", "javascript:alert(1)"] {
            let question = try question(#"{"subtype":"elicitation","message":"?","mode":"url","url":"\#(address)"}"#)
            #expect(question.address == address && question.page == nil)
        }
        #expect(try question(#"{"subtype":"elicitation","message":"?","mode":"url","url":"http://localhost:3000/ok"}"#).page != nil)
    }

    @Test func leavesWhatItDoesNotKnow() throws {
        for json in [#"{"subtype":"elicitation","message":"?","mode":"voice"}"#, #"{"subtype":"elicitation","message":"?","mode":"url"}"#,
                     #"{"subtype":"elicitation","mode":"form"}"#, #"{"subtype":"can_use_tool","message":"?"}"#] {
            #expect(ServerQuestion(try #require(JSONValue.parse(json))) == nil)
        }
        // Older servers give no mode: a form. Without fields the server wants a yes.
        let form = ServerForm(try question(#"{"subtype":"elicitation","message":"Sure?"}"#))
        #expect(form.items.isEmpty && form.isComplete && form.content == [:])
    }

    // MARK: Filling in

    @Test func sendsWhatIsFilledIn() throws {
        var form = ServerForm(try question(Self.form))
        #expect(!form.isComplete)
        form.items[0].text = "  Home "
        #expect(form.isComplete)
        // The server's own values, without the choice nobody made.
        #expect(form.content == ["page": "Home", "count": 2, "draft": true])
        form.items[1].text = "3"
        form.items[2].isOn = false
        form.items[3].chosen = ["m"]
        #expect(form.content == ["page": "Home", "count": 3, "draft": false, "size": "m"])
        form.items[1].text = ""
        #expect(form.content["count"] == nil && form.isComplete)
        form.items[1].text = "12"
        #expect(!form.isComplete)
    }

    @Test func saysWhatIsNotRight() throws {
        #expect(try problem(#"{"type":"integer"}"#, "2,5") == "Vul een heel getal in.")
        #expect(try problem(#"{"type":"number"}"#, "2,5") == nil)
        #expect(try problem(#"{"type":"number"}"#, "twee") == "Vul een getal in.")
        #expect(try problem(#"{"type":"number","minimum":0.5}"#, "0") == "Minstens 0.5.")
        #expect(try problem(#"{"type":"integer","maximum":9}"#, "10") == "Hooguit 9.")
        #expect(try problem(#"{"type":"string","minLength":3}"#, "ab") == "Minstens 3 tekens.")
        #expect(try problem(#"{"type":"string","maxLength":3}"#, "abcd") == "Hooguit 3 tekens.")
        #expect(try problem(#"{"type":"string","format":"email"}"#, "naam") == "Vul een e-mailadres in.")
        #expect(try problem(#"{"type":"string","format":"email"}"#, "naam@example.com") == nil)
        #expect(try problem(#"{"type":"string","format":"uri"}"#, "example.com") != nil)
        #expect(try problem(#"{"type":"string","format":"uri"}"#, "https://example.com") == nil)
        #expect(try problem(#"{"type":"string","format":"date"}"#, "24-12-2026") != nil)
        #expect(try problem(#"{"type":"string","format":"date"}"#, "2026-02-30") != nil)
        #expect(try problem(#"{"type":"string","format":"date"}"#, "2026-12-24") == nil)
        #expect(try problem(#"{"type":"string","format":"date-time"}"#, "morgen") != nil)
    }

    @Test func aMomentIsOnThisMacsClock() throws {
        var form = try field(#"{"type":"string","format":"date-time"}"#)
        form.items[0].text = "2026-12-24T09:30:00Z"
        #expect(form.content["a"] == "2026-12-24T09:30:00Z")
        form.items[0].text = "2026-12-24 09:30"
        let sent = try #require(form.content["a"]?.string.flatMap { ISO8601DateFormatter().date(from: $0) })
        #expect(Calendar.current.dateComponents([.day, .hour, .minute], from: sent) == DateComponents(day: 24, hour: 9, minute: 30))
    }

    @Test func severalChoicesKeepTheirOrderAndLimits() throws {
        var form = try field(#"{"type":"array","items":{"enum":["x","y","z"]},"default":["z","?"],"maxItems":2}"#)
        #expect(form.content == ["a": ["z"]])
        form.items[0].chosen.insert("x")
        #expect(form.content == ["a": ["x", "z"]] && form.isComplete)
        form.items[0].chosen.insert("y")
        #expect(form.items[0].problem == "Kies er hooguit 2." && !form.isComplete)
        form.items[0].chosen = []
        #expect(form.content == [:] && !form.isComplete)
    }

    @Test func answersAsTheCLIWantsIt() throws {
        #expect(JSONValue.parse(StdinMessage.serverReply("r1", .accept(["page": "Home"]))) == [
            "type": "control_response",
            "response": ["subtype": "success", "request_id": "r1", "response": ["action": "accept", "content": ["page": "Home"]]],
        ])
        #expect(ServerQuestion.Reply.accept(nil).json == ["action": "accept"])
        #expect(ServerQuestion.Reply.decline.json == ["action": "decline"])
    }
}

/// The same question in a session: it waits for the user like a question of Claude.
@MainActor
@Suite struct ServerQuestionFlowTests {
    /// A session whose first turn starts with these lines.
    func harness(_ lines: [String]) async throws -> (h: SessionHarness, id: Int64) {
        let recorded = try Fixtures.lines("basic-two-turns.jsonl")
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let fixture = try h.fixture("turn.jsonl", [recorded.first { $0.contains(#""subtype":"init""#) }!] + lines
                                + [recorded.first { $0.contains(#""type":"result""#) }!])
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.restart()
        h.manager.reload()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        return (h, id)
    }

    func asks(_ id: String, _ request: String, waits: Bool = true) -> String {
        #"{"type":"control_request","request_id":"\#(id)","request":\#(request)\#(waits ? "" : #","fake_next_too":true"#)}"#
    }

    func reply(_ h: SessionHarness) -> JSONValue? {
        h.sentLines.compactMap { JSONValue.parse(String($0.dropFirst(3)))?["response"] }
            .first { $0["request_id"]?.string == "q1" }?["response"]
    }

    @Test func waitsForYouAndKeepsTheAnswerToItself() async throws {
        let (h, id) = try await harness([asks("q1", ServerQuestionTests.form)])
        var events: [Attention] = []
        h.manager.onAttention = { events.append($0) }
        try await h.wait("the question") { h.manager.openRequests.count == 1 }
        let record = h.manager.openRequests[0], question = try #require(record.request.serverQuestion)
        #expect(h.status(id) == .waiting && events == [.request(sessionId: id, requestId: record.id!)])
        #expect(record.kind == .question && record.server == "browser" && !record.isAnsweredInMessageField)
        #expect(record.request.wantsTo == "heeft een vraag van browser" && record.request.summary == "Which page?")
        #expect(WaitingItem.ask(record).kind == .question && WaitingItem.ask(record).detail == "Which page?")

        var form = ServerForm(question)
        form.items[0].text = "Geheime pagina"
        #expect(h.manager.answer(record.id!, .accept(form.content)))
        try await h.wait("the end of the turn") { h.status(id) == .idle }
        #expect(reply(h) == ["action": "accept", "content": ["page": "Geheime pagina", "count": 2, "draft": true]])
        // What you filled in is for the server: Kestrel only keeps that you answered.
        let kept = try #require(try h.database.pendingRequests(sessionId: id).first)
        #expect(kept.state == .answered && kept.answer == "Beantwoord" && !kept.input.contains("Geheime"))
        let log = try #require(h.manager.runtime(id)?.log.entries)
        #expect(log.contains { $0.summary == "elicitation · Beantwoord" })
        #expect(!log.contains { ($0.summary + ($0.json?.compactText ?? "")).contains("Geheime") })
        #expect(!h.manager.answer(record.id!, .decline))
        await h.manager.shutdown()
    }

    @Test func aPageThatYouVisited() async throws {
        let (h, id) = try await harness([asks("q1", ServerQuestionTests.web)])
        try await h.wait("the question") { h.manager.openRequests.count == 1 }
        #expect(h.manager.answer(h.manager.openRequests[0].id!, .accept(nil)))
        try await h.wait("the end of the turn") { h.status(id) == .idle }
        #expect(reply(h) == ["action": "accept"])
        // What comes after the page itself can be a one-time code.
        let kept = try #require(try h.database.pendingRequests(sessionId: id).first?.request.serverQuestion)
        #expect(kept.address == "https://example.com/approve" && kept.message == "Approve this in your browser")
        await h.manager.shutdown()
    }

    /// Kestrel stopped while the question was open.
    @Test func aPageThatNobodyVisitedIsForgottenToo() async throws {
        let (h, id) = try await harness([asks("q1", ServerQuestionTests.web)])
        try await h.wait("the question") { h.manager.openRequests.count == 1 }
        #expect(try h.database.pendingRequests(sessionId: id).first?.input.contains("?id=1") == true)
        #expect(try h.database.expireOpenRequests() == 1)
        let kept = try #require(try h.database.pendingRequests(sessionId: id).first)
        #expect(kept.state == .expired && kept.request.serverQuestion?.address == "https://example.com/approve")
        await h.manager.shutdown()
    }

    /// Whoever refuses a request without knowing whose it is, still gives the server an answer it understands.
    @Test func refusingIsDeclining() async throws {
        let (h, id) = try await harness([asks("q1", ServerQuestionTests.form)])
        try await h.wait("the question") { h.manager.openRequests.count == 1 }
        #expect(h.manager.answer(h.manager.openRequests[0].id!, .deny(message: "Nee")))
        try await h.wait("the end of the turn") { h.status(id) == .idle }
        #expect(reply(h) == ["action": "decline"])
        #expect(try h.database.pendingRequests(sessionId: id).first?.answer == "Niet beantwoord")
        await h.manager.shutdown()
    }

    @Test func aQuestionTheServerTakesBackExpires() async throws {
        let (h, id) = try await harness([asks("q1", ServerQuestionTests.form, waits: false),
                                         #"{"type":"control_cancel_request","request_id":"q1"}"#,
                                         asks("q2", ServerQuestionTests.web)])
        try await h.wait("the second question") { h.manager.openRequests.first?.requestId == "q2" }
        let kept = try h.database.pendingRequests(sessionId: id)
        #expect(kept.map(\.state) == [.expired, .open] && h.manager.openRequests.count == 1)
        await h.manager.shutdown()
    }
}

/// What a tool shows (Besluiten, *Beelden van een tool*).
@Suite struct ToolImageTests {
    static let picture = TestImages.make(width: 40, height: 20)

    func result(_ id: String, _ content: String) -> String {
        #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"\#(id)","content":[\#(content)]}]}}"#
    }

    func call(_ id: String, _ name: String) -> String {
        #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","id":"\#(id)","name":"\#(name)","input":{}}]}}"#
    }

    var image: String {
        #"{"type":"image","source":{"type":"base64","media_type":"image/png","data":"\#(Self.picture.base64EncodedString())"}}"#
    }

    func calls(_ conversation: Conversation) -> [ToolCall] { conversation.items.compactMap(\.toolCall) }

    @Test func aStepKeepsItsScreenshot() throws {
        let lines = [call("t1", "mcp__browser__screenshot"), result("t1", #"{"type":"text","text":"The page"},"# + image),
                     call("t2", "mcp__browser__screenshot"), result("t2", image)]
        var live = Conversation()
        for line in lines { live.apply(StreamEvent.decode(line).event) }
        // The same from the transcript.
        for conversation in [live, Conversation.from(transcript: TranscriptReader.parse(lines))] {
            let calls = calls(conversation)
            #expect(calls.map(\.images.count) == [1, 1] && calls.map(\.imageCount) == [1, 1])
            #expect(calls[0].images[0].data == Self.picture && calls[0].images[0].pixelWidth == 40)
            #expect(calls[0].result == "The page" && calls[0].output?.summary == "The page")
            #expect(calls[1].result == "" && calls[1].isFinished && calls[1].output?.summary == "1 afbeelding")
        }
    }

    @Test func aFileWithAnImageIsNotFoldedAway() throws {
        var conversation = Conversation()
        for number in 1...3 {
            conversation.apply(StreamEvent.decode(call("t\(number)", "Read")).event)
            conversation.apply(StreamEvent.decode(result("t\(number)", number == 3 ? image : #"{"type":"text","text":"a"}"#)).event)
        }
        #expect(ConversationLayout.blocks(conversation.items).map(\.id) == ["folded-0", "item-2"])
        #expect(calls(conversation).last?.output?.summary == "1 afbeelding")
    }

    @Test func onlyTheLatestScreenshotsStayInMemory() throws {
        var conversation = Conversation()
        for number in 0...Conversation.keptImageSteps {
            conversation.apply(StreamEvent.decode(call("t\(number)", "mcp__browser__screenshot")).event)
            conversation.apply(StreamEvent.decode(result("t\(number)", image)).event)
        }
        let calls = calls(conversation)
        #expect(calls[0].images.isEmpty && calls[0].imageCount == 1 && calls[0].output?.summary == "1 afbeelding")
        #expect(calls.dropFirst().allSatisfy { $0.images.count == 1 })
    }

    @Test func theLogsHaveNoImageData() throws {
        let (event, json) = StreamEvent.decode(result("t1", #"{"type":"text","text":"The page"},"# + image))
        var log = SessionLog()
        log.add(event, json: json)
        let entry = try #require(log.entries.first)
        #expect(entry.summary == "→ The page · 1 afbeelding")
        let text = try #require(entry.json?.compactText)
        #expect(text.contains("The page") && text.contains("bytes>") && !text.contains(Self.picture.base64EncodedString()))
        // Another field called data stays.
        #expect(PromptImage.withoutData(["data": "x", "a": ["data": "y"]]) == ["data": "x", "a": ["data": "y"]])
    }
}
