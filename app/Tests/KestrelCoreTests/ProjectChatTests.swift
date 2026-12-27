import Foundation
import GRDB
import Testing
@testable import KestrelCore

/// The project chat (Besluiten, *Projectchat*): it runs in the repo's own folder, only reads, takes no slot, and
/// proposes agents that start only with *Starten*. With the fake `claude` and the recording `project-chat.jsonl`.
@MainActor
@Suite struct ProjectChatTests {
    let recording = Fixtures.cli("project-chat.jsonl")
    /// The `propose_agent` call in the recording.
    let proposalId = "toolu_01Jqm7RCHiYyDgyD5xZ7Kg1i"

    struct Setup {
        let h: SessionHarness
        let host: AgentHost
        let chat: ProjectChat
        let repo: Repo
        /// A second repo of the project, for `--add-dir`.
        let other: Repo
        let projectId: Int64
    }

    func setup(maxParallel: Int = 3, fixture: URL? = nil, allowSafeCommands: Bool = false) async throws -> Setup {
        let h = try await SessionHarness(fixture: fixture ?? recording, maxParallel: maxParallel)
        if allowSafeCommands {
            h.configuration.allowSafeCommands = true
            h.restart()
        }
        var worktrees = WorktreeService(database: h.database, git: TestTools.gitService)
        worktrees.ports = PortAllocator(isFree: { _ in true })
        let host = AgentHost(database: h.database, git: TestTools.gitService, worktrees: worktrees, sessions: h.manager)
        h.manager.host = host
        let repo = try #require(try h.database.repos().first)
        let otherFolder = h.dir.url.appendingPathComponent("extra", isDirectory: true)
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
        let other = try h.database.insert(Repo(name: "extra", path: otherFolder.path, remote: nil, defaultBranch: "main",
                                               worktreeRoot: h.dir.url.appendingPathComponent("wt-extra").path,
                                               portRangeStart: 3011, portRangeEnd: 3020))
        let project = try h.database.createProject(name: "Demo", color: .blue, repoIds: [repo.id!, other.id!])
        return Setup(h: h, host: host, chat: host.projectChat, repo: repo, other: other, projectId: project.id!)
    }

    func toolsCall(_ name: String, _ arguments: JSONValue, toolUseId: String?) -> JSONValue {
        var params: [String: JSONValue] = ["name": .string(name), "arguments": arguments]
        if let toolUseId { params["_meta"] = ["claudecode/toolUseId": .string(toolUseId)] }
        return ["jsonrpc": "2.0", "id": 7, "method": "tools/call", "params": .object(params)]
    }

    func resultText(_ reply: JSONValue?) -> (text: String, isError: Bool) {
        let result = reply?["result"]
        return (result?["content"]?.array?.first?["text"]?.string ?? "", result?["isError"]?.bool ?? false)
    }

