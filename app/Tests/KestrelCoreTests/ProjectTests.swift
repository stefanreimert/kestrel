import Foundation
import GRDB
import Testing
@testable import KestrelCore

/// Projects and areas (PLAN, fase 7 task 1).
@Suite struct ProjectTests {
    /// Besluit T: every linked repo becomes a project with only *Meerdere onderdelen*; its goals and worktrees belong
    /// to that area, the orchestrator's checkout to none.
    @Test func migrationTurnsReposIntoProjects() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let old = try DatabaseQueue(path: paths.databaseFile.path)
        try AppDatabase.migrator.migrate(old, upTo: "v7")
        let created = Date(timeIntervalSince1970: 1_000_000)
        try old.write { db in
            for name in ["rides", "Admin", "users"] {
                try db.execute(sql: """
                    INSERT INTO repo (name, path, defaultBranch, worktreeRoot, portRangeStart, portRangeEnd, createdAt)
                    VALUES (?, ?, 'main', ?, 3001, 3010, ?)
                    """, arguments: [name, "/tmp/\(name)", "/tmp/wt/\(name)", created])
            }
            let rides = try Int64.fetchOne(db, sql: "SELECT id FROM repo WHERE name = 'rides'")!
            for (branch, isOrchestrator) in [("feat/a", false), ("_orchestrator", true)] {
                try db.execute(sql: """
                    INSERT INTO worktree (repoId, path, branch, baseBranch, createdAt, status, setupState, isOrchestrator)
                    VALUES (?, ?, ?, 'origin/main', ?, 'active', 'succeeded', ?)
                    """, arguments: [rides, "/tmp/wt/rides/\(branch)", branch, created, isOrchestrator])
            }
            try db.execute(sql: """
                INSERT INTO orchestratorGoal (repoId, text, status, createdAt) VALUES (?, 'Iets bouwen', 'running', ?)
                """, arguments: [rides, created])
        }
        try old.close()

        let db = try AppDatabase.open(paths: paths)
        #expect(db.backupFile?.lastPathComponent.hasSuffix("-v7.sqlite") == true)

        let projects = try db.projects()
        #expect(projects.map(\.name) == ["Admin", "rides", "users"])
        // Colours take turns in the order of the repo names.
        #expect(projects.map(\.color) == [.blue, .green, .orange])
        #expect(projects.allSatisfy { $0.createdAt == created })

        let repos = try db.repos()
        for project in projects {
            let areas = try db.areas(projectId: project.id!)
            #expect(areas.count == 1)
            #expect(areas.first?.isCross == true)
            #expect(areas.first?.displayName == "Meerdere onderdelen")
            #expect(try db.repos(projectId: project.id!).map(\.name) == [project.name])
        }
        let rides = try #require(repos.first { $0.name == "rides" })
        let ridesProject = try #require(try db.project(repoId: rides.id!))
        let cross = try #require(try db.crossArea(projectId: ridesProject.id!))

