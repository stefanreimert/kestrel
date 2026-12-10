import Foundation

/// Locations Kestrel uses on disk.
public struct AppPaths: Sendable {
    public var supportDirectory: URL
    /// Data that may be thrown away, such as the update build. Defaults to `<support>/cache`.
    public var cacheDirectory: URL
    /// Set when `KESTREL_SUPPORT_DIR` chose the support folder; an update passes it on to the new version.
    public var supportOverride: String?

    public init(supportDirectory: URL, cacheDirectory: URL? = nil, supportOverride: String? = nil) {
        self.supportDirectory = supportDirectory
        self.cacheDirectory = cacheDirectory ?? supportDirectory.appendingPathComponent("cache", isDirectory: true)
        self.supportOverride = supportOverride
    }

    /// `~/Library/Application Support/Kestrel`, or `KESTREL_SUPPORT_DIR` when set (for trying out a build
    /// without touching your own data).
    public static var standard: AppPaths {
        let environment = ProcessInfo.processInfo.environment
        // An older version that updated a trial install reopens it with its own variable.
        if let custom = environment["KESTREL_SUPPORT_DIR"] ?? environment[NameMigration.oldSupportEnvironment], !custom.isEmpty {
            return AppPaths(supportDirectory: PathFormatting.url(custom), supportOverride: custom)
        }
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return AppPaths(
            supportDirectory: base.appendingPathComponent("Kestrel", isDirectory: true),
            cacheDirectory: caches.appendingPathComponent("Kestrel", isDirectory: true))
    }

    public var databaseFile: URL { supportDirectory.appendingPathComponent("kestrel.sqlite") }
    public var backupDirectory: URL { supportDirectory.appendingPathComponent("backups", isDirectory: true) }
    /// Build log, swap log and the finished new version.
    public var updatesDirectory: URL { supportDirectory.appendingPathComponent("updates", isDirectory: true) }
    /// A clone of the source with its own `.build`, so an update builds incrementally (no spaces in the path).
    public var updateBuildDirectory: URL { cacheDirectory.appendingPathComponent("update-build", isDirectory: true) }
}

public enum PathFormatting {
    /// Expands a leading `~` to the home directory.
    public static func expand(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + String(path.dropFirst(1)) }
        return path
    }

    /// Replaces the home directory prefix with `~` for display.
    public static func abbreviate(_ path: String, home: String = NSHomeDirectory()) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    public static func url(_ path: String) -> URL {
        URL(fileURLWithPath: expand(path), isDirectory: true)
    }
}
