import Foundation
import Testing
@testable import KestrelCore

/// What sessions get of the user's shell (Besluiten, *Omgeving van sessies*), with a script as the shell.
@MainActor
@Suite struct ShellEnvironmentTests {
    let small = ["PATH": "/opt/homebrew/bin:/usr/bin", "HOME": "/Users/user", "LANG": "en_US.UTF-8"]

    /// A shell that sets `lines` in its own files and then runs the command it was given.
    func shell(_ lines: String, in dir: TempDir, timeout: Duration = TestTools.patience) throws -> LoginShell {
        let url = dir.url.appendingPathComponent("shell-\(UUID().uuidString)")
        let script = """
            #!/bin/sh
            [ "$1 $2 $3" = "-l -i -c" ] || exit 9
            \(lines)
            eval "$4"
            """
        try script.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return LoginShell(executable: url, timeout: timeout)
    }

    @Test func aSessionGetsWhatATerminalHas() async throws {
        let dir = try TempDir()
        let environment = ShellEnvironment(shell: try shell("""
            echo "Welkom terug"
            export PATH="/Users/user/.nvm/bin:$PATH"
            export TRACKER_TOKEN="een=twee
            drie"
            export ANTHROPIC_API_KEY=sk-test-not-real CLAUDE_CONFIG_DIR=/elsewhere CLAUDECODE=1
            """, in: dir), small: small)
        #expect(environment.state == .unread && environment.variables == small)

        let reading = environment.read()
        #expect(environment.state == .reading && environment.isFirstReading)
        await reading.value
        #expect(environment.state == .read && !environment.isFirstReading)
        // A value may have a newline and a `=`.
        #expect(environment.variables["TRACKER_TOKEN"] == "een=twee\ndrie")
        // The user's own folders first, Kestrel's after them, each once.
        #expect(environment.variables["PATH"] == "/Users/user/.nvm/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin")
        // Nothing of Claude itself, and nothing that belongs to that one shell.
        for key in ["ANTHROPIC_API_KEY", "CLAUDE_CONFIG_DIR", "CLAUDECODE", "TERM", "PWD", "SHLVL", "_"] {
            #expect(environment.variables[key] == nil, "\(key)")
        }
        // *Opnieuw controleren* reads it again; meanwhile a session starts with what Kestrel has.
        let again = environment.read()
        #expect(!environment.isFirstReading && environment.variables["TRACKER_TOKEN"] != nil)
        await again.value
    }

    @Test func aShellThatFailsLeavesTheSmallSet() async throws {
        let dir = try TempDir()
        let failing = try [shell("exit 3", in: dir), shell("sleep 600", in: dir, timeout: .milliseconds(1300)), nil]
        for broken in failing {
            let environment = ShellEnvironment(shell: broken, small: small)
            let start = ContinuousClock.now
            await environment.read().value
            #expect(environment.state == .failed && environment.variables == small && !environment.isFirstReading)
            // Far below the 600 seconds, and far above what a slow CI runner takes.
            #expect(ContinuousClock.now - start < .seconds(300))
        }
    }

