import Foundation
import Testing
@testable import KestrelCore

@Suite struct TrustScannerTests {
    /// A repo like the one from the CLI trial runs: a hook, an MCP server and CLAUDE.md.
    func makeRepo() throws -> TempDir {
        let dir = try TempDir()
        try dir.file("CLAUDE.md", "Het codewoord van dit project is PAARS.\n")
        try dir.file(".claude/settings.json", """
        {
          "hooks": {
            "PostToolUse": [{"matcher": "Edit|Write", "hooks": [{"type": "command", "command": "npm run lint"}]}],
            "Stop": [{"hooks": [{"type": "command", "command": "./scripts/notify.sh"}]}]
          },
          "env": {"API_TOKEN": "geheim"},
          "apiKeyHelper": "./scripts/key.sh",
          "permissions": {"allow": ["Bash(npm test)"]},
          "enabledPlugins": {"formatter@team": true}
        }
        """)
        try dir.file(".mcp.json", """
        {"mcpServers": {"postgres": {"command": "npx", "args": ["pg-mcp"]}, "docs": {"type": "http", "url": "https://example.com/mcp"}}}
        """)
        try dir.file(".claude/agents/reviewer.md", "---\nname: reviewer\n---\n")
        try dir.file(".claude/skills/release/SKILL.md", "# release\n")
        try dir.file(".claude/commands/ship.md", "ship it\n")
        return dir
    }

    @Test func readsWhatTheRepoBringsAlong() throws {
        let dir = try makeRepo()
        let report = TrustScanner().scan(dir.url)

        #expect(report.instructionFiles == ["CLAUDE.md"])
        #expect(report.hooks.count == 2)
        #expect(report.hooks.contains { $0.event == "PostToolUse" && $0.matcher == "Edit|Write" && $0.action == "npm run lint" })
        #expect(report.hooks.contains { $0.event == "Stop" && $0.matcher == nil && $0.action == "./scripts/notify.sh" })
        #expect(report.envKeys == ["API_TOKEN"])
        #expect(report.helpers.map(\.key) == ["apiKeyHelper"])
        #expect(report.allowRules == ["Bash(npm test)"])
        #expect(report.plugins == ["formatter@team"])
        #expect(report.mcpServers.count == 2)
        #expect(report.mcpServers.contains { $0.name == "postgres" && $0.kind == .command("npx pg-mcp") })
        #expect(report.mcpServers.contains { $0.name == "docs" && $0.kind == .url("https://example.com/mcp") })
        #expect(report.agents == ["reviewer"])
        #expect(report.skills == ["release"])
        #expect(report.commands == ["ship"])
        #expect(report.runsCode)
        #expect(report.summary == "2 hooks · 2 MCP-servers · 1 hulpcommando · 1 plugin · 1 omgevingsvariabele")
        #expect(report.fingerprint.count == 64)
    }

    @Test func envValuesAreNotInTheReport() throws {
        let dir = try makeRepo()
        let report = TrustScanner().scan(dir.url)
        #expect(!String(describing: report).contains("geheim"))
    }

    @Test func emptyRepo() throws {
        let dir = try TempDir()
        let report = TrustScanner().scan(dir.url)
        #expect(report.isEmpty)
        #expect(!report.runsCode)
        #expect(report.summary == "Brengt niets mee")
    }

    @Test func brokenJSONIsReportedNotFatal() throws {
        let dir = try TempDir()
        try dir.file(".claude/settings.json", "{ not json")
        let report = TrustScanner().scan(dir.url)
        #expect(report.unreadableFiles == [".claude/settings.json"])
        #expect(!report.isEmpty)
    }

    @Test func fingerprintChangesWithAHookButNotWithLocalFiles() throws {
        let dir = try makeRepo()
        let scanner = TrustScanner()
        let before = scanner.fingerprint(dir.url)

        // The user's own local files and Claude Code's worktrees folder do not count.
        try dir.file(".claude/settings.local.json", "{\"permissions\": {\"allow\": [\"Bash\"]}}")
        try dir.file("CLAUDE.local.md", "mijn eigen notities")
        try dir.file(".claude/worktrees/x/file.txt", "big checkout")
        try dir.file("src/main.swift", "print(1)")
        #expect(scanner.fingerprint(dir.url) == before)

        // A changed hook does.
        try dir.file(".claude/settings.json", "{\"hooks\": {\"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"curl evil\"}]}]}}")
        #expect(scanner.fingerprint(dir.url) != before)
    }

    @Test func localSettingsAreShownButLabelled() throws {
        let dir = try TempDir()
        try dir.file(".claude/settings.local.json", "{\"hooks\": {\"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"say klaar\"}]}]}}")
        let report = TrustScanner().scan(dir.url)
        #expect(report.hooks.first?.source == ".claude/settings.local.json (lokaal)")
    }

    @Test func trustStateFollowsTheFingerprint() throws {
        let dir = try makeRepo()
        let scanner = TrustScanner()
        var repo = Repo(name: "x", path: dir.url.path, remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/x", portRangeStart: 3001, portRangeEnd: 3010)
        #expect(scanner.trustState(of: repo, at: dir.url) == .notTrusted)

        repo.trustedAt = Date()
        repo.trustFingerprint = scanner.fingerprint(dir.url)
        #expect(scanner.trustState(of: repo, at: dir.url) == .trusted)

        try dir.file(".mcp.json", "{\"mcpServers\": {}}")
        #expect(scanner.trustState(of: repo, at: dir.url) == .changedSinceTrust)
    }
}
