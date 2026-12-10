import Foundation
import GRDB
import Testing
@testable import KestrelCore

/// A repo with an origin and one worktree of the user, a session manager on the fake `claude` and an orchestrator.
/// Unless a test passes a fixture, every turn of every session answers "ok n".
@MainActor
final class OrchestratorHarness {
    let dir: TempDir
    let database: AppDatabase
    let checkout: URL
    let repo: Repo
    /// The repo's project, with only *Meerdere onderdelen* until a test adds areas.
    let projectId: Int64
    let userWorktree: Worktree
    let log: URL
    let manager: SessionManager
    let signalMonitor: SignalMonitor
    let orchestrator: Orchestrator
    var attention: [OrchestratorAttention] = []

    init(fixture: URL? = nil, maxParallel: Int = 4) async throws {
        dir = try TempDir()
        database = try AppDatabase.inMemory()
        log = dir.url.appendingPathComponent("fake.log")
        var settings = try database.settings()
        settings.claudePath = Fixtures.fakeClaude.path
        settings.maxParallel = maxParallel
        try database.save(settings)

        let (checkout, origin) = try await TestTools.makeRepoWithRemote(in: dir)
        self.checkout = checkout
        repo = try database.insert(Repo(
            name: "demo", path: checkout.path, remote: origin.path, defaultBranch: "main",
            worktreeRoot: dir.url.appendingPathComponent("wt").path, portRangeStart: 3001, portRangeEnd: 3010))
        projectId = try database.createProject(name: "Demo", color: .blue, repoIds: [repo.id!]).id!
        let path = dir.url.appendingPathComponent("wt/feat-user", isDirectory: true)
        try await TestTools.git(["worktree", "add", "-q", "-b", "feat-user", path.path, "origin/main"], in: checkout)
        userWorktree = try database.insert(Worktree(
            repoId: repo.id!, path: path.path, branch: "feat-user", baseBranch: "origin/main", port: 3001, setupState: .skipped))

        let turns = try Self.turns(in: dir, count: 12)
        var configuration = SessionManager.Configuration()
        configuration.stopGrace = .seconds(5)
        configuration.home = dir.url.appendingPathComponent("home", isDirectory: true)
        configuration.extraEnvironment = ["FAKE_CLAUDE_FIXTURE": (fixture ?? turns).path, "FAKE_CLAUDE_LOG": log.path]
        manager = SessionManager(database: database, git: TestTools.gitService, configuration: configuration)
        manager.reload()
        signalMonitor = SignalMonitor(database: database, git: TestTools.gitService, sessions: manager)
        var orchestratorConfiguration = Orchestrator.Configuration()
        // Long enough that only `flushEvents` delivers in a test.
        orchestratorConfiguration.eventDelay = .seconds(60)
        orchestrator = Orchestrator(database: database, git: TestTools.gitService, sessions: manager, signalMonitor: signalMonitor,
                                    configuration: orchestratorConfiguration)
        manager.onStatusChanged = { [weak orchestrator] session, previous in
            orchestrator?.sessionChanged(session, previous: previous)
        }
        orchestrator.onAttention = { [weak self] in self?.attention.append($0) }
    }

    var repoId: Int64 { repo.id! }

