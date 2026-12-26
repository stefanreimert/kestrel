import Foundation
import Testing
@testable import KestrelCore

@Suite struct ProcessRunnerTests {
    let sh = URL(fileURLWithPath: "/bin/sh")

    @Test func collectsOutputAndExitCode() async throws {
        let result = try await ProcessRunner().run(
            sh, ["-c", "echo een; echo twee >&2; exit 3"], environment: ProcessEnvironment.base())
        #expect(result.exitCode == 3)
        #expect(result.stdout == "een\n")
        #expect(result.stderr == "twee\n")
        #expect(!result.succeeded)
    }

    @Test func argumentsAreNotInterpretedByAShell() async throws {
        let result = try await ProcessRunner().run(
            URL(fileURLWithPath: "/bin/echo"), ["$HOME; rm -rf /tmp/nothing"], environment: ProcessEnvironment.base())
        #expect(result.stdout == "$HOME; rm -rf /tmp/nothing\n")
    }

    @Test func streamsLinesInOrder() async throws {
        let lines = LineCollector()
        _ = try await ProcessRunner().run(
            sh, ["-c", "printf 'a\\nb\\n'; printf 'c'"], environment: ProcessEnvironment.base()
        ) { channel, line in
            if channel == .stdout { lines.add(line) }
        }
        #expect(lines.all == ["a", "b", "c"])
    }

    @Test func timeoutInterrupts() async throws {
        let start = Date()
        let result = try await ProcessRunner().run(
            sh, ["-c", "sleep 120"], environment: ProcessEnvironment.base(), timeout: .milliseconds(300))
        #expect(result.timedOut)
        // Far below the 120 seconds, and far above what a slow CI runner takes.
        #expect(Date().timeIntervalSince(start) < 60)
    }

    /// On a busy Mac the reading can lag behind. What the program wrote before it ended has to come along all the same:
    /// Kestrel stopped half a second after the end, and gave back a part as if it were everything.
    @Test func allOutputComesAlongWhenReadingLagsBehind() async throws {
        let lines = LineCollector()
        let result = try await ProcessRunner().run(sh, ["-c", "echo een; sleep 0.2; echo twee"], environment: ProcessEnvironment.base()) { _, line in
            // Longer than the program and the half second after it.
            if line == "een" { Thread.sleep(forTimeInterval: 1.5) }
            lines.add(line)
        }
        #expect(result.succeeded && result.stdout == "een\ntwee\n" && lines.all == ["een", "twee"])
    }

    /// What is in a pipe is read to the end, also when a program still holds it.
    @Test func aPipeIsReadUntilItIsEmpty() throws {
        let pipe = Pipe()
        let lines = LineCollector()
        let reader = PipeReader(pipe) { lines.add(String(decoding: $0, as: UTF8.self)) } onEnd: { lines.add("end") }
        let text = String(repeating: "regel\n", count: 2_000)
        try pipe.fileHandleForWriting.write(contentsOf: Data(text.utf8))
        reader.finish()
        #expect(lines.all.joined() == text)
        try pipe.fileHandleForWriting.write(contentsOf: Data("meer".utf8))
        try pipe.fileHandleForWriting.close()
        // A program that another test starts at this moment holds a copy of the pipe until it runs, so the end can
        // come a moment after the closing. Far above what that takes, also on a slow CI runner.
        let deadline = Date().addingTimeInterval(30)
        repeat {
            reader.finish()
            if lines.all.last != "end" { usleep(1_000) }
        } while lines.all.last != "end" && Date() < deadline
        reader.finish()
        #expect(lines.all.joined() == text + "meerend")
    }

    @Test func backgroundChildHoldingThePipeDoesNotBlock() async throws {
        let start = Date()
        let result = try await ProcessRunner().run(
            sh, ["-c", "sleep 120 & echo $!"], environment: ProcessEnvironment.base())
        // Far below the 120 seconds, and far above what a slow CI runner takes. Any later and the child may be gone.
        try #require(Date().timeIntervalSince(start) < 60)
        let child = try #require(pid_t(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(kill(child, SIGKILL) == 0, "the child should still hold the pipe")
    }

