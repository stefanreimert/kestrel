import Foundation

/// Locations Kestrel uses on disk.
public struct AppPaths: Sendable {
    public var supportDirectory: URL

    public init(supportDirectory: URL) {
        self.supportDirectory = supportDirectory
    }

    /// `~/Library/Application Support/Kestrel`, or `KESTREL_SUPPORT_DIR` when set (for trying out a build
    /// without touching your own data).
    public static var standard: AppPaths {
        if let custom = ProcessInfo.processInfo.environment["KESTREL_SUPPORT_DIR"], !custom.isEmpty {
            return AppPaths(supportDirectory: PathFormatting.url(custom))
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return AppPaths(supportDirectory: base.appendingPathComponent("Kestrel", isDirectory: true))
    }

    public var databaseFile: URL { supportDirectory.appendingPathComponent("kestrel.sqlite") }
    public var backupDirectory: URL { supportDirectory.appendingPathComponent("backups", isDirectory: true) }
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