    @Test func theChatReadsInTheCheckoutTakesNoSlotAndProposesAnAgent() async throws {
        let s = try await setup(maxParallel: 1)
        var repo = s.repo
        repo.allowRules = ["Bash(npm install:*)"]
        try s.h.database.update(repo)
        // Uncommitted work in the repo's own folder is the user's, not something for the chat to review.
        try "wip\n".write(to: repo.url.appendingPathComponent("wip.txt"), atomically: true, encoding: .utf8)

        // An agent takes the only slot: it waits on the recording's `touch` for the user.
        let agent = try s.h.manager.startSession(worktreeId: s.h.worktreeId, prompt: "Bouw het", model: .haiku)
        try await s.h.wait("agent waits") { s.h.status(agent.id!) == .waiting }
        #expect(s.h.manager.activeCount == 1)
        // Its card keeps the rule the CLI suggests, for *Altijd toestaan in deze repo*; the chat's card below has none.
        #expect(s.h.manager.runtime(agent.id!)?.pending.first?.request.suggestedRules == ["Bash(touch notes.txt)"])

        let chat = try #require(try await s.chat.send(UserMessage(text: "Hoe zit dit in elkaar?"), projectId: s.projectId,
                                                      model: .haiku, effort: nil))
        let id = try #require(chat.id)
        #expect(chat.isProjectChat && chat.projectId == s.projectId && chat.permissionMode == .default)
        #expect(s.chat.session(projectId: s.projectId)?.id == id)
        // The recording's `touch` does more than read: a card, without a rule to always allow it.
        try await s.h.wait("chat asks") { s.h.manager.openRequests.contains { $0.sessionId == id } }
        let touch = try #require(s.h.manager.openRequests.first { $0.sessionId == id })
        #expect(touch.request.command == "touch notes.txt" && touch.request.suggestedRules.isEmpty && s.h.status(id) == .waiting)
        #expect(s.h.manager.answer(touch.id!, .deny(message: "Niet in mijn map")))
        try await s.h.wait("chat answered") { s.h.status(id) == .idle }
        #expect(s.h.manager.activeCount == 1)

        // In the repo's own folder, as a checkout that is no worktree.
        let checkout = try #require(try s.h.database.worktree(id: chat.worktreeId))
        #expect(checkout.status == .checkout && checkout.path == repo.path && checkout.port == nil)
        #expect(try s.h.database.worktrees(repoId: repo.id!).map(\.id) == [s.h.worktreeId])
        #expect(try s.h.database.worktreeCount(repoId: repo.id!) == 1)
        #expect(try await s.host.worktrees.checkout(for: repo).id == checkout.id)

        // Read tools, the default mode, Kestrel's tool, the other repo; not the repo's rules.
        // The role has more lines, so the chat's arguments run on in the log until its first stdin line.
        let log = s.h.logLines()
        let start = try #require(log.lastIndex { $0.hasPrefix("ARGS ") })
        let args = log[start...].prefix { !$0.hasPrefix("IN ") }.joined(separator: "\n")
        #expect(args.contains("--permission-mode default"))
        #expect(args.contains("--tools Read,Grep,Glob,Bash,WebSearch,WebFetch,Agent,ToolSearch,ListMcpResourcesTool,"))
        #expect(args.contains(#"--settings {"permissions":{"ask":["Bash(gh *)","ListMcpResourcesTool","ReadMcpResourceDirTool","ReadMcpResourceTool"]}}"#))
        #expect(args.contains("--allowedTools mcp__kestrel"))
        #expect(!args.contains("npm install"))
        #expect(args.contains("--add-dir \(s.other.path)"))
        #expect(args.contains("--append-system-prompt Je bent de projectchat van project Demo"))
        #expect(s.h.launches.first?.contains("Bash(npm install:*)") == true)

        // Only `propose_agent`; the writing command got the user's answer.
        let sent = s.h.sentLines
        let toolList = try #require(sent.first { $0.contains(#""tools":["#) && $0.contains("propose_agent") })
        #expect(!toolList.contains("delegate"))
        #expect(sent.contains { $0.contains(#""behavior":"deny""#) && $0.contains("Niet in mijn map") })
        #expect(s.h.manager.runtime(id)?.pending.isEmpty == true)

        // The proposal is kept by its tool call, open until the user decides.
        let proposal = try #require(s.chat.proposal(toolUseId: proposalId))
        #expect(proposal.sessionId == id && proposal.name == "demo" && proposal.prompt == "Add a README section")
        #expect(proposal.state == .open && proposal.repoId == repo.id && proposal.base == nil)
        let call = s.h.manager.runtime(id)?.conversation.items.compactMap { item -> ToolCall? in
            if case .tool(let call) = item.kind { return call }
            return nil
        }.first { $0.name == "mcp__kestrel__propose_agent" }
        #expect(call?.id == proposalId)
        await s.h.manager.shutdown()
    }

    /// *Veilige commando's vanzelf toestaan* is about an agent's worktree. The chat works in the user's own folder: there
    /// the recording's `touch` is a card too.
    @Test func aSafeCommandOfTheChatIsStillACard() async throws {
        let s = try await setup(allowSafeCommands: true)
        let chat = try #require(try await s.chat.send(UserMessage(text: "Hoe zit dit in elkaar?"), projectId: s.projectId,
                                                      model: .haiku, effort: nil))
        let id = try #require(chat.id)
        try await s.h.wait("chat asks") { s.h.manager.openRequests.contains { $0.sessionId == id } }
        let touch = try #require(s.h.manager.openRequests.first { $0.sessionId == id })
        #expect(touch.request.command == "touch notes.txt" && touch.request.suggestedRules.isEmpty)
        #expect(s.h.manager.runtime(id)?.log.entries.contains { $0.summary.contains("automatisch toegestaan") } == false)
        // Allowed once: the command goes on, and the next one asks again.
        #expect(s.h.manager.answer(touch.id!, .allow()))
        try await s.h.wait("chat answered") { s.h.status(id) == .idle }
        #expect(s.h.sentLines.contains { $0.contains(#""behavior":"allow""#) && !$0.contains("updatedPermissions") })
        await s.h.manager.shutdown()
    }

    @Test func proposeAgentChecksWhatItGets() async throws {
        let s = try await setup()
        let checkout = try await s.host.worktrees.checkout(for: s.repo)
        let chat = try s.h.manager.startSession(worktreeId: checkout.id!, prompt: "Vraag", model: .haiku, held: true,
                                                projectId: s.projectId)
        func propose(_ arguments: JSONValue, toolUseId: String? = "toolu_x") async -> (text: String, isError: Bool) {
            resultText(await s.chat.handleMCP(message: toolsCall("propose_agent", arguments, toolUseId: toolUseId),
                                              sessionId: chat.id!))
        }

        #expect(await propose(["name": "a", "prompt": "b"], toolUseId: nil).isError)
        #expect(await propose(["name": " ", "prompt": "b"]).text.contains("Geef een naam en een opdracht"))
        let badRepo = await propose(["name": "a", "prompt": "b", "repo": "elders"])
        #expect(badRepo.isError && badRepo.text.contains("demo, extra"))
        let badBase = await propose(["name": "a", "prompt": "b", "base": "origin/bestaat-niet"])
        #expect(badBase.isError && badBase.text.contains("origin/bestaat-niet bestaat niet"))
        #expect(try s.h.database.proposals().isEmpty)

        // The base is checked in the repo the agent works in: extra has no origin/main.
        let elsewhere = await propose(["name": "Docs", "prompt": "Schrijf docs", "repo": "EXTRA", "base": "origin/main"])
        #expect(elsewhere.isError)
        #expect(try s.h.database.proposals().isEmpty)

        let inDemo = await propose(["name": "Docs", "prompt": "Schrijf docs", "repo": "demo", "base": "origin/main"],
                                   toolUseId: "toolu_ok")
        #expect(!inDemo.isError && inDemo.text.contains("Starten"), "\(inDemo.text)")
        let saved = try #require(s.chat.proposal(toolUseId: "toolu_ok"))
        #expect(saved.repoId == s.repo.id && saved.base == "origin/main" && saved.state == .open)
        // Without a model of its own the card shows the standard one.
        #expect(saved.model == nil && saved.effort == nil && saved.modelReason == nil)
        let inExtra = await propose(["name": "Docs", "prompt": "Schrijf docs", "repo": "extra"], toolUseId: "toolu_extra")
        #expect(!inExtra.isError)
        #expect(s.chat.proposal(toolUseId: "toolu_extra")?.repoId == s.other.id)

        // A tool of a main agent is unknown here.
        let delegate = resultText(await s.host.handleMCP(server: "kestrel", message: toolsCall("delegate", ["name": "x", "prompt": "y"],
                                                                                              toolUseId: "toolu_d"),
                                                         sessionId: chat.id!))
        #expect(delegate.isError)
        await s.h.manager.shutdown()
    }

    @Test func aProposalNamesTheModelThatFitsTheWork() async throws {
        let s = try await setup()
        let checkout = try await s.host.worktrees.checkout(for: s.repo)
        let chat = try s.h.manager.startSession(worktreeId: checkout.id!, prompt: "Vraag", model: .haiku, held: true,
                                                projectId: s.projectId)
        func propose(_ arguments: [String: JSONValue], _ toolUseId: String) async -> (text: String, isError: Bool) {
            let all = arguments.merging(["name": "Docs", "prompt": "Schrijf docs"]) { given, _ in given }
            return resultText(await s.chat.handleMCP(message: toolsCall("propose_agent", .object(all), toolUseId: toolUseId),
                                                     sessionId: chat.id!))
        }

        let result = await propose(["model": "Sonnet", "effort": "low", "model_reason": " Afgebakend, met een voorbeeld. "], "t1")
        #expect(!result.isError, "\(result.text)")
        let saved = try #require(s.chat.proposal(toolUseId: "t1"))
        #expect(saved.model == .sonnet && saved.effort == .low && saved.modelReason == "Afgebakend, met een voorbeeld.")
        // Put aside and opened again it still has its advice.
        s.chat.dismiss(toolUseId: "t1")
        s.chat.reopen(toolUseId: "t1")
        #expect(s.chat.proposal(toolUseId: "t1") == saved)

        // A model or effort that does not exist comes back to Claude, without a card; empty counts as none.
        let badModel = await propose(["model": "gpt", "model_reason": "x"], "t2")
        #expect(badModel.isError && badModel.text.contains("Onbekend model gpt"))
        let badEffort = await propose(["model": "opus", "effort": "enorm"], "t2")
        #expect(badEffort.isError && badEffort.text.contains("Onbekende effort enorm"))
        #expect(s.chat.proposal(toolUseId: "t2") == nil)
        #expect(!(await propose(["model": "", "model_reason": "Zomaar."], "t3")).isError)
        let without = try #require(s.chat.proposal(toolUseId: "t3"))
        #expect(without.model == nil && without.modelReason == nil)

        // The role says to name one, and what each model is for.
        let role = ProjectChat.role(project: "Demo", repo: s.repo, others: [])
        #expect(role.contains(ProjectChat.modelLine) && role.contains(ModelAdvice.guide))
        for choice in ModelChoice.allCases { #expect(ModelAdvice.guide.contains("- \(choice.rawValue): ")) }
        await s.h.manager.shutdown()
    }

    @Test func aProposalIsPutAsideOrStartedAndTheChatHearsOfIt() async throws {
        let s = try await setup()
        let checkout = try await s.host.worktrees.checkout(for: s.repo)
        let chat = try s.h.manager.startSession(worktreeId: checkout.id!, prompt: "Vraag", model: .haiku, held: true,
                                                projectId: s.projectId)
        try s.h.database.save(AgentProposal(toolUseId: "toolu_p", sessionId: chat.id!, name: "Instellingen",
                                            prompt: "Bouw een instellingenscherm", repoId: s.other.id, base: "origin/dev"))
        var changes = 0
        s.chat.onChange = { changes += 1 }

        s.chat.dismiss(toolUseId: "toolu_p")
        #expect(s.chat.proposal(toolUseId: "toolu_p")?.state == .dismissed)
        s.chat.reopen(toolUseId: "toolu_p")
        #expect(s.chat.proposal(toolUseId: "toolu_p")?.state == .open)

        var proposal = try #require(s.chat.proposal(toolUseId: "toolu_p"))
        proposal.name = "Instellingenscherm"
        let draft = try #require(s.chat.draft(for: proposal, projectId: s.projectId, model: .sonnet, effort: .high))
        #expect(draft.repoId == s.other.id && draft.name == "Instellingenscherm" && draft.base == "origin/dev")
        #expect(draft.model == .sonnet && draft.effort == .high && draft.projectId == s.projectId)

        let agent = s.h.worktrees[0]
        s.chat.started(proposal, worktree: agent, as: draft.title)
        let started = try #require(s.chat.proposal(toolUseId: "toolu_p"))
        #expect(started.state == .started && started.worktreeId == agent.id && started.name == "Instellingenscherm")
        #expect(started.decidedAt != nil)
        let notices = (s.h.manager.runtime(chat.id!)?.conversation.items ?? []).compactMap { item -> String? in
            if case .notice(.info(let text)) = item.kind { return text }
            return nil
        }
        #expect(notices == ["Agent Instellingenscherm gestart op branch feat-0."])
        #expect(changes == 3)
        await s.h.manager.shutdown()
    }

    @Test func aNewConversationArchivesTheOldOne() async throws {
        let s = try await setup()
        let checkout = try await s.host.worktrees.checkout(for: s.repo)
        let first = try s.h.manager.startSession(worktreeId: checkout.id!, prompt: "Vraag", model: .haiku, held: true,
                                                 projectId: s.projectId)
        #expect(s.chat.session(projectId: s.projectId)?.id == first.id)
        s.chat.startOver(projectId: s.projectId)
        #expect(s.h.status(first.id!) == .done)
        #expect(s.chat.session(projectId: s.projectId) == nil)
        #expect(s.chat.session(projectId: s.projectId + 1) == nil)

        // The role names the other repo, which the chat may read.
        let launch = try #require(s.host.launch(for: first, worktree: checkout, repo: s.repo))
        // The other repo, and the folders of both repos' worktrees, to read the agents' code.
        #expect(launch.additionalDirectories == [s.other.url, s.repo.worktreeRootURL, s.other.worktreeRootURL])
        #expect(!launch.usesRepoRules)
        #expect(launch.systemPrompt.contains("extra (\(s.other.path))"))
        // Separate questions each get a helper agent; the chat builds nothing itself, so the line about tasks is not there.
        #expect(launch.systemPrompt.contains(AgentHost.questionsLine()))
        #expect(!launch.systemPrompt.contains(AgentHost.tasksLine()))
        let search = PermissionRequest(requestId: "r1", toolName: "WebSearch", input: ["query": "swift"])
        let write = PermissionRequest(requestId: "r2", toolName: "Write", input: ["file_path": "x"])
        guard case .answer(let allowed, _) = s.host.decide(search, sessionId: first.id!),
              case .answer(let refused, _) = s.host.decide(write, sessionId: first.id!) else {
            Issue.record("the chat answers these itself")
            return
        }
        #expect(allowed.isAllow && !refused.isAllow)
        // A command that does more than read is the user's to decide.
        #expect(s.host.decide(PermissionRequest(requestId: "r3", toolName: "Bash", input: ["command": "touch x"]), sessionId: first.id!) == .ask)
        #expect(launch.systemPrompt.contains("legt Kestrel met een kaart aan de gebruiker voor"))
        await s.h.manager.shutdown()
    }

    /// What the app's tree knows, as `AppModel.workspace` makes it.
    func workspace(_ s: Setup, marks: [Int64: [AgentMark]] = [:]) throws -> Workspace {
        var snapshot = WorkspaceSnapshot()
        snapshot.projects = try s.h.database.projects()
        snapshot.repos = try s.h.database.repos()
        for project in snapshot.projects {
            for repo in try s.h.database.repos(projectId: project.id!) { snapshot.projectOfRepo[repo.id!] = project.id! }
        }
        snapshot.worktrees = try snapshot.repos.flatMap { try s.h.database.worktrees(repoId: $0.id!) }
        snapshot.sessions = s.h.manager.sessions.filter { !$0.isProjectChat }
        snapshot.marks = marks
        return Workspace(snapshot)
    }

    @Test func theChatSeesTheAgentsOfItsProject() async throws {
        let s = try await setupWithTwoAgents()
        let checkout = try await s.host.worktrees.checkout(for: s.repo)
        let chat = try s.h.manager.startSession(worktreeId: checkout.id!, prompt: "Hoe staat het ervoor?", model: .haiku,
                                                held: true, projectId: s.projectId)
        func agents() async -> (text: String, isError: Bool) {
            resultText(await s.chat.handleMCP(message: toolsCall("agents", [:], toolUseId: "toolu_a"), sessionId: chat.id!))
        }

        // Without the app's tree the tool says so; without agents, that there are none.
        #expect(await agents().isError)
        s.chat.workspace = { Workspace(WorkspaceSnapshot()) }
        #expect(await agents().text == "Dit project heeft geen agents.")

        // The main agent has a commit and an uncommitted file; its delegated agent waits in the queue.
        var main = s.h.worktrees[0]
        main.name = "login"
        try s.h.database.update(main)
        try "login\n".write(to: main.url.appendingPathComponent("login.txt"), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "login.txt"], in: main.url)
        try await TestTools.git(["-c", "user.email=t@x", "-c", "user.name=t", "commit", "-qm", "Add the login form"], in: main.url)
        try "wip\n".write(to: main.url.appendingPathComponent("wip.txt"), atomically: true, encoding: .utf8)
        var helper = s.h.worktrees[1]
        helper.name = "tests"
        helper.parentWorktreeId = main.id
        try s.h.database.update(helper)
        _ = try s.h.manager.startSession(worktreeId: main.id!, prompt: "Bouw het inloggen", model: .opus, held: true)
        _ = try s.h.manager.startSession(worktreeId: helper.id!, prompt: "Schrijf de tests", model: .haiku, held: true)
        let conflict = AgentMark(kind: .conflict, tone: .warn, text: "Conflict met main in 2 bestanden")
        let tree = try workspace(s, marks: [main.id!: [conflict]])
        s.chat.workspace = { tree }

        let reply = await agents()
        #expect(!reply.isError, "\(reply.text)")
        let rows = try #require(JSONValue.parse(reply.text)?["agents"]?.array)
        #expect(rows.count == 2)
        let login = try #require(rows.first { $0["name"]?.string == "login" })
        #expect(login["task"]?.string == "Bouw het inloggen" && login["model"]?.string == "Opus")
        #expect(login["branch"]?.string == "feat-0" && login["base"]?.string == "origin/main")
        #expect(login["folder"]?.string == main.path && login["repo"]?.string == "demo")
        #expect(login["state"]?.string == tree.projects.first?.nodes.first { $0.worktreeId == main.id }?.state.displayName)
        #expect(login["signals"]?.array == ["Conflict met main in 2 bestanden"])
        #expect(login["uncommitted"]?.array == ["?? wip.txt"] && login["commits_ahead"]?.int == 1)
        #expect(login["commits_behind"]?.int == 0 && login["commits"]?.array == ["Add the login form"])
        #expect(login["files_changed_since_base"]?.array == ["login.txt"])
        #expect(login["delegated_by"] == nil)
        let tests = try #require(rows.first { $0["name"]?.string == "tests" })
        #expect(tests["delegated_by"]?.string == "login" && tests["task"]?.string == "Schrijf de tests")
        #expect(tests["commits"] == nil && tests["uncommitted"] == nil && tests["files_changed_since_base"] == nil)
        #expect(tests["commits_ahead"]?.int == 0)
        // The chat itself is no agent.
        #expect(!reply.text.contains("Hoe staat het ervoor?"))
        await s.h.manager.shutdown()
    }

    /// `setup` with two worktrees in the first repo.
    func setupWithTwoAgents() async throws -> Setup {
        let h = try await SessionHarness(fixture: recording, worktreeCount: 2)
        var worktrees = WorktreeService(database: h.database, git: TestTools.gitService)
        worktrees.ports = PortAllocator(isFree: { _ in true })
        let host = AgentHost(database: h.database, git: TestTools.gitService, worktrees: worktrees, sessions: h.manager)
        h.manager.host = host
        let repo = try #require(try h.database.repos().first)
        let otherFolder = h.dir.url.appendingPathComponent("extra", isDirectory: true)
        try FileManager.default.createDirectory(at: otherFolder, withIntermediateDirectories: true)
        let other = try h.database.insert(Repo(name: "extra", path: otherFolder.path, remote: nil, defaultBranch: "main",
                                               worktreeRoot: h.dir.url.appendingPathComponent("wt-extra").path,
                                               portRangeStart: 3011, portRangeEnd: 3020))
        let project = try h.database.createProject(name: "Demo", color: .blue, repoIds: [repo.id!, other.id!])
        return Setup(h: h, host: host, chat: host.projectChat, repo: repo, other: other, projectId: project.id!)
    }

    // MARK: send_to_agent

    /// A chat beside two agents, `login` and the agent `tests` it delegated to, both with a conversation.
    func setupForMessages() async throws -> (s: Setup, chat: Session, login: Session, tests: Session) {
        let s = try await setupWithTwoAgents()
        var main = s.h.worktrees[0], helper = s.h.worktrees[1]
        main.name = "login"
        helper.name = "tests"
        helper.parentWorktreeId = main.id
        try s.h.database.update(main)
        try s.h.database.update(helper)
        let login = try s.h.manager.startSession(worktreeId: main.id!, prompt: "Bouw het inloggen", model: .haiku, held: true)
        let tests = try s.h.manager.startSession(worktreeId: helper.id!, prompt: "Schrijf de tests", model: .haiku, held: true)
        let checkout = try await s.host.worktrees.checkout(for: s.repo)
        let chat = try s.h.manager.startSession(worktreeId: checkout.id!, prompt: "Vraag", model: .haiku, held: true,
                                                projectId: s.projectId)
        s.chat.workspace = { (try? self.workspace(s)) ?? Workspace(WorkspaceSnapshot()) }
        return (s, chat, login, tests)
    }

    func write(_ s: Setup, _ chat: Session, _ name: String, _ message: String, id: String? = "toolu_m") async -> (text: String, isError: Bool) {
        resultText(await s.host.handleMCP(server: "kestrel", message: toolsCall("send_to_agent", [
            "name": .string(name), "message": .string(message),
        ], toolUseId: id), sessionId: chat.id!))
    }

    @Test func aMessageWaitsOnItsCardUntilYouSendIt() async throws {
        let (s, chat, login, tests) = try await setupForMessages()
        var changes = 0
        s.chat.onChange = { changes += 1 }

        let result = await write(s, chat, "LOGIN", " Gebruik de bestaande helper. ")
        #expect(!result.isError && result.text.contains("nog niet verstuurd"), "\(result.text)")
        let message = try #require(s.chat.message(toolUseId: "toolu_m"))
        #expect(message.state == .open && message.agentName == "login" && message.text == "Gebruik de bestaande helper.")
        #expect(message.worktreeId == login.worktreeId && message.sessionId == chat.id)
        // Nothing went to the agent.
        #expect(s.h.manager.session(login.id!)?.pendingMessage == "Bouw het inloggen")

        // Put aside it cannot go; opened again it can, with the text as the user left it.
        s.chat.dismissMessage(toolUseId: "toolu_m")
        #expect(s.chat.message(toolUseId: "toolu_m")?.state == .dismissed)
        #expect(!s.chat.send(toolUseId: "toolu_m", text: "Toch maar"))
        s.chat.reopenMessage(toolUseId: "toolu_m")
        #expect(!s.chat.send(toolUseId: "toolu_m", text: "  "))
        #expect(s.chat.send(toolUseId: "toolu_m", text: "Gebruik de helper in src/form.ts.\n"))
        let sent = try #require(s.chat.message(toolUseId: "toolu_m"))
        #expect(sent.state == .sent && sent.decidedAt != nil && sent.text == "Gebruik de helper in src/form.ts.")
        let pending = try #require(s.h.manager.session(login.id!)?.pendingMessage)
        #expect(pending.contains("Bericht van de gebruiker, via de projectchat:\n\nGebruik de helper in src/form.ts."))
        #expect(s.h.manager.session(tests.id!)?.pendingMessage == "Schrijf de tests")

        // Once only, whatever is clicked after that.
        #expect(!s.chat.send(toolUseId: "toolu_m", text: "Nog een keer"))
        s.chat.dismissMessage(toolUseId: "toolu_m")
        s.chat.reopenMessage(toolUseId: "toolu_m")
        #expect(s.chat.message(toolUseId: "toolu_m") == sent)
        #expect(s.h.manager.session(login.id!)?.pendingMessage == pending)
        #expect(changes == 4)
        await s.h.manager.shutdown()
    }

    /// The card said "at its next step" while that step waited for the user.
    @Test func aMessageToAnAgentThatAsksYouSomethingComesAfterYourAnswer() async throws {
        let (s, chat, login, _) = try await setupForMessages()
        #expect(!(await write(s, chat, "login", "Hoi")).isError)
        let message = try #require(s.chat.message(toolUseId: "toolu_m"))
        #expect(s.chat.arrival(of: message) == .whenStarted)
        s.h.manager.release(login.id!)
        try await s.h.wait("asks") { !s.h.manager.openRequests.isEmpty }
        let runtime = try #require(s.h.manager.runtime(login.id!))
        #expect(runtime.takesMessagesDuringTurn && s.chat.arrival(of: message) == .afterAnswer)
        #expect(s.h.manager.answer(s.h.manager.openRequests[0].id!, .allow()))
        #expect(s.chat.arrival(of: message) != .afterAnswer)
        await s.h.manager.shutdown()
    }

    @Test func aMessageNeedsAnAgentThatCanReadIt() async throws {
        let (s, chat, login, _) = try await setupForMessages()
        #expect(await write(s, chat, "login", "Hoi", id: nil).isError)
        #expect(await write(s, chat, " ", "Hoi").isError)
        #expect(await write(s, chat, "login", " \n").isError)
        let unknown = await write(s, chat, "betalen", "Hoi")
        #expect(unknown.isError && unknown.text.contains("De agents: login, tests"), "\(unknown.text)")
        #expect(try s.h.database.agentMessages().isEmpty)

        // By its branch too; that tells two agents with one name apart.
        #expect(!(await write(s, chat, "feat-1", "Hoi", id: "toolu_b")).isError)
        #expect(s.chat.message(toolUseId: "toolu_b")?.agentName == "tests")
        var other = s.h.worktrees[1]
        other.name = "Login"
        try s.h.database.update(other)
        let double = await write(s, chat, "login", "Hoi")
        #expect(double.isError && double.text.contains("feat-0, feat-1"), "\(double.text)")
        #expect(!(await write(s, chat, "feat-0", "Hoi", id: "toolu_c")).isError)

        // One that asked you to log in stops waiting for that, as when you type in its conversation; the card says so.
        s.h.manager.requestLogin("claude.ai Example", for: login.id!)
        let waiting = try #require(s.chat.message(toolUseId: "toolu_c"))
        #expect(s.chat.arrival(of: waiting) == .insteadOfLogin("Example"))
        s.h.manager.declineLogin(login.id!)
        #expect(s.chat.arrival(of: waiting) != .insteadOfLogin("Example"))

        // A paused agent gets it later, and Claude hears so.
        s.h.manager.pauseSession(login.id!, SessionPause(reason: .user, text: "even wachten"))
        let paused = await write(s, chat, "feat-0", "Hoi", id: "toolu_d")
        #expect(!paused.isError && paused.text.contains("gepauzeerd"), "\(paused.text)")
        #expect(s.chat.arrival(of: try #require(s.chat.message(toolUseId: "toolu_d"))) == .afterPause)

        // A closed conversation gets nothing: not from Claude, and not from a card that was still open.
        s.h.manager.archive(login.id!)
        let closed = await write(s, chat, "feat-0", "Hoi", id: "toolu_e")
        #expect(closed.isError && closed.text.contains("geen open gesprek"), "\(closed.text)")
        #expect(s.chat.message(toolUseId: "toolu_e") == nil)
        let late = try #require(s.chat.message(toolUseId: "toolu_c"))
        #expect(s.chat.arrival(of: late) == .never)
        #expect(!s.chat.send(toolUseId: "toolu_c", text: "Hoi"))
        #expect(s.chat.message(toolUseId: "toolu_c")?.state == .open)
        #expect(s.chat.openMessages(try s.h.database.agentMessages()).map(\.toolUseId) == ["toolu_b"])
        // After *Nieuw gesprek* the cards are out of sight, so they wait for nobody.
        s.chat.startOver(projectId: s.projectId)
        #expect(s.chat.openMessages(try s.h.database.agentMessages()).isEmpty)
        await s.h.manager.shutdown()
    }

    @Test func anOpenMessageIsInForYouAtItsProject() async throws {
        let (s, chat, login, _) = try await setupForMessages()
        #expect(!(await write(s, chat, "login", "Gebruik de helper.\nEn commit.")).isError)
        func tree() throws -> Workspace {
            var snapshot = try workspace(s).snapshot
            snapshot.messages = s.chat.openMessages(try s.h.database.agentMessages())
            return Workspace(snapshot)
        }
        let before = try tree()
        let item = try #require(before.waiting.first)
        #expect(before.waiting.count == 1 && before.blocking == [item])
        #expect(item.kind == .message && item.reference == .message("toolu_m") && item.title == "aan login")
        #expect(item.projectId == s.projectId && item.nodeId == WaitingItem.projectNodeId(s.projectId))
        #expect(MenuBarSummary.crumb(item, in: before) == "Demo › Projectchat › aan login")
        // The agent itself waits for nothing: its row stays as it was, and the project counts the message.
        let main = MainTree(workspace: before, helpers: [:])
        let agent = try #require(main.projects.first?.rows.first { $0.node?.worktreeId == login.worktreeId })
        #expect(agent.state != .waiting && !agent.canAnswer)
        #expect(main.projects.first?.counts.waiting == 1)

        #expect(s.chat.send(toolUseId: "toolu_m", text: "Gebruik de helper."))
        #expect(try tree().waiting.isEmpty)
        await s.h.manager.shutdown()
    }

    @Test func theRoleSaysWhenToWriteToAnAgent() async throws {
        let s = try await setup()
        let role = ProjectChat.role(project: "Demo", repo: s.repo, others: [])
        #expect(role.contains(ProjectChat.messagesLine) && role.contains("Je start of stopt agents niet"))
        #expect(!role.contains("Je stuurt agents geen berichten"))
        await s.h.manager.shutdown()
    }

}

