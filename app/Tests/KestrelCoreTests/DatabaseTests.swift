import Foundation
import GRDB
import Testing
@testable import KestrelCore

@Suite struct DatabaseTests {
    @Test func freshDatabaseHasDefaultSettingsAndNoBackup() throws {
        let dir = try TempDir()
        let db = try AppDatabase.open(paths: AppPaths(supportDirectory: dir.url))
        #expect(db.backupFile == nil)
        let settings = try db.settings()
        #expect(settings.maxParallel == 6)
        #expect(settings.maxParallel == AppSettings().maxParallel)
        #expect(settings.theme == .system)
        #expect(settings.worktreeBaseDir == "~/.worktrees")
    }

    @Test func reopeningAMigratedDatabaseMakesNoBackup() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        _ = try AppDatabase.open(paths: paths)
        let again = try AppDatabase.open(paths: paths)
        #expect(again.backupFile == nil)
        #expect(!FileManager.default.fileExists(atPath: paths.backupDirectory.path))
    }

    /// *Vorige versie terugzetten* keeps the data: an older app must open a database that a newer version
    /// already migrated further (extra tables, columns with defaults).
    @Test func anOlderVersionOpensANewerDatabase() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let newer = try AppDatabase.open(paths: paths)
        try newer.writer.write { db in
            try db.execute(sql: "INSERT INTO grdb_migrations (identifier) VALUES ('v99-from-the-future')")
            try db.execute(sql: "CREATE TABLE future (id INTEGER PRIMARY KEY)")
            try db.execute(sql: "ALTER TABLE settings ADD COLUMN futureFlag INTEGER NOT NULL DEFAULT 0")
        }
        var settings = try newer.settings()
        settings.maxParallel = 5
        try newer.save(settings)

        let older = try AppDatabase.open(paths: paths)
        #expect(older.backupFile == nil)
        #expect(try older.settings().maxParallel == 5)
        settings.maxParallel = 4
        try older.save(settings)
        #expect(try older.settings().maxParallel == 4)
    }

    @Test func backupBeforeASwap() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let db = try AppDatabase.open(paths: paths)
        let file = try db.backup(to: paths.backupDirectory, label: "voor-0.4.0")
        #expect(file.lastPathComponent.hasSuffix("-voor-0.4.0.sqlite"))
        let copy = try DatabaseQueue(path: file.path)
        #expect(try copy.read { try Int.fetchOne($0, sql: "SELECT maxParallel FROM settings") } == 6)
    }

    @Test func onlyTheNewestBackupsStay() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let db = try AppDatabase.open(paths: paths)
        let folder = paths.backupDirectory
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in ["mine.sqlite", "kestrel-notes.txt", "kestrel-copy.sqlite"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let files = try (0..<13).map { day in
            try db.backup(to: folder, label: "voor-0.\(day).0", now: start.addingTimeInterval(Double(day) * 86_400))
        }
        let left = Set(try FileManager.default.contentsOfDirectory(atPath: folder.path))
        #expect(left == Set(files.suffix(10).map(\.lastPathComponent) + ["mine.sqlite", "kestrel-notes.txt", "kestrel-copy.sqlite"]))

        // Also with a clock that was set back, the backup just made stays.
        let early = try db.backup(to: folder, label: "voor-1.0.0", now: Date(timeIntervalSince1970: 0))
        #expect(FileManager.default.fileExists(atPath: early.path))
    }

    @Test func aMigrationPrunesOldBackups() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        try DatabaseQueue(path: paths.databaseFile.path).close()
        try FileManager.default.createDirectory(at: paths.backupDirectory, withIntermediateDirectories: true)
        for day in 10..<25 {
            try Data().write(to: paths.backupDirectory.appendingPathComponent("kestrel-202611\(day)-120000-v1.sqlite"))
        }
        let db = try AppDatabase.open(paths: paths)
        let backup = try #require(db.backupFile)
        let left = try FileManager.default.contentsOfDirectory(atPath: paths.backupDirectory.path).sorted()
        #expect(left.count == 10)
        #expect(left.first == "kestrel-20261116-120000-v1.sqlite")
        #expect(left.contains(backup.lastPathComponent))
    }

    @Test func pendingMigrationOnExistingFileMakesBackupFirst() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        // An older database: a file with data but without the v1 migration applied.
        let old = try DatabaseQueue(path: paths.databaseFile.path)
        try old.write { db in
            try db.execute(sql: "CREATE TABLE legacy (value TEXT)")
            try db.execute(sql: "INSERT INTO legacy VALUES ('keep me')")
        }
        try old.close()

        let db = try AppDatabase.open(paths: paths, now: Date(timeIntervalSince1970: 0))
        let backup = try #require(db.backupFile)
        #expect(backup.lastPathComponent.hasPrefix("kestrel-"))
        #expect(backup.lastPathComponent.hasSuffix("-empty.sqlite"))

        let copy = try DatabaseQueue(path: backup.path)
        let value = try copy.read { db in try String.fetchOne(db, sql: "SELECT value FROM legacy") }
        #expect(value == "keep me")
        // The backup is taken before migrating, so it has no repo table.
        let hasRepo = try copy.read { db in try db.tableExists("repo") }
        #expect(!hasRepo)
        // A table Kestrel does not know stays.
        #expect(try db.writer.read { db in try String.fetchOne(db, sql: "SELECT value FROM legacy") } == "keep me")
    }

    @Test func upgradingFromV1KeepsSettingsAndAddsSessions() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let old = try LegacyDatabase.make(at: paths.databaseFile.path, upTo: "v1")
        try old.write { db in try db.execute(sql: "UPDATE settings SET maxParallel = 5") }
        try old.close()

        let db = try AppDatabase.open(paths: paths)
        let backup = try #require(db.backupFile)
        #expect(backup.lastPathComponent.hasSuffix("-v1.sqlite"))
        let settings = try db.settings()
        #expect(settings.maxParallel == 5)
        #expect(try db.sessions().isEmpty)
    }

    @Test func sessionsAndUsageRoundTrip() throws {
        let db = try AppDatabase.inMemory()
        let repo = try db.insert(Repo(name: "demo", path: "/tmp/demo", remote: nil, defaultBranch: "main",
                                      worktreeRoot: "/tmp/wt", portRangeStart: 3001, portRangeEnd: 3010))
        let worktree = try db.insert(Worktree(repoId: repo.id!, path: "/tmp/wt/a", branch: "a", baseBranch: "origin/main", port: 3001))
        var session = try db.insert(Session(worktreeId: worktree.id!, title: "Iets", model: .sonnet, permissionMode: .plan,
                                            pendingMessage: "doe iets"))
        #expect(session.status == .queued)
        #expect(session.claudeSessionId.count == 36)
        session.status = .review
        session.cliStarted = true
        try db.update(session)
        // Dates are stored to the millisecond, so compare the rest.
        let loaded = try #require(try db.session(id: session.id!))
        #expect(loaded.status == .review)
        #expect(loaded.cliStarted)
        #expect(loaded.permissionMode == .plan)
        #expect(loaded.model == .sonnet)
        #expect(loaded.pendingMessage == "doe iets")
        #expect(abs(loaded.startedAt.timeIntervalSince(session.startedAt)) < 0.01)

        try db.insert(UsageRecord(sessionId: session.id!, tokens: TokenUsage(input: 1, output: 2, cacheRead: 3, cacheCreation: 4), estimatedCostUsd: 0.1))
        try db.insert(UsageRecord(sessionId: session.id!, tokens: TokenUsage(input: 10, output: 20), estimatedCostUsd: 0.2, rateLimited: true))
        #expect(try db.totalUsage(sessionId: session.id!) == TokenUsage(input: 11, output: 22, cacheRead: 3, cacheCreation: 4))

        // Removing the repo removes its worktrees, sessions and usage.
        try db.deleteRepo(id: repo.id!)
        #expect(try db.sessions().isEmpty)
        #expect(try db.usage(sessionId: session.id!).isEmpty)
    }

    @Test func agentRunsAreSavedUpdatedAndClosed() throws {
        let db = try AppDatabase.inMemory()
        let repo = try db.insert(Repo(name: "demo", path: "/tmp/demo", remote: nil, defaultBranch: "main",
                                      worktreeRoot: "/tmp/wt", portRangeStart: 3001, portRangeEnd: 3010))
        let worktree = try db.insert(Worktree(repoId: repo.id!, path: "/tmp/wt/a", branch: "a", baseBranch: "origin/main", port: 3001))
        let session = try db.insert(Session(worktreeId: worktree.id!, title: "Iets", model: .sonnet, permissionMode: .default))
        let id = try #require(session.id)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        var outer = SubagentNode(id: "a1", kind: .agent, toolUseId: "toolu_1", depth: 1, name: "Explore", subject: "Kijk rond",
                                 prompt: "Lees src", model: "claude-haiku-5-5", startedAt: start)
        let command = SubagentNode(id: "b1", kind: .command, parentId: "a1", depth: 2, name: "Bash", subject: "npm test",
                                   isBackground: true, startedAt: start.addingTimeInterval(1))
        try db.save(agentRun: outer, sessionId: id)
        try db.save(agentRun: command, sessionId: id)
        outer.status = .done
        outer.report = "Klaar"
        outer.usage = TokenUsage(input: 3, output: 40, cacheRead: 100, cacheCreation: 7)
        outer.toolUses = 4
        outer.endedAt = start.addingTimeInterval(9)
        try db.save(agentRun: outer, sessionId: id)

        let rows = try db.agentRuns(sessionId: id)
        #expect(rows.map(\.taskId) == ["a1", "b1"])
        #expect(rows[0].node.report == "Klaar" && rows[0].node.usage == outer.usage && rows[0].node.toolUses == 4)
        #expect(rows[0].node.status == .done && rows[0].node.model == "claude-haiku-5-5")
        #expect(rows[1].node.parentId == "a1" && rows[1].node.kind == .command && rows[1].node.isBackground)

        try db.stopOpenAgentRuns(at: start.addingTimeInterval(60))
        let after = try db.agentRuns(sessionId: id)
        #expect(after.map(\.status) == [.done, .stopped])
        #expect(after[0].endedAt == rows[0].endedAt)
        #expect(after[1].endedAt != nil)
    }

    @Test func repoAndWorktreeRoundTrip() throws {
        let db = try AppDatabase.inMemory()
        let repo = try db.insert(Repo(
            name: "demo", path: "/tmp/demo", remote: "git@github.com:me/demo.git", defaultBranch: "main",
            worktreeRoot: "~/.worktrees/demo", setupScript: "npm install", portRangeStart: 3001,
            portRangeEnd: 3010, allowRules: ["Bash(npm test)"]))
        let repoId = try #require(repo.id)

        let loaded = try #require(try db.repo(id: repoId))
        #expect(loaded.allowRules == ["Bash(npm test)"])
        #expect(loaded.defaultModel == .opus)
        #expect(!loaded.isTrusted)

        var wt = try db.insert(Worktree(repoId: repoId, path: "/tmp/wt", branch: "feat/x", baseBranch: "origin/main", port: 3001))
        #expect(try db.worktrees(repoId: repoId).count == 1)
        wt.status = .removed
        try db.update(wt)
        #expect(try db.worktrees(repoId: repoId).isEmpty)

        try db.deleteRepo(id: repoId)
        #expect(try db.worktree(id: wt.id!) == nil)
    }

    @Test func settingsSave() throws {
        let db = try AppDatabase.inMemory()
        var s = try db.settings()
        s.theme = .dark
        s.maxParallel = 5
        try db.save(s)
        #expect(try db.settings().theme == .dark)
        #expect(try db.settings().maxParallel == 5)
    }
}

