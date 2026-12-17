import Foundation
import Testing
@testable import KestrelCore

/// Whose move it is when an agent is done (Besluiten, *Review alleen waar het hoort*).
struct HandoverTests {
    func worktree(_ id: Int64, parent: Int64? = nil, status: WorktreeState = .active, merged: Bool = false) -> Worktree {
        var worktree = Worktree(id: id, repoId: 1, path: "/tmp/wt/\(id)", branch: "kestrel/\(id)", baseBranch: "origin/main",
                                port: nil, status: status)
        worktree.parentWorktreeId = parent
        if merged { worktree.mergedIntoParentAt = Date(timeIntervalSince1970: 1_800_000_000) }
        return worktree
    }

    @Test func aMainAgentWaitsOnItsAgentsUntilTheyAreMergedIn() {
        let main = worktree(1), agent = worktree(2, parent: 1), alone = worktree(3)
        let handovers = Handovers([main, agent, alone])
        #expect(handovers.of(main) == .awaitingAgents)
        #expect(handovers.of(agent) == .delegated)
        #expect(handovers.of(alone) == .main)
        // Merged in and removed, or merged in and about to be removed: nothing is out any more.
        #expect(Handovers([main, worktree(2, parent: 1, status: .removed)]).of(main) == .main)
        #expect(Handovers([main, worktree(2, parent: 1, merged: true)]).of(main) == .main)
    }

    @Test func anAgentWhoseMainAgentIsGoneStandsOnItsOwn() {
        let agent = worktree(2, parent: 1)
        #expect(Handovers([agent]).of(agent) == .main)
        #expect(Handovers([worktree(1, status: .removed), agent]).of(agent) == .main)
    }
}

/// The small mark on an agent's row: conflicts from the checks and what Toezicht saw.
struct AgentMarkTests {
    func worktree(_ id: Int64, name: String) -> Worktree {
        var worktree = Worktree(id: id, repoId: 1, path: "/tmp/wt/\(id)", branch: "kestrel/\(name.lowercased())",
                                baseBranch: "origin/main", port: nil)
        worktree.name = name
        return worktree
    }

    func signal(_ kind: SignalRecord.Kind, _ tone: SignalRecord.Tone, subject: String, title: String,
                session: Int64? = nil, worktree: Int64? = nil, resolved: Bool = false) -> SignalRecord {
        SignalRecord(kind: kind, tone: tone, subject: subject, title: title, text: "", sessionId: session,
                     worktreeId: worktree, resolvedAt: resolved ? Date() : nil)
    }

    @Test func conflictsAndOpenSignalsBecomeMarksOrangeFirst() {
        let worktrees = [worktree(1, name: "Valuta"), worktree(2, name: "Export"), worktree(3, name: "Rustig")]
        let signals = RepoSignals(repoId: 1, base: "origin/main", worktrees: [
            // A conflict says enough: no blue mark for the files main touches.
            WorktreeSignals(worktreeId: 1, branch: "kestrel/valuta", behind: 1, baseTouches: ["a.ts"], baseConflicts: ["a.ts", "b.ts"]),
            WorktreeSignals(worktreeId: 2, branch: "kestrel/export", behind: 3),
            WorktreeSignals(worktreeId: 3, branch: "kestrel/rustig"),
            WorktreeSignals(worktreeId: 4, branch: "kestrel/achter", behind: 2, baseTouches: ["e.ts", "f.ts", "g.ts"]),
        ], overlaps: [
            WorktreeOverlap(first: 1, second: 2, files: ["c.ts"], conflicts: ["c.ts"]),
            // The same files without a conflict is no mark.
            WorktreeOverlap(first: 2, second: 3, files: ["d.ts"]),
        ])
        let session = Session(id: 7, worktreeId: 2, title: "Export", model: .sonnet, permissionMode: .auto, status: .running)
        let supervision = [
            signal(.contextFull, .info, subject: "context:session:7", title: "Context 92%: Export", session: 7),
            signal(.stuck, .warn, subject: "stuck:session:7", title: "Gepauzeerd: npm test", session: 7, worktree: 2),
            signal(.quiet, .info, subject: "quiet:session:7:1", title: "Lang stil: Export", session: 7, resolved: true),
            signal(.resumed, .done, subject: "resumed:session:7:2", title: "Hervat door jou: Export", session: 7),
        ]
        let marks = AgentMarks.marks(signals: [signals], supervision: supervision, worktrees: worktrees, sessions: [session])
        #expect(marks[1]?.map(\.text) == ["Conflict met main in 2 bestanden", "Botst met Export in 1 bestand"])
        #expect(marks[2]?.map(\.text) == ["Botst met Valuta in 1 bestand", "Gepauzeerd: npm test", "Context 92%: Export"])
        #expect(marks[2]?.map(\.tone) == [.warn, .warn, .info])
        #expect(marks[3] == nil)
        #expect(marks[4] == [AgentMark(kind: .baseMoved, tone: .info, text: "main raakt e.ts, f.ts en nog 1")])
    }

