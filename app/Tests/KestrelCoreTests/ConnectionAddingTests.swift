import Foundation
import Testing
@testable import KestrelCore

/// Adding and removing MCP servers from Kestrel (Besluiten, *Koppelingen toevoegen en verwijderen*): Claude Code keeps
/// them, so a terminal has them too.
extension ConnectionTests {
    func weather() -> ServerDraft {
        var draft = ServerDraft()
        draft.name = "weather"
        draft.address = "https://example.invalid/mcp"
        draft.headers = [.init(name: "Authorization", value: "Bearer s3cret")]
        return draft
    }

    func problem(_ work: () async throws -> Void) async -> String? {
        do {
            try await work()
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    // MARK: Adding

    @Test func aServerYouAddIsInClaudeCodeItself() async throws {
        let s = try await setup()
        await s.connections.refresh()
        try await s.connections.add(weather(), for: .everywhere)
        try await s.h.wait("listed") { s.connections.confirmations == ["weather": .added] }
        let added = try #require(s.connections.all.first { $0.name == "weather" })
        #expect(added.scope == "user" && added.canRemove && s.connections.problem == nil)
        // The key went over stdin: every program on the Mac can see arguments.
        #expect(s.requests.filter { $0.hasPrefix("ARGS mcp") } == ["ARGS mcp add-json --scope user weather -"])
        let saved = try String(contentsOf: s.folder.appendingPathComponent("servers/user/weather"), encoding: .utf8)
        #expect(JSONValue.parse(saved) == ["type": "http", "url": "https://example.invalid/mcp", "headers": ["Authorization": "Bearer s3cret"]])
        // You see it once.
        await s.connections.refresh()
        #expect(s.connections.confirmations.isEmpty && s.connections.all.contains { $0.name == "weather" })
    }

    /// `local` in Claude Code goes by the folder of the repo, and its worktrees have it too.
    @Test func aServerForOneRepoIsOnlyThere() async throws {
        let s = try await setup()
        let repo = try #require(try s.h.database.repos().first)
        try await s.connections.add(weather(), for: .repo(repo.id!))
        // Kestrel shows the list it is in.
        #expect(s.connections.scope == .repo(repo.id!))
        try await s.h.wait("listed") { s.connections.confirmations == ["weather": .added] }
        #expect(s.connections.all.first { $0.name == "weather" }?.scope == "local")
        #expect(s.requests.contains("ARGS mcp add-json --scope local weather -"))
        let folders = try FileManager.default.contentsOfDirectory(atPath: s.folder.appendingPathComponent("servers/local").path)
        #expect(folders.count == 1 && folders[0].hasSuffix("checkout"))

        await s.connections.show(.everywhere)
        #expect(s.connections.hasLoaded && s.connections.all.map(\.displayName) == ["Example Mail", "tickets", "files"])
        await s.connections.show(.repo(repo.id!))
        #expect(s.connections.all.contains { $0.name == "weather" })
    }

    @Test func aServerThatDoesNotCountYetSaysWhy() async throws {
        let s = try await setup()
        let repo = try #require(try s.h.database.repos().first)
        // Without trust a local settings file from git does not count, and with it the servers for this repo.
        let settings = repo.url.appendingPathComponent(".claude/settings.local.json")
        try FileManager.default.createDirectory(at: settings.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: settings)
        try await TestTools.git(["add", "-f", "."], in: repo.url)
        try await s.connections.add(weather(), for: .repo(repo.id!))
        try await s.h.wait("why") { s.connections.problem?.contains("Vertrouw de repo") == true }
        #expect(s.connections.confirmations.isEmpty && !s.connections.all.contains { $0.name == "weather" })
    }

    @Test func whatClaudeCodeRefusesIsNotAdded() async throws {
        let s = try await setup()
        await s.connections.refresh()
        try await s.connections.add(weather(), for: .everywhere)
        try await s.h.wait("listed") { !s.connections.confirmations.isEmpty }
        #expect(await problem { try await s.connections.add(weather(), for: .everywhere) }?.contains("al een server weather") == true)
        var incomplete = weather()
        incomplete.address = ""
        #expect(await problem { try await s.connections.add(incomplete, for: .everywhere) } != nil)
        #expect(s.requests.filter { $0.hasPrefix("ARGS mcp") }.count == 2)

        let refusing = try await setup(refusal: "Invalid configuration: no")
        #expect(await problem { try await refusing.connections.add(weather(), for: .everywhere) }
                == "Dat lukte niet. Claude Code meldt: Invalid configuration: no")
        let nothing = Connections(sessions: s.h.manager, folder: s.folder) { nil }
        #expect(await problem { try await nothing.add(weather(), for: .everywhere) }?.contains("niet gevonden") == true)
    }

    // MARK: Removing

    @Test func aServerYouRemoveIsGoneFromClaudeCode() async throws {
        let s = try await setup()
        let repo = try #require(try s.h.database.repos().first)
        try await s.connections.add(weather(), for: .repo(repo.id!))
        try await s.h.wait("listed") { !s.connections.confirmations.isEmpty }
        // From the list of a repo you can also remove what is for all projects.
        for name in ["weather", "files"] {
            await s.connections.remove(try #require(s.connections.all.first { $0.name == name }))
            #expect(!s.connections.all.contains { $0.name == name })
        }
        #expect(s.requests.filter { $0.hasPrefix("ARGS mcp remove") }
                == ["ARGS mcp remove --scope local weather", "ARGS mcp remove --scope user files"])
        #expect(s.connections.all.map(\.name) == ["claude.ai Example Mail", "tickets"] && s.connections.problem == nil)

        // A connector belongs to the account, and a server from `.mcp.json` to the repo.
        let connector = try #require(s.connections.all.first)
        #expect(!connector.canRemove && !Connection(name: "x", status: .connected, scope: "project").canRemove)
        await s.connections.remove(connector)
        #expect(s.requests.filter { $0.hasPrefix("ARGS mcp remove") }.count == 2)
        // Someone was faster in a terminal.
        let gone = Connection(name: "weather", status: .connected, scope: "local")
        await s.connections.remove(gone)
        #expect(s.connections.problem?.contains("No MCP server named") == true)
    }

    @Test func aRepoThatIsGoneLeavesTheListForAllProjects() async throws {
        let s = try await setup()
        await s.connections.show(.repo(99))
        #expect(s.connections.scope == .everywhere && s.connections.all.count == 3)
    }

    // MARK: Agents that run

    /// Two agents in one repo, and what the fake CLI says about new servers.
    func running(_ name: String) async throws -> (h: SessionHarness, id: Int64, servers: URL) {
        let h = try await SessionHarness(fixture: basic)
        let servers = h.dir.url.appendingPathComponent("servers", isDirectory: true)
        try FileManager.default.createDirectory(at: servers, withIntermediateDirectories: true)
        h.configuration.extraEnvironment["FAKE_CLAUDE_NEW_SERVERS"] = servers.path
        h.configuration.newServerRetry = .milliseconds(20)
        h.configuration.newServerTimeout = TestTools.patience
        try trust(h)
        h.restart()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: name, model: .haiku).id!
        try await h.wait("first turn") { h.status(id) == .idle }
        return (h, id, servers)
    }

