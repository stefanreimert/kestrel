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
        #expect(settings.maxParallel == 3)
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
