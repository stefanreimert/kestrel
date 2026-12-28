import Foundation
import Testing
@testable import KestrelCore

/// The main agent's tools and the roles of main and delegated agents (spec, *Hoofdagent en uitbestede agents*), with
/// the fake
/// `claude`.
@MainActor
@Suite struct AgentHostTests {
    let basic = Fixtures.cli("basic-two-turns.jsonl")

    struct Setup {
        let h: SessionHarness
        let host: AgentHost
        let main: Worktree
        let repo: Repo
        /// The main agent's session; held, so it takes no slot and its process does not run.
        let sessionId: Int64
    }

    func setup(environment: [String: String] = [:], maxParallel: Int = 3) async throws -> Setup {
        let h = try await SessionHarness(fixture: basic, environment: environment, maxParallel: maxParallel)
        var worktrees = WorktreeService(database: h.database, git: TestTools.gitService)
        worktrees.ports = PortAllocator(isFree: { _ in true })
        let host = AgentHost(database: h.database, git: TestTools.gitService, worktrees: worktrees, sessions: h.manager)
        h.manager.host = host
        let repo = try #require(try h.database.repos().first)
        let session = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku, held: true)
        return Setup(h: h, host: host, main: h.worktrees[0], repo: repo, sessionId: session.id!)
    }

    func call(_ s: Setup, _ name: String, _ arguments: JSONValue = [:], as sessionId: Int64? = nil) async -> MCPToolServer.ToolResult {
        await s.host.call(name, arguments, sessionId: sessionId ?? s.sessionId)
    }

    func commit(_ file: String, in worktree: URL) async throws {
        try "\(file)\n".write(to: worktree.appendingPathComponent(file), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "-A"], in: worktree)
        try await TestTools.git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-q", "-m", file],
                                in: worktree)
    }

    func notices(_ s: Setup, _ sessionId: Int64) -> [String] {
        (s.h.manager.runtime(sessionId)?.conversation.items ?? []).compactMap {
            if case .notice(.info(let text)) = $0.kind { return text }
            return nil
        }
    }

    @Test func aMainAgentGetsTheToolsAndADelegatedAgentOnlyConnect() async throws {
        let s = try await setup()
        let mainLaunch = try #require(s.host.launch(for: s.h.manager.session(s.sessionId)!, worktree: s.main, repo: s.repo))
        #expect(mainLaunch.allowedTools == ["mcp__kestrel"] && mainLaunch.mcpServers == ["kestrel"])
        #expect(mainLaunch.tools == nil)
        #expect(mainLaunch.systemPrompt.contains("hoofdagent") && mainLaunch.systemPrompt.contains("feat-0"))
        // Separate questions in one message each get a helper agent, on a model that is not heavier than its own.
        #expect(mainLaunch.systemPrompt.contains(AgentHost.questionsLine(for: .haiku)))
        // On Haiku it has no helper agents for bounded work (HelperAgentTests): it keeps that itself.
        #expect(mainLaunch.systemPrompt.contains(AgentHost.tasksLine(helpers: false)))
        #expect(!mainLaunch.systemPrompt.contains(AgentHost.helpersLine) && mainLaunch.helpers.isEmpty)
        // It reads what each model is for, and which one a delegated agent gets by itself.
        #expect(mainLaunch.systemPrompt.contains(ModelAdvice.guide))
        #expect(mainLaunch.systemPrompt.contains("zonder model krijgt de agent Sonnet"))
        // A question for the user goes through the tool, so it comes as a card.
        #expect(mainLaunch.systemPrompt.contains(AgentHost.askLine))
        // A review or second look goes to a helper that starts empty.
        #expect(mainLaunch.systemPrompt.contains(AgentHost.reviewLine))
        #expect(AgentHost.reviewLine.contains("verse hulpagent") && AgentHost.reviewLine.contains("general-purpose"))

        s.h.manager.release(s.sessionId)
        try await s.h.wait("main agent ran") { s.h.status(s.sessionId) == .idle }
        let args = try #require(s.h.launches.first)
        #expect(args.contains("--allowedTools mcp__kestrel"))
        #expect(args.contains("--append-system-prompt Je bent een hoofdagent in Kestrel"))
        #expect(s.h.initializeLines.contains { $0.contains(#""sdkMcpServers":["kestrel"]"#) })

        let result = await call(s, "delegate", ["name": "tests", "prompt": "Schrijf de tests", "model": "haiku"])
        #expect(!result.isError, "\(result.text)")
        let child = try #require(s.host.child(named: "Tests", of: s.main))
        let childSession = try #require(s.h.manager.sessions(worktreeId: child.id!).first)
        try await s.h.wait("delegated agent ran") { s.h.status(childSession.id!) == .idle }
        let childArgs = try #require(s.h.launches.last)
        // Its server has one tool, `connect` (ConnectionTests).
        #expect(childArgs.contains("--allowedTools mcp__kestrel"))
        #expect(childArgs.contains("--append-system-prompt Je bent een uitbestede agent in Kestrel"))
        // A delegated agent gets one task from its main agent, already split: no line about separate questions.
        let childRole = try #require(s.host.launch(for: childSession, worktree: child, repo: s.repo)).systemPrompt
        #expect(!childRole.contains(AgentHost.questionsLine(for: .haiku)) && !childRole.contains(AgentHost.tasksLine(helpers: false)))
        // It delegates to no agents of its own, so it reads nothing about their models.
        #expect(!childRole.contains(AgentHost.helpersLine) && !childRole.contains(ModelAdvice.guide))
        #expect(childRole.contains(AgentHost.askLine))
        #expect(!childRole.contains(AgentHost.reviewLine))
        #expect(s.h.initializeLines.count == 2)

        // A delegated agent cannot use the other tools.
        let refused = await call(s, "agents", as: childSession.id!)
        #expect(refused.isError && refused.text.contains("Alleen een hoofdagent"))
        await s.h.manager.shutdown()
    }

    @Test func delegateSplitsOffTheLastCommitAndRefusesUncommittedWork() async throws {
        let s = try await setup()
        try await commit("plan.md", in: s.main.url)
        try "half af\n".write(to: s.main.url.appendingPathComponent("wip.txt"), atomically: true, encoding: .utf8)

        let refused = await call(s, "delegate", ["name": "tests", "prompt": "Schrijf de tests"])
        #expect(refused.isError && refused.text.contains("Commit eerst"))
        #expect(s.host.children(of: s.main).isEmpty)

        try FileManager.default.removeItem(at: s.main.url.appendingPathComponent("wip.txt"))
        var settings = try s.h.database.settings()
        settings.preferences.delegateModel = .haiku
        try s.h.database.save(settings)
        let result = await call(s, "delegate", ["name": "tests", "prompt": "Schrijf de tests"])
        #expect(!result.isError, "\(result.text)")
        #expect(result.text.contains("feat-0-tests") && result.text.contains("Haiku"))

        let child = try #require(s.host.child(named: "tests", of: s.main))
        #expect(child.branch == "feat-0-tests" && child.parentWorktreeId == s.main.id && child.name == "tests")
        #expect(child.baseBranch == "feat-0" && child.port != nil && child.port != s.main.port)
        #expect(FileManager.default.fileExists(atPath: child.url.appendingPathComponent("plan.md").path))
        #expect(try await TestTools.gitService.headCommit(child.url) == (try await TestTools.gitService.headCommit(s.main.url)))
        let session = try #require(s.h.manager.sessions(worktreeId: child.id!).first)
        #expect(session.model == .haiku && session.permissionMode == .auto)

        // Without effort of its own it gets the main agent's; delegate may name another.
        #expect(session.effort == nil)
        s.h.manager.setEffort(.high, for: s.sessionId)
        _ = await call(s, "delegate", ["name": "docs", "prompt": "Docs"])
        let docs = try #require(s.h.manager.sessions(worktreeId: s.host.child(named: "docs", of: s.main)!.id!).first)
        #expect(docs.effort == .high)
        let lint = await call(s, "delegate", ["name": "lint", "prompt": "Lint", "effort": "low"])
        #expect(lint.text.contains("effort low"))
        #expect(s.h.manager.sessions(worktreeId: s.host.child(named: "lint", of: s.main)!.id!).first?.effort == .low)
        let badEffort = await call(s, "delegate", ["name": "x", "prompt": "X", "effort": "enorm"])
        #expect(badEffort.isError && badEffort.text.contains("Onbekende effort enorm"))

        let twice = await call(s, "delegate", ["name": "Tests", "prompt": "Nog eens"])
        #expect(twice.isError && twice.text.contains("al een agent Tests"))
        let badModel = await call(s, "delegate", ["name": "docs", "prompt": "Docs", "model": "gpt"])
        #expect(badModel.isError)
        await s.h.manager.shutdown()
    }

    @Test func aMainAgentLetsAStuckAgentGoOnWithAHeavierModel() async throws {
        let s = try await setup()
        _ = await call(s, "delegate", ["name": "tests", "prompt": "Schrijf de tests", "model": "haiku"])
        let child = try #require(s.host.child(named: "tests", of: s.main))
        let id = try #require(s.h.manager.sessions(worktreeId: child.id!).first?.id)
        try await s.h.wait("delegated agent ran") { s.h.status(id) == .idle }

        // A model that does not exist: nothing is sent.
        let bad = await call(s, "send_to_agent", ["name": "tests", "message": "Nog eens", "model": "gpt"])
        #expect(bad.isError && bad.text.contains("Onbekend model gpt"))
        #expect(!s.h.sentLines.contains { $0.contains("Nog eens") } && s.h.manager.session(id)?.model == .haiku)

        let sent = await call(s, "send_to_agent", ["name": "tests", "message": "Begin bij de afronding", "model": "opus", "effort": "high"])
        #expect(!sent.isError && sent.text == "Verstuurd naar tests. Hij gaat verder op Opus.")
        #expect(s.h.manager.session(id)?.model == .opus && s.h.manager.session(id)?.effort == .high)
        #expect(notices(s, id).contains("Je hoofdagent laat deze agent verdergaan op Opus."))
        // The switch reaches the CLI before the message, so the answer already comes from that model.
        try await s.h.wait("message sent") { s.h.sentLines.contains { $0.contains("Begin bij de afronding") } }
        let lines = s.h.sentLines
        let model = try #require(lines.firstIndex { $0.contains(#""subtype":"set_model""#) && $0.contains("opus") })
        #expect(model < (try #require(lines.firstIndex { $0.contains("Begin bij de afronding") })))

        // The same model again, or none: only the message, without another notice.
        let again = await call(s, "send_to_agent", ["name": "tests", "message": "En nu?", "model": "opus"])
        #expect(again.text == "Verstuurd naar tests.")
        #expect(notices(s, id).filter { $0.contains("verdergaan op") }.count == 1)
        await s.h.manager.shutdown()
    }

    @Test func aDelegatedAgentWaitsWhenAllSlotsAreTaken() async throws {
        let s = try await setup(environment: ["FAKE_CLAUDE_DELAY": "0.3"], maxParallel: 1)
        _ = await call(s, "delegate", ["name": "een", "prompt": "Eerste deel"])
        let second = await call(s, "delegate", ["name": "twee", "prompt": "Tweede deel"])
        #expect(second.text.contains("wachtrij"))
        let one = try #require(s.h.manager.sessions(worktreeId: s.host.child(named: "een", of: s.main)!.id!).first)
        let two = try #require(s.h.manager.sessions(worktreeId: s.host.child(named: "twee", of: s.main)!.id!).first)
        #expect(s.h.status(one.id!) == .running)
        #expect(s.h.status(two.id!) == .queued)
        try await s.h.wait("second starts after the first") { s.h.status(two.id!) == .running || s.h.status(two.id!) == .idle }
        await s.h.manager.shutdown()
    }

    @Test func agentsSendStopAndFinish() async throws {
        let s = try await setup()
        #expect(await call(s, "agents").text.contains("nog geen agents"))
        _ = await call(s, "delegate", ["name": "tests", "prompt": "Schrijf de tests"])
        let child = try #require(s.host.child(named: "tests", of: s.main))
        let session = try #require(s.h.manager.sessions(worktreeId: child.id!).first)
        try await s.h.wait("first turn") { s.h.status(session.id!) == .idle }
        try await commit("tests.txt", in: child.url)

        let listed = await call(s, "agents")
        let rows = try #require(JSONValue.parse(listed.text)?.array)
        #expect(rows.count == 1)
        #expect(rows[0]["name"]?.string == "tests" && rows[0]["branch"]?.string == "feat-0-tests")
        #expect(rows[0]["status"]?.string == "idle" && rows[0]["last_answer"]?.string == "hallo")
        #expect(rows[0]["commits_ahead"]?.int == 1 && rows[0]["commits_behind"]?.int == 0)
        #expect(rows[0]["changed_files"]?.int == 0)

        #expect(!(await call(s, "send_to_agent", ["name": "tests", "message": "En nu?"])).isError)
        // The agent reads who it is from: to Claude it is otherwise a message like yours.
        try await s.h.wait("message sent") {
            s.h.sentLines.contains { $0.contains("Bericht van je hoofdagent") && $0.contains("En nu?") }
        }
        let unknown = await call(s, "send_to_agent", ["name": "docs", "message": "Hoi"])
        #expect(unknown.isError && unknown.text.contains("Je agents: tests"))

        // Not merged yet: it stays.
        let early = await call(s, "finish_agent", ["name": "tests"])
        #expect(early.isError && early.text.contains("git merge feat-0-tests"))
        #expect(FileManager.default.fileExists(atPath: child.path))
        // He stays, with a notice in both conversations.
        let notice = "Kestrel ruimt tests nog niet op: \(early.text)"
        #expect(notices(s, s.sessionId).contains(notice))
        #expect(notices(s, session.id!).contains(notice))
        // Kept for after a restart and for *Wat er gebeurde*, and never sent to the main agent as an event.
        let kept = try s.h.database.agentEvents(worktreeId: s.main.id!).filter { $0.kind == .notice }
        #expect(kept.map(\.text) == [notice])
        #expect(try s.h.database.undeliveredAgentEvents(worktreeId: s.main.id!).allSatisfy { $0.kind != .notice })

        try await TestTools.git(["merge", "-q", "feat-0-tests"], in: s.main.url)
        try "vergeten\n".write(to: child.url.appendingPathComponent("los.txt"), atomically: true, encoding: .utf8)
        let dirty = await call(s, "finish_agent", ["name": "tests"])
        #expect(dirty.isError && dirty.text.contains("niet-gecommitte"))
        try FileManager.default.removeItem(at: child.url.appendingPathComponent("los.txt"))

        let finished = await call(s, "finish_agent", ["name": "tests"])
        #expect(!finished.isError, "\(finished.text)")
        #expect(!FileManager.default.fileExists(atPath: child.path))
        let stored = try #require(try s.h.database.worktree(id: child.id!))
        #expect(stored.status == .removed && stored.mergedIntoParentAt != nil)
        #expect(try await !TestTools.gitService.branchExists("feat-0-tests", in: URL(fileURLWithPath: s.repo.path)))
        #expect(s.h.manager.session(session.id!)?.status == .done)
        #expect(s.host.children(of: s.main).isEmpty)
        await s.h.manager.shutdown()
    }

    @Test func aMergedPullRequestTakesHisAgentsThatAreInIt() async throws {
        let s = try await setup()
        var agents: [String: Worktree] = [:]
        for name in ["klaar", "los", "vies"] {
            _ = await call(s, "delegate", ["name": .string(name), "prompt": "Doe je deel"])
            let agent = try #require(s.host.child(named: name, of: s.main))
            let session = try #require(s.h.manager.sessions(worktreeId: agent.id!).first)
            try await s.h.wait("\(name) ran") { s.h.status(session.id!) == .idle }
            try await commit("\(name).txt", in: agent.url)
            agents[name] = agent
        }
        // klaar and vies are merged into the main agent's branch; los is not, and vies has work left over.
        try await TestTools.git(["merge", "-q", "feat-0-klaar", "feat-0-vies"], in: s.main.url)
        try "vergeten\n".write(to: agents["vies"]!.url.appendingPathComponent("vergeten.txt"), atomically: true, encoding: .utf8)
        let mergedHead = try await TestTools.gitService.headCommit(s.main.url)

        var main = s.main
        main.archiveAfterMerge = true
        main.cleanupAfterMerge = true
        let cleanup = MergeCleanup(database: s.h.database, sessions: s.h.manager, worktrees: s.host.worktrees,
                                   git: TestTools.gitService)
        let note = try #require(await cleanup.run(main, mergedHead: mergedHead))
        #expect(note.contains("Agents opgeruimd: klaar."))
        #expect(note.contains("Agents die blijven staan: los (niet samengevoegd), vies (1 niet-gecommitte wijziging)."))

        let repo = URL(fileURLWithPath: s.repo.path)
        #expect(try s.h.database.worktree(id: agents["klaar"]!.id!)?.status == .removed)
        #expect(try await !TestTools.gitService.branchExists("feat-0-klaar", in: repo))
        for name in ["los", "vies"] {
            #expect(try s.h.database.worktree(id: agents[name]!.id!)?.status != .removed)
            #expect(try await TestTools.gitService.branchExists("feat-0-\(name)", in: repo))
            #expect(FileManager.default.fileExists(atPath: agents[name]!.path))
        }
        await s.h.manager.shutdown()
    }

    @Test func delegatedWorkSaysWhatIsMergedAndWhatIsNot() async throws {
        let s = try await setup()
        var agents: [String: Worktree] = [:]
        for name in ["af", "samen", "los"] {
            _ = await call(s, "delegate", ["name": .string(name), "prompt": "Doe je deel"])
            let agent = try #require(s.host.child(named: name, of: s.main))
            let session = try #require(s.h.manager.sessions(worktreeId: agent.id!).first)
            try await s.h.wait("\(name) ran") { s.h.status(session.id!) == .idle }
            try await commit("\(name).txt", in: agent.url)
            agents[name] = agent
        }
        try await TestTools.git(["merge", "-q", "feat-0-af", "feat-0-samen"], in: s.main.url)
        #expect(!(await call(s, "finish_agent", ["name": "af"])).isError)

        let work = await DelegatedWork.of(s.main, database: s.h.database, sessions: s.h.manager, git: TestTools.gitService)
        #expect(work.map(\.name) == ["af", "samen", "los"])
        #expect(work.map(\.state) == [.finished, .merged, .notMerged])
        #expect(work.filter(\.state.isWarning).map(\.name) == ["los"])
        await s.h.manager.shutdown()
    }

    @Test func stopAgentStopsItsSessionAndKeepsTheWorktree() async throws {
        let s = try await setup(environment: ["FAKE_CLAUDE_DELAY": "0.3"])
        _ = await call(s, "delegate", ["name": "traag", "prompt": "Doe het langzaam"])
        let child = try #require(s.host.child(named: "traag", of: s.main))
        let session = try #require(s.h.manager.sessions(worktreeId: child.id!).first)
        try await s.h.wait("running") { s.h.manager.runtime(session.id!)?.hasProcess == true }
        let result = await call(s, "stop_agent", ["name": "traag"])
        #expect(!result.isError && result.text.contains("blijven staan"))
        try await s.h.wait("stopped") { s.h.manager.runtime(session.id!)?.hasProcess == false }
        #expect(FileManager.default.fileExists(atPath: child.path))
        await s.h.manager.shutdown()
    }

    @Test func delegatedAgentsStandUnderTheirMainAgent() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var s = WorkspaceSnapshot()
        s.projects = [Project(id: 1, name: "Bus")]
        s.projectOfRepo = [1: 1]
        func worktree(_ id: Int64, _ branch: String, minutes: Double, parent: Int64? = nil) -> Worktree {
            var w = Worktree(id: id, repoId: 1, path: "/tmp/wt/\(branch)", branch: branch, baseBranch: "origin/main",
                             port: nil, createdAt: start.addingTimeInterval(minutes * 60))
            w.parentWorktreeId = parent
            w.name = branch
            return w
        }
        s.worktrees = [worktree(1, "hoofd", minutes: 0), worktree(2, "ander", minutes: 1),
                       worktree(3, "tests", minutes: 2, parent: 1), worktree(4, "wees", minutes: 3, parent: 99)]
        let nodes = Workspace(s).project(1)!.nodes
        #expect(nodes.map(\.title) == ["hoofd", "tests", "ander", "wees"])
        #expect(nodes[1].parentWorktreeId == 1)
    }
}
