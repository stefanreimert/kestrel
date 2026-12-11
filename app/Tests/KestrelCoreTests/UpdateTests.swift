import Foundation
import Testing
@testable import KestrelCore

@Suite struct AppVersionTests {
    @Test func parsesAndCompares() {
        #expect(AppVersion("0.3.1") == AppVersion(0, 3, 1))
        #expect(AppVersion("v0.3.1") == AppVersion(0, 3, 1))
        #expect(AppVersion(" 1.2\n") == AppVersion(1, 2, 0))
        #expect(AppVersion("0.3.1-beta") == nil)
        #expect(AppVersion("Unreleased") == nil)
        #expect(AppVersion("1") == nil)
        #expect(AppVersion("1..2") == nil)
        #expect(AppVersion(0, 3, 1) < AppVersion(0, 4, 0))
        #expect(AppVersion(0, 10, 0) > AppVersion(0, 9, 9))
        #expect(AppVersion(1, 0, 0) > AppVersion(0, 99, 99))
        #expect(AppVersion(0, 3, 1).tag == "v0.3.1")
    }

    @Test func channelFromSettings() {
        var settings = AppSettings()
        #expect(settings.channel == .releases)
        settings.channel = .latest
        #expect(settings.updateChannel == "latest")
        settings.updateChannel = "nonsense"
        #expect(settings.channel == .releases)
    }
}

@Suite struct ChangelogTests {
    static let text = """
    # Changelog

    Alle wijzigingen per versie.

    ## [Unreleased]

    - Nog niet uitgebracht: iets nieuws

    ## [0.4.0] - Plannen en gebruik

    - Plankaarten tonen welke bestanden het plan raakt,
      ook als het er veel zijn.
    - Gebruik per repo.

    ### Opgelost

    - Een poort werd soms aan twee worktrees gegeven.

    ## [0.3.1] - Updates

    * Bijwerken vanuit de app.

    ## [0.3.0] - Approvals en meldingen

    - Goedkeuren in de app.
    """

    @Test func parsesSections() {
        let sections = Changelog.parse(Self.text)
        #expect(sections.count == 4)
        #expect(sections[0].isUnreleased)
        #expect(sections[0].items == ["Nog niet uitgebracht: iets nieuws"])
        #expect(sections[1].version == AppVersion(0, 4, 0))
        #expect(sections[1].title == "Plannen en gebruik")
        #expect(sections[1].heading == "0.4.0 · Plannen en gebruik")
        #expect(sections[1].items == [
            "Plankaarten tonen welke bestanden het plan raakt, ook als het er veel zijn.",
            "Gebruik per repo.",
            "Een poort werd soms aan twee worktrees gegeven.",
        ])
        #expect(sections[2].items == ["Bijwerken vanuit de app."])
    }

    @Test func picksTheChangesBetweenVersions() {
        let sections = Changelog.parse(Self.text)
        let release = Changelog.changes(in: sections, after: AppVersion(0, 3, 0), upTo: AppVersion(0, 4, 0), includeUnreleased: false)
        #expect(release.map(\.version) == [AppVersion(0, 4, 0), AppVersion(0, 3, 1)])
        let latest = Changelog.changes(in: sections, after: AppVersion(0, 3, 1), upTo: nil, includeUnreleased: true)
        #expect(latest.map(\.version) == [nil, AppVersion(0, 4, 0)])
        #expect(Changelog.changes(in: sections, after: AppVersion(0, 4, 0), upTo: AppVersion(0, 4, 0), includeUnreleased: false).isEmpty)
    }

    @Test func emptyUnreleasedIsSkipped() {
        let sections = Changelog.parse("## [Unreleased]\n\n## [0.2.0] - X\n\n- a\n")
        #expect(Changelog.changes(in: sections, after: AppVersion(0, 1, 0), upTo: nil, includeUnreleased: true).map(\.version) == [AppVersion(0, 2, 0)])
    }
}

/// A source repository with an origin, as the app sees it, and a second clone where "releases" are made.
struct FakeSource {
    let source: URL
    let dev: URL
    let origin: URL

