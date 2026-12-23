import Foundation

/// Builds the environment for child processes.
///
/// A Mac app started from Finder gets a minimal PATH from launchd without Homebrew, and Kestrel may itself be
/// started from a shell with variables that must not leak into child processes (for example `ANTHROPIC_API_KEY`
/// or the `CLAUDE_CODE_*` variables of a surrounding Claude session). So children get a small, explicit set. A session gets
/// more: the environment of the user's shell (`ShellEnvironment`).
public enum ProcessEnvironment {
    public static let searchPaths = [
        "/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin",
    ]

    static let passThrough = ["HOME", "USER", "LOGNAME", "SHELL", "TMPDIR", "LANG", "__CF_USER_TEXT_ENCODING", "SSH_AUTH_SOCK"]

    public static func base(from source: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env: [String: String] = [:]
        for key in passThrough {
            if let value = source[key] { env[key] = value }
        }
        if env["LANG"] == nil { env["LANG"] = "en_US.UTF-8" }
        env["PATH"] = searchPaths.joined(separator: ":")
        return env
    }

    /// Whether a variable is one Claude Code itself reads: a key would take the place of the subscription, and what a
    /// surrounding session or a shell sets changes how a session works.
    static func isClaudes(_ key: String) -> Bool { key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CLAUDE") }
}

/// Finds command-line tools in the usual install locations.
public struct ToolLocator: Sendable {
    public var searchPaths: [String]

    public init(searchPaths: [String]) {
        self.searchPaths = searchPaths
    }

    public static let standard = ToolLocator(searchPaths: ProcessEnvironment.searchPaths)

    /// Returns the first executable named `name`; `override` (a full path) wins when it is executable.
    public func locate(_ name: String, override: String? = nil) -> URL? {
        let fm = FileManager.default
        if let override, !override.isEmpty {
            let path = PathFormatting.expand(override)
            return fm.isExecutableFile(atPath: path) ? URL(fileURLWithPath: path) : nil
        }
        for dir in searchPaths {
            let path = (dir as NSString).appendingPathComponent(name)
            if fm.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        return nil
    }
}
