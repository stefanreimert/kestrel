import Foundation
import GRDB
import Testing
@testable import KestrelCore

@Suite struct CostLedgerTests {
    func result(_ usage: [String: (Double, TokenUsage)], total: Double? = nil, turn: TokenUsage = TokenUsage()) -> ResultInfo {
        ResultInfo(subtype: "success", isError: false, terminalReason: "completed", sessionId: "s", usage: turn,
                   numTurns: 1, durationMs: 10, totalCostUsd: total ?? usage.values.reduce(0) { $0 + $1.0 },
                   permissionDenials: 0, resultText: "ok", contextWindow: nil,
                   modelUsage: usage.mapValues { ModelTotals(costUsd: $0.0, tokens: $0.1) })
    }

    func message(_ id: String, model: String, parent: String? = nil, _ usage: TokenUsage) -> StreamEvent {
        .assistant(blocks: [.text("x")], usage: usage, parentToolUseId: parent, model: model, messageId: id)
    }

    @Test func aTurnCostsTheDifferenceWithTheTurnBefore() {
        var ledger = CostLedger()
        let first = ledger.settle(result(["claude-haiku-5-5": (0.00168119, TokenUsage(input: 2, output: 3, cacheRead: 13129, cacheCreation: 7741))]))
        #expect(first.map(\.costUsd) == [0.00168119])
        #expect(first.first?.taskId == nil)
        let second = ledger.settle(result(["claude-haiku-5-5": (0.00326333, TokenUsage(input: 4, output: 7, cacheRead: 26823, cacheCreation: 14956))]))
        #expect(abs(second.reduce(0) { $0 + $1.costUsd } - 0.00158214) < 1e-9)
        #expect(second.first?.tokens == TokenUsage(input: 2, output: 4, cacheRead: 13694, cacheCreation: 7215))
    }

    @Test func afterResumeTheSavedTotalsAreTheStart() {
        // The proof from NOTES: after --resume the CLI goes on from the session's totals.
        var ledger = CostLedger(baseline: ["claude-haiku-5-5": ModelTotals(costUsd: 0.00168119, tokens: TokenUsage(input: 2, output: 3))])
        let shares = ledger.settle(result(["claude-haiku-5-5": (0.00326333, TokenUsage(input: 4, output: 7))]))
        #expect(abs(shares.reduce(0) { $0 + $1.costUsd } - 0.00158214) < 1e-9)
        #expect(ledger.baseline?["claude-haiku-5-5"]?.costUsd == 0.00326333)
    }

    @Test func aSessionFromBeforeTheBaselineOnlyCountsWhatIsNew() {
        var ledger = CostLedger(alreadyCounted: 0.00168119)
        let shares = ledger.settle(result(["claude-haiku-5-5": (0.00326333, TokenUsage())]))
        #expect(abs(shares.reduce(0) { $0 + $1.costUsd } - 0.00158214) < 1e-9)
        // Counted more than the CLI says: nothing new.
        var over = CostLedger(alreadyCounted: 1)
        #expect(over.settle(result(["claude-haiku-5-5": (0.5, TokenUsage(output: 10))])).allSatisfy { $0.costUsd == 0 })
    }

    @Test func totalsThatGoDownStartAgain() {
        var ledger = CostLedger(baseline: ["claude-sonnet-5-5": ModelTotals(costUsd: 2)])
        #expect(ledger.settle(result(["claude-sonnet-5-5": (0.25, TokenUsage(output: 5))])).map(\.costUsd) == [0.25])
    }