    /// A fixture of `count` short turns.
    static func turns(in dir: TempDir, count: Int) throws -> URL {
        var lines: [String] = []
        for n in 1...count {
            lines.append(#"{"type":"system","subtype":"init","session_id":"x","model":"claude-sonnet-5-5"}"#)
            lines.append(#"{"type":"assistant","message":{"id":"m\#(n)","model":"claude-sonnet-5-5","role":"assistant","content":[{"type":"text","text":"ok \#(n)"}]}}"#)
            lines.append(#"{"type":"result","subtype":"success","is_error":false,"result":"ok \#(n)","usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0}"#)
        }
        let url = dir.url.appendingPathComponent("turns.jsonl")
        try (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func wait(_ what: String, timeout: Duration = .seconds(15), until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TestError("timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func logText() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }

    /// Every line any fake `claude` read on stdin.
    var sentLines: [String] {
        logText().split(separator: "\n").map(String.init).filter { $0.hasPrefix("IN ") }
    }

    /// The messages a session got, in its conversation.
    func messages(_ sessionId: Int64) -> [String] {
        (manager.runtime(sessionId)?.conversation.items ?? []).compactMap { item -> String? in
            guard case .user(let text, _) = item.kind else { return nil }
            return text
        }
    }

    func idle(_ sessionId: Int64) -> Bool {
        manager.session(sessionId)?.status == .idle && manager.runtime(sessionId)?.isWorking == false
    }

    /// Starts a goal and waits for the orchestrator's first turn.
    func startGoal(_ text: String = "Voeg een export toe") async throws -> (goal: OrchestratorGoal, sessionId: Int64) {
        let goal = try await orchestrator.startGoal(repoId: repoId, text: text)
        let sessionId = try #require(goal.sessionId)
        try await wait("first turn of the orchestrator") { idle(sessionId) }
        return (goal, sessionId)
    }

    /// A goal with an approved plan of these subtasks, the orchestrator idle again.
    func planned(_ titles: [String]) async throws -> (goal: OrchestratorGoal, sessionId: Int64) {
        let (goal, sessionId) = try await startGoal()
        let tasks = JSONValue.array(titles.map { ["title": .string($0), "prompt": .string("Doe: \($0)")] })
        let proposed = await call("propose_plan", ["tasks": tasks], sessionId: sessionId)
        #expect(!proposed.isError, "\(proposed.text)")
        orchestrator.approvePlan(goalId: goal.id!)
        try await wait("approval delivered") {
            messages(sessionId).last?.contains("goedgekeurd") == true && idle(sessionId)
        }
        return (orchestrator.goals(repoId: repoId).first ?? goal, sessionId)
    }

    /// One tool call, as the CLI sends it.
    func call(_ tool: String, _ arguments: JSONValue = [:], sessionId: Int64) async -> MCPToolServer.ToolResult {
        let reply = await orchestrator.handleMCP(server: Orchestrator.serverName, message: [
            "jsonrpc": "2.0", "id": 7, "method": "tools/call",
            "params": ["name": .string(tool), "arguments": arguments],
        ], sessionId: sessionId)
        let text = reply?["result"]?["content"]?.array?.first?["text"]?.string ?? ""
        return MCPToolServer.ToolResult(text, isError: reply?["result"]?["isError"]?.bool ?? true)
    }

    func addWorktree(_ branch: String, pr: Int? = nil) async throws -> Worktree {
        let path = dir.url.appendingPathComponent("wt/" + branch.replacingOccurrences(of: "/", with: "-"), isDirectory: true)
        try await TestTools.git(["worktree", "add", "-q", "-b", branch, path.path, "origin/main"], in: checkout)
        var worktree = Worktree(repoId: repoId, path: path.path, branch: branch, baseBranch: "origin/main", port: nil,
                                setupState: .skipped)
        worktree.prNumber = pr
        return try database.insert(worktree)
    }
}

// MARK: - Read-only policy

@Suite struct OrchestratorPolicyTests {
    let folders = [URL(fileURLWithPath: "/Users/user/.worktrees/demo", isDirectory: true),
                   URL(fileURLWithPath: "/Users/user/code/demo", isDirectory: true)]

    @Test func readingGitCommandsInTheRepoAreAllowed() {
        for command in [
            "git -C /Users/user/.worktrees/demo/feat-a diff origin/main",
            "git -C '/Users/user/.worktrees/demo/feat b' log --oneline -5",
            "git --no-pager -C /Users/user/code/demo show HEAD:README.md",
            "git -C /Users/user/code/demo diff --stat origin/main...HEAD",
            "git diff --name-only",
            "git log --format=%H -3",
        ] {
            #expect(OrchestratorPolicy.allowsBash(command, folders: folders), "\(command)")
        }
    }

    @Test func everythingElseIsRefused() {
        for command in [
            "git push origin main", "git commit -am x", "git checkout main", "git merge origin/main", "git status",
            "git -C /etc diff", "git -C /Users/user/.worktrees/demo/../other diff", "git -C relative/path diff",
            "git -C /Users/user/.worktrees/demo-other diff", "git -C", "git",
            "git diff --output=/tmp/x", "git diff --ext-diff", "git log --textconv", "git -c core.pager=sh log",
            "git log -c", "git log --exec=x", "git diff | sh", "git log; rm -rf /", "git log $(whoami)", "git log `whoami`",
            "git log \"$HOME\"", "rm -rf build", "ls", "cat README.md", "git log > out.txt", "git log &", "git diff\nrm x",
            "git show 'unterminated", "", "  ",
        ] {
            #expect(!OrchestratorPolicy.allowsBash(command, folders: folders), "\(command)")
        }
    }
}

// MARK: - MCP server

@Suite @MainActor struct MCPToolServerTests {
    let server = MCPToolServer(name: "kestrel", version: "1", tools: OrchestratorText.tools)

    final class Calls { var made: [(String, JSONValue)] = [] }

    @Test func handshakeAndToolList() async throws {
        let initialize = await server.reply(to: [
            "jsonrpc": "2.0", "id": 0, "method": "initialize",
            "params": ["protocolVersion": "2025-11-25", "capabilities": [:]],
        ]) { _, _ in .init("") }
        #expect(initialize?["id"] == 0)
        #expect(initialize?["result"]?["protocolVersion"]?.string == "2025-11-25")
        #expect(initialize?["result"]?["serverInfo"]?["name"]?.string == "kestrel")
        #expect(initialize?["result"]?["capabilities"]?["tools"] != nil)

        let notification = await server.reply(to: ["jsonrpc": "2.0", "method": "notifications/initialized"]) { _, _ in .init("") }
        #expect(notification == nil)

        let list = await server.reply(to: ["jsonrpc": "2.0", "id": 1, "method": "tools/list"]) { _, _ in .init("") }
        let tools = try #require(list?["result"]?["tools"]?.array)
        let names = tools.compactMap { $0["name"]?.string }
        #expect(names == ["propose_plan", "request_budget", "split_task", "status", "start_task", "send_to_session",
                          "update_with_main", "read_session", "finish_task", "finish_goal"])
        // Merging and approving stay with the user (SPEC, "Orchestrator": grenzen).
        #expect(!names.contains { $0.contains("merge") || $0.contains("approve") || $0.contains("remove") })
        for tool in tools {
            #expect(tool["_meta"]?["anthropic/alwaysLoad"]?.bool == true)
            #expect(tool["inputSchema"]?["type"]?.string == "object")
            let description = tool["description"]?.string ?? ""
            #expect(description.count > 20)
        }

        #expect(await server.reply(to: ["jsonrpc": "2.0", "id": 2, "method": "ping"]) { _, _ in .init("") }?["result"] == [:])
        let unknown = await server.reply(to: ["jsonrpc": "2.0", "id": 3, "method": "resources/list"]) { _, _ in .init("") }
        #expect(unknown?["error"]?["code"]?.int == -32601)
    }

    @Test func toolCallsGoToTheClosure() async throws {
        let calls = Calls()
        let reply = await server.reply(to: [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call",
            "params": ["name": "start_task", "arguments": ["task": 2], "_meta": ["claudecode/toolUseId": "toolu_1"]],
        ]) { name, arguments in
            calls.made.append((name, arguments))
            return .init("gestart")
        }
        #expect(calls.made.map(\.0) == ["start_task"])
        #expect(calls.made.first?.1["task"]?.int == 2)
        #expect(reply?["id"] == 4)
        #expect(reply?["result"]?["content"]?.array?.first?["text"]?.string == "gestart")
        #expect(reply?["result"]?["isError"]?.bool == false)

        let unknown = await server.reply(to: [
            "jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": ["name": "merge", "arguments": [:]],
        ]) { name, arguments in
            calls.made.append((name, arguments))
            return .init("")
        }
        #expect(calls.made.count == 1)
        #expect(unknown?["result"]?["isError"]?.bool == true)
    }
}

// MARK: - Storage

@Suite struct OrchestratorStoreTests {
    func database() throws -> (AppDatabase, Repo) {
        let database = try AppDatabase.inMemory()
        let repo = try database.insert(Repo(name: "r", path: "/tmp/r", remote: nil, defaultBranch: "main",
                                            worktreeRoot: "/tmp/wt", portRangeStart: 1, portRangeEnd: 2))
        return (database, repo)
    }

    @Test func goalsAndTasksRoundTrip() throws {
        let (database, repo) = try database()
        let old = try database.insert(OrchestratorGoal(repoId: repo.id!, text: "Oud doel", status: .done,
                                                   createdAt: Date(timeIntervalSinceNow: -3600)))
        var goal = try database.insert(OrchestratorGoal(repoId: repo.id!, text: "Export\nmet csv"))
        #expect(goal.title == "Export")
        #expect(try database.goals(repoId: repo.id!).map(\.id) == [goal.id, old.id])
        #expect(try database.activeGoals().map(\.id) == [goal.id])
        goal.status = .awaitingApproval
        goal.planSummary = "Eerst de API."
        try database.update(goal)
        let reread = try #require(try database.goal(id: goal.id!))
        #expect(reread.status == .awaitingApproval)
        #expect(reread.planSummary == "Eerst de API.")

        var second = try database.insert(OrchestratorTask(goalId: goal.id!, number: 2, title: "Scherm", prompt: "b", step: 2))
        var first = try database.insert(OrchestratorTask(goalId: goal.id!, number: 1, title: "API", prompt: "a"))
        first.record("Starten", reason: "  Eerst de basis. ")
        first.record("Sessie gestart", reason: "  ")
        first.status = .started
        try database.update(first)
        let stored = try database.tasks(goalId: goal.id!)
        #expect(stored.map(\.number) == [1, 2])
        #expect(stored[0].log.map(\.action) == ["Starten", "Sessie gestart"])
        #expect(stored[0].log.map(\.reason) == ["Eerst de basis.", nil])
        #expect(stored[0].displayStatus(session: nil) == "Wordt gestart")
        #expect(stored[1].displayStatus(session: nil) == "Gepland")
        second.status = .done
        try database.delete(second)
        #expect(try database.tasks(goalId: goal.id!).map(\.number) == [1])
    }

    @Test func theOrchestratorsWorktreeIsNotInTheList() throws {
        let (database, repo) = try database()
        _ = try database.insert(Worktree(repoId: repo.id!, path: "/tmp/wt/a", branch: "a", baseBranch: "origin/main",
                                         port: nil, setupState: .skipped))
        var own = Worktree(repoId: repo.id!, path: "/tmp/wt/_orchestrator", branch: "_orchestrator", baseBranch: "origin/main",
                           port: nil, setupState: .skipped)
        own.isOrchestrator = true
        own = try database.insert(own)
        #expect(try database.worktrees(repoId: repo.id!).map(\.branch) == ["a"])
        #expect(try database.orchestratorWorktree(repoId: repo.id!)?.id == own.id)
        #expect(try database.worktree(id: own.id!)?.isOrchestrator == true)
    }

    @Test func orchestratorModelIsStored() throws {
        let (database, repo) = try database()
        #expect(try database.orchestratorSettings(repoId: repo.id!).orchestratorModel == .sonnet)
        try database.save(OrchestratorSettings(repoId: repo.id!, autoUpdate: false, orchestratorModel: .opus))
        #expect(try database.orchestratorSettings(repoId: repo.id!).orchestratorModel == .opus)
    }

    @Test func upgradingFromV5KeepsWorktreesAndSettings() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let old = try DatabaseQueue(path: paths.databaseFile.path)
        try AppDatabase.migrator.migrate(old, upTo: "v5")
        try old.write { db in
            try db.execute(sql: """
                INSERT INTO repo (name, path, defaultBranch, worktreeRoot, portRangeStart, portRangeEnd, createdAt)
                VALUES ('r', '/tmp/r', 'main', '/tmp/wt', 1, 2, '2026-12-01 10:00:00.000')
                """)
            try db.execute(sql: """
                INSERT INTO worktree (repoId, path, branch, baseBranch, createdAt, status, setupState)
                VALUES (1, '/tmp/wt/a', 'a', 'origin/main', '2026-12-01 10:00:00.000', 'active', 'skipped')
                """)
            try db.execute(sql: "INSERT INTO seinhuisSettings (repoId, autoUpdate) VALUES (1, 1)")
        }
        try old.close()

        let database = try AppDatabase.open(paths: paths)
        #expect(database.backupFile?.lastPathComponent.hasSuffix("-v5.sqlite") == true)
        #expect(try database.worktrees(repoId: 1).map(\.isOrchestrator) == [false])
        let settings = try database.orchestratorSettings(repoId: 1)
        #expect(settings.autoUpdate)
        #expect(settings.orchestratorModel == .sonnet)
        #expect(try database.goals(repoId: 1).isEmpty)
    }
}

// MARK: - The orchestrator

@Suite @MainActor struct OrchestratorTests {
    @Test func aGoalStartsAReadingOrchestratorInItsOwnWorktree() async throws {
        let h = try await OrchestratorHarness()
        let (goal, sessionId) = try await h.startGoal("Voeg een export toe\nmet csv")
        #expect(goal.status == .planning)
        let session = try #require(h.manager.session(sessionId))
        #expect(session.title == "Doel: Voeg een export toe")
        #expect(session.model == .sonnet)
        #expect(session.permissionMode == .default)

        let worktree = try #require(try h.database.orchestratorWorktree(repoId: h.repoId))
        #expect(worktree.isOrchestrator)
        #expect(worktree.id == session.worktreeId)
        #expect(worktree.url.lastPathComponent == "_orchestrator")
        #expect(worktree.baseBranch == "origin/main")
        #expect(try h.database.worktrees(repoId: h.repoId).map(\.branch) == ["feat-user"])
        let head = try await TestTools.git(["rev-parse", "--abbrev-ref", "HEAD"], in: worktree.url)
        #expect(head.trimmingCharacters(in: .whitespacesAndNewlines) == "HEAD")

        let log = h.logText()
        #expect(log.contains("--model sonnet --permission-mode default"))
        #expect(log.contains("--allowedTools mcp__kestrel"))
        #expect(log.contains("--append-system-prompt Je bent de orchestrator in Kestrel"))
        #expect(log.contains("--tools Read,Grep,Glob,Bash,AskUserQuestion"))
        #expect(log.contains("--add-dir \(h.repo.worktreeRootURL.path)"))
        #expect(log.contains("--add-dir \(h.checkout.path)"))
        let first = try #require(h.sentLines.first)
        #expect(first.contains("\"subtype\":\"initialize\"") && first.contains("sdkMcpServers") && first.contains("kestrel"))

        // The first message holds the goal and the overview.
        let message = try #require(h.messages(sessionId).first)
        #expect(message.contains("Voeg een export toe\nmet csv"))
        #expect(message.contains("- feat-user (van de gebruiker)"))
        // The answer to `initialize` (with the account) is summarised, not kept.
        let runtime = try #require(h.manager.runtime(sessionId))
        #expect(runtime.log.entries.contains { $0.summary == "initialize · ok" && $0.json == nil })
        // After each turn Kestrel asks how full its context is.
        try await h.wait("context usage") { runtime.contextUsage != nil }
        #expect(runtime.contextUsage == ContextUsage(totalTokens: 42000, maxTokens: 200000))
        #expect(runtime.contextUsage?.percentage == 21)
        #expect(h.sentLines.contains { $0.contains("get_context_usage") })

        await #expect(throws: OrchestratorError.emptyGoal) { try await h.orchestrator.startGoal(repoId: h.repoId, text: "  ") }
        await h.manager.shutdown()
    }

    @Test func aPlanWaitsForApprovalAndCanBeRevised() async throws {
        let h = try await OrchestratorHarness()
        let (goal, sessionId) = try await h.startGoal()
        let goalId = try #require(goal.id)
        #expect(await h.call("start_task", ["task": 1], sessionId: sessionId).isError)
        #expect(await h.call("propose_plan", ["tasks": []], sessionId: sessionId).isError)

        let proposed = await h.call("propose_plan", [
            "summary": "Eerst de API, dan het scherm.",
            "tasks": [
                ["title": "API voor export", "prompt": "Maak de API.", "step": 1],
                ["title": "Scherm voor export", "prompt": "Maak het scherm.", "step": 2],
                ["title": " ", "prompt": "zonder titel"],
            ],
        ], sessionId: sessionId)
        #expect(!proposed.isError)
        #expect(proposed.text.contains("deeltaken 1–2"))
        #expect(h.orchestrator.goals(repoId: h.repoId).first?.status == .awaitingApproval)
        #expect(h.orchestrator.goals(repoId: h.repoId).first?.planSummary == "Eerst de API, dan het scherm.")
        #expect(h.orchestrator.tasks(goalId: goalId).map(\.number) == [1, 2])
        #expect(h.orchestrator.tasks(goalId: goalId).map(\.step) == [1, 2])
        #expect(h.attention == [.planReady(goalId: goalId, repoId: h.repoId)])
        #expect(await h.call("start_task", ["task": 1], sessionId: sessionId).isError)

        let status = await h.call("status", sessionId: sessionId)
        #expect(status.text.contains("Doel: Voeg een export toe · Wacht op akkoord"))
        #expect(status.text.contains("1. API voor export · Gepland · stap 1"))
        #expect(status.text.contains("2. Scherm voor export · Gepland · stap 2"))

        // *Aanpassen…*: back to planning, with the feedback.
        h.orchestrator.revisePlan(goalId: goalId, feedback: "Alleen de API graag.")
        #expect(h.orchestrator.goals(repoId: h.repoId).first?.status == .planning)
        try await h.wait("feedback delivered") {
            h.messages(sessionId).last?.contains("Alleen de API graag.") == true && h.idle(sessionId)
        }

        // A new plan replaces the subtasks that did not start.
        _ = await h.call("propose_plan", ["tasks": [["title": "Alleen de API", "prompt": "Maak de API."]]], sessionId: sessionId)
        #expect(h.orchestrator.tasks(goalId: goalId).map(\.title) == ["Alleen de API"])
        #expect(h.orchestrator.tasks(goalId: goalId).map(\.number) == [1])
        #expect(try h.database.tasks(goalId: goalId).count == 1)

        h.orchestrator.approvePlan(goalId: goalId)
        #expect(h.orchestrator.goals(repoId: h.repoId).first?.status == .running)
        try await h.wait("approval delivered") { h.messages(sessionId).last?.contains("goedgekeurd") == true }
        await h.manager.shutdown()
    }

    @Test func aTaskForARunningGoalGoesToItsOrchestrator() async throws {
        let h = try await OrchestratorHarness()
        let (goal, sessionId) = try await h.startGoal()
        let goalId = try #require(goal.id)
        _ = await h.call("propose_plan", ["tasks": [["title": "API", "prompt": "Maak de API."]]], sessionId: sessionId)

        // While the plan waits, the task is feedback on the plan.
        h.orchestrator.addTask(goalId: goalId, text: "  Ook een CSV-knop.  ")
        #expect(h.orchestrator.goals(repoId: h.repoId).first?.status == .planning)
        try await h.wait("feedback delivered") {
            h.messages(sessionId).last?.contains("Voeg deze taak toe: Ook een CSV-knop.") == true && h.idle(sessionId)
        }

        _ = await h.call("propose_plan", ["tasks": [["title": "API", "prompt": "Maak de API."]]], sessionId: sessionId)
        h.orchestrator.approvePlan(goalId: goalId)
        try await h.wait("approval delivered") { h.messages(sessionId).last?.contains("goedgekeurd") == true && h.idle(sessionId) }

        // Once it runs, the orchestrator hears the task and proposes its plan again.
        h.orchestrator.addTask(goalId: goalId, text: "Ook een PDF-knop.")
        h.orchestrator.addTask(goalId: goalId, text: "   ")
        #expect(h.orchestrator.goals(repoId: h.repoId).first?.status == .running)
        try await h.wait("task delivered") {
            h.messages(sessionId).last?.contains("De gebruiker geeft je er een taak bij:\n\nOok een PDF-knop.") == true
        }
        #expect(h.messages(sessionId).last?.contains("propose_plan") == true)
        await h.manager.shutdown()
    }

    @Test func startTaskMakesAWorktreeAndASessionAndHearsItsTurn() async throws {
        let h = try await OrchestratorHarness()
        let (goal, sessionId) = try await h.planned(["Export API", "Export scherm"])
        let goalId = try #require(goal.id)
        let started = await h.call("start_task", ["task": 1, "reason": "Eerst de basis."], sessionId: sessionId)
        #expect(!started.isError)
        #expect(await h.call("start_task", ["task": 1], sessionId: sessionId).isError)
        #expect(await h.call("start_task", ["task": 9], sessionId: sessionId).isError)
        try await h.wait("subtask session") { h.orchestrator.tasks(goalId: goalId).first?.sessionId != nil }

        let task = try #require(h.orchestrator.tasks(goalId: goalId).first)
        #expect(task.status == .started)
        let worktreeId = try #require(task.worktreeId)
        let worktree = try #require(try h.database.worktree(id: worktreeId))
        #expect(worktree.branch == "feat/export-api")
        #expect(!worktree.isOrchestrator)
        #expect(h.orchestrator.task(worktreeId: worktreeId)?.number == 1)
        let taskSession = try #require(task.sessionId)
        #expect(h.manager.session(taskSession)?.worktreeId == worktree.id)
        #expect(task.log.first { $0.action == "Starten" }?.reason == "Eerst de basis.")
        #expect(task.log.map(\.action).contains("Worktree feat/export-api aangemaakt"))
        #expect(task.log.map(\.action).contains("Sessie gestart"))

        // Its turn ends: one event waits for the orchestrator, then goes as one message.
        try await h.wait("subtask turn") { h.messages(taskSession).first == "Export API\n\nDoe: Export API" && h.idle(taskSession) }
        try await h.wait("event queued") { h.orchestrator.pendingEvents[goalId]?.isEmpty == false }
        h.orchestrator.flushEvents()
        try await h.wait("event delivered") {
            h.messages(sessionId).last?.contains("Deeltaak 1 (feat/export-api): de beurt is klaar, zonder wijzigingen") == true
        }

        // A message to its own subtask goes right away.
        try await h.wait("orchestrator idle") { h.idle(sessionId) }
        let sent = await h.call("send_to_session", ["task": 1, "message": "Voeg tests toe.", "reason": "Geen tests"], sessionId: sessionId)
        #expect(!sent.isError)
        try await h.wait("follow-up delivered") { h.messages(taskSession).last == "Voeg tests toe." }
        #expect(h.orchestrator.tasks(goalId: goalId)[0].log.last?.reason == "Geen tests")
        #expect(h.orchestrator.cards.isEmpty)
        await h.manager.shutdown()
    }

    @Test func messagesToTheUsersSessionsBecomeCards() async throws {
        let h = try await OrchestratorHarness()
        let (goal, sessionId) = try await h.planned(["Export API"])
        let goalId = try #require(goal.id)
        let userWorktreeId = try #require(h.userWorktree.id)
        #expect(await h.call("send_to_session", ["task": 1, "message": "x"], sessionId: sessionId).isError)
        #expect(await h.call("send_to_session", ["branch": "bestaat-niet", "message": "x"], sessionId: sessionId).isError)
        #expect(await h.call("send_to_session", ["branch": "feat-user", "message": " "], sessionId: sessionId).isError)

        let result = await h.call("send_to_session", [
            "branch": "feat-user", "message": "Pas op: ik wijzig export.swift.", "reason": "Overlap",
        ], sessionId: sessionId)
        #expect(!result.isError)
        let card = try #require(h.orchestrator.cards(repoId: h.repoId).first)
        #expect(card.branch == "feat-user")
        #expect(card.reason == "Overlap")
        #expect(h.attention.last == .messageCard(id: card.id, repoId: h.repoId))
        #expect(h.manager.sessions(worktreeId: userWorktreeId).isEmpty)

        // *Doorsturen*: without a session in the worktree a new one starts with the text.
        h.orchestrator.approveCard(card.id)
        #expect(h.orchestrator.cards.isEmpty)
        let userSession = try #require(h.manager.sessions(worktreeId: userWorktreeId).first?.id)
        try await h.wait("card delivered") { h.messages(userSession).first == "Pas op: ik wijzig export.swift." }

        _ = await h.call("send_to_session", ["branch": "feat-user", "message": "Nog iets"], sessionId: sessionId)
        let second = try #require(h.orchestrator.cards.first)
        h.orchestrator.dismissCard(second.id)
        #expect(h.orchestrator.cards.isEmpty)
        #expect(h.orchestrator.pendingEvents[goalId]?.count == 2)
        #expect(h.messages(userSession).count == 1)
        h.orchestrator.flushEvents()
        try await h.wait("decisions delivered") { h.messages(sessionId).last?.contains("niet doorgestuurd") == true }
        #expect(h.messages(sessionId).last?.contains("De gebruiker heeft je bericht aan feat-user doorgestuurd.") == true)
        await h.manager.shutdown()
    }

    @Test func eventsCloseTogetherBecomeOneMessage() async throws {
        let h = try await OrchestratorHarness()
        let (goal, sessionId) = try await h.planned(["Export API", "Export scherm"])
        let goalId = try #require(goal.id)
        let a = try await h.addWorktree("feat/a", pr: 12)
        let b = try await h.addWorktree("feat/b")
        var tasks = h.orchestrator.tasks(goalId: goalId)
        for (index, worktree) in [a, b].enumerated() {
            tasks[index].status = .started
            tasks[index].worktreeId = worktree.id
            h.orchestrator.saveTask(tasks[index])
        }
        let before = h.messages(sessionId).count

        h.orchestrator.checksFailed(a, checks: [CheckRun(name: "test", state: "FAILURE", bucket: .fail),
                                                CheckRun(name: "lint", state: "SUCCESS", bucket: .pass)])
        let signals = RepoSignals(repoId: h.repoId, base: "origin/main", overlaps: [
            WorktreeOverlap(first: a.id!, second: b.id!, files: ["x.swift"], conflicts: ["x.swift"]),
        ])
        h.orchestrator.conflict(.pair(a.id!, b.id!), signals: signals)
        // The user's own worktree is not the orchestrator's business.
        h.orchestrator.conflict(.base(worktreeId: h.userWorktree.id!), signals: signals)
        h.orchestrator.merged(b, info: PullRequestInfo(number: 13, url: "https://example.invalid/pr/13", state: .merged))
        #expect(h.orchestrator.pendingEvents[goalId]?.count == 3)
        #expect(h.orchestrator.tasks(goalId: goalId)[1].log.last?.action == "Pull request #13 gemerged")

        try await Task.sleep(for: .milliseconds(200))
        #expect(h.messages(sessionId).count == before)
        h.orchestrator.flushEvents()
        try await h.wait("one message") { h.messages(sessionId).count == before + 1 }
        let message = try #require(h.messages(sessionId).last)
        #expect(message.hasPrefix("Gebeurtenissen in je deeltaken:"))
        #expect(message.contains("- Deeltaak 1 (feat/a): de CI van pull request #12 is rood (test)."))
        #expect(message.contains("- Deeltaak 1 (feat/a): nieuw conflict met feat/b in x.swift."))
        #expect(message.contains("- Deeltaak 2 (feat/b): pull request #13 is gemerged."))
        #expect(h.orchestrator.pendingEvents[goalId] == nil)
        await h.manager.shutdown()
    }

    @Test func aGoalIsDoneOnlyWhenNoSubtaskRuns() async throws {
        let h = try await OrchestratorHarness()
        let (goal, sessionId) = try await h.planned(["Export API", "Export scherm"])
        let goalId = try #require(goal.id)
        _ = await h.call("start_task", ["task": 1], sessionId: sessionId)
        try await h.wait("subtask session") { h.orchestrator.tasks(goalId: goalId).first?.sessionId != nil }

        let early = await h.call("finish_goal", ["summary": "Klaar."], sessionId: sessionId)
        #expect(early.isError)
        #expect(early.text.contains("Deeltaken 1 lopen nog"))
        // No `gh` in this harness: no pull request.
        #expect(await h.call("finish_task", ["task": 1, "pull_request": true], sessionId: sessionId).isError)
        #expect(!(await h.call("finish_task", ["task": 1, "reason": "Diff nagekeken"], sessionId: sessionId).isError))
        #expect(!(await h.call("finish_task", ["task": 2], sessionId: sessionId).isError))
        #expect(await h.call("finish_task", ["task": 2], sessionId: sessionId).isError)
        #expect(h.orchestrator.tasks(goalId: goalId).map(\.status) == [.done, .stopped])

        let done = await h.call("finish_goal", ["summary": "Export staat erin."], sessionId: sessionId)
        #expect(!done.isError)
        #expect(h.orchestrator.goals(repoId: h.repoId).first == nil)
        let stored = try #require(try h.database.goal(id: goalId))
        #expect(stored.status == .done)
        #expect(stored.summary == "Export staat erin.")
        #expect(stored.endedAt != nil)
        #expect(h.attention.last == .goalDone(goalId: goalId, repoId: h.repoId, summary: "Export staat erin."))
        #expect(await h.call("status", sessionId: sessionId).isError)
        #expect(h.orchestrator.history(repoId: h.repoId).map(\.id) == [goalId])
        await h.manager.shutdown()
    }

    @Test func stoppingAGoalLeavesTheSessionsOfItsSubtasks() async throws {
        let h = try await OrchestratorHarness()
        let (goal, sessionId) = try await h.planned(["Export API", "Export scherm"])
        let goalId = try #require(goal.id)
        _ = await h.call("start_task", ["task": 1], sessionId: sessionId)
        try await h.wait("subtask session") { h.orchestrator.tasks(goalId: goalId).first?.sessionId != nil }
        let taskSession = try #require(h.orchestrator.tasks(goalId: goalId).first?.sessionId)
        _ = await h.call("send_to_session", ["branch": "feat-user", "message": "Kaart"], sessionId: sessionId)
        #expect(h.orchestrator.cards.count == 1)

        h.orchestrator.stopGoal(goalId: goalId)
        #expect(h.orchestrator.goals(repoId: h.repoId).first == nil)
        #expect(h.orchestrator.cards.isEmpty)
        let stored = try #require(try h.database.goal(id: goalId))
        #expect(stored.status == .stopped)
        #expect(stored.endedAt != nil)
        let tasks = try h.database.tasks(goalId: goalId)
        #expect(tasks.map(\.status) == [.stopped, .stopped])
        #expect(tasks[0].log.last?.action == "Doel gestopt; de sessie blijft als gewone sessie")
        #expect(tasks[1].log.last?.action == "Doel beëindigd")
        #expect(h.manager.session(sessionId)?.status == .done)
        #expect(h.manager.session(taskSession).map { $0.status != .done } == true)
        #expect(await h.call("status", sessionId: sessionId).isError)

        // A new goal uses the same worktree.
        let next = try await h.orchestrator.startGoal(repoId: h.repoId, text: "Volgende stap")
        let nextSession = try #require(next.sessionId)
        #expect(h.manager.session(nextSession)?.worktreeId == h.manager.session(sessionId)?.worktreeId)
        await h.manager.shutdown()
    }

    @Test func theOrchestratorOnlyReads() async throws {
        let h = try await OrchestratorHarness()
        let (_, sessionId) = try await h.startGoal()
        func decide(_ tool: String, _ input: JSONValue) -> HostDecision {
            h.orchestrator.decide(PermissionRequest(requestId: "1", toolName: tool, input: input), sessionId: sessionId)
        }
        func allowed(_ decision: HostDecision) -> Bool {
            if case .answer(let answer, _) = decision { return answer.isAllow }
            return false
        }
        #expect(decide("AskUserQuestion", ["questions": []]) == .ask)
        #expect(allowed(decide("mcp__kestrel__status", [:])))
        #expect(allowed(decide("Bash", ["command": .string("git -C \(h.userWorktree.path) diff origin/main")])))
        #expect(allowed(decide("Bash", ["command": "git log --oneline -3"])))
        #expect(!allowed(decide("Bash", ["command": "git -C /etc log"])))
        #expect(!allowed(decide("Bash", ["command": "rm -rf ."])))
        #expect(!allowed(decide("Write", ["file_path": "/tmp/x", "content": "x"])))
        #expect(!allowed(decide("Edit", ["file_path": "/tmp/x"])))
        #expect(!allowed(decide("mcp__github__create_issue", [:])))
        await h.manager.shutdown()
    }

    @Test func toolsReachTheOrchestratorOverStdin() async throws {
        // Recorded with the real CLI: handshake, tools/list, a permission request and a tools/call (NOTES).
        let h = try await OrchestratorHarness(fixture: Fixtures.cli("sdk-mcp-basic.jsonl"))
        let (_, sessionId) = try await h.startGoal()
        let lines = h.sentLines
        #expect(lines.first?.contains("\"subtype\":\"initialize\"") == true)
        let responses = lines.filter { $0.contains("mcp_response") }
        #expect(responses.count == 4)
        #expect(responses.contains { $0.contains("alwaysLoad") && $0.contains("propose_plan") })
        #expect(responses.last?.contains("Doel: Voeg een export toe") == true)
        #expect(lines.contains { $0.contains("\"behavior\":\"allow\"") })
        let runtime = try #require(h.manager.runtime(sessionId))
        #expect(runtime.conversation.lastAssistantText == "Codeword: KIWI-42")
        #expect(runtime.log.entries.contains { $0.kind == .control && $0.summary == "kestrel · tools/call · status" })
        await h.manager.shutdown()
    }

    @Test func contextUsageIsReadTolerantly() {
        let response: JSONValue = ["totalTokens": 87000, "maxTokens": 120000, "rawMaxTokens": 120000,
                                   "autocompactSource": "settings", "categories": [["id": "messages", "tokens": 1]]]
        #expect(ContextUsage(response) == ContextUsage(totalTokens: 87000, maxTokens: 120000))
        #expect(ContextUsage(response)?.percentage == 73)
        #expect(ContextUsage(["totalTokens": 1]) == nil)
        #expect(ContextUsage(["totalTokens": 1, "maxTokens": 0]) == nil)
        #expect(ContextUsage(nil) == nil)
    }

    @Test func ordinarySessionsDoNotAskForContextUsage() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku, mode: .acceptEdits).id!
        try await h.wait("turn") { h.status(id) == .idle }
        #expect(!h.sentLines.contains { $0.contains("get_context_usage") })
        #expect(!h.sentLines.contains { $0.contains("initialize") })
        await h.manager.shutdown()
    }

    @Test func loadingPutsCutOffStartsBackInThePlan() throws {
        let database = try AppDatabase.inMemory()
        let repo = try database.insert(Repo(name: "r", path: "/tmp/r", remote: nil, defaultBranch: "main",
                                            worktreeRoot: "/tmp/wt", portRangeStart: 1, portRangeEnd: 2))
        let goal = try database.insert(OrchestratorGoal(repoId: repo.id!, text: "Doel", status: .running))
        _ = try database.insert(OrchestratorTask(goalId: goal.id!, number: 1, title: "A", prompt: "a", status: .started))
        _ = try database.insert(OrchestratorTask(goalId: goal.id!, number: 2, title: "B", prompt: "b", worktreeId: 5, status: .started))
        _ = try database.insert(OrchestratorGoal(repoId: repo.id!, text: "Oud", status: .done))
        let manager = SessionManager(database: database, git: TestTools.gitService, configuration: .init())
        let signalMonitor = SignalMonitor(database: database, git: TestTools.gitService, sessions: manager)
        let orchestrator = Orchestrator(database: database, git: TestTools.gitService, sessions: manager, signalMonitor: signalMonitor)
        orchestrator.load()
        #expect(orchestrator.goals(repoId: repo.id!).first?.text == "Doel")
        let tasks = orchestrator.tasks(goalId: goal.id!)
        #expect(tasks.map(\.status) == [.planned, .started])
        #expect(tasks[0].log.last?.action == "Starten onderbroken: Kestrel werd afgesloten")
        #expect(try database.tasks(goalId: goal.id!)[0].status == .planned)
        #expect(orchestrator.history(repoId: repo.id!).map(\.text) == ["Oud"])
        #expect(manager.host === orchestrator)
    }
}
