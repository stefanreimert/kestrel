import Foundation

struct ConnectionError: Error, LocalizedError, Sendable, Equatable {
    var message: String
    var errorDescription: String? { message }
}

/// Where a `ConnectionProcess` starts, and what counts for it there, as for a session in that folder.
struct ConnectionPlace: Sendable, Equatable {
    var folder: URL
    var trusted: Bool
    /// Without trust: the local settings are the user's own (`TrustScanner.localSettings`).
    var localSettings: Bool
}

/// A `claude` process without a conversation, for what Claude Code knows about the connections: it only answers control
/// requests, so it costs no tokens (NOTES, "Koppelingen: stand en inloggen"). It stays until `stop`: the CLI itself
/// waits in it for the browser to come back from a login.
@MainActor
final class ConnectionProcess {
    let config: LaunchConfig
    private let process: ClaudeProcess
    private var answers: [String: CheckedContinuation<JSONValue, any Error>] = [:]
    private let marker: String
    private let leftoverGrace: Duration

    /// `place`: a folder of a repo, for the connections of a session there, or one of Kestrel's own for the user's
    /// connections. `shell`: the environment of the user's shell, which a session has too.
    init(claude: URL, place: ConnectionPlace, shell: [String: String] = ProcessEnvironment.base(), environment: [String: String] = [:],
         leftoverGrace: Duration = .seconds(3)) {
        marker = UUID().uuidString.lowercased()
        self.leftoverGrace = leftoverGrace
        var config = LaunchConfig.make(
            claude: claude, worktree: place.folder,
            options: .init(sessionId: marker, resume: false, model: .haiku, mode: .default, trusted: place.trusted,
                           localSettings: place.localSettings), baseEnvironment: shell)
        config.environment.merge(environment) { _, new in new }
        self.config = config
        process = ClaudeProcess(config: config)
    }

    func start() async throws {
        try process.start()
        Task { [process] in
            for await output in process.output { self.receive(output) }
        }
        _ = try await request(["subtype": "initialize"], timeout: .seconds(30))
    }

    /// Sends one control request and gives the `response` of its answer.
    @discardableResult
    func request(_ request: JSONValue, timeout: Duration = .seconds(30)) async throws -> JSONValue {
        let id = "connections-\(UUID().uuidString.prefix(8))"
        return try await withCheckedThrowingContinuation { continuation in
            answers[id] = continuation
            do {
                try process.write(StdinMessage.control(id, request))
            } catch {
                finish(id, .failure(error))
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.finish(id, .failure(ConnectionError(message: localized("Claude Code gaf geen antwoord."))))
            }
        }
    }

    /// The connections as they are now; waits a while for those that are still connecting.
    func connections(settleWithin limit: Duration = .seconds(15), every interval: Duration = .milliseconds(500)) async throws -> [Connection] {
        let deadline = ContinuousClock.now + limit
        while true {
            let list = Connection.list(try await request(["subtype": "mcp_status"]))
            guard list.contains(where: { $0.status == .pending }), ContinuousClock.now < deadline else { return list }
            try await Task.sleep(for: interval)
        }
    }

    /// Ends the process and what its MCP servers left running.
    func stop() {
        for id in Array(answers.keys) { finish(id, .failure(CancellationError())) }
        guard process.isRunning else { return }
        let descendants = LeftoverProcesses.descendants(of: process.processIdentifier)
        process.stop(grace: .seconds(5))
        Task { [process, marker, leftoverGrace] in
            let deadline = ContinuousClock.now + .seconds(8)
            while process.isRunning, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(100)) }
            await LeftoverProcesses(grace: leftoverGrace).stop(sessionIds: [marker], remembered: descendants)
        }
    }

    private func receive(_ output: ClaudeProcess.Output) {
        switch output {
        case .stdout(let line):
            guard let response = JSONValue.parse(line)?["response"], let id = response["request_id"]?.string else { return }
            if response["subtype"]?.string == "success" {
                finish(id, .success(response["response"] ?? [:]))
            } else {
                finish(id, .failure(ConnectionError(message: response["error"]?.string ?? localized("onbekende fout"))))
            }
        case .stderr: break
        case .exited:
            for id in Array(answers.keys) {
                finish(id, .failure(ConnectionError(message: localized("Claude Code stopte voordat het antwoord gaf."))))
            }
        }
    }

    private func finish(_ id: String, _ result: Result<JSONValue, any Error>) {
        answers.removeValue(forKey: id)?.resume(with: result)
    }
}
