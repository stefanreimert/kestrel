import Foundation
import Testing
@testable import KestrelCore

/// *Code opruimen* (PLAN, fase 6 herzien, taak 8): `/simplify`, `/code-review` and the fix, each after the `result`
/// of the one before, with the fake `claude`.
@MainActor
@Suite struct CodeCleanupTests {
    static func result(_ text: String, terminal: Bool = true) -> String {
        let reason = terminal ? #","terminal_reason":"completed""# : ""
        let escaped = text.replacingOccurrences(of: "\n", with: "\\n")
        return #"{"type":"result","subtype":"success","is_error":false,"num_turns":1,"result":"\#(escaped)"\#(reason),"usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0}"#
    }

    func harness(delay: String? = nil) async throws -> SessionHarness {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"),
                                         environment: delay.map { ["FAKE_CLAUDE_DELAY": $0] } ?? [:])
        let fixture = try h.fixture("cleanup.jsonl", [
            #"{"type":"system","subtype":"init","session_id":"x","model":"claude-haiku-5-5"}"#,
            Self.result("Gebouwd."),
            Self.result("2 dingen verbeterd\nDubbele code in toCsv samengevoegd."),
            // /code-review: a forked command, no terminal_reason.
            Self.result("Geen bevindingen.", terminal: false),
            Self.result("Er was niets op te lossen; de tests zijn groen."),
        ])
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.restart()
        h.manager.reload()
        return h
    }

    @Test func runsTheThreeStepsOneAfterTheOther() async throws {
        let h = try await harness()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku).id!
        try await h.wait("first turn") { h.status(id) == .idle && h.manager.runtime(id)?.isWorking == false }

        let cleanup = CodeCleanup(sessionId: id)
        let ok = await cleanup.run(sessions: h.manager, base: nil)
        #expect(ok && cleanup.succeeded && !cleanup.isRunning)
        #expect(cleanup.states[.simplify]?.summary == "2 dingen verbeterd")
        #expect(cleanup.states[.review] == .done("Geen bevindingen."))
        #expect(cleanup.states[.fix]?.summary == "Er was niets op te lossen; de tests zijn groen.")

        let sent = h.sentLines.filter { !$0.contains(#""type":"control_request""#) && !$0.contains(#""type":"control_response""#) }
        #expect(sent.count == 4)
        #expect(sent[1].contains(#""text":"/simplify""#))
        #expect(sent[2].contains(#""text":"/code-review""#))
        #expect(sent[3].contains("Los de bevindingen van /code-review op"))
        await h.manager.shutdown()
    }

    @Test func stopsWhenClaudeIsStillBusy() async throws {
        let h = try await harness(delay: "0.3")
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku).id!
        try await h.wait("working") { h.manager.runtime(id)?.isWorking == true }

        let cleanup = CodeCleanup(sessionId: id)
        #expect(await cleanup.run(sessions: h.manager, base: nil) == false)
        #expect(cleanup.states[.simplify] == .failed("Claude was nog bezig of het duurde te lang."))
        #expect(cleanup.states[.review] == nil && !cleanup.succeeded)
        await h.manager.shutdown()
    }

    @Test func namesABaseThatIsNotTheDefaultBranch() throws {
        var worktree = Worktree(repoId: 1, path: "/tmp/x", branch: "kestrel/x", baseBranch: "origin/main", port: nil)
        #expect(CodeCleanup.base(of: worktree, defaultBranch: "main") == nil)
        worktree.baseBranch = "release"
        #expect(CodeCleanup.base(of: worktree, defaultBranch: "main") == "release")

        let plain = CodeCleanup.messages(base: nil)
        #expect(plain[.simplify] == "/simplify" && plain[.review] == "/code-review")
        #expect(plain[.fix]?.contains("release") == false)
        let other = CodeCleanup.messages(base: "release")
        #expect(other[.simplify] == "/simplify Vergelijk met release: git diff release...HEAD.")
        #expect(other[.review] == "/code-review")
        #expect(other[.fix]?.contains("Mijn branch begint bij release") == true)
    }
}
