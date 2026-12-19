import Darwin
import Foundation
import Testing
@testable import KestrelCore

/// What a session leaves running when its `claude` process ends (Besluiten, *Achterblijvende processen*).
@Suite struct LeftoverProcessesTests {
    typealias Running = LeftoverProcesses.Running
    typealias Launch = LeftoverProcesses.Launch

    private func process(_ pid: pid_t, under parent: pid_t, _ name: String = "node") -> Running {
        Running(identity: .init(pid: pid, seconds: Int(pid), microseconds: 0), parent: parent, name: name)
    }

    private func launch(_ path: String = "/opt/homebrew/bin/node", session: String? = nil, app: Bool = false) -> Launch {
        Launch(path: path, showsEnvironment: true, sessionId: session, isApp: app)
    }

    private func hidden(_ path: String) -> Launch {
        Launch(path: path, showsEnvironment: false, sessionId: nil, isApp: false)
    }

    private func found(
        _ running: [Running], _ launches: [pid_t: Launch], remembered: Set<LeftoverProcesses.Identity> = [], own: pid_t = 999
    ) -> [pid_t] {
        LeftoverProcesses.leftovers(
            sessionIds: ["mine"], remembered: remembered, running: running, own: own, launch: { launches[$0] }
        ).map(\.pid)
    }

    @Test func detachedProcessesOfTheSessionGoWithWhatIsUnderThem() {
        let running = [process(10, under: 1), process(11, under: 10), process(12, under: 11), process(20, under: 1), process(30, under: 1)]
        // 12 cleaned its environment, but it is under the server of the session.
        let launches: [pid_t: Launch] = [10: launch(session: "mine"), 11: launch(session: "mine"), 12: launch(), 20: launch(session: "other"), 30: launch()]
        #expect(found(running, launches) == [10, 11, 12])
    }

    @Test func aProcessUnderALivingProgramIsNotALeftover() {
        // The same session resumed in a terminal: 40 is that terminal.
        let running = [process(40, under: 1, "iTerm2"), process(41, under: 40, "claude"), process(42, under: 41)]
        let launches: [pid_t: Launch] = [40: launch("/Applications/iTerm.app/Contents/MacOS/iTerm2"), 41: launch(session: "mine"), 42: launch(session: "mine")]
        #expect(found(running, launches) == [])
    }

    @Test func appsTheAgentOpenedStay() {
        let running = [process(50, under: 1, "Safari"), process(51, under: 50)]
        let launches: [pid_t: Launch] = [50: launch(session: "mine", app: true), 51: launch(session: "mine")]
        #expect(found(running, launches) == [])
    }

    @Test func aShellThatHidesItsEnvironmentIsFoundByWhatItStarted() {
        let running = [
            process(60, under: 1, "bash"), process(61, under: 60, "sh"), process(62, under: 61),
            process(70, under: 1, "bash"), process(71, under: 70),
            process(80, under: 1, "Terminal"), process(81, under: 80),
        ]
        let launches: [pid_t: Launch] = [
            60: hidden("/bin/bash"), 61: hidden("/bin/sh"), 62: launch(session: "mine"),
            70: hidden("/bin/bash"), 71: launch(session: "other"),
            // An app of macOS hides its environment too.
            80: hidden("/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"), 81: launch(session: "mine"),
        ]
        #expect(found(running, launches) == [60, 61, 62])
    }

    @Test func whatWasUnderClaudeGoesAlsoWithoutTheMarker() {
        // Chrome hides its environment. 91 has the id of a process that ended, but started later.
        let running = [process(90, under: 1, "Google Chrome"), process(92, under: 90, "Google Chrome Helper"), process(91, under: 1)]
        let ended = LeftoverProcesses.Identity(pid: 91, seconds: 1, microseconds: 0)
        let launches: [pid_t: Launch] = [90: hidden("/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"), 91: launch()]
        #expect(found(running, launches, remembered: [running[0].identity, ended]) == [90, 92])
    }

    @Test func neverKestrelItself() {
        // A trial Kestrel that an agent started, which manages the same session.
        let running = [process(10, under: 1), process(999, under: 10, "Kestrel"), process(100, under: 999)]
        let launches: [pid_t: Launch] = [10: launch(session: "mine"), 999: launch(session: "mine"), 100: launch(session: "mine")]
        #expect(found(running, launches) == [10])
        #expect(found([process(999, under: 1, "Kestrel")], launches) == [])
    }

    @Test func readsWhatMacOSGives() throws {
        func bytes(_ count: Int32, _ text: String) -> ArraySlice<UInt8> {
            (withUnsafeBytes(of: count) { Array($0) } + Array(text.utf8))[...]
        }
        // The path, filler, two arguments (one looks like a variable), the environment, and what macOS adds.
        let full = bytes(2, "/bin/x\0\0\0\0x\0KESTREL_SESSION_ID=argument\0HOME=/Users/user\0KESTREL_SESSION_ID=abc\0\0KESTREL_SESSION_ID=no\0")
        #expect(LeftoverProcesses.parse(full) == Launch(path: "/bin/x", showsEnvironment: true, sessionId: "abc", isApp: false))
        let app = bytes(1, "/bin/x\0\0x\0XPC_SERVICE_NAME=application.local.x\0KESTREL_SESSION_ID=abc\0")
        #expect(LeftoverProcesses.parse(app)?.isApp == true)
        #expect(LeftoverProcesses.parse(bytes(2, "/bin/sleep\0\0sleep\0005\0")) == hidden("/bin/sleep"))
        #expect(LeftoverProcesses.parse([1, 0]) == nil)
        #expect(LeftoverProcesses.parse(bytes(9, "/bin/x\0x")) == hidden("/bin/x"))
    }

