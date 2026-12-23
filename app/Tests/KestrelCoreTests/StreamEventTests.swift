import Foundation
import Testing
@testable import KestrelCore

@Suite struct StreamEventTests {
    @Test(arguments: Fixtures.allStreamFixtures)
    func everyRecordedLineDecodes(_ name: String) throws {
        let lines = try Fixtures.lines(name)
        #expect(!lines.isEmpty)
        for line in lines {
            let (event, json) = StreamEvent.decode(line)
            #expect(json != nil, "\(name): not JSON")
            #expect(event != .malformed)
        }
        let results = lines.compactMap { line -> ResultInfo? in
            if case .result(let info) = StreamEvent.decode(line).event { return info }
            return nil
        }
        #expect(!results.isEmpty, "\(name): every recorded run ends a turn")
    }

    /// The recordings are public. What they say about the account they were recorded with is replaced by stand-ins
    /// before a recording is committed: its connectors (`claude.ai …` in `mcp_servers`, their `mcp__claude_ai_…`
    /// tools) and its subscription.
    @Test func recordingsCarryNoDetailsOfAnAccount() {
        let standIns = [
            "\"claude.ai ": "Example", "\"mcp__claude_ai_": "Example__", "\"subscriptionType\":\"": "Claude Example",
        ]
        let files = FileManager.default.enumerator(at: Fixtures.directory, includingPropertiesForKeys: nil)
        var standInsSeen = 0
        while let file = files?.nextObject() as? URL {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for (prefix, standIn) in standIns {
                let named = text.components(separatedBy: prefix).dropFirst()
                let real = named.filter { !$0.hasPrefix(standIn) }.map { prefix + $0.prefix(24) }
                #expect(real.isEmpty, "\(file.lastPathComponent) names \(real)")
                standInsSeen += named.count - real.count
            }
        }
        #expect(standInsSeen > 0)
    }

