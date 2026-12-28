import Foundation
import Testing
@testable import KestrelCore

/// The helper agents themselves: their models, what the CLI gets of them, and which names a folder already has
/// (Besluiten, *Vaste hulpagents* and *Model-trap*; NOTES, "Vaste hulpagents").
@Suite struct HelperAgentTests {
    func models(_ model: ModelChoice) -> [String: ModelChoice] {
        Dictionary(uniqueKeysWithValues: HelperAgent.set(for: model).map { ($0.name, $0.model) })
    }

    @Test func aHelperIsNeverHeavierThanItsAgentOrThanSonnet() {
        let light: [String: ModelChoice] = ["explorer": .haiku, "implementer": .sonnet, "test-writer": .sonnet, "docs-writer": .haiku]
        #expect(models(.opus) == light)
        #expect(models(.fable) == light)
        #expect(models(.sonnet) == light)
        // An agent that went to Haiku in a running conversation keeps its helpers, all on Haiku.
        #expect(models(.haiku).values.allSatisfy { $0 == .haiku } && models(.haiku).count == 4)
        for model in ModelChoice.allCases {
            for helper in HelperAgent.set(for: model) {
                #expect(helper.model.weight <= model.weight && helper.model.weight <= ModelChoice.sonnet.weight)
            }
        }
        // One that starts on Haiku has none: there is no lighter model to hand work to.
        #expect(!HelperAgent.suits(.haiku))
        #expect(HelperAgent.suits(.sonnet) && HelperAgent.suits(.opus) && HelperAgent.suits(.fable))
    }

    @Test func eachHelperHasItsOwnToolsAndTheSameRules() throws {
        let helpers = HelperAgent.set(for: .opus)
        #expect(helpers.map(\.name) == ["explorer", "implementer", "test-writer", "docs-writer"])
        let explorer = try #require(helpers.first)
        // It only reads: no tool that edits a file.
        #expect(explorer.tools == ["Read", "Grep", "Glob", "Bash"])
        #expect(helpers[1].tools.contains("Edit") && helpers[1].tools.contains("Bash"))
        #expect(!helpers[3].tools.contains("Bash"))
        for helper in helpers {
            // None starts an agent of its own or uses Kestrel's tools.
            #expect(!helper.tools.contains("Agent") && !helper.tools.contains { $0.hasPrefix("mcp__") })
            #expect(!helper.description.isEmpty)
            // Its part only, nothing that lands the work, and a short report.
            #expect(helper.prompt.contains("Doe alleen het deel uit je opdracht"))
            #expect(helper.prompt.contains("Commit, merge en push niet"))
            #expect(helper.prompt.contains("welke bestanden je veranderde en de uitkomst van de tests"))
        }
    }

    @Test func theCLIGetsThemAsOneObjectByName() throws {
        let options = { (agents: [HelperAgent]) in
            var options = LaunchConfig.Options(sessionId: "abc", resume: false, model: .opus, mode: .auto, trusted: true)
            options.agents = agents
            return LaunchConfig.make(claude: URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
                                     worktree: URL(fileURLWithPath: "/tmp/wt", isDirectory: true), options: options,
                                     baseEnvironment: [:]).arguments
        }
        #expect(!options([]).contains("--agents"))
        let arguments = options(HelperAgent.set(for: .opus))
        let index = try #require(arguments.firstIndex(of: "--agents"))
        let json = try #require(JSONValue.parse(arguments[index + 1]))
        #expect(json["explorer"]?["model"]?.string == "haiku")
        #expect(json["implementer"]?["model"]?.string == "sonnet")
        #expect(json["test-writer"]?["tools"]?.array?.compactMap(\.string) == ["Read", "Grep", "Glob", "Edit", "Write", "Bash"])
        #expect(json["docs-writer"]?["description"]?.string == "Past documentatie, teksten en commentaar aan.")
        #expect(json["docs-writer"]?["prompt"]?.string?.contains("hulpagent van een agent in Kestrel") == true)
    }

    // MARK: Names a folder has itself

    func agent(_ dir: TempDir, _ path: String, name: String?) throws {
        try dir.file(path, "---\n" + (name.map { "name: \($0)\n" } ?? "") + "description: Eigen agent\nmodel: opus\n---\n\nTekst.\n")
    }

