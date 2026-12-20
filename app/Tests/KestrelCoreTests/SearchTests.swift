import Foundation
import Testing
@testable import KestrelCore

/// ⌘K: finding and ranking (spec, *Zoeken*).
struct SearchTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    /// Busmaatschappij (repo 1) with an agent at work, one with a PR, one that waits and a merged one; Ziekenhuis
    /// (repo 2) with an agent at work.
    func workspace() -> Workspace {
        var s = WorkspaceSnapshot()
        s.projects = [Project(id: 1, name: "Busmaatschappij"), Project(id: 2, name: "Ziekenhuis")]
        s.repos = [repo(1, "bus"), repo(2, "zorg")]
        s.projectOfRepo = [1: 1, 2: 2]
        var withPR = worktree(101, branch: "feat/teksten", minutes: 3)
        withPR.prNumber = 57
        withPR.status = .prOpen
        s.worktrees = [
            worktree(100, branch: "feat/realtime", minutes: 2),
            withPR,
            worktree(102, branch: "fix/café-login", minutes: 4),
            worktree(103, branch: "feat/vertraging-oud", minutes: 1, status: .merged),
            worktree(200, repo: 2, branch: "feat/vertraging-live", minutes: 5),
        ]
        s.sessions = [
            session(2, worktree: 100, title: "Realtime koppeling", status: .running, minutes: 2, model: .opus),
            session(3, worktree: 101, title: "Teksten en vertalingen", status: .idle, minutes: 3),
            session(4, worktree: 102, title: "Inloggen repareren", status: .waiting, minutes: 4),
            session(5, worktree: 103, title: "Vertraging oud", status: .idle, minutes: 1),
            session(6, worktree: 200, title: "Vertraging live tonen", status: .running, minutes: 5),
        ]
        s.working = [2, 6]
        return Workspace(s)
    }

    func repo(_ id: Int64, _ name: String) -> Repo {
        Repo(id: id, name: name, path: "/tmp/\(name)", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/wt",
             portRangeStart: 5000, portRangeEnd: 5100)
    }

    func worktree(_ id: Int64, repo: Int64 = 1, branch: String, minutes: Double, status: WorktreeState = .active) -> Worktree {
        Worktree(id: id, repoId: repo, path: "/tmp/wt/\(branch)", branch: branch, baseBranch: "origin/main",
                 port: nil, createdAt: at(minutes), status: status)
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

    @Test func findsAgentsWithTheirProject() {
        let results = SearchIndex(workspace()).search("vertraging")
        // The running agent first; the merged one below it.
        #expect(titles(results, .work) == ["Vertraging live tonen", "Vertraging oud"])
        #expect(results.first?.detail == "Ziekenhuis · Sonnet · bezig · feat/vertraging-live")
        #expect(results.first?.target == .node("feature-200"))
        #expect(titles(results, .places).isEmpty)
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
        #expect(byBranch.first?.detail == "Busmaatschappij · Sonnet · wacht op jou · fix/café-login")
        #expect(index.search("#57").first?.detail == "Busmaatschappij · PR #57 · feat/teksten")
    }

    @Test func findsProjectsAndTheirAgents() {
        let results = SearchIndex(workspace()).search("zieken")
        #expect(titles(results, .places) == ["Ziekenhuis"])
        #expect(results.first { $0.section == .places }?.detail == "1 repo · 1 agent")
        // The project's own action: a new agent in it.
        #expect(results.contains { $0.target == .action(.newAgent(projectId: 2)) })
        #expect(results.first { $0.section == .places }?.target == .project(2))
        // An agent matches through the name of its project.
        #expect(titles(results, .work) == ["Vertraging live tonen"])
    }

    @Test func aProjectTellsWhatWaitsAndWhatIsReadyForReviewApart() {
        var s = WorkspaceSnapshot()
        s.projects = [Project(id: 1, name: "Busmaatschappij")]
        s.repos = [repo(1, "bus")]
        s.projectOfRepo = [1: 1]
        s.worktrees = [worktree(100, branch: "feat/a", minutes: 1), worktree(101, branch: "feat/b", minutes: 2),
                       worktree(102, branch: "feat/c", minutes: 3)]
        s.sessions = [session(1, worktree: 100, title: "A", status: .failed, minutes: 1),
                      session(2, worktree: 101, title: "B", status: .review, minutes: 2),
                      session(3, worktree: 102, title: "C", status: .review, minutes: 3)]
        let results = SearchIndex(Workspace(s)).search("busmaat")
        #expect(results.first { $0.section == .places }?.detail == "1 repo · 3 agents · 1 wacht op jou · 2 klaar voor review")
    }

    @Test func generalActionsMatchByName() {
        let index = SearchIndex(workspace())
        #expect(titles(index.search("pauz"), .actions) == ["Alle agents pauzeren"])
        #expect(index.search("pauz").first?.target == .action(.pauseAll))
        #expect(index.search("qqq").isEmpty)
        #expect(index.search("github").first?.target == .action(.fetchFromGitHub))
        #expect(titles(index.search("ophalen"), .actions) == ["Ophalen van GitHub…"])
    }

    /// The menu bar panel (spec, *Menubalk en meldingen*): agents at work with their subagents, and the cost.
    @Test func menuBarCountsAgentsAtWork() {
        let summary = MenuBarSummary(workspace(), cost: { $0.worktreeId == 100 ? 15.2 : 1 }, subagents: [2: 2, 4: 1])
        // Realtime koppeling runs with two subagents; Inloggen repareren waits, but its subagent still works.
        #expect(summary.busy.map(\.title) == ["Realtime koppeling", "Inloggen repareren", "Vertraging live tonen"])
        #expect(summary.busy.map(\.agents) == [3, 1, 1])
        #expect(summary.busy.first?.costUsd == 15.2)
        #expect(summary.busy.first?.nodeId == "feature-100")
        #expect(summary.busyAgents == 2)
        #expect(summary.waitingCount == 0)
        #expect(summary.badge == nil)
        #expect(MenuBarSummary(workspace(), cost: { _ in 0 }).busy.map(\.agents) == [1, 1])
    }

    @Test func emptyQueryShowsWhatWaitsAndRuns() {
        let results = SearchIndex(workspace()).search("  ")
        // Waiting first (Inloggen repareren waits for you), then what runs; finished work stays out.
        #expect(titles(results, .work) == ["Inloggen repareren", "Realtime koppeling", "Vertraging live tonen"])
        #expect(titles(results, .actions).first == "Voor jou")
    }
}
