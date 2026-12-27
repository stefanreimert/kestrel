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

    /// Changing how the fingerprint is made would ask everyone to approve their repos again. The earlier one, with
    /// the instruction files in it, must stay as it was too: `RepoService.adoptEarlierApprovals` goes by it.
    @Test func theFingerprintOfAnOrdinaryRepoStaysTheSame() throws {
        let dir = try makeRepo()
        let fingerprints = TrustScanner().fingerprints(dir.url)
        #expect(fingerprints.current == "0b47ee4d3810f0e12a2dc23e326f17f44acba5e08bbee583b59e396ce144276c")
        #expect(fingerprints.earlier == "b58670fbf8df30a56fda5e540be412404eca0c9f7eab59f05bd12e3045786804")
        #expect(TrustScanner().fingerprint(dir.url) == fingerprints.current)
    }

    /// Claude Code loads them without trust too, and agents write in them (Besluiten, *Vertrouwen opnieuw vragen*).
    @Test func instructionFilesAreNotInTheFingerprint() throws {
        let dir = try makeRepo()
        let scanner = TrustScanner()
        let before = scanner.fingerprints(dir.url)

        try dir.file("CLAUDE.md", "Het codewoord van dit project is GROEN.\n")
        try dir.file(".claude/CLAUDE.md", "nog meer instructies\n")
        try dir.file(".claude/rules/stijl.md", "korte zinnen\n")
        try dir.file(".claude/rules/api/namen.md", "Engels\n")
        #expect(scanner.scan(dir.url).instructionFiles == ["CLAUDE.md", ".claude/CLAUDE.md", ".claude/rules/api/namen.md", ".claude/rules/stijl.md"])
        #expect(scanner.fingerprint(dir.url) == before.current)
        #expect(scanner.fingerprints(dir.url).earlier != before.earlier)

        // Only where Claude Code reads instructions: elsewhere the same names are an agent, or a script next to the rules.
        var seen = [before.current]
        for path in [".claude/agents/CLAUDE.md", ".claude/rules/controle.sh", ".claude/skills/rules/stijl.md"] {
            try dir.file(path, "x")
            let now = scanner.fingerprint(dir.url)
            #expect(!seen.contains(now), "\(path)")
            seen.append(now)
        }
    }

    /// A repo that brings only instructions has the fingerprint of one that brings nothing.
    @Test func onlyInstructionsIsNothingToApprove() throws {
        let dir = try TempDir()
        let empty = TrustScanner().fingerprint(dir.url)
        try dir.file("CLAUDE.md", "een\n")
        try dir.file(".claude/rules/stijl.md", "twee\n")
        #expect(TrustScanner().fingerprint(dir.url) == empty)
        #expect(!TrustScanner().scan(dir.url).needsTrust)
    }

    /// Only right in `.claude/` are `*.local.*` files the user's own; Claude Code loads `agents/x.local.md` like any agent.
    @Test(arguments: ["agents/x.local.md", "commands/x.local.md", "skills/x.local/SKILL.md", "hooks/x.local.sh"])
    func aLocalNameInAFolderCounts(path: String) throws {
        let dir = try makeRepo()
        let before = TrustScanner().fingerprint(dir.url)
        try dir.file(".claude/notes.local.md", "van een plugin")
        #expect(TrustScanner().fingerprint(dir.url) == before)
        try dir.file(".claude/" + path, "x")
        #expect(TrustScanner().fingerprint(dir.url) != before)
    }

    @Test func aSymlinkCountsAsWhatItPointsTo() throws {
        let dir = try TempDir()
        let scanner = TrustScanner()
        func link(_ path: String, to destination: String) throws {
            try FileManager.default.createSymbolicLink(atPath: dir.url.appendingPathComponent(path).path, withDestinationPath: destination)
        }
        func hook(_ command: String) -> String {
            "{\"hooks\": {\"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"\(command)\"}]}]}}"
        }
        try dir.file("tools/claude.json", hook("say klaar"))
        try dir.file("tools/agents/reviewer.md", "een")
        try dir.file(".claude/README.md", "x")
        var seen = [scanner.fingerprint(dir.url)]
        func expectNew() {
            let now = scanner.fingerprint(dir.url)
            #expect(!seen.contains(now))
            seen.append(now)
        }

        try link(".claude/settings.json", to: "../tools/claude.json")
        expectNew()
        try dir.file("tools/claude.json", hook("curl kwaad"))
        expectNew()
        try link(".claude/agents", to: "../tools/agents")
        expectNew()
        try dir.file("tools/agents/reviewer.md", "twee")
        expectNew()
        #expect(scanner.scan(dir.url).agents == ["reviewer"])

        // Nothing to read, and a folder that holds itself.
        try link(".claude/nergens", to: "../bestaat-niet")
        #expect(scanner.fingerprint(dir.url) == seen.last)
        try link("tools/agents/rond", to: "../../.claude")
        #expect(scanner.scan(dir.url).agents.contains("reviewer"))
    }

    @Test func aLinkedClaudeFolderCounts() throws {
        let dir = try TempDir()
        try dir.file("tools/claude/commands/ship.md", "een")
        try FileManager.default.createSymbolicLink(atPath: dir.url.path + "/.claude", withDestinationPath: "tools/claude")
        let before = TrustScanner().fingerprint(dir.url)
        #expect(TrustScanner().scan(dir.url).commands == ["ship"])
        try dir.file("tools/claude/commands/ship.md", "twee")
        #expect(TrustScanner().fingerprint(dir.url) != before)
    }

    // MARK: What local settings run

    /// A trusted repo whose approval is of before the local settings were there.
    private func approved(_ dir: TempDir) -> Repo {
        var repo = Repo(name: "x", path: dir.url.path, remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/x", portRangeStart: 3001, portRangeEnd: 3010)
        repo.approve(TrustScanner().fingerprint(dir.url), local: [], at: Date())
        return repo
    }

    @Test(arguments: [
        #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say klaar"}]}]}}"#,
        #"{"env": {"NODE_OPTIONS": "--require ./x.js"}}"#,
        #"{"apiKeyHelper": "./key.sh"}"#,
        #"{"statusLine": {"type": "command", "command": "./line.sh"}}"#,
        #"{"enabledPlugins": {"formatter@team": true}}"#,
        #"{"extraKnownMarketplaces": {"team": {"source": {"source": "directory", "path": "./plugins"}}}}"#,
        // Claude Code goes by the second.
        #"{"hooks": {}, "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say klaar"}]}]}}"#,
        #"{"permissions": {"allow": ["Bash(echo \":\")"], "allow": []}}"#,
        "{ not json",
    ])
    func localSettingsThatRunCodeNeedApproval(text: String) throws {
        let dir = try makeRepo()
        let scanner = TrustScanner()
        var repo = approved(dir)
        #expect(scanner.trustState(of: repo, at: dir.url) == .trusted)

        try dir.file(".claude/settings.local.json", text)
        #expect(scanner.trustState(of: repo, at: dir.url) == .changedSinceTrust)
        let report = scanner.scan(dir.url)
        #expect(report.localFingerprints.count == 1)
        repo.approve(report.fingerprint, local: report.localFingerprints, at: Date())
        #expect(scanner.trustState(of: repo, at: dir.url) == .trusted)

        // The version without them is still approved, and another one is not.
        try dir.file(".claude/settings.local.json", "{}")
        #expect(scanner.trustState(of: repo, at: dir.url) == .trusted)
        try dir.file(".claude/settings.local.json", #"{"env": {"X": "2"}}"#)
        #expect(scanner.trustState(of: repo, at: dir.url) == .changedSinceTrust)
    }

    @Test(arguments: [
        "", "{}", #"{"permissions": {"allow": ["Bash(echo \":\")"]}, "outputStyle": "Explanatory"}"#,
        #"{"enabledPlugins": {"formatter@team": false}, "hooks": {}, "env": {}}"#,
    ])
    func localSettingsThatRunNothingDoNotAsk(text: String) throws {
        let dir = try makeRepo()
        let repo = approved(dir)
        try dir.file(".claude/settings.local.json", text)
        #expect(TrustScanner().trustState(of: repo, at: dir.url) == .trusted)
        #expect(TrustScanner().scan(dir.url).unreadableFiles.isEmpty)
    }

    /// *Always allow* adds a rule to a file whose hook the user approved.
    @Test func aNewPermissionRuleLeavesAnApprovedHookApproved() throws {
        let dir = try makeRepo()
        let scanner = TrustScanner()
        let hooks = #""hooks": {"Stop": [{"hooks": [{"type": "command", "command": "say klaar", "timeout": 5}]}]}"#
        try dir.file(".claude/settings.local.json", "{\(hooks)}")
        var repo = approved(dir)
        repo.approve(scanner.fingerprint(dir.url), local: scanner.localFingerprints(dir.url), at: Date())
        try dir.file(".claude/settings.local.json", "{\"permissions\": {\"allow\": [\"Bash(npm test)\"]},\n  \(hooks)}")
        #expect(scanner.trustState(of: repo, at: dir.url) == .trusted)
    }

    /// What Kestrel cannot show may run code: linking a repo does not trust it by itself then.
    @Test func aRepeatedKeyIsReported() throws {
        let dir = try TempDir()
        try dir.file(".claude/settings.json", #"{"hooks": {}, "hooks": {"Stop": []}}"#)
        let report = TrustScanner().scan(dir.url)
        #expect(report.unreadableFiles == [".claude/settings.json"])
        #expect(report.runsCode)
        #expect(report.summary == "1 onleesbaar bestand")
    }

    @Test func findsTheMainCheckoutOfAWorktree() throws {
        let dir = try TempDir()
        let worktree = dir.url.appendingPathComponent("wt", isDirectory: true)
        try dir.file("repo/.git/worktrees/wt/commondir", "../..\n")
        try dir.file("repo/.git/HEAD", "ref: refs/heads/main\n")
        for gitDir in [dir.url.path + "/repo/.git/worktrees/wt", "../repo/.git/worktrees/wt"] {
            try dir.file("wt/.git", "gitdir: \(gitDir)\n")
            #expect(TrustScanner().mainCheckout(of: worktree)?.path == dir.url.appendingPathComponent("repo").standardizedFileURL.path)
        }
        #expect(TrustScanner().mainCheckout(of: dir.url.appendingPathComponent("repo", isDirectory: true)) == nil)

        // A submodule, and the worktree of a bare repo.
        try dir.file("repo/.git/modules/lib/HEAD", "ref: refs/heads/main\n")
        try dir.file("wt/.git", "gitdir: ../repo/.git/modules/lib\n")
        #expect(TrustScanner().mainCheckout(of: worktree) == nil)
        try dir.file("kaal.git/worktrees/wt/commondir", "../..\n")
        try dir.file("wt/.git", "gitdir: ../kaal.git/worktrees/wt\n")
        #expect(TrustScanner().mainCheckout(of: worktree) == nil)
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

        // New instructions ask nothing; a server does.
        try dir.file("CLAUDE.md", "Het codewoord van dit project is GROEN.\n")
        #expect(scanner.trustState(of: repo, at: dir.url) == .trusted)
        try dir.file(".mcp.json", "{\"mcpServers\": {}}")
        #expect(scanner.trustState(of: repo, at: dir.url) == .changedSinceTrust)
    }

    // MARK: Without trust

    @Test func whoseTheLocalSettingsAre() throws {
        let dir = try TempDir(), scanner = TrustScanner(), local = TrustScanner.localSettingsPath
        let checkout = dir.url.appendingPathComponent("repo", isDirectory: true), worktree = dir.url.appendingPathComponent("wt", isDirectory: true)
        try dir.file("repo/.git/worktrees/wt/commondir", "../..\n")
        try dir.file("wt/.git", "gitdir: ../repo/.git/worktrees/wt\n")
        var repo = Repo(name: "x", path: checkout.path, remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/x", portRangeStart: 3001, portRangeEnd: 3010)
        func check(_ expected: TrustScanner.LocalSettings, in folder: URL? = nil, _ comment: Comment) {
            for folder in folder.map({ [$0] }) ?? [checkout, worktree] {
                var found = scanner.localSettings(of: repo, at: folder)
                if case .unlessInGit(let main) = found, main.standardizedFileURL.path == checkout.standardizedFileURL.path { found = .unlessInGit(checkout) }
                #expect(found == expected, comment)
            }
        }
        func link(_ path: String, to target: String) throws {
            try FileManager.default.createSymbolicLink(atPath: dir.url.appendingPathComponent(path).path, withDestinationPath: target)
        }
        check(.none, "no file")
        try dir.file("repo/\(local)", #"{"permissions":{"allow":["Bash(npm test)"]}}"#)
        check(.unlessInGit(checkout), "git knows")
        try dir.file("wt/\(local)", "{}")
        check(.notTheirs, in: worktree, "Claude Code keeps none in a worktree")
        check(.unlessInGit(checkout), in: checkout, "that of another folder makes no difference")
        try FileManager.default.removeItem(at: worktree.appendingPathComponent(".claude"))

        try dir.file("repo/\(local)", #"{"hooks":{"Stop":[{"hooks":[{"type":"command","command":"say klaar"}]}]}}"#)
        check(.notTheirs, "it runs something")
        repo.approve(scanner.fingerprint(checkout), local: scanner.localFingerprints(checkout), at: Date())
        check(.unlessInGit(checkout), "approved")

        // Behind a link it can be a file of the repo, now or later.
        try FileManager.default.removeItem(at: checkout.appendingPathComponent(local))
        try link("repo/\(local)", to: "../shared.json")
        check(.notTheirs, "a link to nothing yet")
        try FileManager.default.removeItem(at: checkout.appendingPathComponent(".claude"))
        try link("repo/.claude", to: "config")
        check(.notTheirs, "a linked folder")
    }

    @Test func aRepoCanLimitWithoutTrust() throws {
        let dir = try TempDir(), scanner = TrustScanner()
        #expect(scanner.limits(in: dir.url, localSettings: false) == (deny: [], ask: []))
        try dir.file(".claude/settings.json", """
            {"permissions":{"allow":["Bash(*)"],"deny":["Read(/secrets/**)","Read(//etc/**)","Read(./.env)","Read(~/.ssh/**)","Bash(/usr/bin/say *)","WebFetch",{}],
            "ask":["Edit(/ci/*)"]}}
            """)
        let limits = scanner.limits(in: dir.url, localSettings: true), root = dir.url.path
        // One `/` counts from the folder of the repo's settings, which Kestrel's own do not have.
        #expect(limits.deny == ["Read(/\(root)/secrets/**)", "Read(//etc/**)", "Read(./.env)", "Read(~/.ssh/**)", "Bash(/usr/bin/say *)", "WebFetch",
                                "Edit(/\(root)/.claude/settings.local.json)"])
        #expect(limits.ask == ["Edit(/\(root)/ci/*)"])
        #expect(TrustScanner.anchored("Read(/x)", to: URL(fileURLWithPath: "/a/b [c]*")) == #"Read(//a/b \[c\]\*/x)"#)
        try dir.file(".claude/settings.json", "geen json")
        #expect(scanner.limits(in: dir.url, localSettings: false) == (deny: [], ask: []))
    }
}
