import Foundation

/// `git` and `gh` for the first start (EersteStart.dc.html, *git en gh*): where they are, their version, and whether
/// `gh` is logged in to GitHub. The account name is not kept (NOTES, *Claude Code bijwerken met Homebrew*).
public struct ToolReport: Sendable, Equatable {
    public struct Tool: Sendable, Equatable {
        public var path: URL?
        public var version: String?

        public init(path: URL?, version: String?) {
            self.path = path
            self.version = version
        }

        public var found: Bool { path != nil }
    }

    public var git: Tool
    public var gh: Tool
    /// Nil when `gh` is missing or its answer could not be read.
    public var githubLoggedIn: Bool?

    public init(git: Tool, gh: Tool, githubLoggedIn: Bool?) {
        self.git = git
        self.gh = gh
        self.githubLoggedIn = githubLoggedIn
    }

    /// Everything Kestrel needs: git, gh and a GitHub login.
    public var isComplete: Bool { git.found && gh.found && githubLoggedIn == true }

    /// "git 2.54 · gh 2.103, ingelogd bij GitHub."
    public var summary: String {
        var parts: [String] = []
        parts.append(git.found ? "git \(git.version ?? "?")" : localized("git ontbreekt"))
        parts.append(gh.found ? "gh \(gh.version ?? "?")" : localized("gh ontbreekt"))
        let tools = parts.joined(separator: " · ")
        switch (gh.found, githubLoggedIn) {
        case (true, true?): return localized("\(tools), ingelogd bij GitHub.")
        case (true, false?): return localized("\(tools), niet ingelogd bij GitHub.")
        default: return tools + "."
        }
    }
}

public enum ToolCheck {
    /// Finds and asks `git` and `gh`. `ghOverride` is `KESTREL_GH`, like the rest of the app.
    public static func run(locator: ToolLocator = .standard, ghOverride: String? = nil,
                           runner: ProcessRunner = ProcessRunner()) async -> ToolReport {
        let git = locator.locate("git")
        let gh = locator.locate("gh", override: ghOverride)
        let environment = ProcessEnvironment.base()
        async let gitVersion = version(of: git, runner: runner, environment: environment)
        async let ghVersion = version(of: gh, runner: runner, environment: environment)
        var loggedIn: Bool?
        if let gh {
            let result = try? await runner.run(gh, ["auth", "status", "--active", "--hostname", "github.com", "--json", "hosts"],
                                               environment: environment, timeout: .seconds(30))
            loggedIn = result.flatMap { githubLoggedIn(json: $0.stdout) }
            // An older gh without --json: the exit code says it.
            if loggedIn == nil, let result, result.stdout.isEmpty { loggedIn = result.succeeded }
        }
        return ToolReport(git: .init(path: git, version: await gitVersion),
                          gh: .init(path: gh, version: await ghVersion), githubLoggedIn: loggedIn)
    }

    private static func version(of tool: URL?, runner: ProcessRunner, environment: [String: String]) async -> String? {
        guard let tool, let result = try? await runner.run(tool, ["--version"], environment: environment, timeout: .seconds(30)),
              result.succeeded else { return nil }
        return version(in: result.stdout)
    }

    /// The first number on the first line: "git version 2.54.0 (Apple Git-157)" → "2.54.0".
    public static func version(in output: String) -> String? {
        let line = output.split(whereSeparator: \.isNewline).first ?? ""
        return line.split(separator: " ").first { $0.first?.isNumber == true && $0.contains(".") }.map(String.init)
    }

    /// `gh auth status --json hosts`: logged in when an active account has state `success`.
    public static func githubLoggedIn(json: String) -> Bool? {
        guard let hosts = JSONValue.parse(json)?["hosts"]?.object else { return nil }
        let accounts = hosts.values.compactMap(\.array).flatMap { $0 }
        return accounts.contains { $0["active"]?.bool == true && $0["state"]?.string == "success" }
    }
}
