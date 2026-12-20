import Foundation

/// Toezicht's own Claude session (Besluiten, *Toezicht*): no tools, only what Kestrel gives it in the message. Tests
/// use a fake.
public protocol SupervisorRunning: Sendable {
    /// Sends `prompt` in the CLI session `session` (new when `resume` is false) and returns the answer and the
    /// session's cost so far (`total_cost_usd`, which adds up over the session).
    func ask(_ prompt: String, model: ModelChoice, session: String, resume: Bool) async throws -> (text: String, totalCostUsd: Double)
}

public struct SupervisorError: Error, LocalizedError, Sendable {
    public var message: String
    public var errorDescription: String? { message }
}

/// Runs `claude -p` in a folder of its own, with `--tools ""` (NOTES, "Toezicht en budget").
public struct ClaudeSupervisorRunner: SupervisorRunning {
    public var claude: URL
    public var folder: URL
    public var environment: [String: String]

    public init(claude: URL, folder: URL, environment: [String: String] = ProcessEnvironment.base()) {
        self.claude = claude
        self.folder = folder
        var env = environment
        for key in env.keys where key.hasPrefix("ANTHROPIC_") || key.hasPrefix("CLAUDE_CODE_") || key == "CLAUDECODE" {
            env[key] = nil
        }
        self.environment = env
    }

    public static func arguments(prompt: String, model: ModelChoice, session: String, resume: Bool) -> [String] {
        ["-p", "--output-format", "json", "--model", model.rawValue, "--tools", "", "--setting-sources", "user",
         "--strict-mcp-config"] + (resume ? ["--resume", session] : ["--session-id", session]) + ["--", prompt]
    }

    public func ask(_ prompt: String, model: ModelChoice, session: String, resume: Bool) async throws -> (text: String, totalCostUsd: Double) {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let result = try await ProcessRunner().run(
            claude, Self.arguments(prompt: prompt, model: model, session: session, resume: resume),
            cwd: folder, environment: environment, timeout: .seconds(240))
        guard let json = JSONValue.parse(result.stdout), json["is_error"]?.bool != true,
              let text = json["result"]?.string else {
            let reason = result.stderr.split(whereSeparator: \.isNewline).last.map(String.init) ?? ""
            throw SupervisorError(message: localized("Toezicht kon niet antwoorden. \(reason)"))
        }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), json["total_cost_usd"]?.double ?? 0)
    }
}
