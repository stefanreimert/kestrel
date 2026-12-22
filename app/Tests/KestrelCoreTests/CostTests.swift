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
    /// A project with four features, one of them started afresh and one with a subagent.
    struct World {
        var data = CostData()
        let day = Date(timeIntervalSince1970: 1_796_000_000)

        init() {
            data.projects = [Project(id: 1, name: "Ziekenhuis")]
            data.repos = [Repo(id: 5, name: "zh", path: "/tmp/zh", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/w",
                               portRangeStart: 3000, portRangeEnd: 3010)]
            data.projectOfRepo = [5: 1]
            data.worktrees = [
                Worktree(id: 101, repoId: 5, path: "/tmp/w/1", branch: "f1", baseBranch: "main", port: nil),
                Worktree(id: 102, repoId: 5, path: "/tmp/w/2", branch: "f2", baseBranch: "main", port: nil),
                Worktree(id: 103, repoId: 5, path: "/tmp/w/own", branch: "own", baseBranch: "main", port: nil),
                Worktree(id: 104, repoId: 5, path: "/tmp/w/cross", branch: "cross", baseBranch: "main", port: nil),
            ]
            data.sessions = [
                Session(id: 2, worktreeId: 101, title: "API", model: .sonnet, permissionMode: .acceptEdits),
                Session(id: 3, worktreeId: 102, title: "Scherm", model: .opus, permissionMode: .acceptEdits),
                // A fresh start in the same worktree.
                Session(id: 4, worktreeId: 102, title: "Scherm, opnieuw", model: .opus, permissionMode: .acceptEdits),
                Session(id: 5, worktreeId: 103, title: "OK-planning sneller", model: .opus, permissionMode: .acceptEdits),
                Session(id: 6, worktreeId: 104, title: "Overal", model: .haiku, permissionMode: .acceptEdits),
            ]
            data.agentRuns = [AgentRunRecord(sessionId: 5, node: SubagentNode(id: "task-e", kind: .agent, depth: 1, name: "Explore",
                                                                               subject: "zoeken", startedAt: day))]
            func cost(_ session: Int64, _ usd: Double, _ model: String = "claude-sonnet-5-5", task: String? = nil, days: Double = 0) -> TurnCostRecord {
                TurnCostRecord(sessionId: session, at: day.addingTimeInterval(days * 86_400),
                               share: CostShare(taskId: task, model: model, costUsd: usd, tokens: TokenUsage(output: Int(usd * 1000))))
            }
            data.costs = [
                cost(2, 6.10), cost(3, 5.00, "claude-opus-5-5"), cost(4, 2.00, "claude-opus-5-5", days: 1),
                cost(5, 3.00, "claude-opus-5-5"), cost(5, 0.90, "claude-haiku-5-5", task: "task-e"), cost(6, 1.00, "claude-haiku-5-5"),
            ]
            data.supervisor = [SupervisorMessage(role: .supervisor, text: "ok", at: day, costUsd: 0.10)]
        }
    }

    @Test func costsAddUpPerAgentFeatureAndProject() {
        let report = CostReport(World().data)
        #expect(report.session(5) == 3.90)
        #expect(report.subagent(sessionId: 5, taskId: "task-e") == 0.90)
        #expect(report.worktree(102) == 7.00)
        #expect(report.project(ofSession: 6) == 1)
        #expect(abs(report.project(1) - 18.00) < 1e-9)
        #expect(abs(report.total - 18.10) < 1e-9)
    }

    /// The version a main agent runs on, without the models of its subagents.
    @Test func remembersTheLastVersionOfAModel() {
        var data = World().data
        data.costs.append(TurnCostRecord(sessionId: 5, at: data.costs[0].at.addingTimeInterval(86_400),
                                         share: CostShare(taskId: nil, model: "claude-opus-5-6", costUsd: 1, tokens: TokenUsage())))
        let report = CostReport(data)
        #expect(report.lastModel(ofSession: 5, .opus) == "claude-opus-5-6")
        #expect(report.lastModel(ofSession: 3, .opus) == "claude-opus-5-5")
        #expect(report.lastModel(ofSession: 5, .haiku) == nil)
        #expect(report.lastModel(ofSession: 99, .opus) == nil)
    }

    @Test func tokensInsteadOfCosts() {
        let world = World()
        let report = CostReport(world.data)
        let tokens = world.data.costs.reduce(0) { $0 + $1.tokens.total }
        #expect(report.total(.tokens) == Double(tokens))
        // Toezicht's own messages have no tokens; their cost counts.
        #expect(abs(report.total(.cost) - 18.10) < 1e-9)
        #expect(report.perModel(.tokens)[.opus] == 10_000)
        #expect(report.perModel(.tokens)[.sonnet] == Double(world.data.costs.filter { $0.modelChoice == .sonnet }.reduce(0) { $0 + $1.tokens.total }))
        #expect(report.project(1, .tokens) == Double(tokens))
        #expect(report.unplaced() == 0)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let second = calendar.startOfDay(for: world.day.addingTimeInterval(86_400))
        #expect(report.perDay(.tokens, calendar: calendar)[second] == [.opus: 2_000])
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
        // Toezicht's own messages count for its model.
        #expect(abs((days[first]?[.sonnet] ?? 0) - 6.20) < 1e-9)
        #expect(abs((days[first]?[.haiku] ?? 0) - 1.90) < 1e-9)
        #expect(abs((report.perModel()[.opus] ?? 0) - 10) < 1e-9)

        // Per agent apart: a fresh start in the same worktree counts for the same agent; helper agents not.
        let heaviest = report.heaviestAgents(limit: 3)
        #expect(heaviest.map(\.name) == ["Scherm", "API", "OK-planning sneller"])
        #expect(heaviest[0].projectName == "Ziekenhuis")
        #expect(heaviest[2].own.cost == 3.00)
        let explore = report.thriftyHelper()
        #expect(explore?.name == "zoeken")
        #expect(explore?.models == [.haiku])
    }

    @Test func csvHasALinePerTurnAgentAndModel() {
        let csv = CostReport(World().data).csv()
        let lines = csv.split(separator: "\n")
        #expect(lines.first?.hasPrefix("date,project,session,agent") == true)
        #expect(lines.count == 1 + 6 + 1)
        #expect(lines.contains { $0.contains(",zoeken,") && $0.contains("0.900000") })
        #expect(lines.contains { $0.contains(",Ziekenhuis,API,main,") })
    }

    @Test func moneyIsShortAndInTheAppsLanguage() {
        #expect(Money.format(0.4, locale: Locale(identifier: "nl")) == "$0,40")
        #expect(Money.format(23.4, locale: Locale(identifier: "nl")) == "$23,40")
        #expect(Money.format(25, locale: Locale(identifier: "nl")) == "$25")
        #expect(Money.format(393.2, locale: Locale(identifier: "en")) == "$393")
        #expect(Money.format(1240, locale: Locale(identifier: "nl")) == "$1.240")
    }

    @Test func costBaselineAndPauseAreSaved() throws {
        let db = try AppDatabase.inMemory()
        let repo = try db.insert(Repo(name: "r", path: "/tmp/r", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/w",
                                      portRangeStart: 3000, portRangeEnd: 3010))
        let worktree = try db.insert(Worktree(repoId: repo.id!, path: "/tmp/w/a", branch: "a", baseBranch: "main", port: nil))
        var session = try db.insert(Session(worktreeId: worktree.id!, title: "t", model: .opus, permissionMode: .acceptEdits))
        #expect(session.costBaseline == nil)
        session.costBaseline = ["claude-opus-5-5": ModelTotals(costUsd: 1, tokens: TokenUsage(output: 3))]
        session.pause = SessionPause(reason: .stuck, text: "4 keer dezelfde fout", costUsd: 5.7)
        try db.update(session)
        let read = try #require(try db.sessions().first)
        #expect(read.costBaseline == session.costBaseline)
        #expect(read.pause?.reason == .stuck)
        #expect(try db.settings().supervision == SupervisionSettings())
    }
}

