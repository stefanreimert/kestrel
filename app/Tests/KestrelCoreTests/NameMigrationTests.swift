import Foundation
import Testing
@testable import KestrelCore

@Suite struct NameMigrationTests {
    /// Library/Application Support and Library/Caches in a temp folder, with Kestrel's paths in them.
    struct Library {
        let dir: TempDir
        let paths: AppPaths
        let oldSupport: URL
        let oldCache: URL
        let trash: URL

        init() throws {
            dir = try TempDir()
            let support = dir.url.appendingPathComponent("Application Support", isDirectory: true)
            let caches = dir.url.appendingPathComponent("Caches", isDirectory: true)
            paths = AppPaths(supportDirectory: support.appendingPathComponent("Kestrel", isDirectory: true),
                             cacheDirectory: caches.appendingPathComponent("Kestrel", isDirectory: true))
            (oldSupport, oldCache) = NameMigration.oldFolders(of: paths)
            trash = dir.url.appendingPathComponent("Trash", isDirectory: true)
            try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        }

        func write(_ relative: String, in folder: URL, _ text: String = "x") throws {
            let file = folder.appendingPathComponent(relative)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }

        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        func move() throws -> NameMigration.Outcome {
            try NameMigration.moveData(from: oldSupport, oldCache: oldCache, to: paths) { url in
                try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
            }
        }

        var trashed: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: trash.path)) ?? []).sorted()
        }
    }

    @Test func theOldFoldersSitNextToKestrels() throws {
        let library = try Library()
        #expect(library.oldSupport.lastPathComponent == "Kestrel")
        #expect(library.oldSupport.deletingLastPathComponent() == library.paths.supportDirectory.deletingLastPathComponent())
        #expect(library.oldCache.deletingLastPathComponent() == library.paths.cacheDirectory.deletingLastPathComponent())
    }

    @Test func withoutAnOldFolderNothingHappens() throws {
        let library = try Library()
        #expect(try library.move() == .nothingToMove)
        #expect(!library.exists(library.paths.supportDirectory))
    }

    @Test func theOldDataBecomesKestrels() throws {
        let library = try Library()
        try library.write("kestrel.sqlite", in: library.oldSupport, "db")
        try library.write("kestrel.sqlite-wal", in: library.oldSupport)
        try library.write("backups/kestrel-20261208-120000-v8.sqlite", in: library.oldSupport)
        try library.write("backups/kestrel-20261209-090000-voor-0.9.0.sqlite", in: library.oldSupport)
        try library.write("previous/Kestrel-0.8.0.app/Contents/Info.plist", in: library.oldSupport)
        try library.write("updates/ready/Kestrel.app/Contents/Info.plist", in: library.oldSupport)
        try library.write("updates/swap.log", in: library.oldSupport, "log")
        try library.write("update-build/Package.swift", in: library.oldCache)

        #expect(try library.move() == .moved)

        let support = library.paths.supportDirectory
        #expect(!library.exists(library.oldSupport))
        #expect(try String(contentsOf: library.paths.databaseFile, encoding: .utf8) == "db")
        #expect(library.exists(support.appendingPathComponent("kestrel.sqlite-wal")))
        let backups = try FileManager.default.contentsOfDirectory(atPath: library.paths.backupDirectory.path).sorted()
        #expect(backups == ["kestrel-20261208-120000-v8.sqlite", "kestrel-20261209-090000-voor-0.9.0.sqlite"])
        #expect(try String(contentsOf: library.paths.updatesDirectory.appendingPathComponent("swap.log"), encoding: .utf8) == "log")
        // Earlier versions, the update the old app built and the old cache would all use the old folder.
        #expect(!library.exists(support.appendingPathComponent("previous")))
        #expect(!library.exists(library.paths.updatesDirectory.appendingPathComponent("ready")))
        #expect(!library.exists(library.oldCache))
        #expect(library.trashed == ["Kestrel", "previous", "ready"])
    }

    @Test func kestrelsOwnDatabaseWins() throws {
        let library = try Library()
        try library.write("kestrel.sqlite", in: library.oldSupport, "old")
        try library.write("kestrel.sqlite", in: library.paths.supportDirectory, "new")

        #expect(try library.move() == .keptBoth)
        #expect(try String(contentsOf: library.paths.databaseFile, encoding: .utf8) == "new")
        #expect(library.exists(library.oldSupport.appendingPathComponent("kestrel.sqlite")))
        #expect(library.trashed.isEmpty)
    }

    @Test func anEarlierKestrelFolderWithoutDatabaseTakesTheOldContents() throws {
        let library = try Library()
        try library.write("kestrel.sqlite", in: library.oldSupport, "db")
        try library.write("updates/swap.log", in: library.oldSupport, "old log")
        try library.write("updates/swap.log", in: library.paths.supportDirectory, "new log")

        #expect(try library.move() == .moved)
        #expect(try String(contentsOf: library.paths.databaseFile, encoding: .utf8) == "db")
        // What Kestrel had stays; the rest of the old folder stays where it was.
        #expect(try String(contentsOf: library.paths.updatesDirectory.appendingPathComponent("swap.log"), encoding: .utf8) == "new log")
        #expect(library.exists(library.oldSupport.appendingPathComponent("updates/swap.log")))
    }

    @Test func anAppUnderTheOldNameMovesToKestrelApp() throws {
        let dir = try TempDir()
        let old = dir.url.appendingPathComponent("Kestrel.app", isDirectory: true)
        #expect(NameMigration.renamedBundle(old)?.path == dir.url.appendingPathComponent("Kestrel.app").path)
        #expect(NameMigration.renamedBundle(dir.url.appendingPathComponent("Kestrel.app")) == nil)
        #expect(NameMigration.renamedBundle(dir.url.appendingPathComponent("Other.app")) == nil)

        try FileManager.default.createDirectory(at: dir.url.appendingPathComponent("Kestrel.app"), withIntermediateDirectories: true)
        #expect(NameMigration.renamedBundle(old) == nil)
    }

    @Test func oldSettingsFillOnlyWhatKestrelLacks() throws {
        let suite = "local.kestrel.NameMigrationTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("updates", forKey: "settingsTab")

        let copied = NameMigration.copySettings(
            ["AppleLanguages": ["en"], "settingsTab": "general"], into: defaults,
            own: defaults.persistentDomain(forName: suite) ?? [:])
        #expect(copied == ["AppleLanguages"])
        #expect(defaults.persistentDomain(forName: suite)?["AppleLanguages"] as? [String] == ["en"])
        #expect(defaults.string(forKey: "settingsTab") == "updates")
    }
}