    @Test func aModelsCostGoesToItsAgentsByWeightedTokens() {
        var ledger = CostLedger()
        // Main agent and one subagent on Sonnet, another subagent on Haiku; one message arrives twice.
        ledger.record(message("m1", model: "claude-sonnet-5-5", TokenUsage(output: 100)))
        ledger.record(message("m1", model: "claude-sonnet-5-5", TokenUsage(output: 100)))
        ledger.record(message("m2", model: "claude-sonnet-5-5", parent: "toolu_a", TokenUsage(output: 300)))
        ledger.record(message("m3", model: "claude-haiku-5-5", parent: "toolu_b", TokenUsage(input: 1000)))
        let shares = ledger.settle(result([
            "claude-sonnet-5-5": (1.0, TokenUsage(output: 400)),
            "claude-haiku-5-5": (0.1, TokenUsage(input: 1200)),
        ])) { ["toolu_a": "task-a", "toolu_b": "task-b"][$0] }

        let main = shares.first { $0.taskId == nil && $0.model == "claude-sonnet-5-5" }
        let a = shares.first { $0.taskId == "task-a" }
        let b = shares.first { $0.taskId == "task-b" }
        #expect(abs((main?.costUsd ?? 0) - 0.25) < 1e-9)
        #expect(abs((a?.costUsd ?? 0) - 0.75) < 1e-9)
        #expect(abs((b?.costUsd ?? 0) - 0.1) < 1e-9)
        // Haiku tokens nobody wrote down (the CLI's own call) count for the main agent, without cost.
        #expect(shares.first { $0.taskId == nil && $0.model == "claude-haiku-5-5" }?.tokens == TokenUsage(input: 200))
        #expect(abs(shares.reduce(0) { $0 + $1.costUsd } - 1.1) < 1e-9)
    }

    @Test func aSubagentNotYetKnownCountsForTheMainAgent() {
        var ledger = CostLedger()
        ledger.record(message("m1", model: "claude-haiku-5-5", parent: "toolu_x", TokenUsage(output: 10)))
        let shares = ledger.settle(result(["claude-haiku-5-5": (0.2, TokenUsage(output: 10))]))
        #expect(shares.count == 1)
        #expect(shares[0].taskId == nil)
        #expect(shares[0].costUsd == 0.2)
    }

    @Test func withoutModelUsageTheTotalCounts() {
        var ledger = CostLedger()
        ledger.record(message("m1", model: "claude-opus-5-5", TokenUsage(output: 10)))
        let shares = ledger.settle(result([:], total: 0.5, turn: TokenUsage(output: 10)))
        #expect(shares == [CostShare(taskId: nil, model: "claude-opus-5-5", costUsd: 0.5, tokens: TokenUsage(output: 10))])
    }

    @Test func resultsReadModelUsageFromTheCLI() throws {
        let line = #"{"type":"result","subtype":"success","is_error":false,"total_cost_usd":0.0021937,"usage":{"input_tokens":2,"output_tokens":13},"modelUsage":{"claude-haiku-5-5":{"inputTokens":2,"outputTokens":13,"cacheReadInputTokens":10540,"cacheCreationInputTokens":10408,"costUSD":0.0021937,"contextWindow":1000000}}}"#
        guard case .result(let info) = StreamEvent.decode(line).0 else { Issue.record("no result"); return }
        #expect(info.modelUsage["claude-haiku-5-5"] == ModelTotals(costUsd: 0.0021937, tokens: TokenUsage(input: 2, output: 13, cacheRead: 10540, cacheCreation: 10408)))
        #expect(info.contextWindow == 1_000_000)
    }
}

@Suite struct CostReportTests {
    /// A project with an area; a goal with an orchestrator and two features; an own feature with a subagent.
    struct World {
        var data = CostData()
        let day = Date(timeIntervalSince1970: 1_796_000_000)