    /// Without `env -0`, on an older macOS.
    @Test func theOutputIsReadTolerantly() {
        let marker = LoginShell.command.split(separator: " ")[2].dropLast()
        #expect(LoginShell.parse("ruis\(marker)A=1\nPATH=/bin\nNOTE=een\ntwee = drie\nZ=\n\(marker)") == [
            "A": "1", "PATH": "/bin", "NOTE": "een\ntwee = drie", "Z": "",
        ])
        #expect(LoginShell.parse("\(marker)PATH=/bin\0=x\0los\0B=a=b\0\(marker)uit") == ["PATH": "/bin", "B": "a=b"])
        for text in ["", "PATH=/bin", "\(marker)PATH=/bin", "\(marker)\(marker)", "\(marker)A=1\0\(marker)"] {
            #expect(LoginShell.parse(text) == nil, "\(text)")
        }
    }

    @Test func theUsersOwnShellIsFound() throws {
        #expect(LoginShell.ofUser(["SHELL": "/bin/bash"])?.executable.path == "/bin/bash")
        // Not a path, or not there: the shell of the account.
        for shell in ["zsh", "/nonexistent/shell", ""] {
            let own = try #require(LoginShell.ofUser(["SHELL": shell]))
            #expect(own.executable.path != shell && FileManager.default.isExecutableFile(atPath: own.executable.path))
        }
    }

    /// *Gesprek samenvatten* reaches the process of a session.
    @Test func aSessionGetsTheCompactWindowOfTheSettings() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let id = try #require(h.manager.startSession(worktreeId: h.worktreeId, prompt: "Hallo", model: .haiku).id)
        try await h.wait("first turn") { h.status(id) == .idle }
        #expect(h.manager.runtime(id)?.process?.config.environment["CLAUDE_CODE_AUTO_COMPACT_WINDOW"] == "200000")
    }

    /// What starts while Kestrel still reads the shell waits for it, and then has its variables.
    @Test func sessionsWaitForTheFirstReading() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), maxParallel: 1, worktreeCount: 2)
        let go = h.dir.url.appendingPathComponent("go")
        let shell = ShellEnvironment(shell: try shell("""
            while [ ! -e '\(go.path)' ]; do sleep 0.05; done
            export TRACKER_TOKEN=uit-de-shell
            """, in: h.dir))
        h.manager = SessionManager(database: h.database, git: TestTools.gitService, configuration: h.configuration, shell: shell)
        h.manager.readShell()
        h.manager.restore()
        let first = try #require(h.manager.startSession(worktreeId: h.worktreeId, prompt: "Hallo", model: .haiku).id)
        // Past the slots, as the project chat starts.
        let second = try #require(h.manager.startSession(worktreeId: h.worktrees[1].id!, prompt: "Hallo", model: .haiku,
                                                         waitForSlot: false).id)
        #expect(h.status(first) == .queued && h.status(second) == .queued && h.launches.isEmpty)
        #expect(h.manager.queueReason(first) == nil)

        try Data().write(to: go)
        try await h.wait("both turns") { h.status(first) == .idle && h.status(second) == .idle }
        #expect(h.manager.runtime(second)?.process?.config.environment["TRACKER_TOKEN"] == "uit-de-shell")
        // The log names the arguments, never the environment.
        #expect(h.manager.runtime(second)?.log.entries.contains { "\($0)".contains("uit-de-shell") } == false)
    }

    /// *Instellingen › Koppelingen* asks with the same environment, and reads it again with *Opnieuw controleren*.
    @Test func theConnectionsUseItToo() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let folder = h.dir.url.appendingPathComponent("connections", isDirectory: true)
        let shell = ShellEnvironment(shell: try shell("export FAKE_CONNECTIONS='\(folder.path)'", in: h.dir))
        h.manager = SessionManager(database: h.database, git: TestTools.gitService, configuration: h.configuration, shell: shell)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let connections = Connections(sessions: h.manager, folder: folder) {
            Fixtures.directory.appendingPathComponent("fake-claude-connections")
        }
        await connections.checkAgain()
        // The fake only knows its connections by the variable that the shell exports.
        #expect(!connections.all.isEmpty && !connections.isShellUnread)

        let broken = ShellEnvironment(shell: nil)
        let other = SessionManager(database: h.database, git: TestTools.gitService, configuration: h.configuration, shell: broken)
        let without = Connections(sessions: other, folder: folder) { nil }
        #expect(!without.isShellUnread)
        await without.checkAgain()
        #expect(without.isShellUnread)
    }

    @Test func aProgramReadsItsInput() async throws {
        let text = String(repeating: "regel met tekst\n", count: 20_000)
        let result = try await ProcessRunner().run(URL(fileURLWithPath: "/bin/cat"), [], environment: [:], input: text)
        #expect(result.succeeded && result.stdout == text)
        // One that does not read it stops all the same, without taking the app along.
        let ignoring = try await ProcessRunner().run(URL(fileURLWithPath: "/usr/bin/true"), [], environment: [:], input: text)
        #expect(ignoring.exitCode == 0)
    }
}