    @Test func aCollisionBetweenMainAgentsMarksBoth() {
        let overlap = signal(.overlap, .info, subject: "conflict:1-2", title: "Botsing: Valuta en Export", worktree: 1)
        let marks = AgentMarks.marks(signals: [], supervision: [overlap],
                                     worktrees: [worktree(1, name: "Valuta"), worktree(2, name: "Export")], sessions: [])
        #expect(marks[1]?.map(\.kind) == [.overlap])
        #expect(marks[2]?.map(\.text) == ["Botsing: Valuta en Export"])
        #expect(AgentMarks.signals(about: 2, in: [overlap], sessions: []).count == 1)
        #expect(AgentMarks.signals(about: 3, in: [overlap], sessions: []).isEmpty)
    }
}

/// Claude's own task list, read along from its task tools (NOTES, "Takenlijst").
struct TaskListTests {
    func call(_ name: String, _ input: JSONValue, result: String? = "ok", id: String = UUID().uuidString,
              isError: Bool = false) -> ToolCall {
        ToolCall(id: id, name: name, input: input, result: result, isError: isError)
    }

    @Test func theRecordedTaskToolsGiveTheProgress() throws {
        var conversation = Conversation()
        for line in try Fixtures.lines("task-list.jsonl") {
            conversation.apply(StreamEvent.decode(line).event)
        }
        // The recording: three tasks; a is done, b is in progress.
        #expect(conversation.tasks.items.map(\.subject) == ["Taak a", "Taak b", "Taak c"])
        #expect(conversation.tasks.items.map(\.status) == [.completed, .inProgress, .pending])
        #expect(conversation.tasks.progress == TaskProgress(done: 1, total: 3))
        #expect(conversation.tasks.progress?.label == "1/3")
        #expect(conversation.tasks.current?.subject == "Taak b")
    }

    @Test func aConversationWithoutTasksHasNoProgress() throws {
        var conversation = Conversation()
        for line in try Fixtures.lines("basic-two-turns.jsonl") {
            conversation.apply(StreamEvent.decode(line).event)
        }
        #expect(conversation.tasks.isEmpty)
        #expect(conversation.tasks.progress == nil)
    }

    @Test func tasksAreUpdatedRenamedAndDeleted() {
        var tasks = TaskList()
        tasks.apply(call("TaskCreate", ["subject": "Model"], result: "Task #1 created successfully: Model"))
        tasks.apply(call("TaskCreate", ["subject": "Tests"], result: "Task #2 created successfully: Tests"))
        tasks.apply(call("TaskCreate", ["subject": "Mislukt"], result: "boom", isError: true))
        tasks.apply(call("TaskUpdate", ["taskId": "1", "status": "completed", "subject": "Datamodel"]))
        tasks.apply(call("TaskUpdate", ["taskId": "9", "status": "completed"]))
        // A call without its result yet changes nothing.
        tasks.apply(call("TaskUpdate", ["taskId": "2", "status": "completed"], result: nil))
        #expect(tasks.items.map(\.subject) == ["Datamodel", "Tests"])
        #expect(tasks.progress == TaskProgress(done: 1, total: 2))
        tasks.apply(call("TaskUpdate", ["taskId": "2", "status": "deleted"]))
        #expect(tasks.progress == TaskProgress(done: 1, total: 1))
        // A new round after everything was done starts from nothing.
        tasks.apply(call("TaskCreate", ["subject": "Opruimen"], result: "Task #3 created successfully: Opruimen"))
        #expect(tasks.items.map(\.subject) == ["Opruimen"])
        #expect(tasks.progress == TaskProgress(done: 0, total: 1))
    }