    /// A finished run lets go of its pipes, also when its timeout is still far away. It kept them until then, two file
    /// descriptors per `git` call, until the app ran out ("Bad file descriptor"). The timer that held them holds
    /// `onLine` as well, so what that captures shows whether the timer is gone, without counting the open files of
    /// the tests that run at the same time.
    @Test func aFinishedRunDoesNotKeepItsPipesUntilTheTimeout() async throws {
        final class Token: Sendable {}
        weak var held: Token?
        do {
            let token = Token()
            held = token
            let result = try await ProcessRunner().run(
                URL(fileURLWithPath: "/usr/bin/true"), [], environment: [:], timeout: .seconds(600)
            ) { _, _ in withExtendedLifetime(token) {} }
            #expect(result.succeeded)
        }
        let deadline = ContinuousClock.now + .seconds(20)
        while held != nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(held == nil)
    }

    @Test func missingExecutableThrows() async throws {
        await #expect(throws: (any Error).self) {
            _ = try await ProcessRunner().run(URL(fileURLWithPath: "/nonexistent/tool"), [], environment: [:])
        }
    }

    @Test func environmentIsCleanAndHasHomebrew() {
        let env = ProcessEnvironment.base(from: [
            "HOME": "/Users/x", "ANTHROPIC_API_KEY": "secret", "CLAUDECODE": "1",
            "CLAUDE_CODE_SIMPLE": "1", "PATH": "/usr/bin",
        ])
        #expect(env["HOME"] == "/Users/x")
        #expect(env["ANTHROPIC_API_KEY"] == nil)
        #expect(env["CLAUDECODE"] == nil)
        #expect(env["CLAUDE_CODE_SIMPLE"] == nil)
        #expect(env["PATH"]?.hasPrefix("/opt/homebrew/bin:") == true)
        #expect(env["LANG"] != nil)
    }

    @Test func toolLocatorFindsGitAndHonoursOverride() {
        #expect(ToolLocator.standard.locate("git") != nil)
        #expect(ToolLocator.standard.locate("definitely-not-a-tool-xyz") == nil)
        #expect(ToolLocator.standard.locate("git", override: "/bin/sh")?.path == "/bin/sh")
        #expect(ToolLocator.standard.locate("git", override: "/nonexistent") == nil)
    }
}

final class LineCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

@Suite struct PortAllocatorTests {
    @Test func skipsTakenAndBusyPorts() {
        let allocator = PortAllocator(isFree: { $0 != 3002 })
        #expect(allocator.allocate(in: 3001...3005, taken: [3001]) == 3003)
        #expect(allocator.allocate(in: 3001...3002, taken: [3001]) == nil)
    }

    @Test func detectsAPortInUse() throws {
        // Hold a port, then ask whether it is free.
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: INADDR_ANY)
        _ = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) } }
        let port = Int(UInt16(bigEndian: addr.sin_port))
        #expect(!PortAllocator.canBind(port))
    }

    @Test func suggestsNonOverlappingRanges() {
        #expect(PortAllocator.suggestRange(existing: []) == 3001...3010)
        #expect(PortAllocator.suggestRange(existing: [3001...3010]) == 3011...3020)
        #expect(PortAllocator.suggestRange(existing: [3001...3010, 3015...3016]) == 3021...3030)
    }
}

@Suite struct SetupScriptRunnerTests {
    @Test func runsInWorktreeWithEnvironment() async throws {
        let dir = try TempDir()
        let result = try await SetupScriptRunner().run(
            script: "echo \"$PORT $WORKTREE $REPO_ROOT\"; pwd; echo fout >&2",
            worktree: dir.url, repoRoot: URL(fileURLWithPath: "/tmp/repo"), port: 3005)
        #expect(result.succeeded)
        let lines = result.log.split(separator: "\n").map(String.init)
        #expect(lines.contains("3005 \(dir.url.path) /tmp/repo"))
        #expect(lines.contains(dir.url.path))
        #expect(lines.contains("fout"))
    }

    @Test func reportsFailure() async throws {
        let dir = try TempDir()
        let result = try await SetupScriptRunner().run(script: "echo bezig; exit 7", worktree: dir.url, repoRoot: dir.url, port: nil)
        #expect(result.exitCode == 7)
        #expect(result.log.contains("bezig"))
    }
}

@Suite struct GhServiceTests {
    @Test func decodesRepoListNewestFirst() throws {
        let json = """
        [{"nameWithOwner":"me/old","description":"","isPrivate":false,"updatedAt":"2026-01-01T10:00:00Z"},
         {"nameWithOwner":"me/new","description":null,"isPrivate":true,"updatedAt":"2026-11-30T10:00:00Z"}]
        """
        let repos = try GhService.decodeRepos(Data(json.utf8))
        #expect(repos.map(\.nameWithOwner) == ["me/new", "me/old"])
        #expect(repos[0].name == "new")
        #expect(repos[0].isPrivate)
    }
}
