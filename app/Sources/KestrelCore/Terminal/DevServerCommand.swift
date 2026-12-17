import Foundation

/// *Starten* of a dev server when the repo has no dev command (Besluiten, *Dev-server per worktree*): a short
/// `claude -p` on Haiku in the worktree reads the project and names the command that starts its dev server on
/// `$PORT`. Kestrel then runs that command in a terminal tab and keeps it for the repo. The helper only reads (Read,
/// Glob, Grep), loads no settings or MCP servers of the repo and leaves no session on disk (NOTES, "Dev-commando
/// zoeken").
public struct DevCommandFinder: Sendable {
    /// What Claude found: the command, or nil when the project has no dev server, and why.
    public struct Answer: Sendable, Equatable {
        public var command: String?
        public var reason: String
        /// What the run cost, for the agent whose worktree it is.
        public var costs: [CostShare]

        public init(command: String?, reason: String, costs: [CostShare] = []) {
            self.command = command
            self.reason = reason
            self.costs = costs
        }

        /// What happens with the answer in a worktree with this trust. The command comes from the repo's own files,
        /// so it only runs at once where a session would also use the repo's hooks; elsewhere the user sees it first.
        public func next(trust: TrustState) -> Next {
            guard let command else { return .noDevServer(reason) }
            return trust == .trusted ? .start(command) : .confirm(command)
        }
    }

    public enum Next: Sendable, Equatable {
        case start(String)
        case confirm(String)
        case noDevServer(String)
    }

    public var claude: URL
    public var environment: [String: String]
    public var timeout: Duration

    public init(claude: URL, environment: [String: String] = ProcessEnvironment.base(), timeout: Duration = .seconds(180)) {
        self.claude = claude
        var env = environment
        // Never let an API key or a surrounding Claude session's settings reach the child (NOTES, "Login en omgeving").
        for key in env.keys where key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CLAUDE_CODE_") || key == "CLAUDECODE" {
            env[key] = nil
        }
        self.environment = env
        self.timeout = timeout
    }

    static let schema = #"{"type":"object","properties":{"command":{"type":"string"},"reason":{"type":"string"}},"required":["command","reason"],"additionalProperties":false}"#

    public static func prompt(language: String = Localization.language) -> String {
        let reasonLanguage = language == "nl" ? "Dutch" : "English"
        return """
            Which shell command starts the development server of the project in this folder: the one a developer runs \
            to try the app locally in a browser? Read the files (package.json scripts, lock files, Makefile, Procfile, \
            README, framework config) instead of guessing. The command runs from this folder in a login shell, with \
            the environment variable PORT set to the port the server must listen on. Make the server use that port: \
            rely on PORT when the server reads it, otherwise pass it, e.g. npm run dev -- --port $PORT. One command, \
            without installing anything. When the project has no dev server (a library, a command-line tool, a native \
            app), leave the command empty. Give the reason as one short sentence in \(reasonLanguage).
            """
    }

    public static func arguments(language: String = Localization.language) -> [String] {
        ["-p", "--output-format", "json", "--model", ModelChoice.haiku.rawValue, "--tools", "Read,Glob,Grep",
         "--setting-sources", "user", "--strict-mcp-config", "--no-session-persistence", "--json-schema", schema,
         "--", prompt(language: language)]
    }

    /// Asks Claude in `worktree`. Throws when the CLI fails or answers something Kestrel cannot read.
    public func find(in worktree: URL) async throws -> Answer {
        let result = try await ProcessRunner().run(
            claude, Self.arguments(), cwd: worktree, environment: environment, timeout: timeout)
        if let answer = Self.parse(result.stdout) { return answer }
        let json = JSONValue.parse(result.stdout)
        let reason: String
        if result.timedOut {
            reason = localized("Het duurde te lang.")
        } else if let json, json["is_error"]?.bool != true {
            reason = localized("Het antwoord was niet te gebruiken.")
        } else {
            reason = json?["result"]?.string ?? result.stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
        }
        throw DevCommandError(message: localized("Claude kon het startcommando niet vinden. \(reason)"))
    }

    /// The answer in the CLI's JSON output (`structured_output`, else the `result` text as JSON); nil for an error,
    /// and for a command with line breaks or invisible characters: what the user sees must be what runs.
    public static func parse(_ stdout: String) -> Answer? {
        guard let json = JSONValue.parse(stdout), json["is_error"]?.bool != true else { return nil }
        let fields = json["structured_output"]?.object != nil
            ? json["structured_output"]
            : json["result"]?.string.flatMap(JSONValue.parse)
        guard let fields, let raw = fields["command"]?.string else { return nil }
        let command = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "`")))
        let hidden = CharacterSet.controlCharacters.union(.newlines)
        guard !command.unicodeScalars.contains(where: hidden.contains) else { return nil }
        var costs: [CostShare] = []
        for (model, usage) in json["modelUsage"]?.object ?? [:] {
            guard let totals = ModelTotals(modelUsage: usage) else { continue }
            costs.append(CostShare(taskId: nil, model: model, costUsd: totals.costUsd, tokens: totals.tokens))
        }
        if costs.isEmpty, let total = json["total_cost_usd"]?.double, total > 0 {
            costs = [CostShare(taskId: nil, model: ModelChoice.haiku.rawValue, costUsd: total, tokens: TokenUsage())]
        }
        return Answer(
            command: command.isEmpty ? nil : command,
            reason: fields["reason"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            costs: costs.sorted { $0.model < $1.model })
    }
}

public struct DevCommandError: Error, LocalizedError, Sendable {
    public var message: String
    public var errorDescription: String? { message }
}
