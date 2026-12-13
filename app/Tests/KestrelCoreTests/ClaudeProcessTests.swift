import Foundation
import Testing
@testable import KestrelCore

/// Gathers everything a `ClaudeProcess` emits, so tests can wait for a condition.
final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [ClaudeProcess.Output] = []

    init(_ process: ClaudeProcess) {
        Task {
            for await item in process.output { self.lock.withLock { self.items.append(item) } }
        }
    }

    var all: [ClaudeProcess.Output] { lock.withLock { items } }

    var events: [StreamEvent] {
        all.compactMap { if case .stdout(let line) = $0 { StreamEvent.decode(line).event } else { nil } }
    }

    var results: [ResultInfo] { events.compactMap { if case .result(let r) = $0 { r } else { nil } } }

    var exitCode: Int32? {
        all.lazy.compactMap { if case .exited(let code) = $0 { code } else { nil } }.first
    }

    func wait(_ timeout: Duration = TestTools.patience, until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else { throw TestError("timed out; got \(all)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

@Suite struct ClaudeProcessTests {
    let dir: TempDir
    let log: URL

    init() throws {
        dir = try TempDir()
        log = dir.url.appendingPathComponent("fake.log")
    }

    func launch(_ fixture: String, extra: [String: String] = [:], resume: Bool = false) throws -> (ClaudeProcess, OutputCollector) {
        var config = LaunchConfig.make(
            claude: Fixtures.fakeClaude, worktree: dir.url,
            options: .init(sessionId: "s-1", resume: resume, model: .haiku, mode: .acceptEdits, trusted: true))
        config.environment["FAKE_CLAUDE_FIXTURE"] = Fixtures.cli(fixture).path
        config.environment["FAKE_CLAUDE_LOG"] = log.path
        config.environment.merge(extra) { _, new in new }
        let process = ClaudeProcess(config: config)
        let collector = OutputCollector(process)
        try process.start()
        return (process, collector)
    }

    func logLines() throws -> [String] {
        try String(contentsOf: log, encoding: .utf8).split(separator: "\n").map(String.init)
    }

    @Test func twoTurnsOnOneProcess() async throws {
        let (process, out) = try launch("basic-two-turns.jsonl")
        try process.write(StdinMessage.user("zeg hallo"))
        try await out.wait { out.results.count == 1 }
        #expect(process.isRunning)
        try process.write(StdinMessage.user("en nu?"))
        try await out.wait { out.results.count == 2 }
        process.closeStdin()
        try await out.wait { out.exitCode != nil }
        #expect(out.exitCode == 0)
        guard case .exited = out.all.last else {
            Issue.record("exited is not the last element")
            return
        }

        let lines = try logLines()
        #expect(lines.first?.hasPrefix("ARGS -p --input-format stream-json") == true)
        #expect(lines.first?.contains("--session-id s-1") == true)
        #expect(lines.filter { $0.hasPrefix("IN ") }.count == 2)
        #expect(lines[1].contains("zeg hallo"))
    }

    @Test func interruptGetsAControlResponse() async throws {
        let (process, out) = try launch("basic-two-turns.jsonl")
        try process.write(StdinMessage.user("hoi"))
        try await out.wait { out.results.count == 1 }
        try process.write(StdinMessage.interrupt("int-7"))
        try await out.wait { out.events.contains(.controlResponse(requestId: "int-7", success: true, error: nil)) }
        #expect(process.isRunning)
        process.stop()
        try await out.wait { out.exitCode != nil }
    }

    @Test func stopDuringATurnUsesSIGINT() async throws {
        // The fake waits at the permission request until it gets an answer, so the turn cannot end before the stop,
        // however slow the machine is.
        let (process, out) = try launch("permission-stdio.jsonl")
        try process.write(StdinMessage.user("lang verhaal"))
        try await out.wait {
            out.events.contains { if case .controlRequest(_, "can_use_tool", _) = $0 { true } else { false } }
        }
        let start = ContinuousClock.now
        process.stop(grace: .seconds(30))
        try await out.wait { out.exitCode != nil }
        // The fake exits 0 on SIGINT, like the real CLI; SIGKILL would give no exit code 0 and take 30 s.
        #expect(out.exitCode == 0)
        #expect(ContinuousClock.now - start < .seconds(5))
        #expect(out.results.isEmpty)
        #expect(throws: ClaudeProcessError.self) { try process.write(StdinMessage.user("nog één")) }
    }

    @Test func unexpectedExitAndStderr() async throws {
        let (process, out) = try launch("resume.jsonl", extra: ["FAKE_CLAUDE_EXIT": "1", "FAKE_CLAUDE_STDERR": "Invalid API key"])
        try process.write(StdinMessage.user("een"))
        try await out.wait { out.results.count == 1 }
        // The fixture has one turn; a second message makes the fake run out and fail.
        try process.write(StdinMessage.user("twee"))
        try await out.wait { out.exitCode != nil }
        #expect(out.exitCode == 1)
        #expect(out.all.contains(.stderr("Invalid API key")))
    }

    @Test func resumeIsPassedToTheCLI() async throws {
        let (process, out) = try launch("resume.jsonl", resume: true)
        try process.write(StdinMessage.user("verder"))
        try await out.wait { out.results.count == 1 }
        process.closeStdin()
        try await out.wait { out.exitCode != nil }
        let args = try #require(try logLines().first)
        #expect(args.contains("--resume s-1"))
        #expect(!args.contains("--session-id"))
    }

    @Test func missingExecutableThrows() {
        let config = LaunchConfig(executable: dir.url.appendingPathComponent("nope"), arguments: [],
                                  environment: [:], workingDirectory: dir.url)
        #expect(throws: (any Error).self) { try ClaudeProcess(config: config).start() }
    }
}
