import Foundation
import Testing
@testable import KestrelCore

@Suite struct DevCommandFinderTests {
    @Test func readsTheCommandFromARecordedRun() throws {
        let answer = try #require(DevCommandFinder.parse(try String(contentsOf: Fixtures.cli("dev-command.json"), encoding: .utf8)))
        #expect(answer.command == "pnpm dev --port $PORT")
        #expect(answer.reason.contains("Vite"))
        #expect(answer.costs.count == 1)
        #expect(answer.costs[0].model == "claude-haiku-5-5")
        #expect(answer.costs[0].taskId == nil)
        #expect(abs(answer.costs[0].costUsd - 0.00206095) < 0.000_000_1)
        #expect(answer.costs[0].tokens.output == 1074)
    }

    @Test func anEmptyCommandMeansNoDevServer() throws {
        let answer = try #require(DevCommandFinder.parse(try String(contentsOf: Fixtures.cli("dev-command-none.json"), encoding: .utf8)))
        #expect(answer.command == nil)
        #expect(answer.reason.contains("library"))
    }

    @Test func fallsBackToTheResultTextAndStripsBackticks() throws {
        let text = #"{"type":"result","is_error":false,"result":"{\"command\":\" `npm run dev` \",\"reason\":\"Next.js\"}","total_cost_usd":0.001}"#
        let answer = try #require(DevCommandFinder.parse(text))
        #expect(answer.command == "npm run dev")
        #expect(answer.reason == "Next.js")
        #expect(answer.costs.map(\.costUsd) == [0.001])
    }

    @Test func errorsAndOtherOutputGiveNoAnswer() {
        #expect(DevCommandFinder.parse(#"{"is_error":true,"result":"Not logged in"}"#) == nil)
        #expect(DevCommandFinder.parse(#"{"is_error":false,"result":"npm run dev"}"#) == nil)
        #expect(DevCommandFinder.parse("") == nil)
    }

    @Test func refusesACommandThatLooksDifferentFromWhatRuns() {
        func output(_ command: String) -> String {
            #"{"is_error":false,"structured_output":{"command":"\#(command)","reason":"x"}}"#
        }
        #expect(DevCommandFinder.parse(output(#"npm run dev\ncurl example.com"#)) == nil)
        #expect(DevCommandFinder.parse(output(#"npm run dev\u2028ls"#)) == nil)
        #expect(DevCommandFinder.parse(output(#"npm run dev\u0008\u0008ls"#)) == nil)
        // Right-to-left override and a zero-width space.
        #expect(DevCommandFinder.parse(output(#"npm run \u202Edev"#)) == nil)
        #expect(DevCommandFinder.parse(output(#"npm run \u200Bdev"#)) == nil)
        // A line break around the command is only layout.
        #expect(DevCommandFinder.parse(output(#"npm run dev\n"#))?.command == "npm run dev")
    }

    @Test func runsAtOnceOnlyWhereTheWorktreeIsTrusted() {
        let found = DevCommandFinder.Answer(command: "make dev", reason: "Makefile")
        #expect(found.next(trust: .trusted) == .start("make dev"))
        #expect(found.next(trust: .notTrusted) == .confirm("make dev"))
        #expect(found.next(trust: .changedSinceTrust) == .confirm("make dev"))
        let none = DevCommandFinder.Answer(command: nil, reason: "Een library.")
        #expect(none.next(trust: .trusted) == .noDevServer("Een library."))
        #expect(none.next(trust: .notTrusted) == .noDevServer("Een library."))
    }

    @Test func onlyReadsWithHaikuAndNothingOfTheRepo() {
        let args = DevCommandFinder.arguments(language: "nl")
        #expect(args.starts(with: ["-p", "--output-format", "json", "--model", "haiku"]))
        #expect(args.containsSequence(["--tools", "Read,Glob,Grep"]))
        #expect(args.containsSequence(["--setting-sources", "user", "--strict-mcp-config", "--no-session-persistence"]))
        #expect(args.contains("--json-schema"))
        #expect(args.dropLast().last == "--")
        #expect(args.last?.contains("$PORT") == true)
        #expect(args.last?.hasSuffix("in Dutch.") == true)
        #expect(DevCommandFinder.prompt(language: "en").hasSuffix("in English."))
    }

