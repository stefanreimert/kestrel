import Foundation
import Testing
@testable import KestrelCore

/// The connections of Claude Code and logging in from Kestrel (Besluiten, *Koppelingen en inloggen*), with a fake
/// `claude` that answers the control requests.
@MainActor
@Suite struct ConnectionTests {
    let basic = Fixtures.cli("basic-two-turns.jsonl")
    /// The connector of `basic` that needs a login.
    let connector = "claude.ai Example 2"

    // MARK: Reading

    @Test func theListIsReadTolerantlyAndWithoutKestrelsOwnServer() throws {
        let json = try #require(JSONValue.parse("""
            {"mcpServers":[{"name":"claude.ai Mail","status":"needs-auth","new_field":[1]},
            {"name":"tickets","status":"connected","transport":"http","tools":[{"name":"a"},{"name":"b"}]},
            {"name":"files","status":"connected","config":{"type":"stdio"}},{"name":"broken","status":"failed","error":"HTTP 500"},
            {"name":"later","status":"something-new"},{"status":"connected"},{"name":"kestrel","status":"connected"}]}
            """))
        let list = Connection.list(json)
        #expect(list.map(\.name) == ["claude.ai Mail", "tickets", "files", "broken", "later"])
        #expect(list.map(\.status) == [.needsLogin, .connected, .connected, .failed("HTTP 500"), .failed(nil)])
        #expect(list[0].displayName == "Mail" && list[0].isClaudeAI)
        #expect(list[1].toolCount == 2)
        // A program on this Mac has no login, and that of a connector belongs to the claude.ai account.
        #expect(list.map(\.canLogOut) == [false, true, false, false, false])
        #expect(Connection.list(nil).isEmpty)
        #expect(Connections.sorted(list).map(\.displayName) == ["Mail", "broken", "later", "files", "tickets"])
    }

    @Test func aNameIsFoundTheWayClaudeWritesIt() {
        let names = ["claude.ai Mail", "tickets", "mail-archive"]
        #expect(Connection.match("claude.ai Mail", in: names) == "claude.ai Mail")
        #expect(Connection.match(" mail ", in: names) == "claude.ai Mail")
        #expect(Connection.match("Tickets", in: names) == "tickets")
        #expect(Connection.match("agenda", in: names) == nil)
        #expect(Connection.match("", in: names) == nil)
    }

    /// The address comes from the server, so only a web page may go to the browser.
    @Test func onlyAWebPageIsOpened() {
        #expect(Connections.loginPage("https://example.invalid/authorize?a=b") != nil)
        #expect(Connections.loginPage("http://127.0.0.1:4000/authorize") != nil)
        #expect(Connections.loginPage("http://localhost/authorize") != nil)
        for text in ["http://example.invalid/", "file:///etc/hosts", "javascript:alert(1)", "vscode://open", "ssh://host", ""] {
            #expect(Connections.loginPage(text) == nil, "\(text)")
        }
    }

    // MARK: Logging in

    struct Setup {
        let h: SessionHarness
        let connections: Connections
        /// What the user did (`mail`, `tickets`) and `requests`.
        let folder: URL

        func give(_ login: String) throws { try Data().write(to: folder.appendingPathComponent(login)) }
        var requests: [String] {
            ((try? String(contentsOf: folder.appendingPathComponent("requests"), encoding: .utf8)) ?? "")
                .split(separator: "\n").map(String.init)
        }
    }

    func setup(page: String? = nil, refusal: String? = nil) async throws -> Setup {
        let h = try await SessionHarness(fixture: basic)
        let folder = h.dir.url.appendingPathComponent("connections", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var configuration = Connections.Configuration()
        configuration.pollInterval = .milliseconds(50)
        configuration.extraEnvironment = ["FAKE_CONNECTIONS": folder.path]
        if let page { configuration.extraEnvironment["FAKE_LOGIN_PAGE"] = page }
        if let refusal { configuration.extraEnvironment["FAKE_REFUSAL"] = refusal }
        let connections = Connections(sessions: h.manager, folder: folder.appendingPathComponent("own"), configuration: configuration) {
            Fixtures.directory.appendingPathComponent("fake-claude-connections")
        }
        return Setup(h: h, connections: connections, folder: folder)
    }

    @Test func theUsersConnectionsComeFromClaudeCodeWithoutAMessage() async throws {
        let s = try await setup()
        #expect(!s.connections.hasLoaded)
        await s.connections.refresh()
        #expect(s.connections.all.map(\.displayName) == ["Example Mail", "tickets", "files"])
        #expect(s.connections.hasLoaded && s.connections.problem == nil && !s.connections.isRefreshing)
        #expect(s.requests.contains { $0.contains(#""subtype":"mcp_status""#) })
        // No user message, so no tokens.
        #expect(!s.requests.contains { $0.contains(#""type":"user""#) })
        let args = try #require(s.requests.first)
        #expect(!args.contains("--strict-mcp-config"))
    }

    @Test func withoutClaudeThereIsAReasonAndNoList() async throws {
        let h = try await SessionHarness(fixture: basic)
        let connections = Connections(sessions: h.manager, folder: h.dir.url) { nil }
        await connections.refresh()
        #expect(connections.all.isEmpty && connections.problem?.contains("niet gevonden") == true)
        connections.logIn("tickets")
        try await h.wait("reason") { connections.logins["tickets"]?.isBusy == false }
    }

    @Test func aLoginInTheBrowserConnects() async throws {
        let s = try await setup()
        await s.connections.refresh()
        var opened: [URL] = []
        s.connections.openURL = { opened.append($0) }

        // A server with its own login: the CLI hears from the browser itself.
        s.connections.logIn("tickets")
        #expect(s.connections.logins["tickets"] == .starting)
        try await s.h.wait("page") { opened.count == 1 }
        #expect(s.connections.logins["tickets"] == .inBrowser(opened[0]))
        // A second click changes nothing; *Opnieuw openen* does.
        s.connections.logIn("tickets")
        s.connections.reopenLogin("tickets")
        #expect(opened.count == 2)
        try s.give("tickets")
        try await s.h.wait("connected") { s.connections.logins["tickets"] == nil }
        #expect(s.connections.all.first { $0.name == "tickets" }?.status == .connected)

        // It keeps its place and says that it worked, until the list is read again.
        #expect(s.connections.all.map(\.name) == ["claude.ai Example Mail", "tickets", "files"])
        #expect(s.connections.confirmations == ["tickets": .loggedIn])

        // A claude.ai connector only shows after Claude Code connects to it again.
        s.connections.logIn("claude.ai Example Mail")
        try await s.h.wait("page") { opened.count == 3 }
        try s.give("mail")
        try await s.h.wait("connected") { s.connections.logins["claude.ai Example Mail"] == nil }
        #expect(s.connections.all.first { $0.name == "claude.ai Example Mail" }?.status == .connected)

        await s.connections.logOut("tickets")
        #expect(s.connections.all.first { $0.name == "tickets" }?.status == .needsLogin)
        #expect(s.connections.confirmations == ["claude.ai Example Mail": .loggedIn])
        await s.connections.refresh()
        #expect(s.connections.confirmations.isEmpty)
    }

    /// The claude.ai account allows the connector already: Claude Code only has to connect to it once.
    @Test func noBrowserWhenConnectingAgainIsEnough() async throws {
        let s = try await setup()
        try s.give("mail")
        var opened = 0
        s.connections.openURL = { _ in opened += 1 }
        s.connections.logIn("claude.ai Example Mail")
        try await s.h.wait("connected") { s.connections.logins["claude.ai Example Mail"] == nil }
        #expect(opened == 0)
        #expect(!s.requests.contains { $0.contains("mcp_authenticate") })
        #expect(s.connections.confirmations == ["claude.ai Example Mail": .withoutBrowser])
    }

    @Test func aLoginCanBeCancelledAndABadPageIsRefused() async throws {
        let s = try await setup(page: "file:///etc/hosts")
        var opened = 0
        s.connections.openURL = { _ in opened += 1 }
        s.connections.logIn("tickets")
        try await s.h.wait("refused") { s.connections.logins["tickets"]?.isBusy == false }
        #expect(opened == 0)
        s.connections.cancelLogin("tickets")
        #expect(s.connections.logins["tickets"] == nil)

        let good = try await setup()
        good.connections.openURL = { _ in opened += 1 }
        good.connections.logIn("tickets")
        try await good.h.wait("page") { opened == 1 }
        good.connections.cancelLogin("tickets")
        try await good.h.wait("cancelled") { good.connections.logins["tickets"] == nil }

        good.connections.logIn("unknown")
        try await good.h.wait("unknown") { good.connections.logins["unknown"]?.isBusy == false }
    }

    // MARK: An agent that needs a login

    func trust(_ h: SessionHarness) throws {
        var repo = try #require(try h.database.repos().first)
        repo.trustedAt = Date()
        repo.trustFingerprint = TrustScanner().fingerprint(repo.url)
        try h.database.update(repo)
    }

    /// A trusted agent that asked for a login during a turn that has ended, so it waits.
    func waitingAgent(_ h: SessionHarness) async throws -> Int64 {
        try trust(h)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Lees de mail", model: .haiku).id!
        // Asked before the turn ends: the fake is still starting.
        h.manager.requestLogin(connector, for: id)
        try await h.wait("waits for the login") { h.manager.session(id)?.waitsForLogin == true }
        return id
    }

    func userLines(_ h: SessionHarness) -> [String] { h.sentLines.filter { $0.contains(#""type":"user""#) } }

    @Test func anAgentWaitsForTheLoginAndThenGoesOn() async throws {
        let h = try await SessionHarness(fixture: basic)
        var attention: [Attention] = []
        h.manager.onAttention = { attention.append($0) }
        let id = try await waitingAgent(h)
        #expect(attention == [.login(sessionId: id)])
        // It waits for you, so it takes no slot.
        #expect(h.manager.activeCount == 0)

        await h.manager.connectionReady("claude.ai Example Mail")
        #expect(h.manager.session(id)?.waitsForLogin == true, "another connection changes nothing")
        #expect(!h.sentLines.contains { $0.contains("mcp_reconnect") })

        await h.manager.connectionReady(connector)
        #expect(h.manager.session(id)?.loginRequest == nil)
        #expect(attention.last == .loginClosed(sessionId: id))
        try await h.wait("goes on") { userLines(h).count == 2 && h.status(id) == .idle }
        // First connected again, then the message, so it finds the tools.
        let reconnect = try #require(h.sentLines.firstIndex { $0.contains("mcp_reconnect") && $0.contains(connector) })
        let message = try #require(h.sentLines.lastIndex { $0.contains("De gebruiker is ingelogd bij Example 2") })
        #expect(reconnect < message)
        #expect(h.manager.runtime(id)?.trusted == true)
        let last = h.manager.runtime(id)?.conversation.items.compactMap { item -> MessageSender? in
            if case .user(let text, _) = item.kind { return MessageSender.split(text).sender }
            return nil
        }.last
        #expect(last == .kestrel)
        await h.manager.shutdown()
    }

    @Test func anAgentCanGoOnWithoutTheLogin() async throws {
        let h = try await SessionHarness(fixture: basic)
        let id = try await waitingAgent(h)
        h.manager.declineLogin(id)
        #expect(h.manager.session(id)?.loginRequest == nil)
        try await h.wait("goes on") { userLines(h).contains { $0.contains("logt nu niet in bij Example 2") } }
        await h.manager.shutdown()
    }

    @Test func yourOwnMessageEndsTheWaitButKestrelsDoesNot() async throws {
        let h = try await SessionHarness(fixture: basic)
        let id = try await waitingAgent(h)
        h.manager.send(UserMessage(text: "Van Kestrel"), to: id)
        try await h.wait("waits again") { userLines(h).count == 2 && h.manager.session(id)?.waitsForLogin == true }
        h.manager.send(UserMessage(text: "Laat maar"), to: id, delivery: .duringTurn)
        #expect(h.manager.session(id)?.loginRequest == nil)
        await h.manager.shutdown()
    }

    @Test func theWaitSurvivesARestartAndEndsWithTheAgent() async throws {
        let h = try await SessionHarness(fixture: basic)
        let id = try await waitingAgent(h)
        await h.manager.shutdown()
        h.restart()
        h.manager.restore()
        #expect(h.manager.session(id)?.waitsForLogin == true)
        #expect(h.manager.runtime(id)?.hasProcess != true)
        // Without a process it only has to go on: the new process connects by itself.
        await h.manager.connectionReady(connector)
        try await h.wait("goes on") { h.launches.count == 2 && userLines(h).count == 2 }
        h.manager.requestLogin(connector, for: id)
        h.manager.archive(id)
        #expect(h.status(id) == .done && h.manager.session(id)?.loginRequest == nil)
        await h.manager.shutdown()
    }

    /// During the turn in which it asked, a permission request is what it waits for.
    @Test func aPermissionRequestInTheSameTurnGoesFirst() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("stdio-deny.jsonl"))
        try trust(h)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Maak het bestand", model: .haiku).id!
        h.manager.requestLogin(connector, for: id)
        try await h.wait("asks permission") { !h.manager.openRequests.isEmpty }
        #expect(h.status(id) == .waiting && h.manager.session(id)?.waitsForLogin == false)
        #expect(h.manager.activeCount == 1)
        h.manager.answer(try #require(h.manager.openRequests.first?.id), .deny(message: "Niet nu"))
        try await h.wait("waits for the login") { h.manager.session(id)?.waitsForLogin == true }
        #expect(h.manager.activeCount == 0)
        await h.manager.shutdown()
    }

    /// You may log in long after its process stopped for want of activity.
    @Test func theWaitOutlivesTheProcess() async throws {
        let h = try await SessionHarness(fixture: basic, idleTimeout: .milliseconds(200))
        let id = try await waitingAgent(h)
        try await h.wait("process stopped") { h.manager.runtime(id)?.hasProcess == false }
        #expect(h.manager.session(id)?.waitsForLogin == true)
        await h.manager.connectionReady(connector)
        try await h.wait("goes on") { h.launches.count == 2 && userLines(h).count == 2 && h.status(id) == .idle }
        #expect(h.launches[1].contains("--resume"))
        await h.manager.shutdown()
    }

    @Test func aWaitingAgentIsInForYou() async throws {
        let h = try await SessionHarness(fixture: basic)
        let id = try await waitingAgent(h)
        var snapshot = WorkspaceSnapshot()
        snapshot.projects = [Project(id: 1, name: "demo", color: .blue)]
        snapshot.repos = try h.database.repos()
        snapshot.projectOfRepo = [snapshot.repos[0].id!: 1]
        snapshot.worktrees = h.worktrees
        snapshot.sessions = h.manager.sessions
        let workspace = Workspace(snapshot)
        let item = try #require(workspace.blocking.first)
        #expect(item.kind == .login && item.detail == "Example 2" && item.sessionId == id)
        let rows = MainTree(workspace: workspace, helpers: [:], options: TreeOptions())
        #expect("\(rows)".contains("wacht tot je inlogt bij Example 2"))
        await h.manager.shutdown()
    }

    // MARK: connect

    func connect(_ host: AgentHost, _ name: String?, _ id: Int64) async -> MCPToolServer.ToolResult {
        await host.call("connect", name.map { ["name": .string($0)] } ?? [:], sessionId: id)
    }

    func host(_ h: SessionHarness) -> AgentHost {
        let host = AgentHost(database: h.database, git: TestTools.gitService,
                             worktrees: WorktreeService(database: h.database, git: TestTools.gitService), sessions: h.manager)
        h.manager.host = host
        return host
    }

    @Test func connectAsksForTheLoginOrSaysWhatThereIs() async throws {
        let h = try await SessionHarness(fixture: basic)
        try trust(h)
        let host = host(h)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("first turn") { h.status(id) == .idle }

        let list = await connect(host, nil, id)
        #expect(!list.isError && list.text.contains("Example 2 (Inloggen nodig)"))
        let unknown = await connect(host, "agenda", id)
        #expect(unknown.isError && unknown.text.contains("Example 2"))
        #expect(h.manager.session(id)?.loginRequest == nil)
        let asked = await connect(host, "example 2", id)
        #expect(!asked.isError && asked.text.contains("knop"))
        #expect(h.manager.session(id)?.loginRequest?.connection == connector)
        await h.manager.shutdown()
    }

    @Test func connectWorksInAnUntrustedRepoToo() async throws {
        let h = try await SessionHarness(fixture: basic)
        let host = host(h)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("first turn") { h.status(id) == .idle }
        let result = await connect(host, "Example 2", id)
        #expect(!result.isError && h.manager.session(id)?.loginRequest?.connection == connector)
        // The login runs in its folder with the same settings: nothing of the repo starts there.
        let folder = h.worktrees[0].url
        #expect(await h.manager.connectionPlace(of: id) == ConnectionPlace(folder: folder, trusted: false, localSettings: true))
        try trust(h)
        #expect(await h.manager.connectionPlace(of: id) == ConnectionPlace(folder: folder, trusted: true, localSettings: true))
        await h.manager.shutdown()
    }

    /// Logging in does not help against a server that does not start, so Claude hears why instead.
    @Test func connectTellsWhyAServerDoesNotStart() async throws {
        let h = try await SessionHarness(fixture: basic)
        let status = try h.fixture("status.json", [#"{"mcpServers":[{"name":"docker","status":"failed","error":"Executable not found in $PATH: docker"},{"name":"off","status":"disabled"},{"name":"fine","status":"connected"}]}"#])
        h.configuration.extraEnvironment["FAKE_CLAUDE_CONNECTIONS"] = status.path
        h.restart()
        let host = host(h)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("first turn") { h.status(id) == .idle }
        // It is there at the second try, as the fake CLI connects everything.
        #expect(await connect(host, "docker", id).text.contains("docker is nu verbonden"))
        #expect(await connect(host, "off", id).isError)
        #expect(await connect(host, "fine", id).text.contains("al verbonden"))
        #expect(h.manager.session(id)?.loginRequest == nil)
        await h.manager.shutdown()
    }

    /// Whether a process has the hooks and servers of the repo is settled when it starts.
    @Test func afterTrustingARepoTheNextMessageHasWhatItBringsAlong() async throws {
        let h = try await SessionHarness(fixture: basic)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("first turn") { h.status(id) == .idle }
        #expect(h.launches[0].contains("--setting-sources"))
        h.manager.trustChanged(repoId: h.worktrees[0].repoId)
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.manager.runtime(id)?.hasProcess == true, "nothing changed yet")

        try trust(h)
        h.manager.trustChanged(repoId: h.worktrees[0].repoId)
        try await h.wait("process stopped") { h.manager.runtime(id)?.hasProcess == false }
        #expect(h.status(id) == .idle)
        h.manager.send("En nu?", to: id)
        try await h.wait("second turn") { h.launches.count == 2 && h.status(id) == .idle }
        #expect(!h.launches[1].contains("--setting-sources") && h.launches[1].contains("--resume"))
        await h.manager.shutdown()
    }

    @Test func everyAgentHasConnectAndIsToldNeverToSendYouToATerminal() async throws {
        let h = try await SessionHarness(fixture: basic, worktreeCount: 2)
        var agent = h.worktrees[1]
        agent.parentWorktreeId = h.worktrees[0].id
        try h.database.update(agent)
        let host = host(h)
        let main = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "hoi", model: .haiku, held: true)
        let delegated = try h.manager.startSession(worktreeId: agent.id!, prompt: "hoi", model: .haiku, held: true)
        let repo = try #require(try h.database.repos().first)
        for (session, worktree) in [(main, h.worktrees[0]), (delegated, agent)] {
            let launch = try #require(host.launch(for: session, worktree: worktree, repo: repo))
            #expect(launch.mcpServers == ["kestrel"] && launch.allowedTools == ["mcp__kestrel"])
            #expect(launch.systemPrompt.contains(AgentHost.connectionsLine))
        }
        func tools(_ id: Int64) async -> [String] {
            let reply = await host.handleMCP(server: "kestrel", message: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"], sessionId: id)
            return (reply?["result"]?["tools"]?.array ?? []).compactMap { $0["name"]?.string }
        }
        let (ofMain, ofDelegated) = (await tools(main.id!), await tools(delegated.id!))
        #expect(ofDelegated == ["connect"])
        #expect(ofMain.contains("connect") && ofMain.contains("delegate"))
    }

    @Test func aMainAgentHearsThatItsAgentWaitsForALogin() async throws {
        let h = try await SessionHarness(fixture: basic, worktreeCount: 2)
        var agent = h.worktrees[1]
        agent.parentWorktreeId = h.worktrees[0].id
        agent.name = "mail"
        try h.database.update(agent)
        let events = AgentEvents(database: h.database, git: TestTools.gitService, sessions: h.manager)
        h.manager.onStatusChanged = { events.sessionChanged($0, previous: $1) }
        _ = try h.manager.startSession(worktreeId: h.worktrees[0].id!, prompt: "hoi", model: .haiku, held: true)
        let id = try h.manager.startSession(worktreeId: agent.id!, prompt: "Lees de mail", model: .haiku).id!
        h.manager.requestLogin(connector, for: id)
        try await h.wait("waits") { h.manager.session(id)?.waitsForLogin == true }
        let texts = try h.database.undeliveredAgentEvents().map(\.text)
        #expect(texts.count == 1 && texts[0].contains("wacht tot de gebruiker inlogt bij Example 2"))
        await h.manager.shutdown()
    }
}
