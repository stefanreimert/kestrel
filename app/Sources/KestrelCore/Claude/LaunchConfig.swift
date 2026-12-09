import Foundation

/// Permission mode of a session, as the CLI names it.
public enum PermissionMode: String, Codable, CaseIterable, Sendable, Identifiable {
    case `default`
    case acceptEdits
    case auto
    case plan

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .default: localized("Handmatig")
        case .acceptEdits: localized("Edits automatisch")
        case .auto: localized("Auto")
        case .plan: localized("Alleen plannen")
        }
    }

    public var explanation: String {
        switch self {
        case .default: localized("Vraag bij elke bewerking en elk commando")
        case .acceptEdits: localized("Bestanden bewerken mag, commando's vragen")
        case .auto: localized("Een classifier beoordeelt acties; twijfel komt bij jou")
        case .plan: localized("Alleen lezen en een plan maken, niets wijzigen")
        }
    }

    /// Reads the mode from an event; the CLI also says `manual` for `default`.
    public init?(cli: String?) {
        guard let cli else { return nil }
        if cli == "manual" { self = .default; return }
        self.init(rawValue: cli)
    }
}

/// Program, arguments, environment and folder for one `claude` process.
public struct LaunchConfig: Sendable, Equatable {
    public var executable: URL
    public var arguments: [String]
    public var environment: [String: String]
    public var workingDirectory: URL

    public struct Options: Sendable, Equatable {
        public var sessionId: String
        /// Continue an existing Claude session (`--resume`) instead of creating it (`--session-id`).
        public var resume: Bool
        public var model: ModelChoice
        public var mode: PermissionMode
        /// Repo trusted and the worktree still matches the trusted fingerprint.
        public var trusted: Bool
        /// "Always allow in this repo" rules.
        public var allowRules: [String]
        public var port: Int?
        /// Main checkout of the repo, as `REPO_ROOT`.
        public var repoRoot: URL?
        /// Extra system prompt (`--append-system-prompt`). Ordinary sessions get none; the orchestrator
        /// gets its role this way (PLAN, fase 6).
        public var appendSystemPrompt: String?
        /// The built-in tools the session has (`--tools`); nil = the CLI's default set. The orchestrator only reads
        /// (NOTES, "Orchestrator: alleen lezen").
        public var tools: [String]?
        /// More folders the session may read and edit in (`--add-dir`).
        public var additionalDirectories: [URL]
        /// Model of subagents whose call names none (`CLAUDE_CODE_SUBAGENT_MODEL`, decision Z).
        public var subagentModel: ModelChoice?

        public init(sessionId: String, resume: Bool, model: ModelChoice, mode: PermissionMode, trusted: Bool,
                    allowRules: [String] = [], port: Int? = nil, repoRoot: URL? = nil, appendSystemPrompt: String? = nil,
                    tools: [String]? = nil, additionalDirectories: [URL] = [], subagentModel: ModelChoice? = nil) {
            self.sessionId = sessionId
            self.resume = resume
            self.model = model
            self.mode = mode
            self.trusted = trusted
            self.allowRules = allowRules
            self.port = port
            self.repoRoot = repoRoot
            self.appendSystemPrompt = appendSystemPrompt
            self.tools = tools
            self.additionalDirectories = additionalDirectories
            self.subagentModel = subagentModel
        }
    }

    /// Builds the launch for a session in `worktree`. See NOTES.md for why each flag is there.
    public static func make(
        claude: URL, worktree: URL, options: Options,
        baseEnvironment: [String: String] = ProcessEnvironment.base()
    ) -> LaunchConfig {
        var args = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose"]
        if options.resume {
            args += ["--resume", options.sessionId]
        } else {
            args += ["--session-id", options.sessionId]
        }
        args += ["--model", options.model.rawValue, "--permission-mode", options.mode.rawValue]
        // Approvals, questions and plans come in as `can_use_tool` requests on stdout (NOTES).
        args += ["--permission-prompt-tool", "stdio"]
        // Every `Agent` call asks, so Kestrel can refuse one that goes too deep (decision AA), and messages of
        // deeper subagents come along for the agent tree (NOTES, "Agentboom op 2.1.311").
        args += ["--settings", Self.agentCallSettings, "--forward-subagent-text"]
        if !options.allowRules.isEmpty {
            args += ["--allowedTools"] + options.allowRules
        }
        // Also when resuming: the CLI keeps the prompt of the first request until the conversation is compacted,
        // and after that this one applies (NOTES, "Systeemprompt aanvullen").
        if let extra = options.appendSystemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !extra.isEmpty {
            args += ["--append-system-prompt", extra]
        }
        if let tools = options.tools {
            args += ["--tools", tools.joined(separator: ",")]
        }
        for directory in options.additionalDirectories where directory.standardizedFileURL != worktree.standardizedFileURL {
            args += ["--add-dir", directory.path]
        }

        var env = baseEnvironment
        // Never let an API key or a surrounding Claude session's settings reach the child (NOTES, "Login en omgeving").
        for key in env.keys where key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CLAUDE_CODE_") || key == "CLAUDECODE" {
            env[key] = nil
        }
        if let model = options.subagentModel { env["CLAUDE_CODE_SUBAGENT_MODEL"] = model.rawValue }
        env["WORKTREE"] = worktree.path
        if let port = options.port { env["PORT"] = String(port) }
        if let root = options.repoRoot { env["REPO_ROOT"] = root.path }

        if !options.trusted {
            // No hooks, repo MCP servers, env block or helpers from the repo; CLAUDE.md still loads.
            args += ["--setting-sources", "user", "--strict-mcp-config", "--add-dir", worktree.path]
            env["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] = "1"
        }
        return LaunchConfig(executable: claude, arguments: args, environment: env, workingDirectory: worktree)
    }

    /// `--settings` with an ask rule for `Agent`: the call itself never asks otherwise, in no mode.
    public static let agentCallSettings = #"{"permissions":{"ask":["Agent"]}}"#
}