/// The models Kestrel offers: the CLI aliases, heaviest first (NOTES, *Standaardmodel van Claude Code*).
@Suite struct ModelChoiceTests {
    @Test func fableIsTheHeaviestChoice() {
        #expect(ModelChoice.allCases == [.fable, .opus, .sonnet, .haiku])
        #expect(ModelChoice.allCases.map(\.weight) == [4, 3, 2, 1])
        #expect(ModelChoice.fable.rawValue == "fable")
    }

    /// The version comes from the CLI, so a new one needs no change in Kestrel.
    @Test func namesTheVersionTheCLIReports() {
        #expect(ModelChoice.versionedName(cliModel: "claude-opus-5-6") == "Opus 5.6")
        #expect(ModelChoice.versionedName(cliModel: "claude-opus-5-6[1m]") == "Opus 5.6")
        #expect(ModelChoice.versionedName(cliModel: "claude-haiku-4-5-20251001") == "Haiku 4.5")
        #expect(ModelChoice.versionedName(cliModel: "claude-sonnet-6") == "Sonnet 6")
        #expect(ModelChoice.versionedName(cliModel: "us.anthropic.claude-opus-5-5-v1:0") == "Opus 5.5")
        #expect(ModelChoice.versionedName(cliModel: "sonnet") == "Sonnet")
        #expect(ModelChoice.versionedName(cliModel: "something-else") == nil)
        #expect(ModelChoice.versionedName(cliModel: nil) == nil)
    }

