import Foundation
import Testing
@testable import KestrelCore

/// ⌘K: finding and ranking (PLAN, fase 10 task 2).
struct SearchTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    /// Busmaatschappij (repo 1) with Ritten and Users; Ziekenhuis (repo 2). A goal "Vertraging live tonen" in Ritten
    /// with two subtasks, one with a PR; an own feature in Users; a finished feature "Vertraging oud".
    func workspace() -> Workspace {
        var s = WorkspaceSnapshot()
        s.projects = [Project(id: 1, name: "Busmaatschappij"), Project(id: 2, name: "Ziekenhuis")]
        s.areas = [
            Area(id: 10, projectId: 1, name: Area.crossName, isCross: true),
            Area(id: 11, projectId: 1, name: "Ritten", sortOrder: 1),
            Area(id: 12, projectId: 1, name: "Users", sortOrder: 2),
            Area(id: 20, projectId: 2, name: Area.crossName, isCross: true),
            Area(id: 21, projectId: 2, name: "Operatie", sortOrder: 1),
        ]
        s.paths = [11: [AreaPath(areaId: 11, repoId: 1, path: "src/rides")]]
        s.repos = [repo(1, "bus"), repo(2, "zorg")]
        s.projectOfRepo = [1: 1, 2: 2]
        var withPR = worktree(101, area: 11, branch: "feat/teksten", minutes: 3)
        withPR.prNumber = 57
        withPR.status = .prOpen
        s.worktrees = [
            worktree(100, area: 11, branch: "feat/realtime", minutes: 2),
            withPR,
            worktree(102, area: 12, branch: "fix/café-login", minutes: 4),
            worktree(103, area: 11, branch: "feat/vertraging-oud", minutes: 1, status: .merged),
        ]
        s.sessions = [
            session(1, worktree: 999, title: "Vertraging live tonen", status: .idle, minutes: 1),
            session(2, worktree: 100, title: "Realtime koppeling", status: .running, minutes: 2, model: .opus),
            session(3, worktree: 101, title: "Teksten en vertalingen", status: .idle, minutes: 3),
            session(4, worktree: 102, title: "Inloggen repareren", status: .waiting, minutes: 4),
            session(5, worktree: 103, title: "Vertraging oud", status: .idle, minutes: 1),
        ]
        s.goals = [OrchestratorGoal(id: 7, repoId: 1, areaId: 11, text: "Vertraging live tonen", sessionId: 1,
                                    status: .running, createdAt: at(1))]
        s.tasks = [7: [
            OrchestratorTask(id: 70, goalId: 7, number: 1, title: "Realtime koppeling", prompt: "…", step: 1,
                             worktreeId: 100, sessionId: 2, status: .started, createdAt: at(1)),
            OrchestratorTask(id: 71, goalId: 7, number: 2, title: "Teksten en vertalingen", prompt: "…", step: 1,
                             worktreeId: 101, sessionId: 3, status: .started, createdAt: at(1)),
        ]]
        s.working = [2]
        return Workspace(s)
    }

    func repo(_ id: Int64, _ name: String) -> Repo {
        Repo(id: id, name: name, path: "/tmp/\(name)", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/wt",
             portRangeStart: 5000, portRangeEnd: 5100)
    }

    func worktree(_ id: Int64, area: Int64?, branch: String, minutes: Double, status: WorktreeState = .active) -> Worktree {
        var worktree = Worktree(id: id, repoId: 1, path: "/tmp/wt/\(branch)", branch: branch, baseBranch: "origin/main",
                                port: nil, createdAt: at(minutes), status: status)
        worktree.areaId = area
        return worktree
    }

    func session(_ id: Int64, worktree: Int64, title: String, status: SessionStatus, minutes: Double,
                 model: ModelChoice = .sonnet) -> Session {
        Session(id: id, worktreeId: worktree, title: title, model: model, permissionMode: .default, status: status,
                startedAt: at(minutes), lastActivityAt: at(minutes))
    }

    func titles(_ results: [SearchResult], _ section: SearchResult.Section) -> [String] {
        results.filter { $0.section == section }.map(\.title)
    }

    @Test func titleScoresPreferTheStart() {
        #expect(SearchIndex.titleScore("ritten", word: "ritten") == 100)
        #expect(SearchIndex.titleScore("ritten plannen", word: "rit") == 80)
        #expect(SearchIndex.titleScore("vertraging live tonen", word: "live") == 60)
        #expect(SearchIndex.titleScore("koppeling", word: "pel") == 40)
        #expect(SearchIndex.titleScore("realtime koppeling", word: "rtk") == 10)
        #expect(SearchIndex.titleScore("realtime", word: "xyz") == 0)
        #expect(SearchIndex.normalize("  Café   Ritten ") == "cafe ritten")
    }

    @Test func findsGoalsWithTheirFeaturesAndArea() {
        let results = SearchIndex(workspace(), budgetPercent: [7: 84]).search("vertraging")
        let work = results.filter { $0.section == .work }
        // The goal first; the merged feature below it (a title match, but done); then the subtasks, which match
        // only through the goal's title ("in Vertraging live tonen"), the running one first.
        #expect(work.map(\.title) == ["Vertraging live tonen", "Vertraging oud", "Realtime koppeling", "Teksten en vertalingen"])
        #expect(work.first?.detail == "Busmaatschappij › Ritten · 84% budget")
        #expect(work[2].detail == "in Vertraging live tonen · Opus")
        let teksten = work.first { $0.title == "Teksten en vertalingen" }
        #expect(teksten?.detail == "in Vertraging live tonen · PR #57")
        // The area of the best match comes along, with actions for it and for the goal.
        #expect(titles(results, .places) == ["Ritten"])
        #expect(titles(results, .actions) == ["Nieuw doel in Ritten…", "Ritten bijwerken vanaf main",
                                              "Toezicht: wat kost Vertraging live tonen?"])
        #expect(results.first { $0.section == .actions }?.target == .action(.newGoal(areaId: 11)))
    }

    @Test func everyWordMustMatch() {
        let index = SearchIndex(workspace())
        #expect(titles(index.search("realtime koppeling"), .work) == ["Realtime koppeling"])
        #expect(titles(index.search("realtime ziekenhuis"), .work).isEmpty)
    }

    @Test func findsBranchesAndPullRequests() {
        let index = SearchIndex(workspace())
        #expect(titles(index.search("#57"), .work) == ["Teksten en vertalingen"])
        #expect(titles(index.search("pr 57"), .work) == ["Teksten en vertalingen"])
        // A branch with an accent, typed without it.
        let byBranch = index.search("cafe-login")
        #expect(titles(byBranch, .work) == ["Inloggen repareren"])
        #expect(byBranch.first?.detail == "Busmaatschappij › Users · Sonnet · fix/café-login")
        #expect(titles(byBranch, .places) == ["Users"])
    }

    @Test func findsProjectsAndAreasByPath() {
        let index = SearchIndex(workspace())
        // The project first, then its areas, which match through the project's name.
        #expect(titles(index.search("zieken"), .places) == ["Ziekenhuis", Area.crossName, "Operatie"])
        #expect(index.search("zieken").first { $0.section == .places }?.detail == "Project · 1 onderdeel")
        #expect(titles(index.search("rides"), .places) == ["Ritten"])
        #expect(titles(index.search("oper"), .places) == ["Operatie"])
    }

    @Test func generalActionsMatchByName() {
        let index = SearchIndex(workspace())
        #expect(titles(index.search("pauz"), .actions) == ["Alle agents pauzeren"])
        #expect(index.search("pauz").first?.target == .action(.pauseAll))
        #expect(index.search("qqq").isEmpty)
        #expect(index.search("github").first?.target == .action(.fetchFromGitHub))
        #expect(titles(index.search("ophalen"), .actions) == ["Ophalen van GitHub…"])
    }

    /// The menu bar panel (PLAN, fase 10 task 1): agents per goal with their subagents, and the cost.
    @Test func menuBarCountsAgentsPerGoal() {
        let summary = MenuBarSummary(workspace(), cost: { $0.isGoal ? 15.2 : 1 }, subagents: [2: 2, 4: 1])
        // The goal: its running subtask with two subagents. The own feature waits, but its subagent still works.
        #expect(summary.busy.map(\.title) == ["Vertraging live tonen", "Inloggen repareren"])
        #expect(summary.busy.map(\.agents) == [3, 1])
        #expect(summary.busy.first?.costUsd == 15.2)
        #expect(summary.busy.first?.nodeId == "goal-7")
        #expect(summary.busyAgents == 1)
        #expect(summary.waitingCount == 0)
        #expect(summary.badge == nil)
        #expect(MenuBarSummary(workspace(), cost: { _ in 0 }).busy.map(\.agents) == [1])
    }

    @Test func emptyQueryShowsWhatWaitsAndRuns() {
        let results = SearchIndex(workspace()).search("  ")
        // Waiting first (Inloggen repareren waits for you), then what runs; finished work stays out.
        #expect(titles(results, .work) == ["Inloggen repareren", "Realtime koppeling", "Vertraging live tonen"])
        #expect(titles(results, .actions).first == "Voor jou")
    }
}