    @Test func anAgentIsNamedInItsFrontMatterNotByItsFile() throws {
        let dir = try TempDir()
        try agent(dir, "repo/.claude/agents/zoeker.md", name: "explorer")
        try agent(dir, "repo/.claude/agents/team/bouwer.md", name: "\"implementer\"")
        // A file's own name does not count, and neither does a file without front matter.
        try agent(dir, "repo/.claude/agents/test-writer.md", name: nil)
        try dir.file("repo/.claude/agents/docs-writer.md", "# Notities\n\nname: docs-writer\n")
        try agent(dir, "home/.claude/agents/mijn.md", name: "docs-writer")
        let scanner = TrustScanner()
        let home = dir.url.appendingPathComponent("home"), repo = dir.url.appendingPathComponent("repo")
        #expect(scanner.agentNames(home: home, folder: repo, trusted: true) == ["explorer", "implementer", "docs-writer"])
        // Without trust Claude Code loads no agents of the repo; the user's own still count.
        #expect(scanner.agentNames(home: home, folder: repo, trusted: false) == ["docs-writer"])
        #expect(scanner.agentNames(home: dir.url.appendingPathComponent("leeg"), folder: dir.url, trusted: true).isEmpty)
    }

    /// A worktree without a folder of agents has those of the main checkout; with one, only its own.
    @Test func aWorktreeWithoutAgentsHasThoseOfTheMainCheckout() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir)
        let worktree = dir.url.appendingPathComponent("wt", isDirectory: true)
        try await TestTools.git(["worktree", "add", "-q", "-b", "feat", worktree.path, "origin/main"], in: checkout)
        let agents = checkout.appendingPathComponent(".claude/agents", isDirectory: true)
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        try "---\nname: explorer\ndescription: Van de hoofdmap\n---\n".write(
            to: agents.appendingPathComponent("explorer.md"), atomically: true, encoding: .utf8)
        let scanner = TrustScanner()
        let home = dir.url.appendingPathComponent("home")
        #expect(scanner.agentNames(home: home, folder: worktree, trusted: true) == ["explorer"])
        try FileManager.default.createDirectory(at: worktree.appendingPathComponent(".claude/agents"), withIntermediateDirectories: true)
        #expect(scanner.agentNames(home: home, folder: worktree, trusted: true).isEmpty)
    }

    // MARK: What the project chat's `agents` says

    @MainActor @Test func theProjectChatSeesWhichHelpersAnAgentStarted() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var nodes = [
            SubagentNode(id: "a", kind: .agent, depth: 1, name: "explorer", subject: "Waar staat de btw-berekening",
                         model: "claude-haiku-5-5", status: .done, startedAt: start),
            SubagentNode(id: "b", kind: .agent, depth: 1, name: "implementer", subject: "Bouw de kaart voor facturen",
                         model: "claude-sonnet-5-6", startedAt: start),
            SubagentNode(id: "b1", kind: .agent, parentId: "b", depth: 2, name: "Explore", subject: "Zoek het patroon",
                         model: "sonnet", status: .stopped, startedAt: start),
            // A command in the background is no helper agent.
            SubagentNode(id: "c", kind: .command, depth: 1, name: "Bash", subject: "npm run dev", startedAt: start),
        ]
        let rows = ProjectAgents.helpers(AgentTree(restoring: nodes))
        #expect(rows == [
            ["agent": "explorer", "status": "klaar", "task": "Waar staat de btw-berekening", "model": "Haiku 5.5"],
            ["agent": "implementer", "status": "bezig", "task": "Bouw de kaart voor facturen", "model": "Sonnet 5.6"],
            ["agent": "Explore", "status": "gestopt", "task": "Zoek het patroon", "model": "Sonnet",
             "started_by": "Bouw de kaart voor facturen"],
        ])
        // Of many, the latest.
        nodes = (1...15).map {
            SubagentNode(id: "h\($0)", kind: .agent, depth: 1, name: "explorer", subject: "Vraag \($0)", status: .done, startedAt: start)
        }
        let many = ProjectAgents.helpers(AgentTree(restoring: nodes))
        #expect(many.count == ProjectAgents.helperLimit + 1)
        #expect(many.first == "… en nog 3 eerdere" && many.last?["task"] == "Vraag 15")
    }
}