@Suite struct ProjectChatMigrationTests {
    /// `v22` adds the messages for agents; they go along with their chat, and stay when the agent's worktree goes.
    @Test func aDatabaseGetsTheMessagesForAgents() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        var config = Configuration()
        config.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: paths.databaseFile.path, configuration: config)
        try AppDatabase.migrator.migrate(queue, upTo: "v19")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO repo (id, name, path, defaultBranch, worktreeRoot, portRangeStart, portRangeEnd, createdAt)
                VALUES (1, 'r', '/tmp/r', 'main', '/tmp/w', 3001, 3010, '2026-12-01 08:00:00');
                INSERT INTO worktree (id, repoId, path, branch, baseBranch, createdAt, status, setupState, setupLog)
                VALUES (1, 1, '/tmp/r', 'main', 'origin/main', '2026-12-01 08:00:00', 'checkout', 'skipped', ''),
                       (2, 1, '/tmp/w/a', 'a', 'origin/main', '2026-12-01 08:00:00', 'active', 'skipped', '');
                INSERT INTO session (id, worktreeId, claudeSessionId, title, model, permissionMode, status, startedAt,
                                     lastActivityAt, cliStarted, resumeTurn)
                VALUES (1, 1, 'abc', 'Vraag', 'opus', 'default', 'idle', '2026-12-01 08:00:00', '2026-12-01 08:00:00', 1, 0);
                """)
        }
        try queue.close()

        let db = try AppDatabase.open(paths: paths)
        #expect(db.backupFile?.lastPathComponent.hasSuffix("-v19.sqlite") == true)
        #expect(try db.agentMessages().isEmpty)
        let message = AgentMessage(toolUseId: "t1", sessionId: 1, worktreeId: 2, agentName: "a", text: "Hoi",
                                   createdAt: Date(timeIntervalSince1970: 1_800_000_000))
        try db.save(message)
        #expect(try db.agentMessage(toolUseId: "t1") == message)
        _ = try db.writer.write { db in try Worktree.deleteOne(db, key: 2) }
        #expect(try db.agentMessage(toolUseId: "t1")?.worktreeId == nil)
        #expect(try db.agentMessage(toolUseId: "t1")?.agentName == "a")
        _ = try db.writer.write { db in try Session.deleteOne(db, key: 1) }
        #expect(try db.agentMessages().isEmpty)
    }

    /// `v23` adds what a project's chat may read; it goes along with the project, and older requests have none.
    @Test func aDatabaseGetsTheConnectionsOfAProject() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let queue = try DatabaseQueue(path: paths.databaseFile.path)
        try AppDatabase.migrator.migrate(queue, upTo: "v22")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO repo (id, name, path, defaultBranch, worktreeRoot, portRangeStart, portRangeEnd, createdAt)
                VALUES (1, 'r', '/tmp/r', 'main', '/tmp/w', 3001, 3010, '2026-12-01 08:00:00');
                INSERT INTO worktree (id, repoId, path, branch, baseBranch, createdAt, status, setupState, setupLog)
                VALUES (1, 1, '/tmp/r', 'main', 'origin/main', '2026-12-01 08:00:00', 'checkout', 'skipped', '');
                INSERT INTO session (id, worktreeId, claudeSessionId, title, model, permissionMode, status, startedAt,
                                     lastActivityAt, cliStarted, resumeTurn)
                VALUES (1, 1, 'abc', 'Vraag', 'opus', 'default', 'idle', '2026-12-01 08:00:00', '2026-12-01 08:00:00', 1, 0);
                INSERT INTO pendingRequest (id, sessionId, requestId, kind, tool, input, suggestions, createdAt, state)
                VALUES (1, 1, 'r1', 'tool', 'Bash', '{}', '[]', '2026-12-01 08:00:00', 'open');
                """)
        }
        try queue.close()

        let db = try AppDatabase.open(paths: paths)
        #expect(try db.openRequests().map(\.connection) == [nil])
        let project = try #require(try db.createProject(name: "Kasboek", color: .blue, repoIds: [1]).id)
        let allowed = ProjectConnection(projectId: project, connection: "jira", allowedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try db.save(allowed)
        try db.save(allowed)
        #expect(try db.projectConnections() == [allowed])
        #expect(try db.mayRead("jira", projectId: project) && !db.mayRead("Jira 2", projectId: project))
        _ = try db.writer.write { db in try Project.deleteOne(db, key: project) }
        #expect(try db.projectConnections().isEmpty)
    }

    /// `v24` adds what a project's chat may always do; it goes along with the project, and older requests name no server.
    @Test func aDatabaseGetsTheRulesOfAProject() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let queue = try DatabaseQueue(path: paths.databaseFile.path)
        try AppDatabase.migrator.migrate(queue, upTo: "v23")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO repo (id, name, path, defaultBranch, worktreeRoot, portRangeStart, portRangeEnd, createdAt)
                VALUES (1, 'r', '/tmp/r', 'main', '/tmp/w', 3001, 3010, '2026-12-01 08:00:00');
                INSERT INTO worktree (id, repoId, path, branch, baseBranch, createdAt, status, setupState, setupLog)
                VALUES (1, 1, '/tmp/r', 'main', 'origin/main', '2026-12-01 08:00:00', 'checkout', 'skipped', '');
                INSERT INTO session (id, worktreeId, claudeSessionId, title, model, permissionMode, status, startedAt,
                                     lastActivityAt, cliStarted, resumeTurn)
                VALUES (1, 1, 'abc', 'Vraag', 'opus', 'default', 'idle', '2026-12-01 08:00:00', '2026-12-01 08:00:00', 1, 0);
                INSERT INTO pendingRequest (id, sessionId, requestId, kind, tool, input, suggestions, createdAt, state)
                VALUES (1, 1, 'r1', 'tool', 'mcp__claude_ai_Example__send', '{}', '[]', '2026-12-01 08:00:00', 'open');
                """)
        }
        try queue.close()

        let db = try AppDatabase.open(paths: paths)
        let old = try #require(try db.openRequests().first)
        #expect(old.server == nil && old.request.wantsTo == "wil send van claude_ai_Example gebruiken")
        let project = try #require(try db.createProject(name: "Kasboek", color: .blue, repoIds: [1]).id)
        let rule = ProjectRule(projectId: project, rule: "mcp__jira__create_issue", connection: "jira",
                               allowedAt: Date(timeIntervalSince1970: 1_800_000_000))
        try db.save(rule)
        try db.save(rule)
        #expect(try db.projectRules() == [rule] && db.projectRules(projectId: project + 1).isEmpty)
        _ = try db.writer.write { db in try Project.deleteOne(db, key: project) }
        #expect(try db.projectRules().isEmpty)
    }

    /// `v19` adds the advised model; a proposal from before it has none, so its card shows the standard model.
    @Test func aProposalFromBeforeTheModelAdviceStaysReadable() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let queue = try DatabaseQueue(path: paths.databaseFile.path)
        try AppDatabase.migrator.migrate(queue, upTo: "v18")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO repo (id, name, path, defaultBranch, worktreeRoot, portRangeStart, portRangeEnd, createdAt)
                VALUES (1, 'r', '/tmp/r', 'main', '/tmp/w', 3001, 3010, '2026-12-01 08:00:00');
                INSERT INTO worktree (id, repoId, path, branch, baseBranch, createdAt, status, setupState, setupLog)
                VALUES (1, 1, '/tmp/r', 'main', 'origin/main', '2026-12-01 08:00:00', 'checkout', 'skipped', '');
                INSERT INTO session (id, worktreeId, claudeSessionId, title, model, permissionMode, status, startedAt,
                                     lastActivityAt, cliStarted, resumeTurn)
                VALUES (1, 1, 'abc', 'Vraag', 'opus', 'default', 'idle', '2026-12-01 08:00:00', '2026-12-01 08:00:00', 1, 0);
                INSERT INTO agentProposal (toolUseId, sessionId, name, prompt, state, createdAt)
                VALUES ('t1', 1, 'Docs', 'Schrijf docs', 'open', '2026-12-01 08:00:00');
                """)
        }
        try queue.close()

        let db = try AppDatabase.open(paths: paths)
        #expect(db.backupFile?.lastPathComponent.hasSuffix("-v18.sqlite") == true)
        let proposal = try #require(try db.proposal(toolUseId: "t1"))
        #expect(proposal.name == "Docs" && proposal.state == .open)
        #expect(proposal.model == nil && proposal.effort == nil && proposal.modelReason == nil)
    }

    /// `v13` adds the project chat to a database of `v12`; sessions there stay agents.
    @Test func aV12DatabaseGetsTheProjectChat() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        var config = Configuration()
        config.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: paths.databaseFile.path, configuration: config)
        try AppDatabase.migrator.migrate(queue, upTo: "v12")
        try queue.write { db in
            try db.execute(sql: """
                INSERT INTO repo (id, name, path, defaultBranch, worktreeRoot, portRangeStart, portRangeEnd, createdAt)
                VALUES (1, 'r', '/tmp/r', 'main', '/tmp/w', 3001, 3010, '2026-12-01 08:00:00');
                INSERT INTO worktree (id, repoId, path, branch, baseBranch, createdAt, status, setupState, setupLog)
                VALUES (1, 1, '/tmp/w/a', 'a', 'origin/main', '2026-12-01 08:00:00', 'active', 'skipped', '');
                INSERT INTO session (id, worktreeId, claudeSessionId, title, model, permissionMode, status, startedAt,
                                     lastActivityAt, cliStarted, resumeTurn)
                VALUES (1, 1, 'abc', 'Agent', 'sonnet', 'auto', 'idle', '2026-12-01 08:00:00', '2026-12-01 08:00:00', 1, 0);
                """)
        }
        try queue.close()

        let db = try AppDatabase.open(paths: paths)
        #expect(db.backupFile?.lastPathComponent.hasSuffix("-v12.sqlite") == true)
        let agent = try #require(try db.session(id: 1))
        #expect(agent.projectId == nil && !agent.isProjectChat)

        let project = try db.createProject(name: "P", color: .blue, repoIds: [1])
        let checkout = try db.insert(Worktree(repoId: 1, path: "/tmp/r", branch: "main", baseBranch: "origin/main", port: nil,
                                              status: .checkout, setupState: .skipped))
        var chat = Session(worktreeId: checkout.id!, title: "Vraag", model: .haiku, permissionMode: .default)
        chat.projectId = project.id
        chat = try db.insert(chat)
        try db.save(AgentProposal(toolUseId: "t1", sessionId: chat.id!, name: "n", prompt: "p", worktreeId: 1))
        #expect(try db.checkout(repoId: 1)?.id == checkout.id)
        #expect(try db.session(id: chat.id!)?.projectId == project.id)
        #expect(try db.worktrees(repoId: 1).map(\.id) == [1])

        // The agent's worktree goes: the proposal stays, without it. The project goes: its chat goes along.
        _ = try db.writer.write { db in try Worktree.deleteOne(db, key: 1) }
        #expect(try db.proposal(toolUseId: "t1")?.worktreeId == nil)
        try db.deleteProject(id: project.id!)
        #expect(try db.session(id: chat.id!) == nil)
        #expect(try db.proposal(toolUseId: "t1") == nil)
    }
}
