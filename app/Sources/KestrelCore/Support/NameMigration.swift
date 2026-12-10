import Foundation

/// The move from the app's old name to Kestrel (spec, decision *Naam Kestrel*): the data folder, the cache, the
/// settings and the app bundle itself. This is the only place in the code that still spells out the old name;
/// `scripts/bundle.sh` and `scripts/install.sh` have the other half.
public enum NameMigration {
    public static let oldName = "Kestrel"
    public static let oldBundleIdentifier = "local.kestrel.Kestrel"
    /// Only the real app takes over the old data and settings; a trial install with its own identifier does not.
    public static let newBundleIdentifier = "local.kestrel.Kestrel"
    /// The variable an older version passes on when it reopens an app it updated, e.g. a trial install with its own
    /// data folder.
    public static let oldSupportEnvironment = "KESTREL_SUPPORT_DIR"
    static let oldFilePrefix = "kestrel"
    static let newFilePrefix = "kestrel"

    public enum Outcome: Equatable, Sendable {
        /// There was no old data folder.
        case nothingToMove
        /// The old data folder is now Kestrel's.
        case moved
        /// Kestrel already had a database; the old folder stays where it is.
        case keptBoth
    }

    /// The old data and cache folders next to Kestrel's standard ones.
    public static func oldFolders(of paths: AppPaths) -> (support: URL, cache: URL) {
        (paths.supportDirectory.deletingLastPathComponent().appendingPathComponent(oldName, isDirectory: true),
         paths.cacheDirectory.deletingLastPathComponent().appendingPathComponent(oldName, isDirectory: true))
    }

    /// Moves the old data folder to `paths.supportDirectory`, unless Kestrel has a database of its own already. The
    /// database and its backups get Kestrel's file names. Earlier versions kept in `previous/`, and builds the old
    /// updater left behind, go to `trash`: they would use the old folder. So does the old cache: it only holds the
    /// update build, whose build products keep absolute paths and would not build again after a move. Call it before
    /// the database opens.
    public static func moveData(from oldSupport: URL, oldCache: URL?, to paths: AppPaths,
                                trash: (URL) throws -> Void) throws -> Outcome {
        let fm = FileManager.default
        guard fm.fileExists(atPath: oldSupport.path) else { return .nothingToMove }
        guard !fm.fileExists(atPath: paths.databaseFile.path) else { return .keptBoth }
        let support = paths.supportDirectory
        if fm.fileExists(atPath: support.path) {
            // Made before without a database (by a log, say): move the old contents in, item by item.
            for name in try fm.contentsOfDirectory(atPath: oldSupport.path) {
                let target = support.appendingPathComponent(name)
                guard !fm.fileExists(atPath: target.path) else { continue }
                try fm.moveItem(at: oldSupport.appendingPathComponent(name), to: target)
            }
            if (try? fm.contentsOfDirectory(atPath: oldSupport.path))?.isEmpty == true {
                try fm.removeItem(at: oldSupport)
            }
        } else {
            try fm.createDirectory(at: support.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.moveItem(at: oldSupport, to: support)
        }
        try renameFiles(in: support)
        try renameFiles(in: paths.backupDirectory)
        let previous = support.appendingPathComponent("previous", isDirectory: true)
        if fm.fileExists(atPath: previous.path) { try trash(previous) }
        let ready = paths.updatesDirectory.appendingPathComponent("ready", isDirectory: true)
        if fm.fileExists(atPath: ready.path) { try trash(ready) }
        if let oldCache, fm.fileExists(atPath: oldCache.path) { try trash(oldCache) }
        return .moved
    }

    /// `kestrel.sqlite` (with `-wal` and `-shm`) and backups `kestrel-<stamp>-<label>.sqlite` get Kestrel's name.
    static func renameFiles(in directory: URL) throws {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return }
        for name in names where name.hasPrefix(oldFilePrefix + ".sqlite") || name.hasPrefix(oldFilePrefix + "-") {
            let target = directory.appendingPathComponent(newFilePrefix + name.dropFirst(oldFilePrefix.count))
            guard !fm.fileExists(atPath: target.path) else { continue }
            try fm.moveItem(at: directory.appendingPathComponent(name), to: target)
        }
    }

    /// Where the app should be when an update by the old app installed it under the old name; nil when it is fine,
    /// or when a `Kestrel.app` is there already.
    public static func renamedBundle(_ bundleURL: URL) -> URL? {
        guard bundleURL.lastPathComponent == "\(oldName).app" else { return nil }
        let target = bundleURL.deletingLastPathComponent().appendingPathComponent("Kestrel.app", isDirectory: true)
        return FileManager.default.fileExists(atPath: target.path) ? nil : target
    }

    /// Copies the old app's settings (its `UserDefaults` domain) into `defaults` where Kestrel's own domain `own` has
    /// none, such as the language. Not `defaults.object(forKey:)`: that also sees global values like `AppleLanguages`.
    /// Returns the keys it copied.
    @discardableResult
    public static func copySettings(_ old: [String: Any], into defaults: UserDefaults, own: [String: Any]) -> [String] {
        var copied: [String] = []
        for (key, value) in old.sorted(by: { $0.key < $1.key }) where own[key] == nil {
            defaults.set(value, forKey: key)
            copied.append(key)
        }
        return copied
    }
}