    /// After a switch the reported model is still the old one until the next turn.
    @Test func takesTheVersionOnlyFromTheSameModel() {
        #expect(ModelChoice.opus.name(reported: "claude-opus-5-6", "claude-opus-5-5") == "Opus 5.6")
        #expect(ModelChoice.opus.name(reported: nil, "claude-opus-5-5") == "Opus 5.5")
        #expect(ModelChoice.sonnet.name(reported: "claude-opus-5-6", nil) == "Sonnet")
    }

    /// The model in the stream is the full name, sometimes with a context suffix.
    @Test func readsTheModelFromTheStream() {
        #expect(ModelChoice(cliModel: "claude-fable-5-2") == .fable)
        #expect(ModelChoice(cliModel: "claude-opus-5-5[1m]") == .opus)
        #expect(ModelChoice(cliModel: "fable") == .fable)
        #expect(ModelChoice(cliModel: "claude-sonnet-5-5") == .sonnet)
        #expect(ModelChoice(cliModel: "something-else") == nil)
    }

    @Test func aStoredFableComesBack() throws {
        let preferences = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"featureModel":"fable"}"#.utf8))
        #expect(preferences.featureModel == .fable)
    }
}

/// Instellingen of fase 10: one JSON column that survives missing and unknown fields.
@Suite struct PreferencesTests {
    /// New agents get Opus unless a model was stored: an older installation keeps the Sonnet it saved.
    @Test func newAgentsGetOpusUnlessAModelWasStored() throws {
        let fresh = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"stayInMenuBar":true}"#.utf8))
        #expect(fresh.featureModel == .opus)
        #expect(fresh.delegateModel == .sonnet)
        let stored = try JSONDecoder().decode(AppPreferences.self, from: Data(#"{"featureModel":"sonnet"}"#.utf8))
        #expect(stored.featureModel == .sonnet)
    }

    @Test func defaultsAndRoundTrip() throws {
        let dir = try TempDir()
        let db = try AppDatabase.open(paths: AppPaths(supportDirectory: dir.url))
        var settings = try db.settings()
        #expect(settings.preferences == AppPreferences())
        #expect(settings.preferences.featureModel == .opus)
        #expect(settings.preferences.delegateModel == .sonnet)
        #expect(settings.preferences.notifies(.review))

        settings.preferences.featureModel = .haiku
        settings.preferences.set(.review, on: false)
        settings.preferences.set(.limit, on: false)
        settings.preferences.set(.limit, on: false)
        settings.preferences.welcomedClaudeVersion = "2.1.332"
        try db.save(settings)
        let again = try db.settings().preferences
        #expect(again.featureModel == .haiku)
        #expect(again.mutedNotifications == [.limit, .review])
        #expect(!again.notifies(.review))
        #expect(again.welcomedClaudeVersion == "2.1.332")
    }

    @Test func toleratesMissingAndUnknownValues() throws {
        // "escalation" is a field of an older version.
        let json = #"{"featureModel":"haiku","escalation":"someday","mutedNotifications":["review","telepathy"],"stayInMenuBar":false}"#
        let preferences = try JSONDecoder().decode(AppPreferences.self, from: Data(json.utf8))
        #expect(preferences.featureModel == .haiku)
        #expect(preferences.mutedNotifications == [.review])
        #expect(!preferences.stayInMenuBar)
        #expect(try JSONDecoder().decode(AppPreferences.self, from: Data("{}".utf8)) == AppPreferences())
    }

    @Test func welcomeShowsOncePerClaudeVersion() {
        var preferences = AppPreferences()
        #expect(preferences.needsWelcome(claudeVersion: "2.1.311"))
        preferences.welcomedClaudeVersion = "2.1.311"
        #expect(!preferences.needsWelcome(claudeVersion: "2.1.311"))
        #expect(preferences.needsWelcome(claudeVersion: "2.1.332"))
        #expect(preferences.needsWelcome(claudeVersion: nil))
    }
}