    static let changelog030 = """
    # Changelog

    ## [Unreleased]

    ## [0.3.0] - Approvals

    - Goedkeuren in de app.
    """

    /// Stands in for scripts/bundle.sh: writes a minimal Kestrel.app with the version, commit and the
    /// environment the updater passes.
    static let bundleScript = #"""
    #!/bin/bash
    set -euo pipefail
    OUT="$2"
    ROOT="$(cd "$(dirname "$0")/.." && pwd)"
    VERSION="$(tr -d '[:space:]' < "$ROOT/VERSION")"
    COMMIT="$(git -C "$ROOT" rev-parse --short HEAD)"
    echo "fake build $VERSION" >&2
    if [ -f "$ROOT/FAIL" ]; then echo "compile error: boom" >&2; exit 1; fi
    APP="$OUT/Kestrel.app"
    mkdir -p "$APP/Contents"
    cat > "$APP/Contents/Info.plist" <<PLIST
    <?xml version="1.0" encoding="UTF-8"?>
    <plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>${KESTREL_BUNDLE_ID:-none}</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>KestrelCommit</key><string>$COMMIT</string>
    <key>KestrelSource</key><string>${KESTREL_SOURCE:-}</string>
    </dict></plist>
    PLIST
    echo "$APP"
    """#

    static func make(in dir: TempDir) async throws -> FakeSource {
        let (source, origin) = try await TestTools.makeRepoWithRemote(in: dir, files: [
            "VERSION": "0.3.0\n", "CHANGELOG.md": changelog030, "scripts/bundle.sh": bundleScript,
        ])
        try await TestTools.git(["tag", "v0.3.0"], in: source)
        try await TestTools.git(["push", "-q", "origin", "v0.3.0"], in: source)
        let dev = dir.url.appendingPathComponent("dev", isDirectory: true)
        try await TestTools.git(["clone", "-q", origin.path, dev.path], in: dir.url)
        return FakeSource(source: source, dev: dev, origin: origin)
    }

    /// Commits on main in the dev clone and pushes; tags it when `tag` is given.
    func publish(version: String, changes: [String], unreleased: [String] = [], tag: Bool, extraFiles: [String: String] = [:]) async throws {
        // Keep the released sections that are already there.
        let existing = (try? String(contentsOf: dev.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)) ?? ""
        let released = existing.range(of: "\n## [0").map { String(existing[$0.lowerBound...]) } ?? ""
        var changelog = "# Changelog\n\n## [Unreleased]\n\n" + unreleased.map { "- \($0)\n" }.joined()
        changelog += "\n## [\(version)] - Nieuw\n\n" + changes.map { "- \($0)\n" }.joined()
        changelog += released
        var files = ["VERSION": version + "\n", "CHANGELOG.md": changelog]
        files.merge(extraFiles) { $1 }
        try await commit(files, message: "Release \(version)")
        if tag {
            try await TestTools.git(["tag", "v\(version)"], in: dev)
            try await TestTools.git(["push", "-q", "origin", "v\(version)"], in: dev)
        }
    }

    func commit(_ files: [String: String], message: String) async throws {
        for (path, contents) in files {
            let target = dev.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: target, atomically: true, encoding: .utf8)
        }
        try await TestTools.git(["add", "-A"], in: dev)
        try await TestTools.git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-q", "-m", message], in: dev)
        try await TestTools.git(["push", "-q", "origin", "main"], in: dev)
    }

    func shortCommit(_ ref: String, in repo: URL? = nil) async throws -> String {
        try await TestTools.git(["rev-parse", "--short", ref], in: repo ?? dev).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func installed(_ version: String, commit: String?, appURL: URL = URL(fileURLWithPath: "/tmp/Kestrel.app")) -> InstalledApp {
        InstalledApp(
            version: AppVersion(version)!, commit: commit, builtAt: nil, appURL: appURL,
            bundleIdentifier: "local.kestrel.Test", sourcePath: source.path)
    }
}

@Suite struct UpdateCheckTests {
    let service = UpdateService(git: TestTools.gitService)

    @Test func findsANewerReleaseAfterFetching() async throws {
        let dir = try TempDir()
        let fake = try await FakeSource.make(in: dir)
        let installed = fake.installed("0.3.0", commit: try await fake.shortCommit("v0.3.0"))

        #expect(try await service.check(source: fake.source, channel: .releases, installed: installed).available == nil)

        try await fake.publish(version: "0.3.1", changes: ["Bijwerken vanuit de app."], tag: true)
        try await fake.publish(version: "0.4.0", changes: ["Plankaarten.", "Gebruik."], tag: true)
        try await fake.commit(["later.txt": "x"], message: "Untagged work")

        let check = try await service.check(source: fake.source, channel: .releases, installed: installed)
        #expect(check.fetchError == nil)
        let update = try #require(check.available)
        #expect(update.version == AppVersion(0, 4, 0))
        #expect(update.ref == "v0.4.0")
        #expect(update.channel == .releases)
        #expect(update.commitCount == 2)
        #expect(update.label == "tag v0.4.0 · 2 commits")
        #expect(update.changes.map(\.version) == [AppVersion(0, 4, 0), AppVersion(0, 3, 1)])
        #expect(update.changes[0].items == ["Plankaarten.", "Gebruik."])
        #expect(update.webURL == nil)

        let current = fake.installed("0.4.0", commit: try await fake.shortCommit("v0.4.0"))
        #expect(try await service.check(source: fake.source, channel: .releases, installed: current).available == nil)
    }

    @Test func latestFollowsMain() async throws {
        let dir = try TempDir()
        let fake = try await FakeSource.make(in: dir)
        try await fake.publish(version: "0.3.1", changes: ["Updates."], unreleased: ["Iets op main."], tag: false)
        let installed = fake.installed("0.3.0", commit: try await fake.shortCommit("v0.3.0"))

        let update = try #require(try await service.check(source: fake.source, channel: .latest, installed: installed).available)
        #expect(update.channel == .latest)
        #expect(update.ref == "main")
        #expect(update.version == AppVersion(0, 3, 1))
        #expect(update.commitCount == 1)
        #expect(update.changes.map(\.version) == [nil, AppVersion(0, 3, 1)])
        #expect(update.label.hasPrefix("main \(update.shortCommit)"))
        // Releases has nothing new: 0.3.1 is not tagged.
        #expect(try await service.check(source: fake.source, channel: .releases, installed: installed).available == nil)

        // Installed from main itself, or from a branch ahead of main: nothing to do.
        let onMain = fake.installed("0.3.1", commit: try await fake.shortCommit("HEAD"))
        #expect(try await service.check(source: fake.source, channel: .latest, installed: onMain).available == nil)
        try await TestTools.git(["checkout", "-q", "-b", "feature"], in: fake.dev)
        try await fake.commit(["feature.txt": "x"], message: "Feature")
        try await TestTools.git(["push", "-q", "origin", "feature"], in: fake.dev)
        try await TestTools.git(["fetch", "-q", "origin"], in: fake.source)
        let ahead = fake.installed("0.3.1", commit: try await fake.shortCommit("HEAD"))
        #expect(try await service.check(source: fake.source, channel: .latest, installed: ahead).available == nil)
    }

    @Test func aFailedFetchStillChecksWhatIsThere() async throws {
        let dir = try TempDir()
        let fake = try await FakeSource.make(in: dir)
        try await fake.publish(version: "0.4.0", changes: ["Nieuw."], tag: true)
        try await TestTools.git(["fetch", "-q", "--tags", "origin"], in: fake.source)
        try await TestTools.git(["remote", "set-url", "origin", dir.url.appendingPathComponent("gone.git").path], in: fake.source)

        let installed = fake.installed("0.3.0", commit: nil)
        let check = try await service.check(source: fake.source, channel: .releases, installed: installed)
        #expect(check.fetchError != nil)
        #expect(check.available?.version == AppVersion(0, 4, 0))
        #expect(check.available?.commitCount == nil)
    }

    @Test func githubLinks() {
        #expect(UpdateService.githubURL(remote: "git@github.com:me/kestrel.git")?.absoluteString == "https://github.com/me/kestrel")
        #expect(UpdateService.githubURL(remote: "https://github.com/me/kestrel")?.absoluteString == "https://github.com/me/kestrel")
        #expect(UpdateService.githubURL(remote: "https://github.com/me/kestrel.git/")?.absoluteString == "https://github.com/me/kestrel")
        #expect(UpdateService.githubURL(remote: "ssh://git@github.com/me/kestrel.git")?.absoluteString == "https://github.com/me/kestrel")
        #expect(UpdateService.githubURL(remote: "/tmp/origin.git") == nil)
        #expect(UpdateService.githubURL(remote: "git@gitlab.com:me/x.git") == nil)
        // A token in the remote never ends up in the link.
        #expect(UpdateService.githubURL(remote: "https://x-access-token:abc123@github.com/me/kestrel.git")?.absoluteString
            == "https://github.com/me/kestrel")
    }

    @Test func theRepositoryLinkComesFromTheSourcesOrigin() async throws {
        let dir = try TempDir()
        let fake = try await FakeSource.make(in: dir)
        #expect(await service.repositoryURL(fake.source) == nil)

        try await TestTools.git(["remote", "set-url", "origin", "git@github.com:me/kestrel.git"], in: fake.source)
        #expect(await service.repositoryURL(fake.source)?.absoluteString == "https://github.com/me/kestrel")
    }
}

@Suite struct UpdateBuildTests {
    let service = UpdateService(git: TestTools.gitService)

    @Test func buildsInItsOwnCloneAndReusesIt() async throws {
        let dir = try TempDir()
        let fake = try await FakeSource.make(in: dir)
        try await fake.publish(version: "0.4.0", changes: ["Nieuw."], tag: true)
        let installed = fake.installed("0.3.0", commit: nil)
        let update = try #require(try await service.check(source: fake.source, channel: .releases, installed: installed).available)

        let buildDir = dir.url.appendingPathComponent("cache/update-build")
        let output = dir.url.appendingPathComponent("updates/ready")
        let log = dir.url.appendingPathComponent("updates/build.log")
        let built = try await service.build(
            update, source: fake.source, buildDirectory: buildDir, output: output,
            bundleIdentifier: "local.kestrel.Test", log: log)
        #expect(built.version == AppVersion(0, 4, 0))
        #expect(built.commit.map { update.commit.hasPrefix($0) } == true)
        #expect(built.bundleIdentifier == "local.kestrel.Test")
        #expect(built.sourcePath == fake.source.path)
        #expect(built.appURL.path == output.appendingPathComponent("Kestrel.app").path)
        let logText = try String(contentsOf: log, encoding: .utf8)
        #expect(logText.contains("fake build 0.4.0"))

        // The user's checkout is untouched: still on main at its old commit, no extra worktrees.
        #expect(try await TestTools.git(["branch", "--show-current"], in: fake.source).contains("main"))
        #expect(try await TestTools.git(["worktree", "list"], in: fake.source).split(separator: "\n").count == 1)

        // A later version builds in the same clone; leftovers are cleaned, ignored build output stays.
        try FileManager.default.createDirectory(at: buildDir.appendingPathComponent(".build"), withIntermediateDirectories: true)
        try "x".write(to: buildDir.appendingPathComponent("stray.txt"), atomically: true, encoding: .utf8)
        try await fake.commit([".gitignore": ".build/\n"], message: "Ignore build")
        try await fake.publish(version: "0.5.0", changes: ["Meer."], tag: true)
        let next = try #require(try await service.check(source: fake.source, channel: .releases, installed: installed).available)
        let second = try await service.build(next, source: fake.source, buildDirectory: buildDir, output: output, bundleIdentifier: nil, log: log)
        #expect(second.version == AppVersion(0, 5, 0))
        #expect(!FileManager.default.fileExists(atPath: buildDir.appendingPathComponent("stray.txt").path))
        #expect(FileManager.default.fileExists(atPath: buildDir.appendingPathComponent(".build").path))
    }

    @Test func aFailedBuildReportsTheLog() async throws {
        let dir = try TempDir()
        let fake = try await FakeSource.make(in: dir)
        try await fake.publish(version: "0.4.0", changes: ["Kapot."], tag: true, extraFiles: ["FAIL": "1"])
        let installed = fake.installed("0.3.0", commit: nil)
        let update = try #require(try await service.check(source: fake.source, channel: .releases, installed: installed).available)
        let output = dir.url.appendingPathComponent("updates/ready")
        do {
            _ = try await service.build(
                update, source: fake.source, buildDirectory: dir.url.appendingPathComponent("cache/b"), output: output,
                bundleIdentifier: nil, log: dir.url.appendingPathComponent("updates/build.log"))
            Issue.record("build should fail")
        } catch let error as UpdateError {
            #expect(error.message == "Het bouwen is mislukt.")
            #expect(error.logTail.contains("compile error: boom"))
        }
        #expect(!FileManager.default.fileExists(atPath: output.appendingPathComponent("Kestrel.app").path))
    }
}

/// A minimal .app with an Info.plist, as InstalledApp reads it.
func makeFakeApp(at url: URL, version: String, commit: String = "abc1234", source: String? = nil) throws {
    let contents = url.appendingPathComponent("Contents")
    try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
    var info: [String: Any] = [
        "CFBundleIdentifier": "local.kestrel.Test", "CFBundleShortVersionString": version, "KestrelCommit": commit,
    ]
    if let source { info["KestrelSource"] = source }
    let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
    try data.write(to: contents.appendingPathComponent("Info.plist"))
}

@Suite struct AppSwapTests {
    /// The pid of a process that has already exited, so the script does not wait.
    func exitedPid() async throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        process.waitUntilExit()
        return process.processIdentifier
    }

    func run(_ swap: AppSwap, dir: TempDir) async throws -> CommandResult {
        let script = dir.url.appendingPathComponent("swap.sh")
        try AppSwap.script.write(to: script, atomically: true, encoding: .utf8)
        return try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/bash"), [script.path] + swap.arguments,
            environment: ProcessEnvironment.base(), timeout: .seconds(30))
    }

    @Test func swapsAndKeepsThePreviousVersion() async throws {
        let dir = try TempDir()
        let current = dir.url.appendingPathComponent("Applications/Kestrel.app")
        let fresh = dir.url.appendingPathComponent("updates/ready/Kestrel.app")
        let previous = dir.url.appendingPathComponent("Applications/previous")
        try makeFakeApp(at: current, version: "0.3.0")
        try makeFakeApp(at: fresh, version: "0.4.0")

        let swap = AppSwap(
            pid: try await exitedPid(), current: current, replacement: fresh, previousDirectory: previous,
            currentVersion: "0.3.0", supportDirectory: nil, openAfterwards: false)
        let result = try await run(swap, dir: dir)
        #expect(result.succeeded, "\(result.stdout)\(result.stderr)")
        #expect(InstalledApp(appURL: current)?.version == AppVersion(0, 4, 0))
        #expect(!FileManager.default.fileExists(atPath: fresh.path))
        #expect(UpdateService.previousApps(in: previous).map(\.app.version) == [AppVersion(0, 3, 0)])

        // Putting the previous version back is the same swap the other way round.
        let saved = previous.appendingPathComponent("Kestrel-0.3.0.app")
        let back = AppSwap(
            pid: try await exitedPid(), current: current, replacement: saved, previousDirectory: previous,
            currentVersion: "0.4.0", supportDirectory: nil, openAfterwards: false)
        #expect(try await run(back, dir: dir).succeeded)
        #expect(InstalledApp(appURL: current)?.version == AppVersion(0, 3, 0))
        #expect(UpdateService.previousApps(in: previous).map(\.app.version) == [AppVersion(0, 4, 0)])
    }

    @Test func keepsThreePreviousVersions() async throws {
        let dir = try TempDir()
        let current = dir.url.appendingPathComponent("Applications/Kestrel.app")
        let previous = dir.url.appendingPathComponent("Applications/previous")
        try makeFakeApp(at: current, version: "0.1.0")
        for (index, version) in ["0.2.0", "0.3.0", "0.4.0", "0.5.0"].enumerated() {
            let fresh = dir.url.appendingPathComponent("ready-\(index)/Kestrel.app")
            try makeFakeApp(at: fresh, version: version)
            let installed = try #require(InstalledApp(appURL: current))
            let swap = AppSwap(
                pid: try await exitedPid(), current: current, replacement: fresh, previousDirectory: previous,
                currentVersion: installed.version.description, supportDirectory: nil, openAfterwards: false)
            #expect(try await run(swap, dir: dir).succeeded)
            // `ls -t` has one-second resolution on some file systems.
            try await Task.sleep(for: .milliseconds(1100))
        }
        #expect(InstalledApp(appURL: current)?.version == AppVersion(0, 5, 0))
        #expect(Set(UpdateService.previousApps(in: previous).map(\.app.version.description)) == ["0.2.0", "0.3.0", "0.4.0"])
    }

    @Test func aMissingReplacementChangesNothing() async throws {
        let dir = try TempDir()
        let current = dir.url.appendingPathComponent("Applications/Kestrel.app")
        try makeFakeApp(at: current, version: "0.3.0")
        let swap = AppSwap(
            pid: try await exitedPid(), current: current, replacement: dir.url.appendingPathComponent("nope.app"),
            previousDirectory: dir.url.appendingPathComponent("previous"), currentVersion: "0.3.0",
            supportDirectory: nil, openAfterwards: false)
        let result = try await run(swap, dir: dir)
        #expect(!result.succeeded)
        #expect(InstalledApp(appURL: current)?.version == AppVersion(0, 3, 0))
    }

    @Test func previousFolderMatchesInstallScript() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(UpdateService.previousDirectory(for: URL(fileURLWithPath: "/Applications/Kestrel.app"), home: home).path
            == "/Users/someone/Library/Application Support/Kestrel/previous")
        #expect(UpdateService.previousDirectory(for: URL(fileURLWithPath: "/tmp/x/Kestrel.app"), home: home).path
            == "/tmp/x/previous")
    }
}

@MainActor @Suite struct UpdateManagerTests {
    final class Recorder {
        var swaps: [AppSwap] = []
        var quits = 0
        var agents = 0
        var announced: [AppVersion] = []
    }

    func makeManager(_ dir: TempDir, fake: FakeSource, recorder: Recorder) throws -> UpdateManager {
        let appURL = dir.url.appendingPathComponent("Applications/Kestrel.app")
        try makeFakeApp(at: appURL, version: "0.3.0", commit: "0000000", source: fake.source.path)
        let paths = AppPaths(supportDirectory: dir.url.appendingPathComponent("support"), supportOverride: "/tmp/somewhere")
        let database = try AppDatabase.open(paths: paths)
        let manager = UpdateManager(
            installed: InstalledApp(appURL: appURL), service: UpdateService(git: TestTools.gitService),
            paths: paths, database: database, pid: 4242)
        manager.launchSwap = { recorder.swaps.append($0) }
        manager.quit = { recorder.quits += 1 }
        manager.activeAgents = { recorder.agents }
        manager.onNewUpdate = { recorder.announced.append($0.version) }
        manager.agentPollInterval = .milliseconds(20)
        return manager
    }

    @Test func checksBuildsWaitsForAgentsAndSwaps() async throws {
        let dir = try TempDir()
        let fake = try await FakeSource.make(in: dir)
        let recorder = Recorder()
        let manager = try makeManager(dir, fake: fake, recorder: recorder)
        #expect(manager.source?.path == fake.source.path)

        await manager.check()
        #expect(manager.available == nil)
        try await fake.publish(version: "0.4.0", changes: ["Nieuw."], tag: true)
        await manager.check()
        #expect(manager.available?.version == AppVersion(0, 4, 0))
        await manager.check()
        #expect(recorder.announced == [AppVersion(0, 4, 0)], "announced once")

        recorder.agents = 2
        manager.buildAndInstall()
        await manager.waitForBuild()
        guard case .waitingForAgents(let app) = manager.phase else {
            Issue.record("expected to wait for agents, got \(manager.phase)")
            return
        }
        #expect(app.version == AppVersion(0, 4, 0))
        #expect(manager.buildLog.contains("fake build 0.4.0"))
        #expect(recorder.swaps.isEmpty)

        recorder.agents = 0
        for _ in 0..<100 where recorder.swaps.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        let swap = try #require(recorder.swaps.first)
        #expect(swap.pid == 4242)
        #expect(swap.replacement == app.appURL)
        #expect(swap.current.lastPathComponent == "Kestrel.app")
        #expect(swap.currentVersion == "0.3.0")
        #expect(swap.supportDirectory == "/tmp/somewhere")
        #expect(swap.previousDirectory.path.hasSuffix("Applications/previous"))
        #expect(recorder.quits == 1)
        #expect(manager.phase == .swapping)
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.url.appendingPathComponent("support/backups").path)
        #expect(backups.contains { $0.hasSuffix("-voor-0.4.0.sqlite") })
    }

    @Test func swapsAtOnceWhenAskedAndRestoresPrevious() async throws {
        let dir = try TempDir()
        let fake = try await FakeSource.make(in: dir)
        try await fake.publish(version: "0.4.0", changes: ["Nieuw."], tag: true)
        let recorder = Recorder()
        let manager = try makeManager(dir, fake: fake, recorder: recorder)
        await manager.check()

        recorder.agents = 3
        manager.swapMoment = .now
        manager.buildAndInstall()
        await manager.waitForBuild()
        #expect(recorder.swaps.count == 1)
        #expect(recorder.quits == 1)

        // A saved earlier version can be put back.
        let previous = dir.url.appendingPathComponent("Applications/previous/Kestrel-0.2.0.app")
        try makeFakeApp(at: previous, version: "0.2.0")
        let fresh = try makeManager(dir, fake: fake, recorder: recorder)
        #expect(fresh.previous.map(\.app.version) == [AppVersion(0, 2, 0)])
        fresh.restore(fresh.previous[0])
        #expect(recorder.swaps.last?.replacement.lastPathComponent == "Kestrel-0.2.0.app")
        #expect(recorder.quits == 2)
    }

    @Test func aFailedBuildChangesNothing() async throws {
        let dir = try TempDir()
        let fake = try await FakeSource.make(in: dir)
        try await fake.publish(version: "0.4.0", changes: ["Kapot."], tag: true, extraFiles: ["FAIL": "1"])
        let recorder = Recorder()
        let manager = try makeManager(dir, fake: fake, recorder: recorder)
        await manager.check()
        manager.buildAndInstall()
        await manager.waitForBuild()
        #expect(manager.phase == .buildFailed("Het bouwen is mislukt."))
        #expect(manager.buildLog.contains("compile error: boom"))
        #expect(recorder.swaps.isEmpty)
        #expect(recorder.quits == 0)
    }

    @Test func needsASourceFolder() throws {
        let dir = try TempDir()
        let appURL = dir.url.appendingPathComponent("Kestrel.app")
        try makeFakeApp(at: appURL, version: "0.3.0")
        let manager = UpdateManager(
            installed: InstalledApp(appURL: appURL), service: UpdateService(git: TestTools.gitService),
            paths: AppPaths(supportDirectory: dir.url), database: nil)
        #expect(manager.source == nil)
        #expect(manager.sourceProblem != nil)
        manager.configure(sourcePath: dir.url.path, channel: .releases)
        #expect(manager.source == nil, "not a git checkout")
        let none = UpdateManager(installed: nil, service: UpdateService(git: TestTools.gitService), paths: AppPaths(supportDirectory: dir.url), database: nil)
        #expect(none.sourceProblem == nil)
    }
}
