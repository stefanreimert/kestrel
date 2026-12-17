import Foundation
import Testing
@testable import KestrelCore

/// *Nalopen* (Besluiten, *Nalopen*): skills as messages to the agent, with the fake `claude`.
@MainActor
@Suite struct ReviewSkillsTests {
    static func result(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "\n", with: "\\n")
        return #"{"type":"result","subtype":"success","is_error":false,"num_turns":1,"result":"\#(escaped)","terminal_reason":"completed","usage":{"input_tokens":1,"output_tokens":1},"total_cost_usd":0}"#
    }

    /// `/code-review` as CLI 2.1.332 runs it: a `ReportFindings` call in the agent itself (NOTES).
    static let reportFindings = #"{"type":"assistant","message":{"model":"claude-haiku-5-5","id":"msg_rf","type":"message","role":"assistant","content":[{"type":"tool_use","id":"toolu_rf","name":"ReportFindings","input":{"level":"medium","findings":[{"file":"cart.py","line":3,"summary":"The discount is divided by 10, not 100.","short_summary":"Wrong divisor","severity":"important","failure_scenario":"10% off makes the total 0."},{"file":"cart.py","line":7,"summary":"Unused import.","severity":"nit"}]}}],"stop_reason":null,"usage":{"input_tokens":1,"output_tokens":1}},"parent_tool_use_id":null,"session_id":"x"}"#
    static let reportResult = #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"toolu_rf","content":"2 findings reported."}]},"parent_tool_use_id":null,"session_id":"x"}"#

    func harness(_ turns: [String], delay: String? = nil) async throws -> SessionHarness {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"),
                                         environment: delay.map { ["FAKE_CLAUDE_DELAY": $0] } ?? [:])
        let fixture = try h.fixture("review.jsonl", [
            #"{"type":"system","subtype":"init","session_id":"x","model":"claude-haiku-5-5","skills":["simplify","code-review","debug"],"slash_commands":["simplify","code-review","security-review"]}"#,
            Self.result("Gebouwd."),
        ] + turns)
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = fixture.path
        h.restart()
        h.manager.reload()
        return h
    }

    private func messages(_ h: SessionHarness) -> [String] {
        h.sentLines.filter { !$0.contains(#""type":"control_request""#) && !$0.contains(#""type":"control_response""#) }
    }

    @Test func codeReviewProposesAndYouChooseToFix() async throws {
        let h = try await harness([Self.reportFindings, Self.reportResult, Self.result("I reviewed the branch and reported two findings."),
                                   Self.result("Opgelost; de tests zijn groen.")])
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku).id!
        try await h.wait("first turn") { h.status(id) == .idle && h.manager.runtime(id)?.isWorking == false }
        #expect(h.manager.runtime(id)?.skills == ["simplify", "code-review", "debug"])
        #expect(h.manager.runtime(id)?.slashCommands.contains("security-review") == true)

        let skills = ReviewSkills(database: h.database, git: TestTools.gitService, sessions: h.manager, restDelay: .milliseconds(10))
        skills.start("code-review", worktreeId: h.worktreeId)
        try await h.wait("review") { skills.run("code-review", worktreeId: h.worktreeId)?.outcome != nil }

        let outcome = try #require(skills.run("code-review", worktreeId: h.worktreeId)?.outcome)
        #expect(outcome.summary == "2 bevindingen")
        #expect(outcome.findings?.first == ReviewSkills.Finding(
            id: 0, file: "cart.py", line: 3, summary: "The discount is divided by 10, not 100.", shortSummary: "Wrong divisor",
            severity: .important, failureScenario: "10% off makes the total 0."))
        #expect(outcome.findings?.last?.severity == .nit)
        #expect(outcome.findings?.last?.location == "cart.py:7")
        #expect(!outcome.isStale && !outcome.sentToClaude)
        #expect(messages(h)[1].contains(#""text":"/code-review medium""#))

        // Nothing changed: still current.
        await skills.refreshStaleness(worktreeId: h.worktreeId)
        #expect(skills.run("code-review", worktreeId: h.worktreeId)?.outcome?.isStale == false)

        skills.fix("code-review", worktreeId: h.worktreeId)
        #expect(skills.run("code-review", worktreeId: h.worktreeId)?.outcome?.sentToClaude == true)
        try await h.wait("fix sent") { messages(h).count == 3 }
        #expect(messages(h)[2].contains("Los de bevindingen van /code-review op die kloppen en draai de tests."))

        // The branch changes: the outcome is stale, nothing runs again.
        try "nieuw\n".write(to: h.worktrees[0].url.appendingPathComponent("nieuw.txt"), atomically: true, encoding: .utf8)
        await skills.refreshStaleness(worktreeId: h.worktreeId)
        #expect(skills.run("code-review", worktreeId: h.worktreeId)?.outcome?.isStale == true)
        #expect(messages(h).count == 3)
        await h.manager.shutdown()
    }

    @Test func waitsForTheEndOfTheTurn() async throws {
        let h = try await harness([Self.result("## 2 dingen vereenvoudigd\nDubbele code samengevoegd.")], delay: "0.3")
        let skills = ReviewSkills(database: h.database, git: TestTools.gitService, sessions: h.manager, restDelay: .milliseconds(10))
        h.manager.onTurnEnded = { skills.turnEnded(worktreeId: $0) }
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku).id!
        try await h.wait("working") { h.manager.runtime(id)?.isWorking == true }

        skills.start("simplify", worktreeId: h.worktreeId)
        #expect(skills.run("simplify", worktreeId: h.worktreeId)?.state == .waiting)
        // One at a time.
        skills.start("code-review", worktreeId: h.worktreeId)
        #expect(skills.run("code-review", worktreeId: h.worktreeId) == nil)
        #expect(skills.busySkill(worktreeId: h.worktreeId) == "simplify")

        try await h.wait("simplify") { skills.run("simplify", worktreeId: h.worktreeId)?.state.isBusy == false }
        let outcome = try #require(skills.run("simplify", worktreeId: h.worktreeId)?.outcome)
        #expect(outcome.summary == "2 dingen vereenvoudigd")
        #expect(outcome.findings == nil)
        #expect(messages(h)[1].contains(#""text":"/simplify""#))
        await h.manager.shutdown()
    }

    @Test func notAfterThisTurn() async throws {
        let h = try await harness([], delay: "0.3")
        let skills = ReviewSkills(database: h.database, git: TestTools.gitService, sessions: h.manager, restDelay: .milliseconds(10))
        h.manager.onTurnEnded = { skills.turnEnded(worktreeId: $0) }
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Bouw het", model: .haiku).id!
        try await h.wait("working") { h.manager.runtime(id)?.isWorking == true }
        skills.start("simplify", worktreeId: h.worktreeId)
        skills.cancel("simplify", worktreeId: h.worktreeId)
        #expect(skills.run("simplify", worktreeId: h.worktreeId) == nil)
        try await h.wait("first turn") { h.manager.runtime(id)?.isWorking == false }
        try await Task.sleep(for: .milliseconds(100))
        #expect(messages(h).count == 1)
        await h.manager.shutdown()
    }

    @Test func withoutASessionItSaysSo() async throws {
        let h = try await harness([])
        let skills = ReviewSkills(database: h.database, git: TestTools.gitService, sessions: h.manager)
        skills.start("simplify", worktreeId: h.worktreeId)
        #expect(skills.run("simplify", worktreeId: h.worktreeId)?.state == .failed("Deze agent heeft geen open sessie."))
        // A failed run does not block another.
        #expect(skills.busySkill(worktreeId: h.worktreeId) == nil)
    }

    @Test func messagesAndBase() {
        #expect(ReviewSkills.message(skill: "simplify") == "/simplify")
        #expect(ReviewSkills.message(skill: "simplify", base: "release") == "/simplify Vergelijk met release: git diff release...HEAD.")
        #expect(ReviewSkills.message(skill: "code-review") == "/code-review medium")
        #expect(ReviewSkills.message(skill: "code-review", depth: .high, base: "release") == "/code-review high")
        #expect(ReviewSkills.message(skill: "security-review") == "/security-review")
        #expect(!ReviewSkills.fixMessage(skill: "code-review").contains("Mijn branch"))
        #expect(ReviewSkills.fixMessage(skill: "code-review", base: "release").contains("Mijn branch begint bij release"))

        var worktree = Worktree(repoId: 1, path: "/tmp/x", branch: "feat/x", baseBranch: "origin/main", port: nil)
        #expect(ReviewSkills.base(of: worktree, defaultBranch: "main") == nil)
        worktree.baseBranch = "release"
        #expect(ReviewSkills.base(of: worktree, defaultBranch: "main") == "release")
    }

    @Test func moreSkillsAndTheRepoChoice() {
        #expect(ReviewSkills.more(skills: ["simplify", "code-review", "debug", "anthropic-skills:pdf"],
                                  slashCommands: ["security-review", "ultrareview", "code-review"],
                                  excluding: ["simplify", "code-review"])
                == ["anthropic-skills:pdf", "debug", "security-review"])

        var repo = Repo(name: "demo", path: "/tmp/demo", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/wt",
                        portRangeStart: 3000, portRangeEnd: 3010)
        #expect(repo.reviewSkillNames == ["simplify", "code-review"])
        repo.reviewSkills = "/code-review, rebuild  code-review"
        #expect(repo.reviewSkillNames == ["code-review", "rebuild"])
    }

    @Test func findingsOnlyFromTheLatestTurn() {
        let call = ToolCall(id: "t", name: "ReportFindings", input: ["findings": [["file": "a.swift", "summary": "x"]]])
        let items = [
            ConversationItem(id: 0, kind: .user("/code-review medium", images: [])),
            ConversationItem(id: 1, kind: .tool(call)),
            ConversationItem(id: 2, kind: .assistant("Klaar.")),
        ]
        #expect(ReviewSkills.findings(in: items)?.map(\.file) == ["a.swift"])
        #expect(ReviewSkills.findings(in: items + [ConversationItem(id: 3, kind: .user("Verder", images: []))]) == nil)
        #expect(ReviewSkills.summary(of: "## Klaar\nmeer", findings: nil) == "Klaar")
        #expect(ReviewSkills.summary(of: "x", findings: []) == "Geen bevindingen")
    }
}
