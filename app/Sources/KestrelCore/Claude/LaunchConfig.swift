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

    /// The mode every session starts with: auto mode, with no choice per session (spec, *Toestemming*). Claude can go
    /// into plan mode itself; a plan approval brings it back to auto mode.
    public static let standard = PermissionMode.auto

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
        /// `--effort`, at every start and resume: `--resume` does not remember it (NOTES, "Effort"). Nil = the
        /// default of Claude Code.
        public var effort: EffortLevel?
        public var mode: PermissionMode
        /// Repo trusted and the worktree still matches the trusted fingerprint.
        public var trusted: Bool
        /// Without trust: the local settings are the user's own, so they count, with the MCP servers the user added to
        /// this repo alone (`TrustScanner.localSettings`).
        public var localSettings: Bool
        /// "Always allow in this repo" rules.
        public var allowRules: [String]
        /// Rules for which the CLI asks Kestrel first, whatever the settings of the user or the repo allow.
        public var askRules: [String]
        /// What Claude may not do at all.
        public var denyRules: [String]
        public var port: Int?
        /// Main checkout of the repo, as `REPO_ROOT`.
        public var repoRoot: URL?
        /// Extra system prompt (`--append-system-prompt`). Ordinary sessions get none; a hosted session gets its
        /// role this way.
        public var appendSystemPrompt: String?
        /// The built-in tools the session has (`--tools`); nil = the CLI's default set.
        public var tools: [String]?
        /// More folders the session may read and edit in (`--add-dir`).
        public var additionalDirectories: [URL]
        /// Kestrel's helper agents (`--agents`); a definition of the same name in the repo or of the user would lose
        /// from it, so those are left out before they get here (NOTES, "Vaste hulpagents").
        public var agents: [HelperAgent] = []
        /// The project chat: its git commands leave everything as it is.
        public var readsOnly = false
        /// The context Claude Code summarizes against (`CompactPoint.window`); nil = its own choice.
        public var compactWindow: Int?

        public init(sessionId: String, resume: Bool, model: ModelChoice, effort: EffortLevel? = nil, mode: PermissionMode, trusted: Bool,
                    localSettings: Bool = false, allowRules: [String] = [], askRules: [String] = [], denyRules: [String] = [], port: Int? = nil, repoRoot: URL? = nil, appendSystemPrompt: String? = nil,
                    tools: [String]? = nil, additionalDirectories: [URL] = []) {
            self.sessionId = sessionId
            self.resume = resume
            self.model = model
            self.effort = effort
            self.mode = mode
            self.trusted = trusted
            self.localSettings = localSettings
            self.allowRules = allowRules
            self.askRules = askRules
            self.denyRules = denyRules
            self.port = port
            self.repoRoot = repoRoot
            self.appendSystemPrompt = appendSystemPrompt
            self.tools = tools
            self.additionalDirectories = additionalDirectories
        }
    }

    /// Builds the launch for a session in `worktree`. NOTES says why each flag is there. `baseEnvironment`: that of the
    /// user's shell (`ShellEnvironment`).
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
        args += ["--model", options.model.rawValue]
        if let effort = options.effort { args += ["--effort", effort.rawValue] }
        args += ["--permission-mode", options.mode.rawValue]
        // Approvals, questions and plans come in as `can_use_tool` requests on stdout (NOTES).
        args += ["--permission-prompt-tool", "stdio"]
        // Messages of deeper subagents come along for the agent tree (NOTES, "Agentboom op 2.1.311").
        args += ["--forward-subagent-text"]
        // An `ask` rule goes before every `allow` rule, wherever that one is (NOTES, "Lezen via `gh` en koppelingen").
        let rules = ["ask": options.askRules, "deny": options.denyRules].filter { !$0.value.isEmpty }
        if !rules.isEmpty {
            let permissions = JSONValue.object(rules.mapValues { .array($0.map { .string($0) }) })
            args += ["--settings", JSONValue.object(["permissions": permissions]).compactText]
        }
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
        if !options.agents.isEmpty {
            args += ["--agents", HelperAgent.definitions(options.agents).compactText]
        }
        for directory in options.additionalDirectories where directory.standardizedFileURL != worktree.standardizedFileURL {
            args += ["--add-dir", directory.path]
        }

        var env = baseEnvironment
        // Never let an API key or a surrounding Claude session's settings reach the child (NOTES, "Login en omgeving").
        for key in env.keys where ProcessEnvironment.isClaudes(key) { env[key] = nil }
        // Claude's task list (TaskCreate, TaskUpdate): off by default on the newer models in this mode; Kestrel
        // shows its progress in the tree (NOTES, "Takenlijst").
        env["CLAUDE_CODE_ENABLE_TODO_TOOLS"] = "1"
        // Summarize before the context gets so large that every step costs a lot (NOTES, "Eerder samenvatten").
        if let window = options.compactWindow { env["CLAUDE_CODE_AUTO_COMPACT_WINDOW"] = String(window) }
        // The user's claude.ai connectors connect in the background; without this the first turn after a start or
        // resume has none of their tools. The CLI now waits for them, at most a few seconds (NOTES,
        // "claude.ai-connectors").
        env["MCP_CONNECTION_NONBLOCKING"] = "0"
        // Everything the session starts inherits this, so Kestrel can find what stays behind (NOTES, "Wat er
        // achterblijft na stoppen").
        env[LeftoverProcesses.marker] = options.sessionId
        env["WORKTREE"] = worktree.path
        if let port = options.port { env["PORT"] = String(port) }
        if let root = options.repoRoot { env["REPO_ROOT"] = root.path }

        if options.readsOnly {
            // `git status` takes no lock that a commit of an agent would run into, and a folder in a repo that looks like
            // a repo itself does not get to say what git runs.
            env["GIT_OPTIONAL_LOCKS"] = "0"
            let count = Int(env["GIT_CONFIG_COUNT"] ?? "") ?? 0
            env["GIT_CONFIG_COUNT"] = String(count + 1)
            env["GIT_CONFIG_KEY_\(count)"] = "safe.bareRepository"
            env["GIT_CONFIG_VALUE_\(count)"] = "explicit"
        }

        if !options.trusted {
            // Nothing of the repo: no hooks, MCP servers, env block, helpers, agents or skills. Its CLAUDE.md still
            // loads, and so do the user's own connections (NOTES, *MCP-servers zoals in de terminal*).
            args += ["--setting-sources", options.localSettings ? "user,local" : "user", "--add-dir", worktree.path]
            env["CLAUDE_CODE_ADDITIONAL_DIRECTORIES_CLAUDE_MD"] = "1"
        }
        return LaunchConfig(executable: claude, arguments: args, environment: env, workingDirectory: worktree)
    }
}