    @Test func backgroundTasksComeAndGo() throws {
        let lists = try Fixtures.lines("background-agent.jsonl").compactMap { line -> [BackgroundTaskInfo]? in
            if case .backgroundTasks(let tasks) = StreamEvent.decode(line).event { return tasks }
            return nil
        }
        #expect(lists.count == 2)
        let task = try #require(lists.first?.first)
        #expect(task == BackgroundTaskInfo(id: "a05cd956d91dce2f9", type: "local_agent",
                                           description: "Zoek bestand met banaan", subagentType: "zoeker"))
        #expect(task.isAgent)
        #expect(!BackgroundTaskInfo(id: "b", type: "local_bash").isAgent)
        #expect(lists.last == [])
    }

    @Test func basicTurnFields() throws {
        let events = try Fixtures.lines("basic-two-turns.jsonl").map { StreamEvent.decode($0).event }
        guard case .systemInit(let info)? = events.first else {
            Issue.record("first event is not init")
            return
        }
        #expect(info.sessionId == "937048d5-5af0-464d-8531-dc61f61554e2")
        #expect(info.model == "claude-haiku-5-5")
        #expect(info.permissionMode == "default")
        #expect(info.claudeCodeVersion == "2.1.311")
        #expect(info.tools.contains("Bash"))
        #expect(info.mcpServers.contains { $0.status == "needs-auth" })

        let texts = events.flatMap { event -> [String] in
            if case .assistant(let blocks, _, _, _, _) = event {
                return blocks.compactMap { if case .text(let t) = $0 { t } else { nil } }
            }
            return []
        }
        #expect(texts.first == "hallo")

        let results = events.compactMap { if case .result(let r) = $0 { r } else { nil } }
        #expect(results.count == 2)
        let first = results[0]
        #expect(first.subtype == "success")
        #expect(!first.isError)
        #expect(!first.wasInterrupted)
        #expect(first.resultText == "hallo")
        #expect(first.usage == TokenUsage(input: 2, output: 5, cacheRead: 9076, cacheCreation: 10621))
        #expect(first.contextWindow == 1_000_000)
        #expect(first.totalCostUsd == 0.00221766)
        #expect(first.numTurns == 1)

        let limits = events.compactMap { if case .rateLimit(let r) = $0 { r } else { nil } }
        let limit = try #require(limits.first)
        #expect(limit.status == "allowed")
        #expect(!limit.isRejected)
        #expect(limit.resetsAt == Date(timeIntervalSince1970: 1_796_245_200))
        #expect(limit.fiveHourUtilization == 0.2)
        #expect(limit.sevenDayResetsAt == Date(timeIntervalSince1970: 1_796_630_400))

        #expect(events.contains(.system(subtype: "thinking_tokens")))
    }

    @Test func interruptedTurn() throws {
        let events = try Fixtures.lines("interrupt-control.jsonl").map { StreamEvent.decode($0).event }
        #expect(events.contains(.controlResponse(requestId: "req-int-1", success: true, error: nil)))
        let results = events.compactMap { if case .result(let r) = $0 { r } else { nil } }
        #expect(results.map(\.wasInterrupted) == [true, false])
        #expect(results[0].subtype == "error_during_execution")
        #expect(results[0].isError)

        let toolResults = events.flatMap { event -> [ContentBlock] in
            if case .user(let blocks, _, _, _) = event { return blocks }
            return []
        }
        #expect(toolResults.contains { if case .toolResult(_, _, true, _) = $0 { true } else { false } })
    }

    @Test func controlResponsesAndStatus() throws {
        let events = try Fixtures.lines("control-requests.jsonl").map { StreamEvent.decode($0).event }
        #expect(events.contains(.controlResponse(requestId: "r1", success: true, error: nil)))
        #expect(events.contains(.controlResponse(
            requestId: "r3", success: false, error: "Unsupported control request subtype: bogus_unknown")))
        #expect(events.contains(.systemStatus(permissionMode: "acceptEdits", status: nil)))
    }

    @Test func permissionDenialsAreCounted() throws {
        let events = try Fixtures.lines("approval-deny.jsonl").map { StreamEvent.decode($0).event }
        let result = try #require(events.compactMap { if case .result(let r) = $0 { r } else { nil } }.first)
        #expect(result.permissionDenials == 1)
    }

    @Test func toolUseBlocksKeepTheirInput() throws {
        let events = try Fixtures.lines("interrupt-sigint.jsonl").map { StreamEvent.decode($0).event }
        let tools = events.flatMap { event -> [ContentBlock] in
            if case .assistant(let blocks, _, _, _, _) = event { return blocks }
            return []
        }
        let use = try #require(tools.first { if case .toolUse = $0 { true } else { false } })
        guard case .toolUse(let id, let name, let input) = use else { return }
        #expect(!id.isEmpty)
        #expect(name == "Bash")
        #expect(input["command"]?.string?.contains("python3") == true)
    }

    @Test func replayAndPartialEvents() throws {
        let events = try Fixtures.lines("partial-messages.jsonl").map { StreamEvent.decode($0).event }
        #expect(events.contains(.partial))
        #expect(events.contains { if case .user(_, true, _, _) = $0 { true } else { false } })
        #expect(events.contains(.systemStatus(permissionMode: nil, status: "requesting")))
    }

    @Test func controlRequestFromCLI() throws {
        let events = try Fixtures.lines("permission-stdio.jsonl").map { StreamEvent.decode($0).event }
        let request = events.compactMap { event -> (String, String, JSONValue)? in
            if case .controlRequest(let id, let subtype, let body) = event { return (id, subtype, body) }
            return nil
        }.first
        let (id, subtype, body) = try #require(request)
        #expect(!id.isEmpty)
        #expect(subtype == "can_use_tool")
        #expect(body["tool_name"]?.string != nil)
    }

    @Test func toleratesGarbageAndUnknowns() {
        #expect(StreamEvent.decode("").event == .malformed)
        #expect(StreamEvent.decode("not json").event == .malformed)
        #expect(StreamEvent.decode("[1,2]").event == .malformed)
        #expect(StreamEvent.decode(#"{"type":"brand_new","x":1}"#).event == .unknown(type: "brand_new"))
        #expect(StreamEvent.decode(#"{"no_type":true}"#).event == .unknown(type: ""))
        #expect(StreamEvent.decode(#"{"type":"system","subtype":"hook_started"}"#).event == .system(subtype: "hook_started"))
        // Wrong shapes everywhere: still a result, with defaults.
        let odd = StreamEvent.decode(#"{"type":"result","usage":"lots","is_error":"yes","modelUsage":[1]}"#).event
        guard case .result(let info) = odd else {
            Issue.record("expected result")
            return
        }
        #expect(info.usage == TokenUsage())
        #expect(!info.isError)
        #expect(info.contextWindow == nil)
        // Assistant content as a plain string and unknown block types.
        // An image block without data is still an image, without the image.
        let assistant = StreamEvent.decode(#"{"type":"assistant","message":{"content":[{"type":"video"},{"type":"image"},{"type":"text","text":"hi"}]}}"#).event
        #expect(assistant == .assistant(blocks: [.other("video"), .image(nil), .text("hi")], usage: nil, parentToolUseId: nil, model: nil, messageId: nil))
    }

    @Test func toolResultContentAsBlocks() {
        let line = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"text","text":"a"},{"type":"image"}]}]}}"#
        #expect(StreamEvent.decode(line).event == .user(
            blocks: [.toolResult(toolUseId: "t1", content: "a\n[image]", isError: false)], isReplay: false, parentToolUseId: nil))
    }

    @Test func stdinMessagesAreSingleJSONLines() throws {
        let user = StdinMessage.user("hallo \"wereld\"\nregel 2")
        #expect(user.hasSuffix("\n"))
        #expect(user.dropLast().contains("\n") == false)
        let json = try #require(JSONValue.parse(user))
        #expect(json["type"]?.string == "user")
        #expect(json["message"]?["content"]?.array?.first?["text"]?.string == "hallo \"wereld\"\nregel 2")

        let interrupt = try #require(JSONValue.parse(StdinMessage.interrupt("i1")))
        #expect(interrupt["request_id"]?.string == "i1")
        #expect(interrupt["request"]?["subtype"]?.string == "interrupt")

        let model = try #require(JSONValue.parse(StdinMessage.setModel("m2", .sonnet)))
        #expect(model["request"]?["model"]?.string == "sonnet")
    }

    @Test func jsonValueRoundTrip() throws {
        let value = try #require(JSONValue.parse(#"{"a":[1,2.5,true,null,"x/y"],"b":{"c":false}}"#))
        #expect(value["a"]?.array?.count == 5)
        #expect(value["a"]?.array?[0].int == 1)
        #expect(value["a"]?.array?[2].bool == true)
        #expect(value["a"]?.array?[2].int == nil)
        #expect(value["b"]?["c"]?.bool == false)
        #expect(value.compactText == #"{"a":[1,2.5,true,null,"x/y"],"b":{"c":false}}"#)
        #expect(JSONValue.parse(value.compactText) == value)
    }
}