    func reconnects(_ h: SessionHarness) -> Int { h.sentLines.filter { $0.contains("mcp_reconnect") }.count }

    @Test func anAgentThatRunsHasANewServerRightAway() async throws {
        let (h, id, servers) = try await running("hoi")
        let repo = try #require(try h.database.repos().first)
        await h.manager.serverAdded("weather", repoId: repo.id! + 1)
        #expect(reconnects(h) == 0, "for another repo")

        // Claude Code sees the new server only after a few seconds.
        let told = Task { await h.manager.serverAdded("weather", repoId: repo.id!) }
        try await h.wait("tried a few times") { reconnects(h) >= 3 }
        #expect(h.manager.runtime(id)?.servers.contains { $0.name == "weather" } == false)
        try Data().write(to: servers.appendingPathComponent("weather"))
        await told.value
        #expect(h.manager.runtime(id)?.servers.last == MCPServerStatus(name: "weather", status: "connected"))
        #expect(h.manager.runtime(id)?.hasProcess == true && h.launches.count == 1)

        // One that needs a login is known, so a login later reaches the agent.
        try Data("Server status: needs-auth".utf8).write(to: servers.appendingPathComponent("tickets"))
        await h.manager.serverAdded("tickets", repoId: nil)
        #expect(h.manager.runtime(id)?.servers.last?.status == "needs-auth")
        try Data().write(to: servers.appendingPathComponent("tickets"))
        await h.manager.connectionReady("tickets")
        #expect(h.manager.runtime(id)?.servers.last?.status == "connected")
        await h.manager.shutdown()
    }

    /// A process keeps a server that was removed, so it starts anew.
    @Test func anAgentThatRunsLosesAServerYouRemove() async throws {
        let (h, id, _) = try await running("hoi")
        h.manager.serverRemoved("weather", repoId: nil)
        let known = try #require(h.manager.runtime(id)?.servers.last { $0.name != "kestrel" }?.name)
        h.manager.serverRemoved(known, repoId: 99)
        try await Task.sleep(for: .milliseconds(100))
        #expect(h.manager.runtime(id)?.hasProcess == true, "it has no such server, or the server was for another repo")

        h.manager.serverRemoved(known, repoId: nil)
        try await h.wait("process stopped") { h.manager.runtime(id)?.hasProcess == false }
        #expect(h.status(id) == .idle)
        h.manager.send("En nu?", to: id)
        try await h.wait("second turn") { h.launches.count == 2 && h.status(id) == .idle }
        #expect(h.launches[1].contains("--resume"))
        await h.manager.shutdown()
    }
}