        init() {
            data.settings.goalBudgetUsd = 25
            data.settings.featureBudgetUsd = 10
            data.projects = [Project(id: 1, name: "Ziekenhuis")]
            data.areas = [Area(id: 10, projectId: 1, name: "Operatie", featureBudgetUsd: 4),
                          Area(id: 11, projectId: 1, name: Area.crossName, isCross: true)]
            data.repos = [Repo(id: 5, name: "zh", path: "/tmp/zh", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/w",
                               portRangeStart: 3000, portRangeEnd: 3010)]
            data.projectOfRepo = [5: 1]
            var orchestrator = Worktree(id: 100, repoId: 5, path: "/tmp/w/o", branch: "", baseBranch: "main", port: nil)
            orchestrator.isOrchestrator = true
            data.worktrees = [
                orchestrator,
                Worktree(id: 101, repoId: 5, path: "/tmp/w/1", branch: "f1", baseBranch: "main", port: nil, areaId: 10),
                Worktree(id: 102, repoId: 5, path: "/tmp/w/2", branch: "f2", baseBranch: "main", port: nil, areaId: 10),
                Worktree(id: 103, repoId: 5, path: "/tmp/w/own", branch: "own", baseBranch: "main", port: nil, areaId: 10),
                Worktree(id: 104, repoId: 5, path: "/tmp/w/cross", branch: "cross", baseBranch: "main", port: nil),
            ]
            data.sessions = [
                Session(id: 1, worktreeId: 100, title: "orchestrator", model: .sonnet, permissionMode: .plan),
                Session(id: 2, worktreeId: 101, title: "API", model: .sonnet, permissionMode: .acceptEdits),
                Session(id: 3, worktreeId: 102, title: "Scherm", model: .opus, permissionMode: .acceptEdits),
                // A fresh start in the same worktree.
                Session(id: 4, worktreeId: 102, title: "Scherm, opnieuw", model: .opus, permissionMode: .acceptEdits),
                Session(id: 5, worktreeId: 103, title: "OK-planning sneller", model: .opus, permissionMode: .acceptEdits),
                Session(id: 6, worktreeId: 104, title: "Overal", model: .haiku, permissionMode: .acceptEdits),
            ]
            var goal = OrchestratorGoal(id: 7, repoId: 5, areaId: 10, text: "Een OK-zaal blokkeren", sessionId: 1, status: .running)
            goal.budgetUsd = 20
            data.goals = [goal]
            var t1 = OrchestratorTask(id: 1, goalId: 7, number: 1, title: "API", prompt: "p", worktreeId: 101, sessionId: 2, status: .started)
            t1.budgetUsd = 8
            let t2 = OrchestratorTask(id: 2, goalId: 7, number: 2, title: "Scherm", prompt: "p", worktreeId: 102, sessionId: 4, status: .started)
            data.tasks = [t1, t2]
            data.agentRuns = [AgentRunRecord(sessionId: 5, node: SubagentNode(id: "task-e", kind: .agent, depth: 1, name: "Explore",
                                                                               subject: "zoeken", startedAt: day))]
            func cost(_ session: Int64, _ usd: Double, _ model: String = "claude-sonnet-5-5", task: String? = nil, days: Double = 0) -> TurnCostRecord {
                TurnCostRecord(sessionId: session, at: day.addingTimeInterval(days * 86_400),
                               share: CostShare(taskId: task, model: model, costUsd: usd, tokens: TokenUsage(output: Int(usd * 1000))))
            }
            data.costs = [
                cost(1, 0.40), cost(2, 6.10), cost(3, 5.00, "claude-opus-5-5"), cost(4, 2.00, "claude-opus-5-5", days: 1),
                cost(5, 3.00, "claude-opus-5-5"), cost(5, 0.90, "claude-haiku-5-5", task: "task-e"), cost(6, 1.00, "claude-haiku-5-5"),
            ]
            data.supervisor = [SupervisorMessage(role: .supervisor, text: "ok", at: day, costUsd: 0.10)]
        }
    }

    @Test func costsAddUpPerFeatureGoalAreaAndProject() {
        let report = CostReport(World().data)
        #expect(report.session(5) == 3.90)
        #expect(report.subagent(sessionId: 5, taskId: "task-e") == 0.90)
        #expect(report.worktree(102) == 7.00)
        #expect(abs(report.goal(7) - 13.50) < 1e-9)
        #expect(abs(report.area(10) - 17.40) < 1e-9)
        // An own feature without an area belongs to *Meerdere onderdelen*.
        #expect(report.area(11) == 1.00)
        #expect(abs(report.project(1) - 18.40) < 1e-9)
        #expect(abs(report.total - 18.50) < 1e-9)
    }