/// How an agent starts with its helper agents, with the fake `claude` (Besluiten, *Vaste hulpagents* and *Model-trap*).
@MainActor
@Suite struct HelperAgentLaunchTests {
    let basic = Fixtures.cli("basic-two-turns.jsonl")

    struct Setup {
        let h: SessionHarness
        let host: AgentHost
        let repo: Repo
    }

    func setup(worktreeCount: Int = 1) async throws -> Setup {
        let h = try await SessionHarness(fixture: basic, worktreeCount: worktreeCount)
        var worktrees = WorktreeService(database: h.database, git: TestTools.gitService)
        worktrees.ports = PortAllocator(isFree: { _ in true })
        let host = AgentHost(database: h.database, git: TestTools.gitService, worktrees: worktrees, sessions: h.manager)
        h.manager.host = host
        return Setup(h: h, host: host, repo: try #require(try h.database.repos().first))
    }

    /// Starts an agent in a worktree and waits for its first turn.
    func run(_ s: Setup, _ model: ModelChoice, worktree index: Int = 0) async throws -> Int64 {
        let id = try s.h.manager.startSession(worktreeId: s.h.worktrees[index].id!, prompt: "Bouw het", model: model).id!
        // *Review* when the worktree has files of its own.
        try await s.h.wait("first turn of \(model.rawValue)") { s.h.status(id) == .idle || s.h.status(id) == .review }
        return id
    }

    /// The arguments of each process a session started, as the log keeps them.
    func launches(_ s: Setup, _ id: Int64) -> [[String]] {
        (s.h.manager.runtime(id)?.log.entries ?? []).compactMap { $0.json?["arguments"]?.array?.compactMap(\.string) }
    }

    func value(_ flag: String, in arguments: [String]) -> String? {
        arguments.firstIndex(of: flag).map { arguments[$0 + 1] }
    }

    /// The models of the helpers a process got, by name; nil without `--agents`.
    func helpers(_ arguments: [String]) -> [String: String]? {
        guard let json = value("--agents", in: arguments).flatMap({ JSONValue.parse($0) }), case .object(let agents) = json else {
            return nil
        }
        return agents.compactMapValues { $0["model"]?.string }
    }

    let light = ["explorer": "haiku", "implementer": "sonnet", "test-writer": "sonnet", "docs-writer": "haiku"]

    @Test func aNewAgentStartsWithTheFourHelpersAndTheLineAboutThem() async throws {
        let s = try await setup(worktreeCount: 2)
        let id = try await run(s, .opus)
        let arguments = try #require(launches(s, id).first)
        #expect(helpers(arguments) == light)
        let role = try #require(value("--append-system-prompt", in: arguments))
        #expect(role.hasPrefix("Je bent een hoofdagent in Kestrel"))
        #expect(role.contains(AgentHost.helpersLine))
        #expect(role.contains("- implementer bouwt één afgebakend stuk") && role.contains("geef bij deze vier geen model mee"))
        #expect(role.contains(AgentHost.tasksLine()) && role.contains(AgentHost.questionsLine()))
        // Every call that starts a helper comes to Kestrel first.
        let settings = try #require(value("--settings", in: arguments).flatMap { JSONValue.parse($0) })
        #expect(settings["permissions"]?["ask"]?.array?.contains("Agent") == true)
        #expect(s.h.manager.session(id)?.usesHelpers == true)

        // A delegated agent has them too.
        var child = s.h.worktrees[1]
        child.parentWorktreeId = s.h.worktrees[0].id
        try s.h.database.update(child)
        let childId = try await run(s, .sonnet, worktree: 1)
        let childArguments = try #require(launches(s, childId).first)
        #expect(helpers(childArguments) == light)
        let childRole = try #require(value("--append-system-prompt", in: childArguments))
        #expect(childRole.hasPrefix("Je bent een uitbestede agent in Kestrel") && childRole.contains(AgentHost.helpersLine))
        await s.h.manager.shutdown()
    }

    /// Opus and Sonnet get the same helpers, none heavier than Sonnet; Haiku has nothing lighter to hand work to.
    @Test func theHelpersFollowTheModelOfTheirAgent() async throws {
        let s = try await setup(worktreeCount: 3)
        let opus = try await run(s, .opus, worktree: 0)
        let sonnet = try await run(s, .sonnet, worktree: 1)
        let haiku = try await run(s, .haiku, worktree: 2)
        #expect(helpers(try #require(launches(s, opus).first)) == light)
        #expect(helpers(try #require(launches(s, sonnet).first)) == light)

        let arguments = try #require(launches(s, haiku).first)
        #expect(!arguments.contains("--agents"))
        let role = try #require(value("--append-system-prompt", in: arguments))
        #expect(!role.contains(AgentHost.helpersLine) && !role.contains("implementer"))
        // Bounded work stays with the agent itself, and a helper for a separate question runs on Haiku too.
        #expect(role.contains(AgentHost.tasksLine(helpers: false)) && !role.contains(AgentHost.tasksLine()))
        #expect(role.contains(AgentHost.questionsLine(for: .haiku)) && role.contains("met model op haiku"))
        #expect(!role.contains("met model op sonnet"))
        #expect(s.h.manager.session(haiku)?.usesHelpers == false)
        #expect(AgentHost.questionsLine(for: .opus) == AgentHost.questionsLine() && AgentHost.questionsLine().contains("met model op sonnet"))
        await s.h.manager.shutdown()
    }

    /// The role a conversation began with stays, so its helpers stay too; their models go along with the agent's.
    @Test func aConversationKeepsItsHelpersWhenItsModelChanges() async throws {
        let s = try await setup(worktreeCount: 2)
        let id = try await run(s, .opus)
        // Sonnet has the same helpers: the process stays.
        s.h.manager.setModel(.sonnet, for: id)
        try await Task.sleep(for: .milliseconds(100))
        #expect(s.h.manager.runtime(id)?.hasProcess == true)

        s.h.manager.setModel(.haiku, for: id)
        try await s.h.wait("process stopped") { s.h.manager.runtime(id)?.hasProcess == false }
        s.h.manager.send("En nu?", to: id)
        try await s.h.wait("second turn") { launches(s, id).count == 2 && s.h.status(id) == .idle }
        let arguments = launches(s, id)[1]
        #expect(arguments.contains("--resume") && value("--model", in: arguments) == "haiku")
        #expect(helpers(arguments) == ["explorer": "haiku", "implementer": "haiku", "test-writer": "haiku", "docs-writer": "haiku"])
        #expect(value("--append-system-prompt", in: arguments)?.contains(AgentHost.helpersLine) == true)

        // One that began on Haiku has none, also on a heavier model: its role never named them.
        let other = try await run(s, .haiku, worktree: 1)
        s.h.manager.setModel(.opus, for: other)
        try await Task.sleep(for: .milliseconds(100))
        #expect(s.h.manager.runtime(other)?.hasProcess == true)
        let session = try #require(s.h.manager.session(other))
        #expect(s.host.helpers(for: session, repo: s.repo).isEmpty)
        await s.h.manager.shutdown()
    }

    /// Claude Code lets `--agents` win from a definition of the same name, so Kestrel leaves its own out.
    @Test func aDefinitionOfTheRepoOrTheUserGoesFirst() async throws {
        let s = try await setup(worktreeCount: 2)
        for worktree in s.h.worktrees {
            let file = worktree.url.appendingPathComponent(".claude/agents/zoeker.md")
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "---\nname: explorer\ndescription: Zoekt met de kaart van deze repo\nmodel: sonnet\n---\n".write(
                to: file, atomically: true, encoding: .utf8)
        }
        let own = s.h.configuration.home.appendingPathComponent(".claude/agents/docs.md")
        try FileManager.default.createDirectory(at: own.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "---\nname: docs-writer\ndescription: Schrijft zoals ik het wil\n---\n".write(to: own, atomically: true, encoding: .utf8)

        // Not trusted: Claude Code loads no agents of the repo, so Kestrel's explorer stays. The user's own always counts.
        let untrusted = try await run(s, .opus, worktree: 0)
        #expect(helpers(try #require(launches(s, untrusted).first)) == ["explorer": "haiku", "implementer": "sonnet", "test-writer": "sonnet"])

        var repo = s.repo
        repo.trustedAt = Date()
        try s.h.database.update(repo)
        let trusted = try await run(s, .opus, worktree: 1)
        let arguments = try #require(launches(s, trusted).first)
        #expect(!arguments.contains("--setting-sources"))
        #expect(helpers(arguments) == ["implementer": "sonnet", "test-writer": "sonnet"])
        // The line about them stays: the names still exist.
        #expect(value("--append-system-prompt", in: arguments)?.contains(AgentHost.helpersLine) == true)
        await s.h.manager.shutdown()
    }

    @Test func aProjectCanSwitchThemOff() async throws {
        let s = try await setup(worktreeCount: 2)
        var project = try s.h.database.createProject(name: "Kasboek", color: .blue, repoIds: [s.repo.id!])
        #expect(project.usesHelpers)
        project.usesHelpers = false
        try s.h.database.update(project)

        let id = try await run(s, .opus)
        let arguments = try #require(launches(s, id).first)
        #expect(!arguments.contains("--agents"))
        let role = try #require(value("--append-system-prompt", in: arguments))
        #expect(!role.contains(AgentHost.helpersLine) && role.contains(AgentHost.tasksLine(helpers: false)))
        #expect(s.h.manager.session(id)?.usesHelpers == false)

        // Switched on again: an agent that starts now has them, the conversation that began without keeps none.
        project.usesHelpers = true
        try s.h.database.update(project)
        let later = try await run(s, .opus, worktree: 1)
        #expect(helpers(try #require(launches(s, later).first)) == light)
        let session = try #require(s.h.manager.session(id))
        #expect(s.host.helpers(for: session, repo: s.repo).isEmpty)
        await s.h.manager.shutdown()
    }

    /// A model in the call wins from the helper's definition, so Kestrel answers every call itself.
    @Test func aCallCannotPutAHelperOnAHeavierModel() async throws {
        let s = try await setup()
        let id = try await run(s, .sonnet)
        func decide(_ input: JSONValue, classifier: Bool = false) -> HostDecision {
            var request = PermissionRequest(requestId: "r1", toolName: "Agent", input: input)
            if classifier { request.decisionReasonType = "classifier" }
            return s.host.decide(request, sessionId: id)
        }
        func input(of decision: HostDecision) -> JSONValue? {
            guard case .answer(.allow(let updated, _), _) = decision else { return nil }
            return updated
        }
        func isPlain(_ decision: HostDecision) -> Bool {
            if case .answer(.allow(nil, _), _) = decision { return true }
            return false
        }

        // One of Kestrel's helpers runs on the model of its definition.
        let fixed = decide(["subagent_type": "implementer", "model": "opus", "prompt": "Bouw de kaart"])
        #expect(input(of: fixed) == ["subagent_type": "implementer", "prompt": "Bouw de kaart"])
        #expect(input(of: decide(["subagent_type": "explorer", "model": "sonnet", "prompt": "Zoek"])) == ["subagent_type": "explorer", "prompt": "Zoek"])
        // Any other helper gets the agent's own model in place of a heavier one.
        let other = decide(["subagent_type": "general-purpose", "model": "opus", "prompt": "Zoek het uit"])
        #expect(input(of: other) == ["subagent_type": "general-purpose", "model": "sonnet", "prompt": "Zoek het uit"])
        #expect(input(of: decide(["model": "claude-fable-5-2", "prompt": "Zoek"])) == ["model": "sonnet", "prompt": "Zoek"])
        // Lighter, as heavy, or none: the call runs as it is.
        #expect(isPlain(decide(["subagent_type": "general-purpose", "model": "haiku", "prompt": "Zoek"])))
        #expect(isPlain(decide(["subagent_type": "Explore", "model": "sonnet", "prompt": "Zoek"])))
        #expect(isPlain(decide(["subagent_type": "implementer", "prompt": "Bouw"])))
        // What auto mode blocked goes to the user.
        #expect(decide(["subagent_type": "implementer", "prompt": "Bouw"], classifier: true) == .ask)
        await s.h.manager.shutdown()
    }
}