    @Test func theOlderTodoListReplacesEverything() {
        var tasks = TaskList()
        tasks.apply(call("TodoWrite", ["todos": [
            ["content": "Lezen", "status": "completed", "activeForm": "Leest"],
            ["content": "Schrijven", "status": "in_progress", "activeForm": "Schrijft"],
            ["content": "", "status": "pending"],
            ["content": "Testen", "status": "iets nieuws"],
        ]]))
        #expect(tasks.items.map(\.subject) == ["Lezen", "Schrijven", "Testen"])
        #expect(tasks.items.map(\.status) == [.completed, .inProgress, .pending])
        // Other tools and shapes it does not know change nothing.
        tasks.apply(call("TodoWrite", ["todos": "kapot"]))
        tasks.apply(call("Bash", ["command": "ls"]))
        #expect(tasks.progress == TaskProgress(done: 1, total: 3))
    }
}

/// Who wrote a message in an agent's conversation, and Kestrel's own lines in it.
struct MessageSenderTests {
    @Test func aMessageOfTheMainAgentSaysSo() {
        let text = MessageSender.fromMainAgent("Gebruik de helper in src/rates.ts.\nEn commit.", name: "Valuta")
        #expect(text.hasPrefix("Bericht van je hoofdagent Valuta:\n\n"))
        let split = MessageSender.split(text)
        #expect(split.sender == .mainAgent("Valuta"))
        #expect(split.body == "Gebruik de helper in src/rates.ts.\nEn commit.")
        #expect(split.sender.displayName == "Hoofdagent Valuta")
    }

    @MainActor @Test func whatKestrelTellsAMainAgentIsFromKestrel() {
        let split = MessageSender.split(AgentEvents.message(["Agent tests: de beurt is klaar."]))
        #expect(split.sender == .kestrel)
        #expect(split.body.hasPrefix("- Agent tests: de beurt is klaar."))
    }

    @Test func everythingElseIsYours() {
        #expect(MessageSender.split("Bericht van je hoofdagent").sender == .you)
        #expect(MessageSender.split("Bericht van je hoofdagent :").sender == .you)
        let yours = MessageSender.split("Maak de export af.\nMet tests.")
        #expect(yours.sender == .you)
        #expect(yours.body == "Maak de export af.\nMet tests.")
    }

    @Test func aSenderIsRecognisedInEveryLanguage() {
        for language in Localization.supported {
            let header = MessageSender.mainAgentHeader("Valuta", language: language)
            #expect(MessageSender.split(header + "\n\nhoi").sender == .mainAgent("Valuta"), "\(language)")
            #expect(MessageSender.split(MessageSender.kestrelHeader(language: language) + "\n- x").sender == .kestrel)
        }
    }

    @Test func noticesComeBackAtTheirMomentInARebuiltConversation() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func entry(_ role: TranscriptEntry.Role, _ text: String, minutes: Double) -> TranscriptEntry {
            TranscriptEntry(role: role, blocks: [.text(text)], timestamp: start.addingTimeInterval(minutes * 60),
                            isSynthetic: false, isMeta: false)
        }
        let entries = [entry(.user, "Bouw het", minutes: 0), entry(.assistant, "Klaar.", minutes: 1),
                       entry(.user, "En nu de tests", minutes: 10), entry(.assistant, "Ook klaar.", minutes: 11)]
        let conversation = Conversation.from(transcript: entries, notices: [
            (start.addingTimeInterval(20 * 60), "Hervat."),
            (start.addingTimeInterval(5 * 60), "Kestrel heeft origin/main in deze branch gemerged (2 commits)."),
        ])
        #expect(conversation.items.map(\.kind) == [
            .user("Bouw het", images: []), .assistant("Klaar."),
            .notice(.info("Kestrel heeft origin/main in deze branch gemerged (2 commits).")),
            .user("En nu de tests", images: []), .assistant("Ook klaar."), .notice(.info("Hervat.")),
        ])
        #expect(conversation.firstUserItemId == conversation.items.first?.id)
        #expect(Conversation.from(transcript: entries).items.count == 4)
    }
}

/// *Wat er gebeurde* beside a main agent with agents.
struct MainAgentHistoryTests {
    let start = Date(timeIntervalSince1970: 1_800_000_000)

    func at(_ minutes: Double) -> Date { start.addingTimeInterval(minutes * 60) }

    func session(_ status: SessionStatus) -> Session {
        Session(id: 1, worktreeId: 10, title: "Valuta", model: .sonnet, permissionMode: .auto, status: status,
                startedAt: at(0), lastActivityAt: at(40))
    }