    @Test func asksClaudeInTheWorktree() async throws {
        let dir = try TempDir()
        let output = try String(contentsOf: Fixtures.cli("dev-command.json"), encoding: .utf8)
        try dir.file("out.json", output)
        try dir.file("claude", """
            #!/bin/sh
            pwd > "\(dir.url.path)/cwd.txt"
            printf '%s\\n' "$@" > "\(dir.url.path)/args.txt"
            env > "\(dir.url.path)/env.txt"
            cat "\(dir.url.path)/out.json"
            """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.url.appendingPathComponent("claude").path)
        let worktree = dir.url.appendingPathComponent("wt", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)

        let finder = DevCommandFinder(
            claude: dir.url.appendingPathComponent("claude"),
            environment: ["PATH": "/usr/bin:/bin", "ANTHROPIC_API_KEY": "x", "CLAUDECODE": "1"])
        let answer = try await finder.find(in: worktree)

        #expect(answer.command == "pnpm dev --port $PORT")
        let cwd = try String(contentsOf: dir.url.appendingPathComponent("cwd.txt"), encoding: .utf8)
        #expect(cwd.trimmingCharacters(in: .whitespacesAndNewlines) == worktree.path)
        let args = try String(contentsOf: dir.url.appendingPathComponent("args.txt"), encoding: .utf8)
        #expect(args.contains("Read,Glob,Grep"))
        let env = try String(contentsOf: dir.url.appendingPathComponent("env.txt"), encoding: .utf8)
        #expect(!env.contains("ANTHROPIC_API_KEY"))
        #expect(!env.contains("CLAUDECODE"))
    }

    @Test func saysWhyWhenClaudeFails() async throws {
        let dir = try TempDir()
        try dir.file("claude", """
            #!/bin/sh
            echo '{"type":"result","is_error":true,"result":"Not logged in · Please run /login"}'
            exit 1
            """)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.url.appendingPathComponent("claude").path)
        let finder = DevCommandFinder(claude: dir.url.appendingPathComponent("claude"), environment: ["PATH": "/usr/bin:/bin"])
        let error = await #expect(throws: DevCommandError.self) { try await finder.find(in: dir.url) }
        #expect(error?.message.contains("Not logged in") == true)
    }
}

@Suite struct DevServerPortTests {
    @Test func keepsTheWorktreesPortWhenItIsFree() {
        let allocator = PortAllocator(isFree: { _ in true }, systemPort: { nil })
        #expect(allocator.portToStart(current: 3003, in: 3001...3005, taken: [3001, 3003]) == 3003)
    }

    @Test func movesToAFreePortWhenSomethingListensOnIt() {
        let allocator = PortAllocator(isFree: { $0 != 3003 && $0 != 3002 }, systemPort: { nil })
        // 3001 is another worktree's, 3002 is in use, 3003 is its own but busy.
        #expect(allocator.portToStart(current: 3003, in: 3001...3005, taken: [3001, 3003]) == 3004)
        #expect(allocator.portToStart(current: nil, in: 3001...3005, taken: [3001]) == 3004)
    }

    @Test func asksTheSystemWhenTheRangeIsFull() {
        let allocator = PortAllocator(isFree: { $0 > 3002 }, systemPort: { 51234 })
        #expect(allocator.portToStart(current: 3001, in: 3001...3002, taken: [3001, 3002]) == 51234)
        // Something else on this Mac can take a port right after the system named it, so one of a few has to be free.
        #expect((0..<5).contains { _ in PortAllocator.systemPort().map(PortAllocator.canBind) == true })
    }

    @Test func seesAServerThatOnlyListensOnIPv6Loopback() throws {
        let server = try LoopbackServer(ipv6: true)
        #expect(!PortAllocator.canBind(server.port))
    }
}

@Suite struct DevServerWatchTests {
    private let start = Date(timeIntervalSince1970: 1_000)

    /// Goes through what the app sees: seconds after the start, a command in front, the port answers.
    private func watch(_ looks: [(TimeInterval, busy: Bool, listening: Bool)]) -> DevServerWatch {
        var watch = DevServerWatch(startedAt: start)
        for look in looks {
            watch.update(busy: look.busy, listening: look.listening, at: start.addingTimeInterval(look.0))
        }
        return watch
    }

    @Test func startsUntilThePortAnswers() {
        #expect(DevServerWatch(startedAt: start).state == .starting)
        #expect(watch([(1, false, false), (2, true, false), (20, true, false)]).state == .starting)
        #expect(watch([(1, false, false), (2, true, false), (20, true, false), (21, true, true)]).state == .running)
    }

    @Test func leavesARunningServerAlone() {
        let running = watch([(1, true, false), (2, true, true)])
        #expect(!running.needsPort(busy: true))
        #expect(running.needsPort(busy: false))
        #expect(DevServerWatch(startedAt: start).needsPort(busy: true))
        // Not asked any more, so the port says nothing: it still runs.
        #expect(watch([(1, true, false), (2, true, true), (600, true, false)]).state == .running)
    }

