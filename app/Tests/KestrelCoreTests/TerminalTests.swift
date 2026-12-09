import Foundation
import Testing
@testable import KestrelCore

@Suite struct ClaudeCommandTests {
    private func conversation() -> Conversation {
        var conversation = Conversation()
        let start = Date(timeIntervalSince1970: 1_000)
        func bash(_ id: String, _ command: String, description: String? = nil) -> StreamEvent {
            var input: [String: JSONValue] = ["command": .string(command)]
            if let description { input["description"] = .string(description) }
            return .assistant(blocks: [.toolUse(id: id, name: "Bash", input: .object(input))], usage: nil, parentToolUseId: nil, model: "m", messageId: nil)
        }
        func result(_ id: String, _ text: String, error: Bool = false) -> StreamEvent {
            .user(blocks: [.toolResult(toolUseId: id, content: text, isError: error)], isReplay: false, parentToolUseId: nil)
        }
        conversation.apply(bash("1", "npm install zod", description: "Install zod"), at: start)
        conversation.apply(result("1", "added 1 package"), at: start.addingTimeInterval(4))
        conversation.apply(.assistant(blocks: [.toolUse(id: "2", name: "Read", input: ["file_path": "a.ts"])], usage: nil, parentToolUseId: nil, model: "m", messageId: nil), at: start)
        conversation.apply(bash("3", "npx tsc --noEmit"), at: start.addingTimeInterval(10))
        conversation.apply(result("3", "error TS2322", error: true), at: start.addingTimeInterval(16))
        conversation.apply(bash("4", "npm test -- checkout\n# and more"), at: start.addingTimeInterval(20))
        conversation.apply(result("4", "1 failed"), at: start.addingTimeInterval(30))
        conversation.apply(bash("5", "npx tsc --noEmit"), at: start.addingTimeInterval(40))
        return conversation
    }

    @Test func listsBashCallsNewestFirst() {
        let commands = ClaudeCommand.list(from: conversation())
        #expect(commands.map(\.id) == ["5", "4", "3", "1"])
        #expect(commands[0].state == .running)
        #expect(commands[0].duration == nil)
        #expect(commands[1].title == "npm test -- checkout")
        #expect(commands[2].state == .failed)
        #expect(commands[2].duration == 6)
        #expect(commands[3].state == .succeeded)
        #expect(commands[3].description == "Install zod")
        #expect(commands[3].output == "added 1 package")
    }

    @Test func checksAreTestsBuildsAndLinters() {
        let checks = ClaudeCommand.checks(from: conversation())
        // The newest tsc run only; npm install is no check.
        #expect(checks.map(\.id) == ["5", "4"])
        #expect(ClaudeCommand.isCheck("swift test --package-path app"))
        #expect(ClaudeCommand.isCheck("npm run lint"))
        #expect(ClaudeCommand.isCheck("node --check app.js"))
        #expect(!ClaudeCommand.isCheck("git status"))
        #expect(!ClaudeCommand.isCheck("cat latest.txt"))
    }

    @Test func transcriptsHaveNoTimes() {
        let call = ToolCall(id: "x", name: "Bash", input: ["command": "ls"], result: "a")
        #expect(call.duration == nil)
    }
}

