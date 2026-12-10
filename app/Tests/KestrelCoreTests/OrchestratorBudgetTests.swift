import Foundation
import Testing
@testable import KestrelCore

/// The orchestrator's plan with a model and budget per feature, the *Budget* card, the question in the plan card and
/// splitting a feature (PLAN, fase 9 task 2 and 3).
@MainActor
@Suite struct OrchestratorBudgetTests {
    private func task(_ title: String, model: String, budget: Double, step: Int = 1) -> JSONValue {
        ["title": .string(title), "prompt": .string("Doe: \(title)"), "model": .string(model),
         "budget_usd": .number(budget), "step": .number(Double(step))]
    }

    @Test func thePlanSpreadsTheBudgetAndPicksAModelPerFeature() async throws {
        let h = try await OrchestratorHarness()
        let (goal, sessionId) = try await h.startGoal()
        let goalId = try #require(goal.id)
        #expect(goal.budgetUsd == 25)
        #expect(h.messages(sessionId).first?.contains("Budget: $25 (geschat), voor jou en alle deeltaken samen.") == true)

        // More than the budget: refused, with the way out.
        let over = await h.call("propose_plan", [
            "summary": "Te duur", "model_reason": "x",
            "tasks": [task("API", model: "opus", budget: 20), task("Scherm", model: "sonnet", budget: 8)],
        ], sessionId: sessionId)
        #expect(over.isError)
        #expect(over.text.contains("request_budget"))
        #expect(h.orchestrator.tasks(goalId: goalId).isEmpty)

        let plan = await h.call("propose_plan", [
            "summary": "API en scherm",
            "model_reason": "De API is lastig ontwerpwerk; het scherm is gewoon werk.",
            "tasks": [task("API", model: "opus", budget: 12), task("Scherm", model: "Sonnet", budget: 8, step: 2)],
            "question": ["question": "CSV of Excel?", "options": ["CSV", "Excel", ""], "recommended": 0],
        ], sessionId: sessionId)
        #expect(!plan.isError, "\(plan.text)")
        let tasks = h.orchestrator.tasks(goalId: goalId)
        #expect(tasks.map(\.model) == [.opus, .sonnet])
        #expect(tasks.map(\.budgetUsd) == [12, 8])
        let planned = try #require(h.orchestrator.goals[goalId])
        #expect(planned.modelReason == "De API is lastig ontwerpwerk; het scherm is gewoon werk.")
        #expect(planned.planQuestion == PlanQuestion(question: "CSV of Excel?", options: ["CSV", "Excel"], recommended: 0))

        // The answer goes to the orchestrator, which proposes the plan again.
        try await h.wait("orchestrator idle") { h.idle(sessionId) }
        h.orchestrator.answerPlanQuestion(goalId: goalId, answer: "CSV")
        #expect(h.orchestrator.goals[goalId]?.status == .planning)
        #expect(h.orchestrator.goals[goalId]?.planQuestion == nil)
        try await h.wait("answer delivered") {
            h.messages(sessionId).last?.hasPrefix("De gebruiker beantwoordde je vraag “CSV of Excel?”: CSV") == true && h.idle(sessionId)
        }
        let again = await h.call("propose_plan", [
            "summary": "API en scherm, CSV", "model_reason": "Zelfde.",
            "tasks": [task("API", model: "opus", budget: 12), task("Scherm", model: "haiku", budget: 8, step: 2)],
        ], sessionId: sessionId)
        #expect(!again.isError)
        h.orchestrator.approvePlan(goalId: goalId)
        try await h.wait("approved") { h.messages(sessionId).last?.contains("goedgekeurd") == true && h.idle(sessionId) }

        // A feature starts with its own model, and the overview shows the budget.
        #expect(!(await h.call("start_task", ["task": "1", "reason": "Eerst"], sessionId: sessionId)).isError)
        try await h.wait("feature session") { h.orchestrator.tasks(goalId: goalId).first?.sessionId != nil }
        let featureSession = try #require(h.orchestrator.tasks(goalId: goalId).first?.sessionId)
        #expect(h.manager.session(featureSession)?.model == .opus)
        let digest = h.orchestrator.digest(goalId: goalId)
        #expect(digest.contains("Budget: $0 van $25 gebruikt (0%, geschat)"))
        #expect(digest.contains("1. API · Bezig · stap 1 · Opus · $0 van $12 · feat/api"))
        #expect(digest.contains("2. Scherm · Gepland · stap 2 · Haiku · $0 van $8"))
        await h.manager.shutdown()
    }

