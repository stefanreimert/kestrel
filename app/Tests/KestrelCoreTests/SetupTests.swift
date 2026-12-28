import Foundation
import Testing
@testable import KestrelCore

/// A small shell script that stands in for a tool: it records its arguments and prints `output`.
private func fakeTool(_ name: String, in dir: TempDir, output: String, exit: Int32 = 0) throws -> URL {
    let quoted = output.replacingOccurrences(of: "'", with: "'\\''")
    try dir.file(name, """
        #!/bin/sh
        echo "$@" >> "\(dir.url.path)/\(name).args"
        printf '%s\\n' '\(quoted)'
        exit \(exit)
        """)
    let url = dir.url.appendingPathComponent(name)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    return url
}

/// The first start: git and gh (spec, *Eerste start*).
struct ToolCheckTests {
    @Test func readsVersions() {
        #expect(ToolCheck.version(in: "git version 2.54.0 (Apple Git-157)\n") == "2.54.0")
        #expect(ToolCheck.version(in: "gh version 2.103.3 (2026-10-26)\nhttps://github.com/cli/cli/releases/tag/v2.103.3") == "2.103.3")
        #expect(ToolCheck.version(in: "") == nil)
    }

    @Test func readsTheGitHubLogin() {
        let ok = #"{"hosts":{"github.com":[{"state":"success","active":true,"host":"github.com","login":"x"}]}}"#
        let bad = #"{"hosts":{"github.com":[{"state":"error","active":true,"host":"github.com"}]}}"#
        let inactive = #"{"hosts":{"github.com":[{"state":"success","active":false,"host":"github.com"}]}}"#
        #expect(ToolCheck.githubLoggedIn(json: ok) == true)
        #expect(ToolCheck.githubLoggedIn(json: bad) == false)
        #expect(ToolCheck.githubLoggedIn(json: inactive) == false)
        #expect(ToolCheck.githubLoggedIn(json: #"{"hosts":{}}"#) == false)
        #expect(ToolCheck.githubLoggedIn(json: "not json") == nil)
    }

    @Test func checksBothTools() async throws {
        let dir = try TempDir()
        _ = try fakeTool("git", in: dir, output: "git version 2.54.0 (Apple Git-157)")
        // One script answers both --version and auth status: the JSON line has no version number.
        try dir.file("gh", """
            #!/bin/sh
            echo "$@" >> "\(dir.url.path)/gh.args"
            if [ "$1" = "--version" ]; then echo "gh version 2.103.3 (2026-10-26)"; exit 0; fi
            echo '{"hosts":{"github.com":[{"state":"success","active":true}]}}'
            """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.url.appendingPathComponent("gh").path)
        let report = await ToolCheck.run(locator: ToolLocator(searchPaths: [dir.url.path]))
        #expect(report.git.version == "2.54.0")
        #expect(report.gh.version == "2.103.3")
        #expect(report.githubLoggedIn == true)
        #expect(report.isComplete)
        #expect(report.summary == "git 2.54.0 · gh 2.103.3, ingelogd bij GitHub.")
        let args = try String(contentsOf: dir.url.appendingPathComponent("gh.args"), encoding: .utf8)
        #expect(args.contains("auth status --active --hostname github.com --json hosts"))
        #expect(!args.contains("--show-token"))
    }

    @Test func reportsWhatIsMissing() async throws {
        let dir = try TempDir()
        _ = try fakeTool("git", in: dir, output: "git version 2.54.0")
        let report = await ToolCheck.run(locator: ToolLocator(searchPaths: [dir.url.path]))
        #expect(report.git.found)
        #expect(!report.gh.found)
        #expect(report.githubLoggedIn == nil)
        #expect(!report.isComplete)
        #expect(report.summary == "git 2.54.0 · gh ontbreekt.")
    }
}

/// Claude Code bijwerken (Besluiten, *Claude Code bijwerken*).
struct ClaudeCodeUpdaterTests {
    static let info = #"{"formulae":[],"casks":[{"token":"claude-code","version":"2.1.332","installed":"2.1.311","outdated":true}]}"#

