import Foundation
import GRDB
import Testing
@testable import KestrelCore

/// The notes of an area (PLAN, fase 7 task 3).
@Suite struct AreaNotesTests {
    static let project = Project(id: 1, name: "Busmaatschappij 1")
    static let platform = Repo(id: 1, name: "busmij-platform", path: "/tmp/p", remote: nil, defaultBranch: "main",
                               worktreeRoot: "/tmp/wt", portRangeStart: 1, portRangeEnd: 2)
    static let app = Repo(id: 2, name: "busmij-app", path: "/tmp/a", remote: nil, defaultBranch: "main",
                          worktreeRoot: "/tmp/wt2", portRangeStart: 1, portRangeEnd: 2)
    static let users = Area(id: 10, projectId: 1, name: "Users",
                            notes: "Inloggen loopt altijd via AuthService.\nMails gaan via sendMail.")
    static let rides = Area(id: 11, projectId: 1, name: "Ritten")
    static let cross = Area(id: 12, projectId: 1, name: Area.crossName, isCross: true)

    @Test func anAreaGivesItsNotesWithItsPaths() {
        let paths: [Int64: [AreaPath]] = [10: [AreaPath(areaId: 10, repoId: 1, path: "src/users"),
                                               AreaPath(areaId: 10, repoId: 1, path: "api/users")]]
        let text = AreaNotes.text(for: Self.users, project: Self.project, areas: [Self.users, Self.rides, Self.cross],
                                  paths: paths, repos: [Self.platform])
        #expect(text == """
            Je werkt in het onderdeel ‘Users’ van het project ‘Busmaatschappij 1’. Paden van dit onderdeel: src/users, api/users.
            Notities voor agents in dit onderdeel:

            Inloggen loopt altijd via AuthService.
            Mails gaan via sendMail.
            """)
        // No notes, no prompt.
        #expect(AreaNotes.text(for: Self.rides, project: Self.project, areas: [Self.users, Self.rides, Self.cross],
                               paths: [:], repos: [Self.platform]) == nil)
    }

    /// *Meerdere onderdelen* can touch every area: it gets each area's notes with its paths, per repo when the
    /// project has more than one.
    @Test func crossGetsTheNotesOfEveryArea() {
        var cross = Self.cross
        cross.notes = "Draai alle tests."
        let paths: [Int64: [AreaPath]] = [10: [AreaPath(areaId: 10, repoId: 1, path: "src/users"),
                                               AreaPath(areaId: 10, repoId: 2, path: "lib/users")]]
        let text = AreaNotes.text(for: cross, project: Self.project, areas: [Self.users, Self.rides, cross],
                                  paths: paths, repos: [Self.app, Self.platform])
        #expect(text == """
            Je werkt in ‘Meerdere onderdelen’ van het project ‘Busmaatschappij 1’: dit werk kan meer onderdelen raken. Volg de notities van elk onderdeel waarvan je bestanden verandert.

            Voor werk dat meer onderdelen raakt:
            Draai alle tests.

            Onderdeel ‘Users’ (busmij-app: lib/users; busmij-platform: src/users):
            Inloggen loopt altijd via AuthService.
            Mails gaan via sendMail.
            """)
        #expect(AreaNotes.text(for: Self.cross, project: Self.project, areas: [Self.rides, Self.cross],
                               paths: [:], repos: [Self.platform]) == nil)
    }

    @Test func notesFollowTheAppLanguage() {
        let english = Localization.string("Notities voor agents in dit onderdeel:", language: "en")
        #expect(english == "Notes for agents in this area:")
    }
}

/// A session in a worktree of an area gets the area's notes with `--append-system-prompt`.
@MainActor
@Suite struct AreaSessionTests {
    @Test func aSessionInAnAreaGetsItsNotes() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), worktreeCount: 3)
        let repoId = h.worktrees[0].repoId
        let project = try h.database.createProject(name: "Demo", color: .green, repoIds: [repoId])
        let users = try h.database.insert(Area(projectId: project.id!, name: "Users", notes: "Inloggen via AuthService."))
        let rides = try h.database.insert(Area(projectId: project.id!, name: "Ritten"))
        try h.database.setPaths([AreaPath(areaId: users.id!, repoId: repoId, path: "src/users")], areaId: users.id!)
        for (index, area) in [users.id, rides.id, nil].enumerated() {
            var worktree = h.worktrees[index]
            worktree.areaId = area
            try h.database.update(worktree)
        }
        var sessions: [Session] = []
        for worktree in h.worktrees {
            sessions.append(try h.manager.startSession(worktreeId: worktree.id!, prompt: "hoi", model: .haiku, mode: .acceptEdits))
        }
        try await h.wait("three launches") { h.launches.count == 3 }
        let log = h.logLines().joined(separator: "\n")
        func launch(_ session: Session) -> String {
            // The arguments of one launch run until the next ARGS or IN line.
            guard let start = log.range(of: "ARGS -p")?.lowerBound else { return "" }
            let launches = log[start...].components(separatedBy: "\nARGS ")
            return launches.first { $0.contains(session.claudeSessionId) }?.components(separatedBy: "\nIN ").first ?? ""
        }
        #expect(launch(sessions[0]).contains("--append-system-prompt Je werkt in het onderdeel ‘Users’ van het project ‘Demo’. Paden van dit onderdeel: src/users."))
        #expect(launch(sessions[0]).contains("Inloggen via AuthService."))
        #expect(!launch(sessions[1]).contains("--append-system-prompt"))
        #expect(launch(sessions[2]).contains("--append-system-prompt Je werkt in ‘Meerdere onderdelen’ van het project ‘Demo’"))
        #expect(launch(sessions[2]).contains("Onderdeel ‘Users’ (src/users):\nInloggen via AuthService."))
        for session in sessions { h.manager.stop(session.id!) }
    }
}

/// Goals in areas and more goals at a time in one repo (PLAN, fase 7 tasks 3 and 4; besluit U).
@MainActor
@Suite struct GoalsInAreasTests {
    @Test func aGoalInAnAreaPassesItsNotesToItsOrchestratorAndSubtasks() async throws {
        let h = try await OrchestratorHarness()
        var users = try h.database.insert(Area(projectId: h.projectId, name: "Users", notes: "Inloggen via AuthService."))
        users.orchestratorModel = .haiku
        try h.database.update(users)
        try h.database.setPaths([AreaPath(areaId: users.id!, repoId: h.repoId, path: "src/users")], areaId: users.id!)

        let goal = try await h.orchestrator.startGoal(repoId: h.repoId, areaId: users.id, text: "Wachtwoord vergeten")
        let goalId = try #require(goal.id)
        let sessionId = try #require(goal.sessionId)
        try await h.wait("first turn") { h.idle(sessionId) }
        #expect(goal.areaId == users.id)
        #expect(try h.database.goal(id: goalId)?.areaId == users.id)
        #expect(h.manager.session(sessionId)?.model == .haiku)
        let log = h.logText()
        #expect(log.contains("--append-system-prompt Je bent de orchestrator in Kestrel"))
        #expect(log.contains("Er kunnen in deze repo meer doelen tegelijk lopen"))
        #expect(log.contains("Je werkt in het onderdeel ‘Users’ van het project ‘Demo’. Paden van dit onderdeel: src/users."))
        #expect(h.messages(sessionId).first?.contains("Onderdeel: Users (src/users)") == true)

        // Its subtask works in the same area, so its session gets the notes too.
        let proposed = await h.call("propose_plan", ["tasks": [["title": "Reset-mail", "prompt": "Stuur een mail."]]],
                                    sessionId: sessionId)
        #expect(!proposed.isError)
        h.orchestrator.approvePlan(goalId: goalId)
        try await h.wait("approval delivered") { h.messages(sessionId).last?.contains("goedgekeurd") == true && h.idle(sessionId) }
        #expect(!(await h.call("start_task", ["task": 1], sessionId: sessionId)).isError)
        try await h.wait("subtask session") { h.orchestrator.tasks(goalId: goalId).first?.sessionId != nil }
        let task = try #require(h.orchestrator.tasks(goalId: goalId).first)
        #expect(try h.database.worktree(id: task.worktreeId!)?.areaId == users.id)
        let taskSession = try #require(h.manager.session(task.sessionId!))
        try await h.wait("subtask launch") { h.logText().contains("--session-id \(taskSession.claudeSessionId)") }
        let launches = h.logText().components(separatedBy: "\nARGS ")
        let taskLaunch = try #require(launches.first { $0.contains("--session-id \(taskSession.claudeSessionId)") })
        #expect(taskLaunch.contains("--append-system-prompt Je werkt in het onderdeel ‘Users’"))
        #expect(!taskLaunch.contains("Je bent de orchestrator"))
        await h.manager.shutdown()
    }

    @Test func twoGoalsInOneRepoRunAtTheSameTimeInOneCheckout() async throws {
        let h = try await OrchestratorHarness()
        let (first, firstSession) = try await h.startGoal("Eerste doel")
        let (second, secondSession) = try await h.startGoal("Tweede doel")
        #expect(h.orchestrator.goals(repoId: h.repoId).map(\.id) == [first.id, second.id])

        // One `_orchestrator` checkout for both; neither orchestrator is limited to planning.
        let checkouts = try await h.database.writer.read { db in
            try Worktree.filter(Column("isOrchestrator") == true).fetchAll(db)
        }
        #expect(checkouts.count == 1)
        let one = try #require(h.manager.session(firstSession))
        let two = try #require(h.manager.session(secondSession))
        #expect(one.worktreeId == checkouts[0].id && two.worktreeId == checkouts[0].id)
        #expect(!one.planOnly && !two.planOnly)
        #expect(two.effectiveMode == .default)
        #expect(h.orchestrator.isOrchestrator(sessionId: secondSession))

        // The second hears about the first.
        let message = try #require(h.messages(secondSession).first)
        #expect(message.contains("Andere doelen in deze repo (elk met een eigen orchestrator):\n- ‘Eerste doel’ · Plant"))
        #expect(await h.call("status", sessionId: firstSession).text.contains("- ‘Tweede doel’ · Plant"))

        // Stopping one leaves the other.
        h.orchestrator.stopGoal(goalId: first.id!)
        #expect(h.orchestrator.goals(repoId: h.repoId).map(\.id) == [second.id])
        #expect(h.manager.session(secondSession)?.status != .done)
        #expect(!(await h.call("status", sessionId: secondSession)).isError)
        #expect(await h.call("status", sessionId: firstSession).isError)
        await h.manager.shutdown()
    }

    @Test func goalsStartedTogetherMakeOneCheckout() async throws {
        let h = try await OrchestratorHarness()
        async let one = h.orchestrator.startGoal(repoId: h.repoId, text: "Een")
        async let two = h.orchestrator.startGoal(repoId: h.repoId, text: "Twee")
        let goals = try await [one, two]
        let count = try await h.database.writer.read { db in
            try Worktree.filter(Column("isOrchestrator") == true).fetchCount(db)
        }
        #expect(count == 1)
        let worktrees = Set(goals.compactMap { $0.sessionId.flatMap { h.manager.session($0)?.worktreeId } })
        #expect(worktrees.count == 1)
        for goal in goals { try await h.wait("first turn") { h.idle(goal.sessionId!) } }
        await h.manager.shutdown()
    }

    /// Another goal's subtask is steered by its own orchestrator; a conflict with it names that goal.
    @Test func anotherGoalsSubtaskIsNotYours() async throws {
        let h = try await OrchestratorHarness()
        let (first, firstSession) = try await h.planned(["Export API"])
        #expect(!(await h.call("start_task", ["task": 1], sessionId: firstSession)).isError)
        try await h.wait("first subtask") { h.orchestrator.tasks(goalId: first.id!).first?.sessionId != nil }
        let exportWorktree = try #require(h.orchestrator.tasks(goalId: first.id!).first?.worktreeId)

        let (second, secondSession) = try await h.startGoal("Import toevoegen")
        let secondId = try #require(second.id)
        let sent = await h.call("send_to_session", ["branch": "feat/export-api", "message": "Wacht even."], sessionId: secondSession)
        #expect(sent.isError)
        #expect(sent.text.contains("deeltaak 1 van een ander doel (‘Voeg een export toe’)"))
        #expect(h.orchestrator.cards.isEmpty)
        let read = await h.call("read_session", ["branch": "feat/export-api"], sessionId: secondSession)
        #expect(read.text.hasPrefix("Worktree feat/export-api (deeltaak 1 van het doel ‘Voeg een export toe’)"))
        let status = await h.call("status", sessionId: secondSession)
        #expect(status.text.contains("- feat/export-api (deeltaak 1 van het doel ‘Voeg een export toe’)"))
        #expect(status.text.contains("- feat-user (van de gebruiker)"))

        // The second goal gets a subtask of its own; a conflict between the two reaches both orchestrators.
        #expect(!(await h.call("propose_plan", ["tasks": [["title": "Import scherm", "prompt": "Maak het."]]],
                               sessionId: secondSession)).isError)
        h.orchestrator.approvePlan(goalId: secondId)
        try await h.wait("approval delivered") { h.messages(secondSession).last?.contains("goedgekeurd") == true && h.idle(secondSession) }
        #expect(!(await h.call("start_task", ["task": 1], sessionId: secondSession)).isError)
        try await h.wait("second subtask") { h.orchestrator.tasks(goalId: secondId).first?.worktreeId != nil }
        let importWorktree = try #require(h.orchestrator.tasks(goalId: secondId).first?.worktreeId)
        let signals = RepoSignals(repoId: h.repoId, base: "origin/main", overlaps: [
            WorktreeOverlap(first: exportWorktree, second: importWorktree, files: ["x.swift"], conflicts: ["x.swift"]),
        ])
        h.orchestrator.conflict(.pair(exportWorktree, importWorktree), signals: signals)
        #expect(h.orchestrator.pendingEvents[first.id!]?.last
                == "Deeltaak 1 (feat/export-api): nieuw conflict met feat/import-scherm (deeltaak 1 van het doel ‘Import toevoegen’) in x.swift.")
        #expect(h.orchestrator.pendingEvents[secondId]?.last
                == "Deeltaak 1 (feat/import-scherm): nieuw conflict met feat/export-api (deeltaak 1 van het doel ‘Voeg een export toe’) in x.swift.")
        await h.manager.shutdown()
    }

    @Test func anAreaOfAnotherProjectIsRefused() async throws {
        let h = try await OrchestratorHarness()
        let other = try h.database.createProject(name: "Ander", color: .gray)
        let area = try h.database.insert(Area(projectId: other.id!, name: "Elders"))
        await #expect(throws: OrchestratorError.areaNotInProject) {
            try await h.orchestrator.startGoal(repoId: h.repoId, areaId: area.id, text: "Doel")
        }
        #expect(h.orchestrator.goals.isEmpty)
        // Without an area the goal goes to *Meerdere onderdelen*.
        let goal = try await h.orchestrator.startGoal(repoId: h.repoId, text: "Doel")
        #expect(goal.areaId == (try h.database.crossArea(projectId: h.projectId))?.id)
        try await h.wait("first turn") { h.idle(goal.sessionId!) }
        await h.manager.shutdown()
    }
}
