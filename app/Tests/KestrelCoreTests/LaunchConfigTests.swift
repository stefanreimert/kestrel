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
        ])
        #expect(config.environment["WORKTREE"] == worktree.path)
        #expect(config.environment["PORT"] == "3004")
        #expect(config.environment["HOME"] == "/Users/user")
        #expect(config.environment["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] == nil)
    }

    @Test func noApiKeyOrOuterSessionReachesTheChild() {
        let config = make(.init(sessionId: "abc", resume: false, model: .opus, mode: .default, trusted: true))
        #expect(config.environment.keys.allSatisfy { !$0.hasPrefix("ANTHROPIC_") })
        #expect(config.environment["CLAUDE_CODE_ENTRYPOINT"] == nil)
        #expect(config.environment["CLAUDECODE"] == nil)
        #expect(config.environment["PORT"] == nil)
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

    @Test func untrustedSessionLocksRepoSettings() {
        let config = make(.init(sessionId: "abc", resume: false, model: .opus, mode: .default, trusted: false))
        #expect(config.arguments.suffix(5) == ["--setting-sources", "user", "--strict-mcp-config", "--add-dir", worktree.path])
        #expect(config.environment["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] == "1")
    }

    @Test func allowRulesArePassedAsSeparateArguments() {
        let config = make(.init(sessionId: "abc", resume: false, model: .opus, mode: .default, trusted: true,
                                allowRules: ["Bash(npm test)", "Bash(git status:*)"]))
        let index = config.arguments.firstIndex(of: "--allowedTools")!
        #expect(Array(config.arguments[(index + 1)...]) == ["Bash(npm test)", "Bash(git status:*)"])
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
}