    @Test func budgetsComeFromTheGoalTheTaskTheAreaOrTheDefault() throws {
        let world = World()
        let report = CostReport(world.data)
        let goal = try #require(world.data.goals.first)
        #expect(report.budgetStatus(goal: goal) == BudgetStatus(spentUsd: report.goal(7), budgetUsd: 20))
        #expect(report.budgetStatus(goal: goal).level() == .ok)
        #expect(report.budget(ofWorktree: world.data.worktrees[1]) == 8)
        // A feature of a goal without its own part has no budget of its own.
        #expect(report.budget(ofWorktree: world.data.worktrees[2]) == nil)
        // An own feature: the area's feature budget.
        #expect(report.budgetStatus(worktree: world.data.worktrees[3]) == BudgetStatus(spentUsd: 3.90, budgetUsd: 4))
        #expect(report.budgetStatus(worktree: world.data.worktrees[3])?.level() == .warning)
        // Without an area: the default.
        #expect(report.budget(ofWorktree: world.data.worktrees[4]) == 10)
        // Session 2 counts against its feature (6.10 of 8) and its goal (13.50 of 20): the feature is tighter.
        let tightest = try #require(report.tightestBudget(ofSession: 2))
        #expect(tightest.worktreeId == 101)
        #expect(tightest.status.percent == 76)
        // The orchestrator only counts against its goal.
        #expect(report.tightestBudget(ofSession: 1)?.goalId == 7)
    }

    @Test func tokensInsteadOfCosts() {
        let world = World()
        let report = CostReport(world.data)
        let tokens = world.data.costs.reduce(0) { $0 + $1.tokens.total }
        #expect(report.total(.tokens) == Double(tokens))
        // Toezicht's own messages have no tokens; their cost counts.
        #expect(abs(report.total(.cost) - 18.50) < 1e-9)
        #expect(report.perModel(.tokens)[.opus] == 10_000)
        #expect(report.perModel(.tokens)[.sonnet] == Double(world.data.costs.filter { $0.modelChoice == .sonnet }.reduce(0) { $0 + $1.tokens.total }))
        #expect(report.project(1, .tokens) == Double(tokens))
        #expect(report.unplaced() == 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let second = calendar.startOfDay(for: world.day.addingTimeInterval(86_400))
        #expect(report.perDay(.tokens, calendar: calendar)[second] == [.opus: 2_000])
    }

    @Test func budgetLevels() {
        #expect(BudgetStatus(spentUsd: 7.9, budgetUsd: 10).level() == .ok)
        #expect(BudgetStatus(spentUsd: 8, budgetUsd: 10).level() == .warning)
        #expect(BudgetStatus(spentUsd: 10, budgetUsd: 10).level() == .spent)
        #expect(BudgetStatus(spentUsd: 9, budgetUsd: 10).level(warnPercent: 95, pausePercent: 90) == .spent)
        #expect(BudgetStatus(spentUsd: 9, budgetUsd: 0).level() == .ok)
    }

    @Test func perDayPerModelAndTheHeaviestAgents() {
        let world = World()
        let report = CostReport(world.data)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let days = report.perDay(calendar: calendar)
        let first = calendar.startOfDay(for: world.day)
        #expect(days.count == 2)
        #expect(abs((days[first]?[.opus] ?? 0) - 8.0) < 1e-9)
        #expect(abs((days[first]?[.sonnet] ?? 0) - 6.60) < 1e-9)
        #expect(abs((days[first]?[.haiku] ?? 0) - 1.90) < 1e-9)
        #expect(abs((report.perModel()[.opus] ?? 0) - 10) < 1e-9)

        let heaviest = report.heaviestAgents(limit: 3)
        #expect(heaviest.map(\.name) == ["API", "Scherm", "OK-planning sneller"])
        #expect(heaviest[0].context == "Operatie")
        let explore = report.heaviestAgents(limit: 10).first { $0.taskId == "task-e" }
        #expect(explore?.name == "Explore")
        #expect(explore?.context == "OK-planning sneller")
        #expect(explore?.models == [.haiku])
    }

