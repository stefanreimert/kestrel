import Foundation
import Testing
@testable import KestrelCore

/// The left column of the main screen (Besluiten, *Hoofdscherm: de boom*): main agent › delegated agent › helper, the
/// filters, the search field and the counts.
struct MainTreeTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    func worktree(_ id: Int64, repo: Int64 = 1, name: String, minutes: Double, parent: Int64? = nil,
                  status: WorktreeState = .active, pr: Int? = nil) -> Worktree {
        var worktree = Worktree(id: id, repoId: repo, path: "/tmp/wt/\(id)", branch: "kestrel/\(name.lowercased())",
                                baseBranch: "origin/main", port: 3000 + Int(id), createdAt: at(minutes), prNumber: pr,
                                status: status)
        worktree.name = name
        worktree.parentWorktreeId = parent
        return worktree
    }

    func session(_ id: Int64, worktree: Int64, status: SessionStatus, minutes: Double = 0) -> Session {
        Session(id: id, worktreeId: worktree, title: "s\(id)", model: .sonnet, permissionMode: .default, status: status,
                startedAt: at(minutes), lastActivityAt: at(minutes))
    }

    func question(_ id: Int64, session: Int64, text: String, minutes: Double, agentId: String? = nil) -> PendingRequest {
        let input: JSONValue = .object(["questions": .array([.object([
            "question": .string(text), "header": .string("Vraag"),
            "options": .array([.object(["label": .string("Ja")])]),
        ])])])
        var request = PermissionRequest(requestId: "r\(id)", toolName: "AskUserQuestion", input: input)
        request.agentId = agentId
        var record = PendingRequest(sessionId: session, request: request, createdAt: at(minutes))
        record.id = id
        return record
    }

    func helper(_ id: String, parent: String? = nil, subject: String, status: SubagentNode.Status = .running,
                minutes: Double = 0, model: String = "haiku") -> SubagentNode {
        SubagentNode(id: id, kind: .agent, parentId: parent, depth: parent == nil ? 1 : 2, name: "general-purpose",
                     subject: subject, model: model, status: status, activity: status == .running ? "Read src/a.ts" : nil,
                     startedAt: at(minutes))
    }

    /// Two projects. In Kasboek a main agent (waiting on its agents) with two delegated agents: one busy with two
    /// helpers (one done), one that asks something. Next to it one in review and one merged. In Dagboek one that failed.
    func snapshot() -> WorkspaceSnapshot {
        var s = WorkspaceSnapshot()
        s.projects = [Project(id: 1, name: "Kasboek"), Project(id: 2, name: "Dagboek")]
        s.repos = [
            Repo(id: 1, name: "kasboek", path: "/tmp/r", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/wt",
                 portRangeStart: 3000, portRangeEnd: 3100),
            Repo(id: 2, name: "dagboek", path: "/tmp/o", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/wt",
                 portRangeStart: 3000, portRangeEnd: 3100),
        ]
        s.projectOfRepo = [1: 1, 2: 2]
        s.worktrees = [
            worktree(10, name: "Valuta", minutes: 0),
            worktree(11, name: "Koersen", minutes: 5, parent: 10),
            worktree(12, name: "Euro", minutes: 6, parent: 10),
            worktree(13, name: "Export", minutes: 1, status: .prOpen, pr: 42),
            worktree(14, name: "Oud", minutes: -60, status: .merged, pr: 40),
            worktree(20, repo: 2, name: "iOS", minutes: 2),
        ]
        var failed = session(6, worktree: 20, status: .failed, minutes: 2)
        failed.lastError = "build faalt: signing-certificaat ontbreekt\nmeer"
        s.sessions = [
            session(1, worktree: 10, status: .idle),
            session(2, worktree: 11, status: .running, minutes: 5),
            session(3, worktree: 12, status: .waiting, minutes: 6),
            session(4, worktree: 13, status: .review, minutes: 1),
            session(5, worktree: 14, status: .done, minutes: -60),
            failed,
        ]
        s.working = [2]
        s.activity = [2: "schrijft een cache"]
        s.requests = [question(1, session: 3, text: "Ook in de detailweergave?", minutes: 8)]
        return s
    }

    var helpers: [Int64: AgentTree] {
        [2: AgentTree(restoring: [
            helper("a", subject: "API-limieten", status: .done, minutes: 5),
            helper("b", subject: "Testdata", minutes: 7),
        ])]
    }

    func tree(_ options: TreeOptions = TreeOptions(), snapshot: WorkspaceSnapshot? = nil) -> MainTree {
        MainTree(workspace: Workspace(snapshot ?? self.snapshot()), helpers: helpers, options: options)
    }

    func titles(_ tree: MainTree, project: Int = 0) -> [String] {
        tree.projects[project].rows.map { String(repeating: "  ", count: $0.depth) + $0.title }
    }

    // MARK: The tree

    @Test func mainAgentDelegatedAgentAndHelperAreLayers() {
        let tree = tree()
        #expect(tree.projects.map(\.project.name) == ["Dagboek", "Kasboek"])
        #expect(titles(tree, project: 1) == [
            "Oud",
            "Valuta",
            "  Koersen",
            "    API-limieten",
            "    Testdata",
            "  Euro",
            "Export",
        ])
        let rows = tree.projects[1].rows
        #expect(rows[1].hasChildren && rows[2].hasChildren && !rows[3].hasChildren)
        #expect(rows[3].model == .haiku)
    }

    @Test func aRowCountsEveryLayerUnderIt() throws {
        let tree = tree()
        let valuta = try #require(tree.row(id: "feature-10"))
        // Koersen and Testdata are busy, Euro waits, API-limieten is done.
        #expect(valuta.below == TreeCounts(busy: 2, waiting: 1, failed: 0, done: 1))
        let koersen = try #require(tree.row(id: "feature-11"))
        #expect(koersen.below == TreeCounts(busy: 1, waiting: 0, failed: 0, done: 1))
    }

    @Test func projectsAndTheStatusLineCountEverything() {
        let tree = tree()
        let kasboek = tree.projects[1]
        // Koersen and its helper Testdata busy; Euro asks. Export's open PR waits on GitHub, not in Kestrel.
        #expect(kasboek.counts.busy == 2)
        #expect(kasboek.counts.waiting == 1)
        #expect(kasboek.counts.failed == 0)
        #expect(tree.projects[0].counts.failed == 1)
        #expect(tree.counts == TreeCounts(busy: 2, waiting: 1, failed: 1, done: 2))
    }

    @Test func theSecondLineSaysWhatItDoesOrAsks() throws {
        let tree = tree()
        #expect(try #require(tree.row(id: "feature-10")).line == "wacht op zijn agents")
        #expect(try #require(tree.row(id: "feature-11")).line == "schrijft een cache")
        let euro = try #require(tree.row(id: "feature-12"))
        #expect(euro.line == "vraagt: Ook in de detailweergave?")
        #expect(euro.canAnswer)
        #expect(euro.trailing == .since(at(8)))
        let export = try #require(tree.row(id: "feature-13"))
        #expect(export.line == "PR open, wacht op jouw review")
        #expect(export.trailing == .text("PR #42"))
        #expect(!export.canAnswer)
        let ios = try #require(tree.row(id: "feature-20"))
        #expect(ios.line == "build faalt: signing-certificaat ontbreekt")
        #expect(ios.trailing == .text("fout"))
        let done = try #require(tree.row(id: MainTree.helperRowId(sessionId: 2, taskId: "a")))
        #expect(done.line == "verslag teruggegeven")
        #expect(done.trailing == .text("klaar"))
        #expect(try #require(tree.row(id: MainTree.helperRowId(sessionId: 2, taskId: "b"))).line == "Read src/a.ts")
    }

    @Test func whenItsAgentsAreDoneTheirWorkIsNotMergedYet() throws {
        var s = snapshot()
        s.sessions = s.sessions.map { var session = $0; if session.id == 2 || session.id == 3 { session.status = .idle }; return session }
        s.working = []
        s.requests = []
        let tree = MainTree(workspace: Workspace(s), helpers: [:])
        let valuta = try #require(tree.row(id: "feature-10"))
        #expect(valuta.state == .awaitingAgents)
        #expect(valuta.line == "agents klaar, nog niet samengevoegd")
        // Once they are merged in and cleaned up, it is back to you.
        s.worktrees.removeAll { $0.parentWorktreeId == 10 }
        let after = MainTree(workspace: Workspace(s), helpers: [:])
        #expect(try #require(after.row(id: "feature-10")).line == "wacht op je bericht")
    }

    // MARK: Who reviews (Besluiten, *Review alleen waar het hoort*)

    /// Valuta and its two agents all finished a turn with changes.
    func allDone() -> WorkspaceSnapshot {
        var s = snapshot()
        s.sessions = s.sessions.map { var session = $0; if [1, 2, 3].contains(session.id) { session.status = .review }; return session }
        s.working = []
        s.requests = []
        return s
    }

    @Test func aDelegatedAgentHandsItsWorkToItsMainAgent() throws {
        let workspace = Workspace(allDone())
        let tree = MainTree(workspace: workspace, helpers: [:])
        let koersen = try #require(tree.row(id: "feature-11"))
        #expect(koersen.state == .handedIn)
        #expect(koersen.line == "klaar, wacht op samenvoegen")
        // Not yours to review, and neither is the main agent while their work is not in its branch.
        #expect(workspace.reviews.isEmpty)
        #expect(workspace.waiting.allSatisfy { $0.nodeId == "feature-20" })
        let valuta = try #require(tree.row(id: "feature-10"))
        #expect(valuta.state == .awaitingAgents)
        #expect(valuta.line == "agents klaar, nog niet samengevoegd")
        #expect(valuta.below == TreeCounts(done: 2))
        #expect(tree.projects[1].counts.reviews == 0)
    }

    /// Half work does not wait to be merged, and its main agent's agents are not done.
    @Test func aDelegatedAgentThatWasInterruptedIsNotDone() throws {
        var s = allDone()
        let index = try #require(s.sessions.firstIndex { $0.worktreeId == 11 })
        s.sessions[index].cutShort = .user
        let tree = MainTree(workspace: Workspace(s), helpers: [:])
        let koersen = try #require(tree.row(id: "feature-11"))
        #expect(koersen.state == .stopped)
        #expect(koersen.line == "onderbroken, nog niet af")
        #expect(tree.row(id: "feature-10")?.line == "wacht op zijn agents")
    }

    @Test func aMainAgentIsForReviewOnceItsAgentsAreMergedIn() throws {
        var s = allDone()
        // Koersen is merged in and cleaned up; Euro still stands.
        s.worktrees.removeAll { $0.id == 11 }
        #expect(Workspace(s).reviews.isEmpty)
        s.worktrees.removeAll { $0.id == 12 }
        let workspace = Workspace(s)
        #expect(workspace.reviews.map(\.nodeId) == ["feature-10"])
        let tree = MainTree(workspace: workspace, helpers: [:])
        let valuta = try #require(tree.row(id: "feature-10"))
        #expect(valuta.state == .review)
        #expect(valuta.line == "klaar, wacht op jouw review")
        #expect(tree.projects[1].counts.reviews == 1)
    }

    @Test func whileAnAgentStillWorksTheMainAgentWaitsOnIt() throws {
        var s = allDone()
        s.sessions[1].status = .running
        s.working = [2]
        let tree = MainTree(workspace: Workspace(s), helpers: [:])
        let valuta = try #require(tree.row(id: "feature-10"))
        #expect(valuta.state == .awaitingAgents)
        #expect(valuta.line == "wacht op zijn agents")
        // An agent that asks you something is not done either.
        s.sessions[1].status = .waiting
        s.working = []
        #expect(try #require(MainTree(workspace: Workspace(s), helpers: [:]).row(id: "feature-10")).line == "wacht op zijn agents")
    }

    @Test func aDelegatedAgentWithoutItsMainAgentStandsOnItsOwn() throws {
        var s = allDone()
        s.worktrees.removeAll { $0.id == 10 }
        let workspace = Workspace(s)
        #expect(workspace.node(worktreeId: 11)?.state == .review)
        #expect(Set(workspace.reviews.map(\.nodeId)) == ["feature-11", "feature-12"])
    }

    // MARK: Time and progress

    @Test func theTimeIsHowLongTheTurnRunsOrSinceItLastDidSomething() throws {
        var s = snapshot()
        s.turnStarted = [2: at(40)]
        s.sessions[0].lastActivityAt = at(30)
        let tree = tree(snapshot: s)
        // Koersen was made at 5 and works since 40; Valuta's last turn ended at 30.
        #expect(try #require(tree.row(id: "feature-11")).trailing == .since(at(40)))
        #expect(try #require(tree.row(id: "feature-10")).trailing == .since(at(30)))
    }

    @Test func aRowCarriesProgressAndMarks() throws {
        var s = snapshot()
        s.progress = [2: TaskProgress(done: 3, total: 7)]
        s.marks = [11: [AgentMark(kind: .conflict, tone: .warn, text: "Conflict met main in 2 bestanden")]]
        let koersen = try #require(tree(snapshot: s).row(id: "feature-11")?.node)
        #expect(koersen.progress?.label == "3/7")
        #expect(koersen.marks.map(\.text) == ["Conflict met main in 2 bestanden"])
        #expect(try #require(tree(snapshot: s).row(id: "feature-12")?.node).progress == nil)
    }

    @Test func aHelperThatAsksWaitsForYou() throws {
        var s = snapshot()
        s.requests.append(question(2, session: 2, text: "Welke feed?", minutes: 9, agentId: "b"))
        let tree = tree(snapshot: s)
        let row = try #require(tree.row(id: MainTree.helperRowId(sessionId: 2, taskId: "b")))
        #expect(row.state == .waiting)
        #expect(row.line == "vraagt: Welke feed?")
        #expect(row.canAnswer)
        #expect(try #require(tree.row(id: "feature-11")).below.waiting == 1)
    }

    // MARK: Folding

    @Test func aFoldedRowHidesWhatIsUnderIt() throws {
        let tree = tree(TreeOptions(collapsed: ["feature-11"]))
        #expect(titles(tree, project: 1) == ["Oud", "Valuta", "  Koersen", "  Euro", "Export"])
        let koersen = try #require(tree.row(id: "feature-11"))
        #expect(koersen.hasChildren && !koersen.isOpen)
        #expect(tree.parent(of: "feature-12")?.id == "feature-10")
        #expect(tree.parent(of: "feature-10") == nil)
    }

    @Test func manyFinishedHelpersBecomeOneRow() {
        var nodes = (0..<7).map { helper("d\($0)", subject: "Klaar \($0)", status: .done, minutes: Double($0)) }
        nodes.append(helper("r", subject: "Loopt", minutes: 8))
        let tree = MainTree(workspace: Workspace(snapshot()), helpers: [2: AgentTree(restoring: nodes)])
        let under = tree.projects[1].rows.filter { $0.depth == 2 }.map(\.title)
        #expect(under == ["en nog 2 eerdere hulpagents", "Klaar 2", "Klaar 3", "Klaar 4", "Klaar 5", "Klaar 6", "Loopt"])
    }

    @Test func aHelperSaysHowItEnded() {
        let nodes = [helper("a", subject: "Af", status: .done), helper("b", subject: "Mislukt", status: .failed),
                     helper("c", subject: "Gestopt", status: .stopped)]
        let tree = MainTree(workspace: Workspace(snapshot()), helpers: [2: AgentTree(restoring: nodes)])
        let under = tree.projects[1].rows.filter { $0.depth == 2 }
        #expect(under.map(\.trailing) == [.text("klaar"), .text("fout"), .text("gestopt")])
    }

    /// *Zijn agents* names the helper agent a row is, beside its model (Besluiten, *Vaste hulpagents*).
    @Test func aHelpersRowSaysWhichHelperAgentItIs() {
        var explorer = helper("a", subject: "Waar staat de btw", status: .done)
        explorer.name = "explorer"
        let command = SubagentNode(id: "c", kind: .command, depth: 1, name: "Bash", subject: "npm run dev", startedAt: at(0))
        let tree = MainTree(workspace: Workspace(snapshot()), helpers: [2: AgentTree(restoring: [explorer, helper("b", subject: "Loopt"), command])])
        let under = tree.projects[1].rows.filter { $0.depth == 2 }
        #expect(under.map(\.helperKind) == ["explorer", "general-purpose", nil])
        #expect(under.first?.model == .haiku)
        // An agent with a worktree of its own is no helper agent.
        #expect(tree.rows.filter { $0.node != nil }.allSatisfy { $0.helperKind == nil })
    }

    /// Under the word on the right: why it failed, and that a stopped one has no result.
    @Test func aHelpersLineSaysWhyItEnded() {
        var failed = helper("a", subject: "Mislukt", status: .failed)
        failed.report = "API Error: verbroken\nMeer"
        let nodes = [failed, helper("b", subject: "Zonder verslag", status: .failed), helper("c", subject: "Gestopt", status: .stopped)]
        let tree = MainTree(workspace: Workspace(snapshot()), helpers: [2: AgentTree(restoring: nodes)])
        #expect(tree.projects[1].rows.filter { $0.depth == 2 }.map(\.line) == ["API Error: verbroken", "fout", "niet afgemaakt"])
    }

    /// One light line for a helper that ended; one that failed or still has something under it stays a full row.
    @Test func aFinishedHelperIsOneLine() throws {
        let nodes = [
            helper("a", subject: "Af", status: .done), helper("b", subject: "Mislukt", status: .failed),
            helper("c", subject: "Gestopt", status: .stopped), helper("d", subject: "Loopt"),
            helper("e", subject: "Af, zijn hulpagent niet", status: .done), helper("e1", parent: "e", subject: "Loopt nog"),
            helper("f", subject: "Alles af", status: .done), helper("f1", parent: "f", subject: "Ook af", status: .done),
        ]
        let tree = MainTree(workspace: Workspace(snapshot()), helpers: [2: AgentTree(restoring: nodes)])
        #expect(tree.rows.filter(\.isFinishedHelper).map(\.title) == ["Af", "Gestopt", "Alles af", "Ook af"])
        // An agent that is done is not a helper.
        #expect(try #require(tree.row(id: "feature-14")).state == .merged)
    }

    /// *Nalopen* stands under *Zijn agents* until every delegated agent is done; helpers do not move it.
    @Test func agentsAreOutUntilAllAreDone() throws {
        func out(_ s: WorkspaceSnapshot, helpers: [Int64: AgentTree] = [:]) -> Bool {
            let rows = MainTree(workspace: Workspace(s), helpers: helpers).rows
            return TreeRow.hasAgentsOut(rows.filter { ["feature-11", "feature-12"].contains($0.id) || $0.node == nil })
        }
        var s = snapshot()
        #expect(out(s))
        // Koersen is done; Euro still asks something.
        s.working = []
        s.sessions[1].status = .review
        #expect(out(s))
        s.requests = []
        s.sessions[2].status = .review
        #expect(!out(s))
        // A helper of the main agent itself.
        #expect(!out(s, helpers: [1: AgentTree(restoring: [helper("a", subject: "Zoekt")])]))
        // Koersen's own helper still works: Koersen is not done.
        #expect(out(s, helpers: helpers))
        s.sessions[1].status = .failed
        #expect(out(s))
        #expect(!TreeRow.hasAgentsOut([]))
    }

    func command(_ id: String, parent: String? = nil, subject: String, status: SubagentNode.Status = .running,
                 minutes: Double = 0) -> SubagentNode {
        SubagentNode(id: id, kind: .command, parentId: parent, depth: parent == nil ? 1 : 2, name: "Bash",
                     subject: subject, status: status, isBackground: true, startedAt: at(minutes))
    }

    @Test func aBackgroundCommandShowsOnlyWhileItRuns() throws {
        var nodes = (0..<7).map { command("c\($0)", subject: "npm test \($0)", status: .done, minutes: Double($0)) }
        nodes += [
            helper("a", subject: "API-limieten", status: .done, minutes: 7),
            command("r", subject: "npm run dev", minutes: 8),
            helper("b", subject: "Testdata", minutes: 9),
            command("b1", parent: "b", subject: "sleep 5", status: .stopped, minutes: 9),
            command("b2", parent: "b", subject: "tail -f log", minutes: 10),
        ]
        let tree = MainTree(workspace: Workspace(snapshot()), helpers: [2: AgentTree(restoring: nodes)])
        #expect(titles(tree, project: 1) == ["Oud", "Valuta", "  Koersen", "    API-limieten", "    npm run dev",
                                             "    Testdata", "      tail -f log", "  Euro", "Export"])
        // Finished commands are not counted as finished helpers, here or in *en nog …*.
        let koersen = try #require(tree.row(id: "feature-11"))
        #expect(koersen.below.done == 1)
        #expect(koersen.below.busy == 3)
    }

    @Test func anAgentWithOnlyFinishedCommandsHasNothingUnderIt() throws {
        let nodes = (0..<3).map { command("c\($0)", subject: "npm test \($0)", status: .done, minutes: Double($0)) }
        let tree = MainTree(workspace: Workspace(snapshot()), helpers: [4: AgentTree(restoring: nodes)])
        let export = try #require(tree.row(id: "feature-13"))
        #expect(!export.hasChildren)
        #expect(export.below == TreeCounts())
    }

    // MARK: Filters

    @Test func busyShowsWhatRunsWithTheAgentsAboveIt() {
        // A folded row opens when a filter is on: nothing that matches stays out of view.
        let tree = tree(TreeOptions(filter: .busy, collapsed: ["feature-10", "feature-11"]))
        #expect(tree.projects.count == 2)
        #expect(titles(tree, project: 1) == ["Valuta", "  Koersen", "    Testdata"])
        #expect(tree.projects[0].rows.isEmpty)
        #expect(!tree.rows.contains { !$0.isOpen })
    }

    @Test func waitingShowsQuestionsReviewsAndErrors() {
        let tree = tree(TreeOptions(filter: .waiting))
        #expect(titles(tree, project: 0) == ["iOS"])
        #expect(titles(tree, project: 1) == ["Valuta", "  Euro"])
    }

    // MARK: The queue

    /// Dagboek gets an agent in the queue, with the reason the sessions give for it.
    func queued(_ reason: QueueReason?) -> WorkspaceSnapshot {
        var s = snapshot()
        s.worktrees.append(worktree(21, repo: 2, name: "Widget", minutes: 9))
        s.sessions.append(session(7, worktree: 21, status: .queued, minutes: 9))
        if let reason { s.queueReasons[7] = reason }
        return s
    }

    @Test func busyShowsAgentsInTheQueue() {
        #expect(titles(tree(TreeOptions(filter: .busy), snapshot: queued(.slots)), project: 0) == ["Widget"])
        let held = tree(TreeOptions(filter: .busy), snapshot: queued(.hold(.fiveHour(percent: 95))))
        #expect(titles(held, project: 0) == ["Widget"])
        // It does not wait for you: *Nu starten* is there, but nothing stands still until you act.
        #expect(titles(tree(TreeOptions(filter: .waiting), snapshot: queued(.slots)), project: 0) == ["iOS"])
    }

    @Test func aQueuedAgentSaysWhyItWaits() throws {
        let slots = try #require(tree(snapshot: queued(.slots)).row(id: "feature-21"))
        #expect(slots.state == .queued)
        #expect(slots.line == "in de wachtrij: alle plekken bezet")
        #expect(slots.node?.marks.isEmpty == true)
        #expect(slots.node?.queueReason?.canStartNow == true)
        let unknown = try #require(tree(snapshot: queued(nil)).row(id: "feature-21"))
        #expect(unknown.line == "in de wachtrij")
    }

    @Test func anAgentHeldAtTheLimitGetsAnOrangeMark() throws {
        let fiveHour = try #require(tree(snapshot: queued(.hold(.fiveHour(percent: 95)))).row(id: "feature-21"))
        #expect(fiveHour.line == "in de wachtrij: 5-uurslimiet op 95% of hoger")
        let mark = try #require(fiveHour.node?.marks.first)
        #expect(mark.kind == .limit && mark.tone == .warn && mark.kind.showsInTree)
        #expect(mark.text.hasSuffix("Met Nu starten begint hij toch."))
        #expect(fiveHour.node?.queueReason?.canStartNow == true)

        let week = try #require(tree(snapshot: queued(.hold(.week(percent: 90)))).row(id: "feature-21"))
        #expect(week.line == "in de wachtrij: weeklimiet op 90% of hoger")
        #expect(week.node?.marks.map(\.kind) == [.limit])

        // At the limit itself nothing can start: the mark says it goes on by itself.
        let reached = try #require(tree(snapshot: queued(.limitReached(until: at(60)))).row(id: "feature-21"))
        #expect(reached.line == "in de wachtrij: abonnementslimiet bereikt")
        #expect(reached.node?.marks.first?.text == "Je abonnementslimiet is bereikt. Hij start vanzelf na de reset.")
        #expect(reached.node?.queueReason?.canStartNow == false)
    }

    @Test func theLimitMarkComesBeforeWhatToezichtSaw() throws {
        var s = queued(.hold(.fiveHour(percent: 95)))
        s.marks[21] = [AgentMark(kind: .baseMoved, tone: .info, text: "main raakt a.swift")]
        let row = try #require(tree(snapshot: s).row(id: "feature-21"))
        #expect(row.node?.marks.map(\.kind) == [.limit, .baseMoved])
    }

    @Test func aReasonForASessionThatStartedIsIgnored() throws {
        var s = queued(.hold(.fiveHour(percent: 95)))
        s.sessions[s.sessions.count - 1].status = .running
        let row = try #require(tree(snapshot: s).row(id: "feature-21"))
        #expect(row.state == .running)
        #expect(row.node?.queueReason == nil)
        #expect(row.node?.marks.isEmpty == true)
    }

    @Test func anAgentInReviewWaitsForYou() throws {
        var s = snapshot()
        s.worktrees[3].status = .active
        s.worktrees[3].prNumber = nil
        let tree = tree(snapshot: s)
        let export = try #require(tree.row(id: "feature-13"))
        #expect(export.state == .review)
        #expect(export.line == "klaar, wacht op jouw review")
        #expect(!export.canAnswer)
        // A review is not something an agent stands still for: it has its own count.
        #expect(tree.projects[1].counts.waiting == 1)
        #expect(tree.projects[1].counts.reviews == 1)
        #expect(self.tree(TreeOptions(filter: .waiting), snapshot: s).rows.map(\.title) == ["iOS", "Valuta", "Euro", "Export"])
    }

    // MARK: Search

    @Test func searchFindsAgentsByNameOrBranchWithTheirParents() {
        let tree = tree(TreeOptions(query: "eurö"))
        #expect(tree.projects.map(\.project.name) == ["Kasboek"])
        #expect(titles(tree, project: 0) == ["Valuta", "  Euro"])
        let byBranch = self.tree(TreeOptions(query: "kestrel/export"))
        #expect(byBranch.rows.map(\.title) == ["Export"])
        let helper = self.tree(TreeOptions(query: "testdata"))
        #expect(helper.rows.map(\.title) == ["Valuta", "Koersen", "Testdata"])
    }

    @Test func searchingAProjectShowsAllOfIt() {
        let tree = tree(TreeOptions(query: "dagboek"))
        #expect(tree.projects.map(\.project.name) == ["Dagboek"])
        #expect(titles(tree, project: 0) == ["iOS"])
        // The filter still counts within it.
        #expect(self.tree(TreeOptions(filter: .busy, query: "dagboek")).projects.first?.rows.isEmpty == true)
    }

    // MARK: Repos (Besluiten, *Repo's in de boom*)

    func repo(_ id: Int64, _ name: String) -> Repo {
        Repo(id: id, name: name, path: "/tmp/\(id)", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/wt",
             portRangeStart: 3000, portRangeEnd: 3100)
    }

    /// Kasboek gets two more repos: Api with one agent, and leeg without agents.
    func moreRepos() -> WorkspaceSnapshot {
        var s = snapshot()
        s.repos += [repo(3, "Api"), repo(4, "leeg")]
        s.projectOfRepo[3] = 1
        s.projectOfRepo[4] = 1
        s.worktrees.append(worktree(30, repo: 3, name: "Endpoint", minutes: 3))
        s.sessions.append(session(30, worktree: 30, status: .running, minutes: 3))
        return s
    }

    func groups(_ tree: MainTree, project: Int = 1) -> [String: [String]] {
        Dictionary(uniqueKeysWithValues: tree.projects[project].groups.map { group in
            (group.repo?.name ?? "", group.rows.map { String(repeating: "  ", count: $0.depth) + $0.title })
        })
    }

    @Test func aProjectWithMoreReposHasAHeadingPerRepo() {
        let tree = MainTree(workspace: Workspace(moreRepos()), helpers: helpers)
        let kasboek = tree.projects[1]
        #expect(kasboek.showsRepos)
        // By name, whatever the case; a repo without agents keeps its heading.
        #expect(kasboek.groups.map { $0.repo?.name } == ["Api", "kasboek", "leeg"])
        #expect(groups(tree)["Api"] == ["Endpoint"])
        // Delegated agents and helpers stay under their main agent.
        #expect(groups(tree)["kasboek"] == ["Oud", "Valuta", "  Koersen", "    API-limieten", "    Testdata", "  Euro", "Export"])
        #expect(groups(tree)["leeg"] == [])
        // ↑↓ go through the repos in that order.
        #expect(kasboek.rows.map(\.title).prefix(3) == ["Endpoint", "Oud", "Valuta"])
        #expect(tree.parent(of: "feature-11")?.title == "Valuta")
        #expect(kasboek.counts.busy == 3)
    }

    @Test func aProjectWithOneRepoHasNoHeading() {
        let tree = MainTree(workspace: Workspace(moreRepos()), helpers: helpers)
        let dagboek = tree.projects[0]
        #expect(!dagboek.showsRepos)
        #expect(dagboek.groups.count == 1)
        #expect(dagboek.rows.map(\.title) == ["iOS"])
    }

    @Test func aFilterOrSearchHidesReposWithoutRows() {
        let waiting = MainTree(workspace: Workspace(moreRepos()), helpers: helpers, options: TreeOptions(filter: .waiting))
        #expect(waiting.projects[1].groups.map { $0.repo?.name } == ["kasboek"])
        let search = MainTree(workspace: Workspace(moreRepos()), helpers: helpers, options: TreeOptions(query: "endpoint"))
        #expect(search.projects.map(\.project.name) == ["Kasboek"])
        #expect(search.projects[0].groups.map { $0.repo?.name } == ["Api"])
        // Nothing in Kasboek waits once Euro's question is gone: no headings, so the project says nothing matches.
        var quiet = moreRepos()
        quiet.requests = []
        quiet.sessions = quiet.sessions.map { var session = $0; if session.id == 3 { session.status = .idle }; return session }
        let none = MainTree(workspace: Workspace(quiet), helpers: helpers, options: TreeOptions(filter: .waiting))
        #expect(none.projects[1].project.name == "Kasboek")
        #expect(none.projects[1].groups.isEmpty)
        #expect(!none.projects[1].showsRepos)
    }

    @Test func aNewAgentStandsUnderItsRepo() throws {
        var s = moreRepos()
        var draft = AgentDraft(projectId: 1, repoId: 4, model: .sonnet, createdAt: at(20))
        s.drafts = [draft]
        #expect(groups(MainTree(workspace: Workspace(s), helpers: [:]))["leeg"] == ["Nieuwe agent"])
        // Choosing another repo in *in ‹repo›* moves it there, on top.
        draft.repoId = 3
        s.drafts = [draft]
        let moved = MainTree(workspace: Workspace(s), helpers: [:])
        #expect(groups(moved)["Api"] == ["Nieuwe agent", "Endpoint"])
        #expect(groups(moved)["leeg"] == [])
    }

    @Test func theRepoIsNamedBesideTheProjectOnlyWithMoreRepos() {
        let workspace = Workspace(moreRepos())
        #expect(workspace.repoToShow(3, projectId: 1)?.name == "Api")
        #expect(workspace.repoToShow(2, projectId: 2) == nil)
        #expect(workspace.repoToShow(nil, projectId: 1) == nil)
    }
}