    @Test func seesItsOwnProcess() throws {
        let own = try #require(LeftoverProcesses.running().first { $0.pid == getpid() })
        #expect(own.parent == getppid())
        #expect(LeftoverProcesses.launch(of: getpid())?.showsEnvironment == true)
    }
}

/// The same with real processes: a fake `claude` that starts one server and lets it go, and has one as a child.
@MainActor
@Suite struct SessionLeftoversTests {
    /// Both write their process id to `<name>.pid` and stay until they are stopped. macOS shows the environment of
    /// this one (Python of Xcode)…
    private func detachedServer(_ h: SessionHarness, ignoringSIGTERM: Bool) throws -> URL {
        let file = h.dir.url.appendingPathComponent("detached.pid").path
        return try program("detached", in: h, """
            #!/usr/bin/python3
            import os, signal, time
            \(ignoringSIGTERM ? "signal.signal(signal.SIGTERM, signal.SIG_IGN)" : "")
            with open("\(file).new", "w") as f: f.write(str(os.getpid()))
            os.rename("\(file).new", "\(file)")
            time.sleep(600)
            """)
    }

    /// … and hides that of this one, so only its place under `claude` tells whose it is. Not on a Mac without System
    /// Integrity Protection, such as a CI runner: there it shows every environment.
    private func childServer(_ h: SessionHarness) throws -> URL {
        let file = h.dir.url.appendingPathComponent("child.pid").path
        return try program("child", in: h, """
            #!/bin/bash
            printf %s $$ > "\(file).new" && mv "\(file).new" "\(file)"
            for i in {1..600}; do sleep 1; done
            """)
    }

    private func program(_ name: String, in h: SessionHarness, _ text: String) throws -> URL {
        let url = h.dir.url.appendingPathComponent(name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func pid(_ name: String, in h: SessionHarness) -> pid_t? {
        (try? String(contentsOf: h.dir.url.appendingPathComponent("\(name).pid"), encoding: .utf8)).flatMap { pid_t($0) }
    }

    private func runs(_ pid: pid_t) -> Bool { LeftoverProcesses.running().contains { $0.pid == pid } }

    /// A session whose process started the servers and finished its first turn.
    private func start(
        idleTimeout: Duration = .seconds(600), ignoringSIGTERM: Bool = false
    ) async throws -> (h: SessionHarness, id: Int64, detached: pid_t, child: pid_t) {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), idleTimeout: idleTimeout)
        h.configuration.extraEnvironment["FAKE_CLAUDE_DETACH"] = try detachedServer(h, ignoringSIGTERM: ignoringSIGTERM).path
        h.configuration.extraEnvironment["FAKE_CLAUDE_CHILD"] = try childServer(h).path
        h.configuration.leftoverGrace = ignoringSIGTERM ? .milliseconds(300) : TestTools.patience
        h.restart()
        h.manager.reload()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("servers") { pid("detached", in: h) != nil && pid("child", in: h) != nil }
        return (h, id, try #require(pid("detached", in: h)), try #require(pid("child", in: h)))
    }

    @Test func stopTakesWhatTheSessionLeftRunning() async throws {
        let (h, id, detached, child) = try await start()
        try await h.wait("turn") { h.status(id) == .idle }
        #expect(runs(detached) && runs(child))
        h.manager.stop(id)
        #expect(h.manager.isStopping(id))
        try await h.wait("stopped") { !h.manager.isStopping(id) }
        #expect(!runs(detached) && !runs(child))
        let log = h.manager.runtime(id)?.log.entries.map(\.summary) ?? []
        let line = log.first { $0.hasPrefix("achtergebleven processen gestopt: ") }
        // Two names; not the `sleep` under the second.
        #expect(line?.split(separator: ",").count == 2 && line?.contains("sleep") == false, "\(line ?? "no line")")
        await h.manager.shutdown()
    }

    @Test func whatIgnoresSIGTERMIsKilled() async throws {
        let (h, id, detached, _) = try await start(ignoringSIGTERM: true)
        h.manager.archive(id)
        try await h.wait("killed") { !h.manager.isStopping(id) && !runs(detached) }
        await h.manager.shutdown()
    }

    @Test func aQuietSessionKeepsItsServerUntilItIsDone() async throws {
        let (h, id, detached, child) = try await start(idleTimeout: .milliseconds(200))
        try await h.wait("idle process stopped") { h.manager.runtime(id)?.hasProcess == false }
        #expect(!h.manager.isStopping(id))
        #expect(runs(detached) && runs(child))
        h.manager.archive(id)
        try await h.wait("cleaned up") { !h.manager.isStopping(id) }
        #expect(!runs(detached) && !runs(child))
        await h.manager.shutdown()
    }

    @Test(arguments: [false, true])
    func quittingTakesLeftoversOfQuietSessions(afterRestart: Bool) async throws {
        let (h, id, detached, child) = try await start(idleTimeout: .milliseconds(200))
        try await h.wait("idle process stopped") { h.manager.runtime(id)?.hasProcess == false }
        if afterRestart {
            h.restart()
            h.manager.reload()
        }
        // Another run of the app knows only the marker, not what was under `claude`.
        let stays = try afterRestart && !#require(LeftoverProcesses.launch(of: child)).showsEnvironment
        await h.manager.shutdown()
        #expect(!runs(detached))
        #expect(runs(child) == stays)
        if stays { kill(child, SIGKILL) }
    }
}
