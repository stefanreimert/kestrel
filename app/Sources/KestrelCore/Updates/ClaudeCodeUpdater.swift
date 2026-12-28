import Foundation

/// The Homebrew cask a `claude` comes from (NOTES, *Claude Code bijwerken met Homebrew*).
public enum ClaudeCodeCask: String, Sendable, CaseIterable {
    /// About a week behind.
    case stable = "claude-code"
    /// New versions at once.
    case latest = "claude-code@latest"

    public var displayName: String {
        switch self {
        case .stable: localized("stabiel")
        case .latest: localized("nieuwste")
        }
    }

    /// The cask of `executable`, following its symlink into `Caskroom`; nil when it is not from Homebrew.
    public static func of(_ executable: URL) -> ClaudeCodeCask? {
        let path = executable.resolvingSymlinksInPath().path
        if path.contains("/Caskroom/claude-code@latest/") { return .latest }
        if path.contains("/Caskroom/claude-code/") { return .stable }
        return nil
    }
}

/// What Homebrew knows about the cask: the installed version and the newest it can install.
public struct ClaudeCodeRelease: Sendable, Equatable {
    public var installed: ClaudeVersion?
    public var available: ClaudeVersion?

    public init(installed: ClaudeVersion?, available: ClaudeVersion?) {
        self.installed = installed
        self.available = available
    }

    /// A newer version than the one installed.
    public var canUpdate: Bool {
        guard let installed, let available else { return false }
        return installed < available
    }

    /// `brew info --cask --json=v2 <cask>`: `{"casks":[{"installed": "2.1.311", "version": "2.1.332", …}]}`.
    public static func parse(info json: String) -> ClaudeCodeRelease? {
        guard let cask = JSONValue.parse(json)?["casks"]?.array?.first else { return nil }
        return ClaudeCodeRelease(installed: cask["installed"]?.string.flatMap(ClaudeVersion.init),
                                 available: cask["version"]?.string.flatMap(ClaudeVersion.init))
    }
}

/// A newer Claude Code in the cask you do not have.
public struct ClaudeCodeElsewhere: Sendable, Equatable {
    public var cask: ClaudeCodeCask
    public var version: ClaudeVersion

    public init(cask: ClaudeCodeCask, version: ClaudeVersion) {
        self.cask = cask
        self.version = version
    }
}

public struct ClaudeCodeUpdateError: Error, LocalizedError, Sendable {
    public var message: String
    public var errorDescription: String? { message }
}

/// Claude Code bijwerken (Besluiten, *Claude Code bijwerken*): Homebrew does not update the cask by
/// itself, so Kestrel asks it what is new and runs `brew upgrade --cask` when you choose to. Running sessions keep
/// their version; new sessions get the new one.
public struct ClaudeCodeUpdater: Sendable {
    public var brew: URL
    public var cask: ClaudeCodeCask
    public var runner = ProcessRunner()

    public init(brew: URL, cask: ClaudeCodeCask) {
        self.brew = brew
        self.cask = cask
    }

    /// The updater for `claude`, or nil when it is not a Homebrew cask or there is no `brew`.
    public static func forClaude(_ executable: URL, locator: ToolLocator = .standard) -> ClaudeCodeUpdater? {
        guard let cask = ClaudeCodeCask.of(executable), let brew = locator.locate("brew") else { return nil }
        return ClaudeCodeUpdater(brew: brew, cask: cask)
    }

    private var environment: [String: String] {
        var environment = ProcessEnvironment.base()
        environment["HOMEBREW_NO_ENV_HINTS"] = "1"
        environment["HOMEBREW_NO_COLOR"] = "1"
        return environment
    }

    public func check() async throws -> ClaudeCodeRelease {
        let result = try await runner.run(brew, ["info", "--cask", "--json=v2", cask.rawValue],
                                          environment: environment, timeout: .seconds(120))
        guard result.succeeded, let release = ClaudeCodeRelease.parse(info: result.stdout) else {
            let reason = result.stderr.split(whereSeparator: \.isNewline).last.map(String.init)
            throw ClaudeCodeUpdateError(message: reason ?? localized("Homebrew gaf geen antwoord over \(cask.rawValue)."))
        }
        return release
    }

    /// The other cask, when it has a newer version than both the installed one and what this cask offers: "up to
    /// date" only says something about your own channel. Nil when not, or when Homebrew does not answer about it.
    public func newerElsewhere(than release: ClaudeCodeRelease) async -> ClaudeCodeElsewhere? {
        guard let own = [release.installed, release.available].compactMap({ $0 }).max() else { return nil }
        for other in ClaudeCodeCask.allCases where other != cask {
            var updater = self
            updater.cask = other
            if let version = try? await updater.check().available, version > own {
                return ClaudeCodeElsewhere(cask: other, version: version)
            }
        }
        return nil
    }

    /// `brew upgrade --cask <cask>`, with each line of output for the log.
    public func upgrade(onLine: (@Sendable (String) -> Void)? = nil) async throws {
        let result = try await runner.run(brew, ["upgrade", "--cask", cask.rawValue], environment: environment,
                                          timeout: .seconds(900)) { _, line in onLine?(line) }
        guard result.succeeded else {
            let lines = (result.stderr + "\n" + result.stdout).split(whereSeparator: \.isNewline)
            let reason = lines.last { $0.localizedCaseInsensitiveContains("error") }.map(String.init) ?? lines.last.map(String.init)
            throw ClaudeCodeUpdateError(message: reason ?? localized("brew upgrade is mislukt (exit \(result.exitCode))."))
        }
    }
}