/// The menu bar panel's lists, from the same tree.
struct MenuBarListTests {
    let fixture = MainTreeTests()

    @Test func agentsAtWorkAreEveryLayerWithWhoTheyWorkFor() {
        let lines = MenuBarSummary.agentsAtWork(fixture.tree())
        // Valuta waits on its agents, Koersen works for it, Testdata is a helper of Koersen.
        #expect(lines.map(\.title) == ["Valuta", "Koersen", "Testdata"])
        #expect(lines.map(\.context) == ["wacht op zijn agents", "agent van Valuta", "hulpagent van Koersen"])
        #expect(lines[2].model == .haiku)
        #expect(MenuBarSummary.agentsAtWork(fixture.tree(), limit: 1).count == 1)
    }

    @Test func waitingItemsShowTheirPathAndReviewsAreDone() {
        let workspace = Workspace(fixture.snapshot())
        let question = workspace.waiting.first { $0.kind == .question }
        #expect(question.map { MenuBarSummary.crumb($0, in: workspace) } == "Kasboek › Valuta › Euro")
        var snapshot = fixture.snapshot()
        snapshot.sessions[3].status = .review
        snapshot.worktrees[3].status = .active
        let summary = MenuBarSummary(Workspace(snapshot), cost: { _ in 0 })
        #expect(summary.done.map(\.title) == ["Export"])
        #expect(!summary.forYou.contains { $0.kind == .review })
        // The number on the icon is what an agent stands still for: Euro's question and the failed iOS, not the review.
        #expect(summary.waitingCount == 2)
        #expect(summary.badge == "2")
        #expect(summary.reviewCount == 1)
    }
}