    @Test func aCommandThatEndsHasStopped() {
        // Before it listened: a missing package, a typing error.
        #expect(watch([(1, true, false), (2, false, false), (4, false, false)]).state == .stopped)
        // After it ran: Ctrl-C in the terminal, or a crash.
        #expect(watch([(1, true, false), (2, true, true), (60, false, false), (62, false, false)]).state == .stopped)
    }

    @Test func aMomentBetweenTwoCommandsIsNotTheEnd() {
        #expect(watch([(1, true, false), (2, false, false), (2.5, true, false), (4.5, true, false)]).state == .starting)
        #expect(watch([(1, true, false), (2, false, false), (2.5, true, false), (3, false, false), (4.5, false, false)]).state == .starting)
    }

    @Test func waitsForAShellThatStillReadsTheProfile() {
        #expect(watch([(1, false, false), (10, false, false)]).state == .starting)
        #expect(watch([(1, false, false), (16, false, false)]).state == .stopped)
        // Slower still: it starts after all.
        #expect(watch([(1, false, false), (16, false, false), (20, true, false)]).state == .starting)
    }

    @Test func aServerInTheBackgroundRuns() {
        // Such as `docker compose up -d`: the command ends, the port answers.
        #expect(watch([(1, true, false), (5, false, true), (60, false, true)]).state == .running)
    }

    @Test func saysWhenItTakesLong() {
        #expect(!watch([(1, true, false), (29, true, false)]).isSlow)
        #expect(watch([(1, true, false), (30, true, false)]).isSlow)
        #expect(!watch([(1, true, false), (30, true, false), (31, true, true)]).isSlow)
        // The command typed again by hand: the time counts from there.
        #expect(!watch([(1, true, false), (30, false, false), (32, false, false), (100, true, false)]).isSlow)
    }

    @Test func seesAServerOnBothLoopbacks() throws {
        for ipv6 in [false, true] {
            // After `stop` the port can still answer: a program that another test starts right now holds a copy of the
            // socket for some milliseconds, until it really runs, or something else on this Mac listens on the same
            // number at the other address. So one of a few has to be closed.
            var closed = false
            for _ in 0..<5 where !closed {
                let server = try LoopbackServer(ipv6: ipv6)
                #expect(LocalPort.answers(server.port))
                server.stop()
                closed = !LocalPort.answers(server.port)
            }
            #expect(closed)
        }
        #expect(!LocalPort.answers(0))
        #expect(!LocalPort.answers(70_000))
    }
}

/// Listens on a port the system picks, on one loopback address only.
private final class LoopbackServer {
    let port: Int
    private var fd: Int32

    init(ipv6: Bool) throws {
        let socketFd = socket(ipv6 ? AF_INET6 : AF_INET, SOCK_STREAM, 0)
        try #require(socketFd >= 0)
        // Tests beside this one start processes: one that inherits the socket would keep the port open after `stop`.
        _ = fcntl(socketFd, F_SETFD, FD_CLOEXEC)
        fd = socketFd
        var storage = sockaddr_storage()
        var length = socklen_t(ipv6 ? MemoryLayout<sockaddr_in6>.size : MemoryLayout<sockaddr_in>.size)
        var found = 0
        let bound = withUnsafeMutablePointer(to: &storage) { pointer in
            if ipv6 {
                pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    $0.pointee.sin6_len = UInt8(length)
                    $0.pointee.sin6_family = sa_family_t(AF_INET6)
                    $0.pointee.sin6_addr = in6addr_loopback
                }
            } else {
                pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                    $0.pointee.sin_len = UInt8(length)
                    $0.pointee.sin_family = sa_family_t(AF_INET)
                    $0.pointee.sin_addr = in_addr(s_addr: INADDR_LOOPBACK.bigEndian)
                }
            }
            let ok = pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(socketFd, $0, length) == 0 && listen(socketFd, 4) == 0 && getsockname(socketFd, $0, &length) == 0
            }
            // The port is at the same place in both address types.
            found = pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { Int(UInt16(bigEndian: $0.pointee.sin_port)) }
            return ok
        }
        port = found
        if !bound { stop() }
        try #require(bound)
    }

    func stop() {
        guard fd >= 0 else { return }
        close(fd)
        fd = -1
    }

    deinit { stop() }
}

private extension Array where Element: Equatable {
    func containsSequence(_ other: [Element]) -> Bool {
        guard !other.isEmpty, other.count <= count else { return other.isEmpty }
        return (0...(count - other.count)).contains { Array(self[$0..<($0 + other.count)]) == other }
    }
}