/// Gebruik › Per agent: a main agent with its delegated agents and helper agents as one amount.
@Suite struct AgentCostTests {
    /// kasboek: main agent Valuta (201) with agents Koersen (202, two helpers) and Euro (203, one helper), and an
    /// earlier main agent Export (204, merged). Dagboek: main agent iOS (301).
    static var data: CostData {
        var data = CostData()
        let day = Date(timeIntervalSince1970: 1_796_000_000)
        data.projects = [Project(id: 1, name: "kasboek"), Project(id: 2, name: "Dagboek")]
        data.projectOfRepo = [5: 1, 6: 2]
        func worktree(_ id: Int64, repo: Int64 = 5, parent: Int64? = nil, name: String, status: WorktreeState = .active) -> Worktree {
            var worktree = Worktree(id: id, repoId: repo, path: "/tmp/w/\(id)", branch: "b\(id)", baseBranch: "main", port: nil)
            worktree.parentWorktreeId = parent
            worktree.name = name
            worktree.status = status
            worktree.createdAt = day.addingTimeInterval(Double(id))
            return worktree
        }
        data.worktrees = [worktree(201, name: "Valuta"), worktree(202, parent: 201, name: "Koersen"),
                          worktree(203, parent: 201, name: "Euro"), worktree(204, name: "Export", status: .merged),
                          worktree(205, name: "Leeg"), worktree(301, repo: 6, name: "iOS")]
        data.sessions = [201, 202, 203, 204, 205, 301].map {
            Session(id: $0, worktreeId: $0, title: "s\($0)", model: .sonnet, permissionMode: .acceptEdits)
        }
        data.agentRuns = [AgentRunRecord(sessionId: 202, node: SubagentNode(id: "t-a", kind: .agent, depth: 1, name: "API-limieten",
                                                                             subject: "", startedAt: day))]
        func cost(_ session: Int64, _ usd: Double, _ model: String = "claude-sonnet-5-5", task: String? = nil) -> TurnCostRecord {
            TurnCostRecord(sessionId: session, at: day, share: CostShare(taskId: task, model: model, costUsd: usd,
                                                                          tokens: TokenUsage(output: Int(usd * 1000))))
        }
        data.costs = [
            cost(201, 6.40), cost(202, 5.10), cost(202, 0.35, "claude-haiku-5-5", task: "t-a"),
            cost(202, 0.20, "claude-haiku-5-5", task: "t-b"), cost(203, 3.60), cost(203, 0.15, "claude-haiku-5-5", task: "t-c"),
            cost(204, 7.40), cost(301, 14.60, "claude-opus-5-5"), cost(301, 0.40, "claude-haiku-5-5", task: "t-x"),
        ]
        return data
    }

