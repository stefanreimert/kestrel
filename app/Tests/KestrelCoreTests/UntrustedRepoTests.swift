import Foundation
import Testing
@testable import KestrelCore

/// A repo that is not trusted (Besluiten, *Niet-vertrouwde repo*): nothing of the repo runs, and the user's own
/// connections work with a question per action.
@MainActor
@Suite struct UntrustedRepoTests {
    let local = TrustScanner.localSettingsPath

    /// A turn that calls these tools of `jira`, one after the other. Kestrel's rule made the CLI ask, so there is no
    /// suggestion for *Altijd toestaan*.
    func turn(_ h: SessionHarness, _ tools: [String]) throws -> [String] {
        let lines = try Fixtures.lines("basic-two-turns.jsonl")
        let calls = tools.enumerated().map { number, tool in
            let server = tool.hasPrefix("mcp__kestrel__") ? AgentHost.serverName : "jira"
            return """
                {"type":"control_request","request_id":"call-\(number)","request":{"subtype":"can_use_tool","tool_name":"\(tool)",\
                "input":{},"tool_use_id":"toolu_\(number)","decision_reason_type":"rule","decision_reason_rule_source":"flagSettings",\
                "mcp_server":{"name":"\(server)","source":"user"}}}
                """
        }
        return [lines.first { $0.contains(#""subtype":"init""#) }!] + calls + [lines.first { $0.contains(#""type":"result""#) }!]
    }

    func harness(tools: [String] = [], worktreeCount: Int = 1, maxParallel: Int = 3) async throws -> (h: SessionHarness, host: AgentHost) {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), maxParallel: maxParallel, worktreeCount: worktreeCount)
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = try h.fixture("turn.jsonl", turn(h, tools)).path
        h.restart()
        h.manager.reload()
        let host = AgentHost(database: h.database, git: TestTools.gitService,
                             worktrees: WorktreeService(database: h.database, git: TestTools.gitService), sessions: h.manager)
        h.manager.host = host
        return (h, host)
    }

    /// As after `claude mcp add` for this repo alone.
    func addOwnServer(_ h: SessionHarness) throws {
        let checkout = h.dir.url.appendingPathComponent("checkout").path
        try h.dir.file("home/.claude.json", #"{"projects":{"/tmp/x":{"mcpServers":{}},"\#(checkout)":{"mcpServers":{"notes":{"command":"notes"}}}}}"#)
    }

    func start(_ h: SessionHarness, _ worktree: Int = 0) throws -> Int64 {
        try h.manager.startSession(worktreeId: h.worktrees[worktree].id!, prompt: "hoi", model: .haiku).id!
    }

    /// The turn is over; a worktree with a new file is for review.
    func isDone(_ h: SessionHarness, _ id: Int64) -> Bool { [.idle, .review].contains(h.status(id)) }

    /// Every start of the CLI with its arguments. The role among them has more than one line and reaches the log in
    /// pieces, so wait for what the last one should have and not only for how many there are.
    func launches(_ h: SessionHarness) -> [String] {
        ((try? String(contentsOf: h.log, encoding: .utf8)) ?? "").components(separatedBy: "ARGS ").dropFirst().map { String($0) }
    }

    func answers(_ h: SessionHarness) -> [String: String] {
        let responses = h.sentLines.compactMap { JSONValue.parse(String($0.dropFirst(3)))?["response"] }
            .filter { $0["request_id"]?.string?.hasPrefix("call-") == true }
        return Dictionary(responses.map { ($0["request_id"]!.string!, $0["response"]?["behavior"]?.string ?? "") }) { _, new in new }
    }

    // MARK: Starting

    @Test func theUsersConnectionsStartAndNothingOfTheRepo() async throws {
        let (h, host) = try await harness()
        try addOwnServer(h)
        try h.dir.file("wt/feat-0/.claude/settings.json", """
            {"hooks": {}, "permissions": {"allow": ["Bash(*)"], "ask": ["Bash(git push *)"], "deny": ["Read(/secrets/**)", 7]}}
            """)
        let id = try start(h)
        try await h.wait("first turn") { isDone(h, id) }
        let launch = try #require(launches(h).first)
        let folder = h.worktrees[0].path, checkout = h.dir.url.appendingPathComponent("checkout").standardizedFileURL.path
        #expect(launch.contains("--setting-sources user,local --add-dir \(folder)") && !launch.contains("--strict-mcp-config"))
        // Claude Code would run the hooks in a local settings file, so Claude cannot write one.
        #expect(launch.contains("""
            --settings {"permissions":{"ask":["Agent","mcp__*","ListMcpResourcesTool","ReadMcpResourceDirTool","ReadMcpResourceTool","Bash(git push *)"],\
            "deny":["Read(/\(folder)/secrets/**)","Edit(/\(folder)/\(local))","Edit(/\(checkout)/\(local))"]}}
            """))
        #expect(!launch.contains("Bash(*)"))
        withExtendedLifetime(host) {}
        await h.manager.shutdown()
    }

    /// Without them the MCP servers that the user added to this repo alone stay off; those for all repos work.
    @Test func localSettingsCountOnlyWhenTheyAreTheUsersOwn() async throws {
        let (h, host) = try await harness(worktreeCount: 5, maxParallel: 5)
        let checkout = h.dir.url.appendingPathComponent("checkout")
        func sources(_ worktree: Int) async throws -> String? {
            let id = try start(h, worktree)
            try await h.wait("turn \(worktree)") { isDone(h, id) }
            let launch = launches(h).last { $0.contains("--add-dir \(h.worktrees[worktree].path)") }
            return launch?.split(separator: " ").drop { $0 != "--setting-sources" }.dropFirst().first.map(String.init)
        }
        try addOwnServer(h)
        // *Altijd toestaan* in a terminal wrote it.
        try h.dir.file("checkout/\(local)", #"{"permissions":{"allow":["Bash(npm test)"]}}"#)
        #expect(try await sources(0) == "user,local")
        try h.dir.file("wt/feat-1/\(local)", "{}")
        #expect(try await sources(1) == "user", "the branch or an agent put it there")
        try h.dir.file("checkout/\(local)", #"{"hooks":{"Stop":[]}}"#)
        #expect(try await sources(2) == "user", "it runs something nobody approved")
        try h.dir.file("checkout/\(local)", #"{"permissions":{"allow":["Bash(*)"]}}"#)
        try await TestTools.git(["add", "-f", local], in: checkout)
        #expect(try await sources(3) == "user", "the repo brings it along")
        withExtendedLifetime(host) {}
        await h.manager.shutdown()
    }

    /// While git tells whose the local settings are, the session keeps its slot; stopped in that time, it does not start.
    @Test func aSessionWaitsForGitInItsOwnSlot() async throws {
        let (h, host) = try await harness(worktreeCount: 3, maxParallel: 1)
        try addOwnServer(h)
        try h.dir.file("checkout/\(local)", "{}")
        let first = try start(h, 0), second = try start(h, 1)
        #expect(h.status(first) == .queued && h.launches.isEmpty)
        #expect(h.manager.queueReason(first) == nil && h.manager.queueReason(second) == .slots)
        h.manager.stop(first)
        try await h.wait("second turn") { h.status(second) == .idle }
        #expect(launches(h).count == 1 && launches(h)[0].contains(h.worktrees[1].path))
        #expect(h.status(first) == .idle && h.manager.waitsForStart(first))
        withExtendedLifetime(host) {}
        await h.manager.shutdown()
    }

    /// Without a server for this repo alone there is nothing in the local settings that a session needs.
    @Test func withoutAnOwnServerTheLocalSettingsStayOut() async throws {
        let (h, host) = try await harness()
        try h.dir.file("checkout/\(local)", "{}")
        let id = try start(h)
        try await h.wait("first turn") { isDone(h, id) }
        #expect(launches(h).first?.contains("--setting-sources user --add-dir") == true)
        // It cannot get such a server while it runs, so it starts anew.
        await h.manager.serverAdded("notes", repoId: try #require(try h.database.repos().first?.id))
        try await h.wait("stopped") { h.manager.runtime(id)?.hasProcess == false }
        withExtendedLifetime(host) {}
        await h.manager.shutdown()
    }

    /// Kestrel quits while git still looks: nothing starts any more.
    @Test func nothingStartsWhileKestrelQuits() async throws {
        let (h, host) = try await harness()
        try addOwnServer(h)
        try h.dir.file("checkout/\(local)", "{}")
        let id = try start(h)
        await h.manager.shutdown()
        try await Task.sleep(for: .milliseconds(500))
        #expect(h.launches.isEmpty && h.status(id) == .queued)
        withExtendedLifetime(host) {}
    }

    /// A script that the agent starts can write what `Edit` may not. Claude Code would run the hooks in it.
    @Test func anAgentStopsWhenTheLocalSettingsChange() async throws {
        let (h, host) = try await harness(tools: ["mcp__jira__create_issue"])
        try addOwnServer(h)
        let lines = try String(contentsOf: h.dir.url.appendingPathComponent("turn.jsonl"), encoding: .utf8).split(separator: "\n").map(String.init)
        let result = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_0","content":"ok"}]}}"#
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = try h.fixture("hook.jsonl", [lines[0], lines[1], result, lines[1], lines[2]]).path
        h.restart()
        h.manager.reload()
        h.manager.host = host
        let id = try start(h)
        try await h.wait("asks") { !h.manager.openRequests.isEmpty }
        try h.dir.file("checkout/\(local)", #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say klaar"}]}]}}"#)
        h.manager.answer(try #require(h.manager.openRequests.first?.id), .allow())
        try await h.wait("paused") { h.manager.session(id)?.pause != nil }
        #expect(h.manager.session(id)?.pause?.reason == .settings)
        // Its second call waits for an answer, so the turn only ends because the CLI read the interrupt.
        try await h.wait("stopped") { h.manager.runtime(id)?.hasProcess == false }
        #expect(h.sentLines.contains { $0.contains(#""subtype":"interrupt""#) })
        h.manager.resumeSession(id)
        try await h.wait("goes on without them") { launches(h).last?.contains("--setting-sources user --add-dir") == true }
        #expect(launches(h).count == 2)
        withExtendedLifetime(host) {}
        await h.manager.shutdown()
    }

    /// A command in the background can write it after the turn: then the next message starts without it.
    @Test func aMessageAfterTheLocalSettingsChangedStartsAnew() async throws {
        let (h, host) = try await harness()
        try addOwnServer(h)
        let id = try start(h)
        try await h.wait("first turn") { isDone(h, id) }
        #expect(launches(h).first?.contains("--setting-sources user,local") == true)
        try h.dir.file("checkout/\(local)", #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say klaar"}]}]}}"#)
        h.manager.send("En nu?", to: id)
        try await h.wait("starts anew") { launches(h).last?.contains("--setting-sources user --add-dir") == true }
        #expect(launches(h).count == 2)
        #expect(h.manager.session(id)?.pause == nil)
        withExtendedLifetime(host) {}
        await h.manager.shutdown()
    }

    // MARK: Asking

    /// Nor can an agent allow itself something in that file, or in one it changes while it works.
    @Test func anAgentCannotAllowItselfAnything() async throws {
        let (h, host) = try await harness(tools: ["mcp__jira__create_issue", "mcp__jira__create_issue"])
        let allows = #"{"permissions":{"allow":["mcp__jira"]}}"#
        try h.dir.file("checkout/\(local)", allows)
        let id = try start(h)
        try await h.wait("asks") { !h.manager.openRequests.isEmpty }
        try h.dir.file("home/.claude/settings.json", allows)
        let first = try #require(h.manager.openRequests.first?.id)
        h.manager.answer(first, .allow())
        try await h.wait("asks again") { h.manager.openRequests.first.map { $0.id != first } == true }
        h.manager.answer(try #require(h.manager.openRequests.first?.id), .deny(message: "Nee"))
        try await h.wait("done") { h.status(id) == .idle }
        withExtendedLifetime(host) {}
        await h.manager.shutdown()
    }

    @Test func everyActionAsksExceptWhatYouAllowed() async throws {
        let tools = ["mcp__jira__get_issue", "mcp__kestrel__agents", "mcp__jira__add_comment", "mcp__jira__create_issue", "mcp__jira__create_issue"]
        let (h, host) = try await harness(tools: tools)
        try h.dir.file("home/.claude/settings.json", #"{"permissions":{"allow":["mcp__*","mcp__jira__get_*"]}}"#)
        var repo = try #require(try h.database.repos().first)
        repo.allowRules = ["mcp__jira__add_comment"]
        try h.database.update(repo)
        let id = try start(h)
        try await h.wait("asks") { !h.manager.openRequests.isEmpty }
        #expect(answers(h) == ["call-0": "allow", "call-1": "allow", "call-2": "allow"])
        let request = try #require(h.manager.openRequests.first)
        #expect(request.tool == "mcp__jira__create_issue" && h.status(id) == .waiting)
        #expect(request.request.suggestedRules == ["mcp__jira__create_issue"])
        // *Altijd toestaan in deze repo*: the next one needs no question.
        #expect(h.manager.allowAlways(request.id!))
        try await h.wait("done") { h.status(id) == .idle }
        #expect(answers(h).count == 5 && answers(h).values.allSatisfy { $0 == "allow" })
        #expect(try h.database.repos().first?.allowRules == ["mcp__jira__add_comment", "mcp__jira__create_issue"])
        let log = h.manager.runtime(id)?.log.entries.map { "\($0)" }.joined() ?? ""
        #expect(log.contains("toegestaan (je instellingen van Claude Code)") && log.contains("toegestaan (tool van Kestrel)"))
        withExtendedLifetime(host) {}
        await h.manager.shutdown()
    }

    /// Such a rule goes before what anyone allows, also in a trusted repo, so *Altijd toestaan* would do nothing.
    @Test func whatTheRepoWantsAskedIsAlwaysAsked() async throws {
        let (h, host) = try await harness(tools: ["mcp__jira__delete_issue"])
        try h.dir.file("wt/feat-0/.claude/settings.json", #"{"permissions":{"ask":["mcp__jira__delete_*"]}}"#)
        try h.dir.file("home/.claude/settings.json", #"{"permissions":{"allow":["mcp__jira"]}}"#)
        var repo = try #require(try h.database.repos().first)
        repo.allowRules = ["mcp__jira__delete_issue"]
        try h.database.update(repo)
        let id = try start(h)
        try await h.wait("asks") { !h.manager.openRequests.isEmpty }
        #expect(h.status(id) == .waiting && h.manager.openRequests[0].request.suggestedRules.isEmpty)
        withExtendedLifetime(host) {}
        await h.manager.shutdown()
    }
}

/// The rules of Claude Code that Kestrel applies itself.
@Suite struct ConnectionRulesTests {
    func answer(_ rules: ConnectionRules, _ tool: String, server: String? = "jira") -> ConnectionRules.Answer? {
        rules.answer(to: PermissionRequest(requestId: "r", toolName: tool, input: [:], server: server))
    }

    @Test func anAllowRuleIsOneToolAConnectionOrAPatternAfterItsName() {
        let tool = "mcp__jira__create_issue"
        for rule in [tool, "mcp__jira", "mcp__jira__*", "mcp__jira__create_*", "mcp__jira__*_issue", "mcp__jira__c*_*ue"] {
            #expect(answer(ConnectionRules(allow: [rule]), tool) == .allow, "\(rule)")
        }
        for rule in ["mcp__*", "*", "mcp__j*__create_issue", "mcp__jira__create", "mcp__jira__get_*", "mcp__jir", "mcp__jira__create_issue(project:X)", "Bash", ""] {
            #expect(answer(ConnectionRules(allow: [rule]), tool) == nil, "\(rule)")
        }
        // The connection counts, not what the name starts with.
        #expect(answer(ConnectionRules(allow: ["mcp__my", "mcp__my__*"]), "mcp__my__server__run", server: "my__server") == nil)
        #expect(answer(ConnectionRules(allow: ["mcp__my__server__*"]), "mcp__my__server__run", server: "my__server") == .allow)
        #expect(answer(ConnectionRules(allow: ["mcp__claude_ai_Example_Mail"]), "mcp__claude_ai_Example_Mail__send", server: "claude.ai Example Mail") == .allow)
        // An older CLI does not name the connection: then only the tool itself.
        #expect(answer(ConnectionRules(allow: ["mcp__jira"]), tool, server: nil) == nil)
        #expect(answer(ConnectionRules(allow: [tool]), tool, server: nil) == .allow)
    }

    @Test func anAskRuleWinsAndCountsBroadly() {
        let tool = "mcp__jira__create_issue"
        for rule in [tool, "mcp__jira", "mcp__*", "mcp__*__create_*", "mcp__jira__create_issue(project:X)"] {
            #expect(answer(ConnectionRules(allow: [tool], ask: [rule]), tool) == .ask, "\(rule)")
        }
        for rule in ["mcp__jira__delete_issue", "mcp__jir", "Bash(git push *)", "mcp__*__delete_*"] {
            #expect(answer(ConnectionRules(allow: [tool], ask: [rule]), tool) == .allow, "\(rule)")
        }
    }

    @Test func rulesComeFromTheFilesThatCanBeRead() throws {
        let dir = try TempDir()
        try dir.file("one.json", #"{"permissions":{"allow":["mcp__jira__get_issue",3],"ask":["mcp__jira__delete_issue"]}}"#)
        try dir.file("two.json", #"{"permissions":{"allow":"mcp__jira"}}"#)
        try dir.file("three.json", "geen json")
        let files = ["one", "two", "three", "four"].map { dir.url.appendingPathComponent("\($0).json") }
        let rules = ConnectionRules(files: (files, files), ask: ["Bash(git push *)"])
        #expect(rules.allow == ["mcp__jira__get_issue"] && rules.ask == ["Bash(git push *)", "mcp__jira__delete_issue"])
    }
}
