import Foundation
import Testing
@testable import KestrelCore

@Suite struct LaunchConfigTests {
    let claude = URL(fileURLWithPath: "/opt/homebrew/bin/claude")
    let worktree = URL(fileURLWithPath: "/Users/user/.worktrees/demo/feat", isDirectory: true)
    let base = ["HOME": "/Users/user", "PATH": "/usr/bin", "ANTHROPIC_API_KEY": "sk-test-not-real",
                "ANTHROPIC_BASE_URL": "https://example.invalid", "CLAUDE_CODE_ENTRYPOINT": "cli", "CLAUDECODE": "1"]

    func make(_ options: LaunchConfig.Options) -> LaunchConfig {
        LaunchConfig.make(claude: claude, worktree: worktree, options: options, baseEnvironment: base)
    }

    @Test func newTrustedSession() {
        let config = make(.init(sessionId: "abc", resume: false, model: .sonnet, mode: .acceptEdits, trusted: true, port: 3004))
        #expect(config.executable == claude)
        #expect(config.workingDirectory == worktree)
        #expect(config.arguments == [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--session-id", "abc", "--model", "sonnet", "--permission-mode", "acceptEdits",
            "--permission-prompt-tool", "stdio",
            "--forward-subagent-text",
        ])
        #expect(config.environment["CLAUDE_CODE_SUBAGENT_MODEL"] == nil)
        // The task list, for the progress in the tree (NOTES, "Takenlijst").
        #expect(config.environment["CLAUDE_CODE_ENABLE_TODO_TOOLS"] == "1")
        #expect(config.environment["WORKTREE"] == worktree.path)
        // What the session leaves running is found by this (NOTES, "Wat er achterblijft na stoppen").
        #expect(config.environment["KESTREL_SESSION_ID"] == "abc")
        #expect(config.environment["PORT"] == "3004")
        #expect(config.environment["HOME"] == "/Users/user")
        #expect(config.environment["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] == nil)
    }

    /// `--effort` at every start and resume: `--resume` does not remember it (NOTES, "Effort").
    /// The git commands of the project chat take no lock, and a folder that looks like a repo cannot say what git runs.
    @Test func theProjectChatOnlyReadsWithGit() {
        var options = LaunchConfig.Options(sessionId: "abc", resume: false, model: .haiku, mode: .default, trusted: true)
        func environment(_ base: [String: String] = [:]) -> [String: String] {
            LaunchConfig.make(claude: URL(filePath: "/usr/bin/true"), worktree: URL(filePath: "/tmp"), options: options, baseEnvironment: base).environment
        }
        #expect(environment()["GIT_OPTIONAL_LOCKS"] == nil && environment()["GIT_CONFIG_COUNT"] == nil)
        options.readsOnly = true
        #expect(environment()["GIT_OPTIONAL_LOCKS"] == "0" && environment()["GIT_CONFIG_KEY_0"] == "safe.bareRepository")
        // Next to what the user's shell sets.
        let more = environment(["GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "core.pager", "GIT_CONFIG_VALUE_0": "cat"])
        #expect(more["GIT_CONFIG_COUNT"] == "2" && more["GIT_CONFIG_KEY_0"] == "core.pager" && more["GIT_CONFIG_VALUE_1"] == "explicit")
    }

    @Test func effortGoesAlongAtStartAndResume() {
        for resume in [false, true] {
            let config = make(.init(sessionId: "abc", resume: resume, model: .haiku, effort: .xhigh, mode: .auto, trusted: true))
            #expect(config.arguments.joined(separator: " ").contains("--model haiku --effort xhigh --permission-mode auto"))
        }
        let none = make(.init(sessionId: "abc", resume: true, model: .haiku, mode: .auto, trusted: true))
        #expect(!none.arguments.contains("--effort"))
    }

    @Test func noApiKeyOrOuterSessionReachesTheChild() {
        let config = make(.init(sessionId: "abc", resume: false, model: .opus, mode: .default, trusted: true))
        #expect(config.environment.keys.allSatisfy { !$0.hasPrefix("ANTHROPIC_") })
        #expect(config.environment["CLAUDE_CODE_ENTRYPOINT"] == nil)
        #expect(config.environment["CLAUDECODE"] == nil)
        #expect(config.environment["PORT"] == nil)
    }

    /// The claude.ai connectors are there from the first turn, at every start and resume, trusted or not (NOTES,
    /// "claude.ai-connectors"); a value from the surrounding environment does not win.
    @Test func connectorsLoadBeforeTheFirstTurn() {
        for resume in [false, true] {
            for trusted in [false, true] {
                let config = LaunchConfig.make(claude: claude, worktree: worktree,
                                               options: .init(sessionId: "abc", resume: resume, model: .opus, mode: .auto, trusted: trusted),
                                               baseEnvironment: ["HOME": "/Users/user", "MCP_CONNECTION_NONBLOCKING": "1"])
                #expect(config.environment["MCP_CONNECTION_NONBLOCKING"] == "0")
            }
        }
    }

    /// *Eerder samenvatten*: the window goes along when there is one; a value from the surrounding environment never does.
    @Test func theCompactWindowGoesAlong() {
        func window(_ choice: CompactPoint) -> String? {
            var options = LaunchConfig.Options(sessionId: "abc", resume: true, model: .opus, mode: .auto, trusted: true)
            options.compactWindow = choice.window
            return LaunchConfig.make(claude: claude, worktree: worktree, options: options,
                                     baseEnvironment: ["HOME": "/Users/user", "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "900000"])
                .environment["CLAUDE_CODE_AUTO_COMPACT_WINDOW"]
        }
        #expect(window(.early) == "200000")
        #expect(window(.claudeCode) == nil)
        // Early is the standard, also for preferences saved before the setting.
        #expect(AppPreferences().compactPoint == .early)
        #expect(try! JSONDecoder().decode(AppPreferences.self, from: Data("{}".utf8)).compactPoint == .early)
    }

    @Test func subagentsChooseTheirOwnModel() {
        // A CLAUDE_CODE_SUBAGENT_MODEL of the surrounding environment does not reach the child either.
        let config = LaunchConfig.make(claude: claude, worktree: worktree,
                                       options: .init(sessionId: "abc", resume: false, model: .opus, mode: .default, trusted: true),
                                       baseEnvironment: ["HOME": "/Users/user", "CLAUDE_CODE_SUBAGENT_MODEL": "haiku"])
        #expect(config.environment["CLAUDE_CODE_SUBAGENT_MODEL"] == nil)
    }

    @Test func resumeUsesResumeFlag() {
        let config = make(.init(sessionId: "abc", resume: true, model: .haiku, mode: .plan, trusted: true))
        #expect(config.arguments.contains("--resume"))
        #expect(!config.arguments.contains("--session-id"))
        let index = config.arguments.firstIndex(of: "--resume")!
        #expect(config.arguments[index + 1] == "abc")
        let mode = config.arguments.firstIndex(of: "--permission-mode")!
        #expect(config.arguments[mode + 1] == "plan")
    }

    /// Nothing of the repo but its CLAUDE.md; the user's own connections do come along.
    @Test func untrustedSessionLocksRepoSettings() {
        for (localSettings, sources) in [(false, "user"), (true, "user,local")] {
            let config = make(.init(sessionId: "abc", resume: false, model: .opus, mode: .default, trusted: false, localSettings: localSettings))
            #expect(config.arguments.suffix(4) == ["--setting-sources", sources, "--add-dir", worktree.path])
            #expect(!config.arguments.contains("--strict-mcp-config"))
            #expect(config.environment["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] == "1")
        }
        let trusted = make(.init(sessionId: "abc", resume: false, model: .opus, mode: .default, trusted: true, localSettings: true))
        #expect(!trusted.arguments.contains("--setting-sources"))
    }

    @Test func allowRulesArePassedAsSeparateArguments() {
        let config = make(.init(sessionId: "abc", resume: false, model: .opus, mode: .default, trusted: true,
                                allowRules: ["Bash(npm test)", "Bash(git status:*)"]))
        let index = config.arguments.firstIndex(of: "--allowedTools")!
        #expect(Array(config.arguments[(index + 1)...]) == ["Bash(npm test)", "Bash(git status:*)"])
    }

    /// For the project chat: the CLI asks for these also when a setting allows them.
    @Test func askRulesGoAlongAsSettings() {
        let config = make(.init(sessionId: "abc", resume: true, model: .opus, mode: .default, trusted: false,
                                allowRules: ["mcp__kestrel"], askRules: ["mcp__*", "Bash(gh *)"]))
        let index = config.arguments.firstIndex(of: "--settings")!
        #expect(config.arguments[index + 1] == #"{"permissions":{"ask":["mcp__*","Bash(gh *)"]}}"#)
        let denied = make(.init(sessionId: "abc", resume: true, model: .opus, mode: .auto, trusted: false, denyRules: ["Read(./.env)"]))
        #expect(denied.arguments.contains(#"{"permissions":{"deny":["Read(./.env)"]}}"#))
        #expect(!make(.init(sessionId: "abc", resume: false, model: .opus, mode: .default, trusted: true)).arguments.contains("--settings"))
    }

    @Test func approvalsComeOverStdio() {
        for trusted in [true, false] {
            let config = make(.init(sessionId: "abc", resume: false, model: .opus, mode: .default, trusted: trusted))
            let index = config.arguments.firstIndex(of: "--permission-prompt-tool")!
            #expect(config.arguments[index + 1] == "stdio")
        }
    }

    @Test func permissionModeFromCLI() {
        #expect(PermissionMode(cli: "manual") == .default)
        #expect(PermissionMode(cli: "acceptEdits") == .acceptEdits)
        #expect(PermissionMode(cli: "bypassPermissions") == nil)
        #expect(PermissionMode(cli: nil) == nil)
    }

    /// For a role with its own tools, such as the main agent of fase 6 (revised).
    @Test func aRoleGetsItsToolsAndExtraFolders() {
        let checkout = URL(fileURLWithPath: "/Users/user/code/demo", isDirectory: true)
        let root = URL(fileURLWithPath: "/Users/user/.worktrees/demo", isDirectory: true)
        let config = make(.init(sessionId: "abc", resume: false, model: .sonnet, mode: .default, trusted: true,
                                allowRules: ["mcp__kestrel"], appendSystemPrompt: "Rol",
                                tools: ["Read", "Grep", "Bash"], additionalDirectories: [root, checkout, worktree]))
        let args = config.arguments
        #expect(args.firstIndex(of: "--tools").map { args[$0 + 1] } == "Read,Grep,Bash")
        #expect(args.firstIndex(of: "--allowedTools").map { args[$0 + 1] } == "mcp__kestrel")
        // The worktree itself is the working directory, not an extra folder.
        let extra = args.indices.filter { args[$0] == "--add-dir" }.map { args[$0 + 1] }
        #expect(extra == [root.path, checkout.path])
        let none = make(.init(sessionId: "abc", resume: false, model: .sonnet, mode: .default, trusted: true)).arguments
        #expect(!none.contains("--tools"))
        #expect(!none.contains("--add-dir"))
    }
}