        let worktrees = try db.writer.read { db in try Worktree.fetchAll(db) }
        #expect(worktrees.first { $0.branch == "feat/a" }?.areaId == cross.id)
        #expect(worktrees.first { $0.isOrchestrator }?.areaId == nil)
        let goal = try #require(try db.goals(repoId: rides.id!).first)
        #expect(goal.areaId == cross.id)
        #expect(try db.area(of: goal) == cross)
    }

    @Test func linkingARepoMakesAProjectOrJoinsOne() throws {
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let first = try service.link(Self.draft("busmij-platform"), trusted: false)
        let project = try #require(try db.project(repoId: first.id!))
        #expect(project.name == "busmij-platform")
        #expect(project.color == .blue)
        #expect(try db.areas(projectId: project.id!).map(\.isCross) == [true])

        let second = try service.link(Self.draft("busmij-app"), trusted: false, projectId: project.id)
        #expect(try db.project(repoId: second.id!)?.id == project.id)
        #expect(try db.repos(projectId: project.id!).map(\.name) == ["busmij-app", "busmij-platform"])

        let third = try service.link(Self.draft("ziekenhuis"), trusted: false)
        #expect(try db.project(repoId: third.id!)?.color == .green)
        #expect(try db.projects().count == 2)
    }

    /// A repo an older version linked after *Vorige versie terugzetten* has no project; at launch it gets one.
    @Test func reposWithoutAProjectAreAdopted() throws {
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        try service.link(Self.draft("met-project"), trusted: false)
        let orphan = try db.insert(Self.draft("zonder-project"))
        #expect(try db.project(repoId: orphan.id!) == nil)

        let made = try db.adoptReposWithoutProject()
        #expect(made.map(\.name) == ["zonder-project"])
        #expect(made.first?.color == .green)
        let project = try #require(try db.project(repoId: orphan.id!))
        #expect(try db.crossArea(projectId: project.id!) != nil)
        #expect(try db.adoptReposWithoutProject().isEmpty)
    }

    @Test func areasKeepTheirOrderAndFallBackToCrossWhenRemoved() throws {
        let db = try AppDatabase.inMemory()
        let repo = try db.insert(Self.draft("busmij"))
        let project = try db.createProject(name: "Busmaatschappij 1", color: .purple, repoIds: [repo.id!])
        let projectId = try #require(project.id)
        let users = try db.insert(Area(projectId: projectId, name: "Users", notes: "Inloggen via AuthService."))
        let rides = try db.insert(Area(projectId: projectId, name: "Ritten"))
        #expect(users.sortOrder == 1)
        #expect(rides.sortOrder == 2)
        #expect(try db.areas(projectId: projectId).map(\.displayName) == ["Users", "Ritten", "Meerdere onderdelen"])

        try db.setPaths([AreaPath(areaId: 0, repoId: repo.id!, path: "src/users"),
                         AreaPath(areaId: 0, repoId: repo.id!, path: "api/users")], areaId: users.id!)
        #expect(try db.paths(areaId: users.id!).map(\.path) == ["api/users", "src/users"])
        #expect(try db.paths(projectId: projectId)[users.id!]?.count == 2)

        var worktree = Worktree(repoId: repo.id!, path: "/tmp/wt/a", branch: "a", baseBranch: "origin/main", port: nil)
        worktree.areaId = users.id
        worktree = try db.insert(worktree)
        let goal = try db.insert(OrchestratorGoal(repoId: repo.id!, areaId: users.id, text: "Wachtwoord vergeten"))
        #expect(try db.area(of: worktree)?.name == "Users")

        try db.deleteArea(id: users.id!)
        let cross = try #require(try db.crossArea(projectId: projectId))
        #expect(try db.worktree(id: worktree.id!)?.areaId == nil)
        #expect(try db.area(of: try #require(try db.worktree(id: worktree.id!))) == cross)
        #expect(try db.area(of: try #require(try db.goal(id: goal.id!))) == cross)
        #expect(try db.paths(areaId: users.id!).isEmpty)

        // *Meerdere onderdelen* always stays.
        try db.deleteArea(id: cross.id!)
        #expect(try db.crossArea(projectId: projectId) == cross)
    }

    @Test func removingTheLastRepoRemovesTheProject() throws {
        let db = try AppDatabase.inMemory()
        let app = try db.insert(Self.draft("app"))
        let api = try db.insert(Self.draft("api"))
        let project = try db.createProject(name: "Klant", color: .blue, repoIds: [app.id!, api.id!])
        let area = try db.insert(Area(projectId: project.id!, name: "Users"))
        try db.setPaths([AreaPath(areaId: area.id!, repoId: app.id!, path: "src/users"),
                         AreaPath(areaId: area.id!, repoId: api.id!, path: "users")], areaId: area.id!)

        try db.deleteRepo(id: app.id!)
        #expect(try db.project(id: project.id!) != nil)
        #expect(try db.paths(areaId: area.id!).map(\.path) == ["users"])

        try db.deleteRepo(id: api.id!)
        #expect(try db.project(id: project.id!) == nil)
        #expect(try db.area(id: area.id!) == nil)
    }

    @Test func aRepoMovesToANewProject() throws {
        let db = try AppDatabase.inMemory()
        let repo = try db.insert(Self.draft("app"))
        let first = try db.createProject(name: "Eerst", color: .blue, repoIds: [repo.id!])
        let second = try db.createProject(name: "Daarna", color: .green, repoIds: [repo.id!])
        #expect(try db.project(repoId: repo.id!)?.id == second.id)
        #expect(try db.repos(projectId: first.id!).isEmpty)
    }

    @Test func coloursTakeTurns() {
        #expect(ProjectColor.next(after: 0) == .blue)
        #expect(ProjectColor.next(after: 4) == .gray)
        #expect(ProjectColor.next(after: 5) == .blue)
    }

    /// *Nieuw project*: a linked repo moves in (its empty project goes), a new one is linked, areas get their folders.
    @Test func newProjectLinksMovesAndMakesAreas() throws {
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let api = try service.link(Self.draft("api"), trusted: false)
        let old = try #require(try db.project(repoId: api.id!))
        let kept = try service.link(Self.draft("site"), trusted: false)
        let keptProject = try #require(try db.project(repoId: kept.id!))
        let app = Self.draft("app")

        let project = try service.createProject(ProjectSetup(
            name: "  Busmaatschappij ", color: .orange, linkedRepoIds: [api.id!],
            newRepos: [.init(draft: app, trusted: true)],
            areas: [
                .init(name: "Users", folders: [.init(repo: api.url, path: "src/users"),
                                               .init(repo: URL(fileURLWithPath: app.path), path: "app/users"),
                                               .init(repo: api.url, path: "src/users")]),
                .init(name: " ", folders: []),
                .init(name: "Ritten", folders: [.init(repo: URL(fileURLWithPath: "/elders"), path: "rides")]),
            ]))

        #expect(project.name == "Busmaatschappij")
        #expect(project.color == .orange)
        let repos = try db.repos(projectId: project.id!)
        #expect(repos.map(\.name) == ["api", "app"])
        #expect(repos.first { $0.name == "app" }?.isTrusted == true)
        let areas = try db.areas(projectId: project.id!)
        #expect(areas.map(\.displayName) == ["Users", "Ritten", "Meerdere onderdelen"])
        let users = try db.paths(areaId: areas[0].id!)
        #expect(users.map(\.path).sorted() == ["app/users", "src/users"])
        #expect(try db.paths(areaId: areas[1].id!).isEmpty)
        // The project api came from had nothing else, so it went; the other one stays.
        #expect(try db.project(id: old.id!) == nil)
        #expect(try db.project(id: keptProject.id!) != nil)
    }

    @Test func newProjectNeedsANameAndARepoAndRefusesALinkedFolder() throws {
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let api = try service.link(Self.draft("api"), trusted: false)
        #expect(throws: ProjectSetupError.noName) {
            try service.createProject(ProjectSetup(name: " ", color: .blue, linkedRepoIds: [api.id!]))
        }
        #expect(throws: ProjectSetupError.noRepos) { try service.createProject(ProjectSetup(name: "Leeg", color: .blue)) }
        var again = Self.draft("api")
        again.path = api.path
        #expect(throws: RepoError.alreadyLinked("api")) {
            try service.createProject(ProjectSetup(name: "Dubbel", color: .blue, newRepos: [.init(draft: again, trusted: false)]))
        }
        #expect(try db.projects().count == 1)
    }

    /// A project that still holds notes stays, even without repos: the user removes it.
    @Test func aProjectWithNotesStaysWhenItsRepoMoves() throws {
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let api = try service.link(Self.draft("api"), trusted: false)
        let old = try #require(try db.project(repoId: api.id!))
        var cross = try #require(try db.crossArea(projectId: old.id!))
        cross.notes = "Gebruik altijd de logger."
        try db.update(cross)
        try service.createProject(ProjectSetup(name: "Nieuw", color: .green, linkedRepoIds: [api.id!]))
        #expect(try db.project(id: old.id!) != nil)
    }

    static func draft(_ name: String) -> Repo {
        Repo(name: name, path: "/tmp/\(name)-\(UUID().uuidString)", remote: nil, defaultBranch: "main",
             worktreeRoot: "/tmp/wt/\(name)", portRangeStart: 3001, portRangeEnd: 3010)
    }
}