    @Test func theOrchestratorAsksForMoreBudgetAndHearsTheAnswer() async throws {
        let h = try await OrchestratorHarness()
        let (goal, sessionId) = try await h.startGoal()
        let goalId = try #require(goal.id)
        #expect(await h.call("request_budget", ["amount_usd": 20, "reason": "x"], sessionId: sessionId).isError)
        let asked = await h.call("request_budget", ["amount_usd": 48, "reason": "De migratie is groter dan gedacht."],
                                 sessionId: sessionId)
        #expect(!asked.isError)
        #expect(h.attention.contains(.budgetRequested(goalId: goalId, repoId: h.repoId)))
        #expect(h.orchestrator.goals[goalId]?.budgetRequest?.amountUsd == 48)
        #expect(try h.database.goal(id: goalId)?.budgetRequest?.reason == "De migratie is groter dan gedacht.")

        // Afronden binnen $25.
        h.orchestrator.declineBudget(goalId: goalId)
        #expect(h.orchestrator.goals[goalId]?.budgetRequest == nil)
        try await h.wait("declined") { h.messages(sessionId).last?.contains("Rond het doel af binnen $25") == true && h.idle(sessionId) }

        // Budget naar $48, through Toezicht (which also lets paused work go on).
        _ = await h.call("request_budget", ["amount_usd": 48, "reason": "Echt nodig."], sessionId: sessionId)
        let supervisor = Supervisor(database: h.database, sessions: h.manager)
        supervisor.orchestrator = h.orchestrator
        supervisor.setBudget(48, goalId: goalId)
        #expect(h.orchestrator.goals[goalId]?.budgetUsd == 48)
        #expect(h.orchestrator.goals[goalId]?.budgetRequest == nil)
        #expect(try h.database.goal(id: goalId)?.budgetUsd == 48)
        try await h.wait("granted") { h.messages(sessionId).last?.contains("verhoogd naar $48") == true }
        await h.manager.shutdown()
    }

    @Test func aFeatureIsSplitWithinItsBudget() async throws {
        let h = try await OrchestratorHarness()
        let (goal, sessionId) = try await h.startGoal()
        let goalId = try #require(goal.id)
        _ = await h.call("propose_plan", [
            "summary": "s", "model_reason": "r",
            "tasks": [task("Export", model: "sonnet", budget: 10), task("Teksten", model: "haiku", budget: 4)],
        ], sessionId: sessionId)
        h.orchestrator.approvePlan(goalId: goalId)
        try await h.wait("approved") { h.messages(sessionId).last?.contains("goedgekeurd") == true && h.idle(sessionId) }

        // A planned feature: replaced by its parts.
        let tooMuch = await h.call("split_task", ["task": 2, "reason": "x", "parts": [
            task("NL", model: "haiku", budget: 3), task("EN", model: "haiku", budget: 3)]], sessionId: sessionId)
        #expect(tooMuch.isError)
        let split = await h.call("split_task", ["task": 2, "reason": "Twee talen", "parts": [
            task("Teksten NL", model: "haiku", budget: 2), task("Teksten EN", model: "haiku", budget: 2)]], sessionId: sessionId)
        #expect(!split.isError, "\(split.text)")
        #expect(h.orchestrator.tasks(goalId: goalId).map(\.label) == ["1", "2a", "2b"])
        #expect(await h.call("split_task", ["task": "2a", "reason": "x", "parts": [
            task("a", model: "haiku", budget: 1), task("b", model: "haiku", budget: 1)]], sessionId: sessionId).isError)

        // A started feature: its session goes on with the first part.
        #expect(!(await h.call("start_task", ["task": 1, "reason": "Eerst"], sessionId: sessionId)).isError)
        try await h.wait("feature session") { h.orchestrator.tasks(goalId: goalId).first?.sessionId != nil }
        let featureSession = try #require(h.orchestrator.tasks(goalId: goalId).first?.sessionId)
        try await h.wait("feature idle") { h.idle(featureSession) }
        let running = await h.call("split_task", ["task": 1, "reason": "Te groot", "parts": [
            task("Export API", model: "sonnet", budget: 6), task("Export scherm", model: "haiku", budget: 4)]], sessionId: sessionId)
        #expect(!running.isError, "\(running.text)")
        let tasks = h.orchestrator.tasks(goalId: goalId)
        #expect(tasks.map(\.label) == ["1a", "1b", "2a", "2b"])
        #expect(tasks[0].sessionId == featureSession)
        #expect(tasks[0].title == "Export API")
        #expect(tasks[0].budgetUsd == 6)
        #expect(tasks[1].status == .planned)
        try await h.wait("narrowed") { h.messages(featureSession).last?.hasPrefix("Je opdracht is kleiner gemaakt.") == true }
        #expect(try h.database.tasks(goalId: goalId).map(\.label) == ["1a", "1b", "2a", "2b"])
        #expect(!(await h.call("start_task", ["task": "1b", "reason": "Nu"], sessionId: sessionId)).isError)
        await h.manager.shutdown()
    }
}

