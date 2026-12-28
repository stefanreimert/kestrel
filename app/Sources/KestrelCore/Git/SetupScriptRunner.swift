import Foundation

public struct SetupResult: Sendable, Equatable {
    public var exitCode: Int32
    public var log: String
    public var duration: TimeInterval

    public var succeeded: Bool { exitCode == 0 }
}

/// Runs a repo's setup script in a new worktree.
///
/// The script is text the user wrote in Kestrel, so it is the one place where we run a shell string
/// (`zsh -l -c`). It gets `PORT`, `WORKTREE` and `REPO_ROOT` in its environment.
public struct SetupScriptRunner: Sendable {
    public var shell: URL
    public var runner = ProcessRunner()

    public init(shell: URL = URL(fileURLWithPath: "/bin/zsh")) {
        self.shell = shell
    }

    public static func environment(worktree: URL, repoRoot: URL, port: Int?) -> [String: String] {
        var env = ProcessEnvironment.base()
        env["WORKTREE"] = worktree.path
        env["REPO_ROOT"] = repoRoot.path
        if let port { env["PORT"] = String(port) }
        return env
    }

    public func run(
        script: String,
        worktree: URL,
        repoRoot: URL,
        port: Int?,
        timeout: Duration = .seconds(1800),
        onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> SetupResult {
        let start = Date()
        let log = LogBuffer()
        let result = try await runner.run(
            shell, ["-l", "-c", script],
            cwd: worktree,
            environment: Self.environment(worktree: worktree, repoRoot: repoRoot, port: port),
            timeout: timeout,
            stopsChildren: true
        ) { _, line in
            log.append(line)
            onLine?(line)
        }
        var text = log.text
        if result.timedOut { text += (text.isEmpty ? "" : "\n") + localized("Gestopt na de time-out.") }
        return SetupResult(exitCode: result.exitCode, log: text, duration: Date().timeIntervalSince(start))
    }
}

/// Collects stdout and stderr lines in the order they arrive.
final class LogBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    func append(_ line: String) {
        lock.withLock { lines.append(line) }
    }

    var text: String {
        lock.withLock { lines.joined(separator: "\n") }
    }
}