    func agent(_ id: Int64, _ name: String, minutes: Double, merged: Double? = nil) -> Worktree {
        var worktree = Worktree(id: id, repoId: 1, path: "/tmp/wt/\(id)", branch: "kestrel/valuta-\(name.lowercased())",
                                baseBranch: "kestrel/valuta", port: nil, createdAt: at(minutes),
                                status: merged == nil ? .active : .removed)
        worktree.name = name
        worktree.parentWorktreeId = 10
        worktree.mergedIntoParentAt = merged.map(at)
        return worktree
    }

    @Test func aMainAgentsHistoryTellsWhatWentOnWithItsAgents() {
        let records = [
            AgentEventRecord(worktreeId: 10, kind: .turnDone, text: "Agent Koersen: de beurt is klaar.", createdAt: at(20),
                             deliveredAt: at(21)),
            AgentEventRecord(worktreeId: 10, kind: .failed, text: "Agent Euro stopte met een fout.", createdAt: at(22)),
            AgentEventRecord(worktreeId: 10, kind: .notice, text: "Kestrel ruimt Euro nog niet op: niet samengevoegd",
                             createdAt: at(30), deliveredAt: at(30)),
        ]
        let history = AgentHistory(session: session(.review), delegatedBy: nil, helpers: [], requests: [],
                                   agents: [agent(11, "Koersen", minutes: 5, merged: 25), agent(12, "Euro", minutes: 6)],
                                   records: records, handover: .awaitingAgents, limit: 14)
        #expect(history.events.map(\.text) == [
            "Gestart door jou", "Uitbesteed: Koersen", "Uitbesteed: Euro", "Agent Koersen: de beurt is klaar.",
            "Agent Euro stopte met een fout.", "Samengevoegd en opgeruimd: Koersen",
            "Kestrel ruimt Euro nog niet op: niet samengevoegd",
            "Klaar; het werk van zijn agents is nog niet samengevoegd",
        ])
        #expect(history.events[4].tone == .failed)
    }

    @Test func theLastLineSaysWhoseMoveItIs() {
        func last(_ handover: Handover) -> String? {
            AgentHistory(session: session(.review), delegatedBy: handover == .delegated ? "Valuta" : nil, helpers: [],
                         requests: [], handover: handover).events.last?.text
        }
        #expect(last(.main) == "Klaar, wacht op jouw review")
        #expect(last(.delegated) == "Klaar, wacht op samenvoegen")
    }
}

/// A page beside the tree: one column, or two once the window is wide enough for both.
struct PageColumnsTests {
    @Test func aNarrowPageIsOneColumnUpToItsWidestLine() {
        // Narrower than the widest line: the column takes what there is.
        #expect(PageColumns.fit(width: 600, single: 760, primaryMinimum: 520, secondaryMinimum: 520) == PageColumns(primary: 600))
        // Wider, but not wide enough for two: the column stops at its widest line.
        #expect(PageColumns.fit(width: 1000, single: 760, primaryMinimum: 520, secondaryMinimum: 520) == PageColumns(primary: 760))
        #expect(PageColumns.fit(width: 1067, single: 760, primaryMinimum: 520, secondaryMinimum: 520).isSplit == false)
    }

    @Test func aWidePageIsTwoColumnsThatShareTheRoom() {
        // Just wide enough: both at their narrowest.
        #expect(PageColumns.fit(width: 1068, single: 760, primaryMinimum: 520, secondaryMinimum: 520)
            == PageColumns(primary: 520, secondary: 520))
        #expect(PageColumns.fit(width: 1528, single: 760, primaryMinimum: 520, secondaryMinimum: 520)
            == PageColumns(primary: 750, secondary: 750))
    }

    @Test func theColumnThatNeedsMoreGetsMore() {
        let columns = PageColumns.fit(width: 1428, single: 920, primaryMinimum: 480, secondaryMinimum: 640)
        #expect(columns == PageColumns(primary: 600, secondary: 800))
    }

    @Test func noColumnGrowsPastItsWidestLine() {
        let columns = PageColumns.fit(width: 2400, single: 760, primaryMinimum: 520, secondaryMinimum: 520)
        #expect(columns == PageColumns(primary: 760, secondary: 760))
        // What one column cannot use goes to the other.
        #expect(PageColumns.fit(width: 1628, single: 900, primaryMinimum: 400, secondaryMinimum: 1200)
            == PageColumns(primary: 700, secondary: 900))
    }
}