    @Test func csvHasALinePerTurnAgentAndModel() {
        let csv = CostReport(World().data).csv()
        let lines = csv.split(separator: "\n")
        #expect(lines.first?.hasPrefix("date,project,area") == true)
        #expect(lines.count == 1 + 7 + 1)
        #expect(lines.contains { $0.contains("Explore") && $0.contains("0.900000") })
        #expect(lines.contains { $0.contains("Een OK-zaal blokkeren") && $0.contains(",API,main,") })
    }

    @Test func moneyIsShortAndInTheAppsLanguage() {
        #expect(Money.format(0.4, locale: Locale(identifier: "nl")) == "$0,40")
        #expect(Money.format(23.4, locale: Locale(identifier: "nl")) == "$23,40")
        #expect(Money.format(25, locale: Locale(identifier: "nl")) == "$25")
        #expect(Money.format(393.2, locale: Locale(identifier: "en")) == "$393")
        #expect(Money.format(1240, locale: Locale(identifier: "nl")) == "$1.240")
    }

    @Test func turnCostsAreSavedAndEarlierUsageIsCarriedOver() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let old = try DatabaseQueue(path: paths.databaseFile.path)
        try AppDatabase.migrator.migrate(old, upTo: "v9")
        try old.write { db in
            try db.execute(sql: """
                INSERT INTO repo (id, name, path, defaultBranch, worktreeRoot, portRangeStart, portRangeEnd, createdAt)
                VALUES (1, 'r', '/tmp/r', 'main', '/tmp/w', 3000, 3010, '2026-12-01 10:00:00');
                INSERT INTO worktree (id, repoId, path, branch, baseBranch, createdAt, status, setupState, setupLog)
                VALUES (1, 1, '/tmp/w/a', 'a', 'main', '2026-12-01 10:00:00', 'active', 'done', '');
                INSERT INTO session (id, worktreeId, claudeSessionId, title, model, permissionMode, status, planOnly, startedAt, lastActivityAt)
                VALUES (1, 1, 'abc', 't', 'opus', 'acceptEdits', 'idle', 0, '2026-12-01 10:00:00', '2026-12-01 10:00:00');
                INSERT INTO usage (sessionId, at, inputTokens, outputTokens, cacheReadTokens, cacheCreationTokens, estimatedCostUsd, rateLimited)
                VALUES (1, '2026-12-01 11:00:00', 1, 2, 3, 4, 0.75, 0);
                """)
        }
        try old.close()

        let db = try AppDatabase.open(paths: paths)
        let costs = try db.turnCosts()
        #expect(costs.count == 1)
        #expect(costs.first?.costUsd == 0.75)
        #expect(costs.first?.modelChoice == .opus)
        #expect(costs.first?.tokens == TokenUsage(input: 1, output: 2, cacheRead: 3, cacheCreation: 4))
        let settings = try db.settings()
        #expect(settings.goalBudgetUsd == 25)
        #expect(settings.supervision == SupervisionSettings())
        var session = try #require(try db.sessions().first)
        #expect(session.costBaseline == nil)
        session.costBaseline = ["claude-opus-5-5": ModelTotals(costUsd: 1, tokens: TokenUsage(output: 3))]
        session.pause = SessionPause(reason: .stuck, text: "4 keer dezelfde fout", costUsd: 5.7)
        try db.update(session)
        let read = try #require(try db.sessions().first)
        #expect(read.costBaseline == session.costBaseline)
        #expect(read.pause?.reason == .stuck)
    }
}