@Suite struct ClaudeCLIParsingTests {
    @Test func versionParsing() throws {
        let version = try #require(ClaudeVersion("2.1.311 (Claude Code)\n"))
        #expect(version.description == "2.1.311")
        #expect(version >= ClaudeVersion.lowestTested)
        #expect(try #require(ClaudeVersion("2.0.99")) < ClaudeVersion.lowestTested)
        #expect(try #require(ClaudeVersion("2.2")) > ClaudeVersion.lowestTested)
        #expect(try #require(ClaudeVersion("2.1.311")) == ClaudeVersion.lowestTested)
        #expect(ClaudeVersion("Claude Code") == nil)
        #expect(ClaudeVersion("") == nil)
    }

    @Test func authStatusKeepsNoPersonalData() throws {
        let text = #"{"loggedIn":true,"authMethod":"claude.ai","apiProvider":"firstParty","email":"user@example.com","orgId":"x","orgName":"Org","subscriptionType":"example"}"#
        let status = try #require(ClaudeAuthStatus.parse(text))
        #expect(status == ClaudeAuthStatus(loggedIn: true, authMethod: "claude.ai", subscriptionType: "example"))
        #expect(status.subscriptionName == "Example")
        #expect(!String(describing: status).contains("example.com"))
        #expect(ClaudeAuthStatus.parse(#"{"loggedIn":false}"#)?.loggedIn == false)
        #expect(ClaudeAuthStatus.parse("Not logged in") == nil)
    }
}