    @Test func readsBrewInfo() throws {
        let release = try #require(ClaudeCodeRelease.parse(info: Self.info))
        #expect(release.installed?.description == "2.1.311")
        #expect(release.available?.description == "2.1.332")
        #expect(release.canUpdate)

        let current = try #require(ClaudeCodeRelease.parse(info: #"{"casks":[{"version":"2.1.332","installed":"2.1.332"}]}"#))
        #expect(!current.canUpdate)
        let missing = try #require(ClaudeCodeRelease.parse(info: #"{"casks":[{"version":"2.1.337","installed":null}]}"#))
        #expect(missing.installed == nil)
        #expect(!missing.canUpdate)
        #expect(ClaudeCodeRelease.parse(info: #"{"casks":[]}"#) == nil)
        #expect(ClaudeCodeRelease.parse(info: "Error: No available cask") == nil)
    }

    @Test func knowsTheCaskFromThePath() throws {
        let dir = try TempDir()
        for (folder, link) in [("Caskroom/claude-code/2.1.311", "stable"), ("Caskroom/claude-code@latest/2.1.337", "latest")] {
            try dir.file("\(folder)/claude", "#!/bin/sh\n")
            try FileManager.default.createSymbolicLink(at: dir.url.appendingPathComponent(link),
                                                       withDestinationURL: dir.url.appendingPathComponent("\(folder)/claude"))
        }
        try dir.file("own/claude", "#!/bin/sh\n")
        #expect(ClaudeCodeCask.of(dir.url.appendingPathComponent("stable")) == .stable)
        #expect(ClaudeCodeCask.of(dir.url.appendingPathComponent("latest")) == .latest)
        #expect(ClaudeCodeCask.of(dir.url.appendingPathComponent("own/claude")) == nil)
    }

    @Test func checksAndUpgradesWithBrew() async throws {
        let dir = try TempDir()
        let brew = try fakeTool("brew", in: dir, output: Self.info)
        let updater = ClaudeCodeUpdater(brew: brew, cask: .latest)
        let release = try await updater.check()
        #expect(release.canUpdate)
        try await updater.upgrade()
        let args = try String(contentsOf: dir.url.appendingPathComponent("brew.args"), encoding: .utf8)
        #expect(args == "info --cask --json=v2 claude-code@latest\nupgrade --cask claude-code@latest\n")
    }

    /// "Up to date" is about your own cask; the other one can be further.
    @Test func seesANewerVersionInTheOtherCask() async throws {
        let dir = try TempDir()
        func brew(stable: String, latest: String) throws -> URL {
            try dir.file("brew", """
                #!/bin/sh
                case "$4" in
                  claude-code@latest) echo '{"casks":[{"version":"\(latest)","installed":null}]}' ;;
                  *) echo '{"casks":[{"version":"\(stable)","installed":"\(stable)"}]}' ;;
                esac
                """)
            let url = dir.url.appendingPathComponent("brew")
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
            return url
        }
        var updater = ClaudeCodeUpdater(brew: try brew(stable: "2.1.352", latest: "2.1.358"), cask: .stable)
        var release = try await updater.check()
        #expect(!release.canUpdate)
        #expect(await updater.newerElsewhere(than: release)
            == ClaudeCodeElsewhere(cask: .latest, version: ClaudeVersion("2.1.358")!))

        // Nothing to say when the other channel is not further.
        updater = ClaudeCodeUpdater(brew: try brew(stable: "2.1.358", latest: "2.1.358"), cask: .stable)
        release = try await updater.check()
        #expect(await updater.newerElsewhere(than: release) == nil)
    }

    @Test func reportsAFailedUpgrade() async throws {
        let dir = try TempDir()
        let brew = try fakeTool("brew", in: dir, output: "Error: claude-code is not installed", exit: 1)
        let updater = ClaudeCodeUpdater(brew: brew, cask: .stable)
        await #expect(throws: ClaudeCodeUpdateError.self) { try await updater.check() }
        do {
            try await updater.upgrade()
            Issue.record("upgrade should fail")
        } catch let error as ClaudeCodeUpdateError {
            #expect(error.message == "Error: claude-code is not installed")
        }
    }
}