@Suite struct TerminalSupportTests {
    @Test func environment() {
        let worktree = Worktree(repoId: 1, path: "/tmp/wt/feat", branch: "feat", baseBranch: "main", port: 3004)
        let repo = Repo(name: "r", path: "/tmp/repo", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/wt", portRangeStart: 3000, portRangeEnd: 3010)
        let env = TerminalEnvironment.make(worktree: worktree, repo: repo, base: ["HOME": "/Users/x", "PATH": "/usr/bin"])
        #expect(env["PORT"] == "3004")
        #expect(env["WORKTREE"] == "/tmp/wt/feat")
        #expect(env["REPO_ROOT"] == "/tmp/repo")
        #expect(env["TERM"] == "xterm-256color")
        #expect(env["HOME"] == "/Users/x")
        #expect(TerminalEnvironment.shown(env).map(\.key) == ["PORT", "REPO_ROOT", "WORKTREE"])

        var noPort = worktree
        noPort.port = nil
        #expect(TerminalEnvironment.make(worktree: noPort, repo: nil, base: [:])["PORT"] == nil)
        #expect(TerminalEnvironment.shell(from: ["SHELL": "/bin/sh"]) == "/bin/sh")
        #expect(TerminalEnvironment.shell(from: ["SHELL": "fish"]) == "/bin/zsh")
        #expect(TerminalEnvironment.shell(from: [:]) == "/bin/zsh")
    }

    @Test func lastLines() {
        let text = (1...80).map { "regel \($0)   " }.joined(separator: "\n") + "\n\n   \n"
        let lines = TerminalShare.lastLines(of: text)
        #expect(lines.count == 50)
        #expect(lines.first == "regel 31")
        #expect(lines.last == "regel 80")
        #expect(TerminalShare.lastLines(of: "a\n\nb", count: 2) == ["", "b"])
    }

    @Test func messageForClaude() {
        #expect(TerminalShare.message(title: "zsh", text: "\n  \n") == nil)
        #expect(TerminalShare.message(title: "dev server · :3004", text: "GET / 200\nPOST /api 422\n") == """
        Output van de terminal ‘dev server · :3004’ in deze worktree (laatste 2 regels):

        ```
        GET / 200
        POST /api 422
        ```
        """)
        #expect(TerminalShare.message(title: "zsh", text: "```js\nx\n```")?.contains("````\n```js") == true)
    }
}

@Suite struct DirectoryWatcherTests {
    final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        func add(_ new: [String]) { lock.withLock { paths += new } }
        var all: [String] { lock.withLock { paths } }
    }

    @Test func reportsChangesButNotIgnoredFolders() async throws {
        let dir = try TempDir()
        try FileManager.default.createDirectory(at: dir.url.appendingPathComponent("node_modules"), withIntermediateDirectories: true)
        let box = Box()
        let watcher = DirectoryWatcher(paths: [dir.url.path], latency: 0.1) { box.add($0) }
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(300))

        try dir.file("node_modules/x/index.js", "x")
        try await Task.sleep(for: .milliseconds(800))
        #expect(box.all.isEmpty, "\(box.all)")

        try dir.file("src/app.ts", "let x = 1\n")
        let deadline = ContinuousClock.now + .seconds(10)
        while !box.all.contains(where: { $0.contains("/src") }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(box.all.contains { $0.hasSuffix("src/app.ts") || $0.hasSuffix("src") }, "\(box.all)")

        watcher.stop()
        let count = box.all.count
        try dir.file("after.txt", "x")
        try await Task.sleep(for: .milliseconds(500))
        #expect(box.all.count == count)
    }
}

@MainActor @Suite struct ReviewStoreTests {
    @Test func reviewedFilesAndComments() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let worktree = h.worktrees[0]
        try "a\nb\n".write(to: worktree.url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        let store = ReviewStore(worktreeId: h.worktreeId, database: h.database, service: ReviewService(git: TestTools.gitService))
        await store.refresh()
        #expect(store.error == nil)
        let file = try #require(store.files.first)
        #expect(file.path == "a.txt")
        #expect(store.reviewedCount == 0)

        store.setReviewed(file, true)
        #expect(store.isReviewed(file))
        #expect(store.reviewedCount == 1)

        // A changed file is no longer *Bekeken*.
        try "a\nb\nc\n".write(to: worktree.url.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        await store.refresh()
        #expect(store.reviewedCount == 0)

        let lines = try #require(store.files.first?.hunks.first?.lines)
        let comment = try #require(store.addComment(path: "a.txt", line: lines[1], text: "  Waarom b?  "))
        #expect(comment.line == 2)
        #expect(comment.side == .new)
        #expect(store.comments(for: "a.txt", line: lines[1]).map(\.text) == ["Waarom b?"])
        #expect(store.addComment(path: "a.txt", line: lines[0], text: "   ") == nil)
        store.updateComment(comment, text: "Waarom b hier?")
        #expect(store.comments.map(\.text) == ["Waarom b hier?"])

        // Sending needs a session that is not archived.
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku, mode: .acceptEdits).id!
        try await h.wait("idle") { h.manager.runtime(id)?.turnActive == false && h.status(id) != .running }
        #expect(store.send(to: id, sessions: h.manager))
        #expect(store.comments.isEmpty)
        try await h.wait("sent") { h.sentLines.count == 2 }
        #expect(h.sentLines[1].contains("Een opmerking bij de review van je wijzigingen"))
        #expect(!store.send(to: id, sessions: h.manager), "nothing left to send")

        let other = try #require(store.addComment(path: "a.txt", line: lines[0], text: "x"))
        store.deleteComment(other)
        #expect(store.comments.isEmpty)
        await h.manager.shutdown()
    }
}
