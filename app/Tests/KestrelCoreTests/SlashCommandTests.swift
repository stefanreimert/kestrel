import Foundation
import Testing
@testable import KestrelCore

/// The list behind a `/` in the message field (Besluiten, *Skills in het berichtveld*).
@MainActor
@Suite struct SlashCommandTests {
    /// The answer to `initialize` as CLI 2.1.352 gives it (NOTES), cut down to a few commands of each kind.
    static let answer = #"""
    {"account":{"email":"iemand@example.com","organization":"Voorbeeld"},"pid":4242,"commands":[
    {"name":"kasboek-check","description":"Controleert of het kasboek sluit. (project)","source":"project","descriptionEnding":" (project)"},
    {"name":"dagafsluiting","description":"Maakt een dagafsluiting.","argumentHint":"[datum]","source":"project"},
    {"name":"compact","description":"Free up context by summarizing the conversation so far","argumentHint":"<optional custom summarization instructions>","builtin":true,"hostLineRunsOwn":true},
    {"name":"clear","description":"Start a new session with empty context","argumentHint":"[name]","aliases":["reset","new"],"builtin":true},
    {"name":"code-review","description":"Review the current diff, or a PR number/branch/path target,\n for correctness bugs at the effort level given first.","menuDescription":"Review the current diff or a PR for bugs","argumentHint":"[low|medium|high]","aliases":["review"],"builtin":true},
    {"name":"verify","description":"Try your change and report if it works","builtin":true},
    {"name":"model","description":"Set the AI model for Claude Code","argumentHint":"<model>","builtin":true},
    {"name":"security-review","description":"Complete a security review of the pending changes","builtin":true},
    {"name":"tools:deploy","description":"Zet de app op de testserver.","source":"plugin"},
    {"name":"docx","description":"Use this skill whenever the user wants a Word document. (claude.ai sync)","aliases":["anthropic-skills:docx"],"source":"synced","descriptionEnding":" (claude.ai sync)"},
    {"description":"Has no name."},
    {"name":17}
    ]}
    """#.replacingOccurrences(of: "\n", with: "")

    static var commands: [SlashCommand] { SlashCommand.list(from: JSONValue.parse(answer)) ?? [] }
    static let skills = ["kasboek-check", "code-review", "verify", "anthropic-skills:docx"]
    static var offered: [SlashCommand] { SlashCommands.offered(commands, skills: skills) }

    @Test func readsTheCommandsOfTheCLI() throws {
        let commands = Self.commands
        #expect(commands.map(\.name) == ["kasboek-check", "dagafsluiting", "compact", "clear", "code-review", "verify",
                                         "model", "security-review", "tools:deploy", "docx"])
        #expect(commands.map(\.origin) == [.repo, .repo, .builtin, .builtin, .builtin, .builtin, .builtin, .builtin,
                                           .user, .synced])
        let review = try #require(commands.first { $0.name == "code-review" })
        // The short text for a menu goes before the description.
        #expect(review.description == "Review the current diff or a PR for bugs")
        #expect(review.argumentHint == "[low|medium|high]")
        #expect(review.aliases == ["review"])
        #expect(commands[0].argumentHint == nil)
        // Where a command is from stands in its tag, not behind its description.
        #expect(commands[0].description == "Controleert of het kasboek sluit.")
        #expect(commands.last?.description == "Use this skill whenever the user wants a Word document.")

        // A page of text becomes one line.
        let long = SlashCommand.list(from: ["commands": [["name": "lang", "description": .string("een\n\ntwee   drie " + String(repeating: "x", count: 400))]]])
        #expect(long?.first?.description.hasPrefix("een twee drie xxx") == true)
        #expect(long?.first?.description.count == 301)

        // An older CLI names no commands; a list of something else gives none.
        #expect(SlashCommand.list(from: ["pid": 1]) == nil)
        #expect(SlashCommand.list(from: nil) == nil)
        #expect(SlashCommand.list(from: ["commands": ["compact", 3]]) == [])
    }

    @Test func offersSkillsAndPicksButNoTerminalCommands() {
        // The repo's first, then the user's and plugins, the built-in ones and those of claude.ai; within each the
        // order of the CLI. `/clear` and `/model` are for the terminal.
        #expect(Self.offered.map(\.name) == ["kasboek-check", "dagafsluiting", "tools:deploy", "compact", "code-review",
                                             "verify", "security-review", "docx"])
        // Before the CLI named its skills: of its own only Kestrel's picks.
        #expect(SlashCommands.offered(Self.commands, skills: []).map(\.name) == [
            "kasboek-check", "dagafsluiting", "tools:deploy", "compact", "code-review", "security-review", "docx",
        ])
    }

    @Test func aQueryIsACommandThatIsStillBeingTyped() {
        #expect(SlashCommands.query(in: "/") == "")
        #expect(SlashCommands.query(in: "/co") == "co")
        #expect(SlashCommands.query(in: "/tools:dep") == "tools:dep")
        #expect(SlashCommands.query(in: "/code-review") == "code-review")
        // With arguments it is chosen already; a path, a line further on or other text is no command.
        #expect(SlashCommands.query(in: "/code-review ") == nil)
        #expect(SlashCommands.query(in: "/code-review high") == nil)
        #expect(SlashCommands.query(in: "/Users/iemand/kasboek") == nil)
        #expect(SlashCommands.query(in: "/tmp/") == nil)
        #expect(SlashCommands.query(in: "/co\n") == nil)
        #expect(SlashCommands.query(in: "kijk naar /co") == nil)
        #expect(SlashCommands.query(in: " /co") == nil)
        #expect(SlashCommands.query(in: "") == nil)
    }

    @Test func matchesByNameThenAliasThenWhatItContains() {
        let offered = Self.offered
        #expect(SlashCommands.matches("", in: offered) == offered)
        // Starts with it, before contains it.
        #expect(SlashCommands.matches("co", in: offered).map(\.name) == ["compact", "code-review"])
        #expect(SlashCommands.matches("CHECK", in: offered).map(\.name) == ["kasboek-check"])
        // An alias, and the part of a plugin's skill after the colon.
        #expect(SlashCommands.matches("review", in: offered).map(\.name) == ["code-review", "security-review"])
        #expect(SlashCommands.matches("dep", in: offered).map(\.name) == ["tools:deploy"])
        #expect(SlashCommands.matches("anthropic", in: offered).map(\.name) == ["docx"])
        // The one that is named so goes first, also when another starts with it and stands higher in the list.
        let twins = [SlashCommand(name: "init-db", origin: .repo), SlashCommand(name: "init", origin: .builtin)]
        #expect(SlashCommands.matches("init", in: twins).map(\.name) == ["init", "init-db"])
        // A folder is no command: nothing opens.
        #expect(SlashCommands.matches("tmp", in: offered).isEmpty)
        #expect(SlashCommands.matches("users", in: offered).isEmpty)
    }

    @Test func fillsInTheNameAndShowsWhatToTypeAfterIt() throws {
        let offered = Self.offered
        let review = try #require(offered.first { $0.name == "code-review" })
        #expect(SlashCommands.completion(review) == "/code-review ")
        // ↩ sends a name that stands there in full, or its alias.
        #expect(SlashCommands.isTyped(review, as: "code-review"))
        #expect(SlashCommands.isTyped(review, as: "Review"))
        #expect(!SlashCommands.isTyped(review, as: "code"))

        #expect(SlashCommands.argumentHint(for: "/code-review ", in: offered) == "[low|medium|high]")
        #expect(SlashCommands.argumentHint(for: "/review ", in: offered) == "[low|medium|high]")
        #expect(SlashCommands.argumentHint(for: "/dagafsluiting  ", in: offered) == "[datum]")
        // Not while the name is being typed, not once an argument stands there, not for a command without a hint.
        #expect(SlashCommands.argumentHint(for: "/code-review", in: offered) == nil)
        #expect(SlashCommands.argumentHint(for: "/code-review high", in: offered) == nil)
        #expect(SlashCommands.argumentHint(for: "/code-review high ", in: offered) == nil)
        #expect(SlashCommands.argumentHint(for: "/kasboek-check ", in: offered) == nil)
        #expect(SlashCommands.argumentHint(for: "/onbekend ", in: offered) == nil)
        #expect(SlashCommands.argumentHint(for: "/ ", in: offered) == nil)
    }

    @Test func keepsTheListOfARepoBetweenStarts() throws {
        let dir = try TempDir()
        let file = dir.url.appendingPathComponent("cache/slash-commands.json")
        let store = SlashCommandStore(file: file)
        #expect(store.offered(repoId: 1, trusted: true).isEmpty)

        store.setCommands(Self.commands, repoId: 1, trusted: true)
        store.setSkills(Self.skills, repoId: 1, trusted: true)
        // A repo that is not trusted has its own list, without what the repo brings.
        store.setCommands(Self.commands.filter { $0.origin != .repo }, repoId: 1, trusted: false)
        #expect(store.offered(repoId: 1, trusted: true) == Self.offered)
        #expect(!store.offered(repoId: 1, trusted: false).contains { $0.origin == .repo })
        #expect(store.offered(repoId: 2, trusted: true).isEmpty)
        // A command the list leaves out is still one: typed in full, ↩ sends it.
        #expect(store.isCommand("model", repoId: 1, trusted: true) && store.isCommand("RESET", repoId: 1, trusted: true))
        #expect(!store.isCommand("mod", repoId: 1, trusted: true) && !store.isCommand("model", repoId: 2, trusted: true))
        #expect(!store.isCommand("kasboek-check", repoId: 1, trusted: false))

        // As after a restart of Kestrel.
        let again = SlashCommandStore(file: file)
        #expect(again.offered(repoId: 1, trusted: true) == Self.offered)
        #expect(again.offered(repoId: 1, trusted: false).map(\.name).first == "tools:deploy")

        // A file that cannot be read is no problem: the list comes again at the next start of a process.
        try "geen json".write(to: file, atomically: true, encoding: .utf8)
        #expect(SlashCommandStore(file: file).offered(repoId: 1, trusted: true).isEmpty)
        // Without a file it lives in memory.
        let loose = SlashCommandStore()
        loose.setCommands(Self.commands, repoId: 1, trusted: true)
        #expect(loose.offered(repoId: 1, trusted: true).count == 7)
    }

    @Test func everyProcessAsksTheCLIForItsCommands() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let fixture = try h.fixture("skills.jsonl", [
            #"{"type":"system","subtype":"init","session_id":"x","model":"claude-haiku-5-5","skills":["kasboek-check","code-review","verify","anthropic-skills:docx"],"slash_commands":["compact"]}"#,
            ReviewSkillsTests.result("Gedaan."),
        ])
        let file = h.dir.url.appendingPathComponent("cache/slash-commands.json")
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.configuration.extraEnvironment["FAKE_CLAUDE_COMMANDS"] = try h.fixture("commands.json", [Self.answer]).path
        h.configuration.commandsFile = file
        h.restart()
        h.manager.reload()

        // An agent without tools of Kestrel: it gets `initialize` too, before its first message.
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku).id!
        try await h.wait("first turn") { h.status(id) == .idle && h.manager.runtime(id)?.isWorking == false }
        #expect(h.initializeLines.count == 1)
        #expect(h.initializeLines.first?.contains("sdkMcpServers") == false)
        #expect(h.logLines().first { $0.hasPrefix("IN ") } == h.initializeLines.first)

        let runtime = try #require(h.manager.runtime(id))
        let repoId = try #require(runtime.repoId)
        #expect(h.manager.slashCommands.offered(repoId: repoId, trusted: runtime.trusted) == Self.offered)

        // Of the answer only the commands are kept: not the account, in the file nor in the log.
        let kept = try String(contentsOf: file, encoding: .utf8)
        #expect(kept.contains("kasboek-check"))
        #expect(!kept.contains("example.com") && !kept.contains("Voorbeeld"))
        #expect(!runtime.log.entries.contains { ($0.json?.compactText ?? "").contains("example.com") || $0.summary.contains("example.com") })
        #expect(runtime.log.entries.contains { $0.summary == "initialize · ok" })
        await h.manager.shutdown()

        // After a restart of Kestrel the list is there before any process runs.
        h.restart()
        #expect(h.manager.runtime(id)?.hasProcess != true)
        #expect(h.manager.slashCommands.offered(repoId: repoId, trusted: runtime.trusted) == Self.offered)
    }
}