    @Test func aMainAgentCountsItsAgentsAndHelperAgents() throws {
        let projects = CostReport(Self.data).perAgent()
        #expect(projects.map(\.name) == ["kasboek", "Dagboek"])
        let kasboek = projects[0]
        #expect(abs(kasboek.total.cost - 23.20) < 1e-9)
        // Without costs an agent is left out; a finished main agent goes under the earlier ones.
        #expect(kasboek.agents.map(\.name) == ["Valuta"])
        #expect(kasboek.earlier.map(\.name) == ["Export"])
        #expect(kasboek.earlierTotal.cost == 7.40)

        let valuta = kasboek.agents[0]
        #expect(valuta.own.cost == 6.40)
        #expect(abs(valuta.total.cost - 15.80) < 1e-9)
        #expect(valuta.total.tokens == 15_800)
        #expect(valuta.agentCount == 2)
        #expect(valuta.helperCount == 3)
        #expect(valuta.models == [.sonnet, .haiku])
        #expect(valuta.agents.map(\.name) == ["Koersen", "Euro"])
        let koersen = valuta.agents[0]
        #expect(abs(koersen.total.cost - 5.65) < 1e-9)
        #expect(koersen.helpers.map(\.name) == ["API-limieten", "t-b"])
        #expect(koersen.helpers[0].isHelper)
        #expect(koersen.children.count == 2)
    }

    /// Its task, as in the tree: five times "Explore" says nothing.
    @Test func aHelperAgentIsNamedAfterItsTask() {
        var data = Self.data
        data.agentRuns = [AgentRunRecord(sessionId: 202, node: SubagentNode(id: "t-a", kind: .agent, depth: 1, name: "Explore",
                                                                             subject: "Zoek de koersen", startedAt: Date()))]
        let report = CostReport(data)
        #expect(report.perAgent()[0].agents[0].agents[0].helpers.map(\.name) == ["Zoek de koersen", "t-b"])
        #expect(report.csv().contains(",Zoek de koersen,"))
    }

    @Test func theHeaviestAgentsCountWhatEachUsedItself() {
        let report = CostReport(Self.data)
        let heaviest = report.heaviestAgents(limit: 4)
        #expect(heaviest.map(\.name) == ["iOS", "Export", "Valuta", "Koersen"])
        #expect(heaviest.map(\.own.cost) == [14.60, 7.40, 6.40, 5.10])
        #expect(heaviest[1].isFinished)
        #expect(report.thriftyHelper()?.name == "t-x")
    }

    @Test func aLoopOfParentsAndAMissingParentDoNotHang() {
        var data = Self.data
        data.worktrees[0].parentWorktreeId = 203
        data.worktrees[5].parentWorktreeId = 999
        let projects = CostReport(data).perAgent()
        // A main agent whose parent is unknown stands on its own; the loop has no main agent and drops out.
        #expect(projects.first { $0.name == "Dagboek" }?.agents.map(\.name) == ["iOS"])
        #expect(projects.first { $0.name == "kasboek" }?.agents.isEmpty == true)
    }
}