/// *Klaar om te mergen* (PLAN, fase 9 task 7): the order from `finish_goal`, merged one after the other.
@MainActor
@Suite struct GoalMergeTests {
    @Test func theGoalsPullRequestsAreMergedInTheProposedOrder() async throws {
        let h = try await OrchestratorHarness()
        let gh = try FakeGh(in: h.dir)
        h.orchestrator.pullRequests = PullRequestMonitor(database: h.database,
                                                         service: PullRequestService(git: TestTools.gitService, gh: gh.service))
        let (goal, sessionId) = try await h.planned(["API", "Scherm", "Teksten"])
        let goalId = try #require(goal.id)
        for (index, var task) in h.orchestrator.tasks(goalId: goalId).enumerated() {
            task.worktreeId = try await h.addWorktree("feat/t\(index + 1)", pr: 71 + index).id
            task.status = .done
            h.orchestrator.saveTask(task)
        }
        let list = h.orchestrator.tasks(goalId: goalId)

        let done = await h.call("finish_goal", [
            "summary": "Klaar.", "merge_note": "2 krijgt zo de types van 1.",
            "merge_order": [["task": 1, "note": "klaar om te mergen"], ["task": "2", "note": "deelt types.ts met 1"],
                            ["task": 9]],
        ], sessionId: sessionId)
        #expect(!done.isError)
        let plan = try #require(try h.database.goal(id: goalId)?.mergePlan)
        // The order it named, then the rest with a pull request.
        #expect(plan.steps.map(\.taskId) == list.map(\.id!))
        #expect(plan.steps.map(\.note) == ["klaar om te mergen", "deelt types.ts met 1", nil])
        #expect(plan.note == "2 krijgt zo de types van 1.")
        #expect(plan.state == .proposed)
        #expect(h.orchestrator.goalsToMerge.map(\.id) == [goalId])

        // The second merge fails: the rest waits, and the plan says why.
        try gh.failMerge(72, "Pull request is not mergeable: the merge commit cannot be cleanly created.")
        await h.orchestrator.merge(goalId: goalId, method: .squash, cleanUp: true)
        var stored = try #require(try h.database.goal(id: goalId)?.mergePlan)
        #expect(stored.state == .stopped)
        #expect(stored.steps.map { $0.mergedAt != nil } == [true, false, false])
        #expect(stored.problem == "Pull request #72 (2) is niet gemerged: Pull request is not mergeable: the merge commit cannot be cleanly created.")
        #expect(gh.calls.filter { $0.contains("[merge]") } == ["gh [pr] [merge] [71] [--squash]", "gh [pr] [merge] [72] [--squash]"])
        #expect(try h.database.worktree(id: list[2].worktreeId!)?.cleanupAfterMerge == true)
        #expect(h.orchestrator.goalsToMerge.map(\.id) == [goalId])

        // Fixed: it goes on from 2.
        try gh.failMerge(72, nil)
        await h.orchestrator.merge(goalId: goalId, method: .mergeCommit, cleanUp: false)
        stored = try #require(try h.database.goal(id: goalId)?.mergePlan)
        #expect(stored.state == .merged)
        #expect(stored.method == .mergeCommit)
        #expect(gh.calls.filter { $0.contains("[merge]") }.suffix(2) == ["gh [pr] [merge] [72] [--merge]", "gh [pr] [merge] [73] [--merge]"])
        #expect(h.orchestrator.goalsToMerge.isEmpty)
        await h.manager.shutdown()
    }

    @Test func mergingOnGitHubLeavesItToTheUser() async throws {
        let h = try await OrchestratorHarness()
        let gh = try FakeGh(in: h.dir)
        h.orchestrator.pullRequests = PullRequestMonitor(database: h.database,
                                                         service: PullRequestService(git: TestTools.gitService, gh: gh.service))
        let (goal, sessionId) = try await h.planned(["API"])
        let goalId = try #require(goal.id)
        var task = try #require(h.orchestrator.tasks(goalId: goalId).first)
        task.worktreeId = try await h.addWorktree("feat/api", pr: 5).id
        task.status = .done
        h.orchestrator.saveTask(task)
        #expect(!(await h.call("finish_goal", ["summary": "Klaar."], sessionId: sessionId)).isError)
        await h.orchestrator.merge(goalId: goalId, method: .github, cleanUp: true)
        #expect(try h.database.goal(id: goalId)?.mergePlan?.state == .byUser)
        #expect(try h.database.worktree(id: task.worktreeId!)?.cleanupAfterMerge == true)
        #expect(gh.calls.isEmpty)
        #expect(h.orchestrator.goalsToMerge.isEmpty)
        await h.manager.shutdown()
    }
}
