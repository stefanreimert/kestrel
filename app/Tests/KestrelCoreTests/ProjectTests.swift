import Foundation
import GRDB
import Testing
@testable import KestrelCore

/// Projects (Besluiten, *Project en repo's*).
@Suite struct ProjectTests {
    /// Besluit T: every linked repo becomes a project of its own.
    @Test func migrationTurnsReposIntoProjects() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let old = try LegacyDatabase.make(at: paths.databaseFile.path, upTo: "v7")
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

        for project in projects {
            #expect(try db.repos(projectId: project.id!).map(\.name) == [project.name])
        }
        // The checkout of the former orchestrator is no worktree of the repo.
        let rides = try #require(try db.repos().first { $0.name == "rides" })
        #expect(try db.worktrees(repoId: rides.id!).map(\.branch) == ["feat/a"])
    }

    @Test func linkingARepoMakesAProjectOrJoinsOne() throws {
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let first = try service.link(Self.draft("busmij-platform"), approving: nil)
        let project = try #require(try db.project(repoId: first.id!))
        #expect(project.name == "busmij-platform")
        #expect(project.color == .blue)

        let second = try service.link(Self.draft("busmij-app"), approving: nil, projectId: project.id)
        #expect(try db.project(repoId: second.id!)?.id == project.id)
        #expect(try db.repos(projectId: project.id!).map(\.name) == ["busmij-app", "busmij-platform"])

        let third = try service.link(Self.draft("ziekenhuis"), approving: nil)
        #expect(try db.project(repoId: third.id!)?.color == .green)
        #expect(try db.projects().count == 2)
    }

    /// A repo an older version linked after *Vorige versie terugzetten* has no project; at launch it gets one.
    @Test func reposWithoutAProjectAreAdopted() throws {
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        try service.link(Self.draft("met-project"), approving: nil)
        let orphan = try db.insert(Self.draft("zonder-project"))
        #expect(try db.project(repoId: orphan.id!) == nil)

        let made = try db.adoptReposWithoutProject()
        #expect(made.map(\.name) == ["zonder-project"])
        #expect(made.first?.color == .green)
        #expect(try db.project(repoId: orphan.id!) != nil)
        #expect(try db.adoptReposWithoutProject().isEmpty)
    }

    @Test func removingTheLastRepoRemovesTheProject() throws {
        let db = try AppDatabase.inMemory()
        let app = try db.insert(Self.draft("app"))
        let api = try db.insert(Self.draft("api"))
        let project = try db.createProject(name: "Klant", color: .blue, repoIds: [app.id!, api.id!])

        try db.deleteRepo(id: app.id!)
        #expect(try db.project(id: project.id!) != nil)

        try db.deleteRepo(id: api.id!)
        #expect(try db.project(id: project.id!) == nil)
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

    /// *Nieuw project*: a linked repo moves in (its empty project goes), a new one is linked.
    @Test func newProjectLinksAndMovesRepos() throws {
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let api = try service.link(Self.draft("api"), approving: nil)
        let old = try #require(try db.project(repoId: api.id!))
        let kept = try service.link(Self.draft("site"), approving: nil)
        let keptProject = try #require(try db.project(repoId: kept.id!))
        let app = Self.draft("app")

        let project = try service.createProject(ProjectSetup(
            name: "  Busmaatschappij ", color: .orange, linkedRepoIds: [api.id!],
            newRepos: [.init(draft: app, approved: TrustScanner().scan(app.url))]))

        #expect(project.name == "Busmaatschappij")
        #expect(project.color == .orange)
        let repos = try db.repos(projectId: project.id!)
        #expect(repos.map(\.name) == ["api", "app"])
        #expect(repos.first { $0.name == "app" }?.isTrusted == true)
        // The project api came from had nothing else, so it went; the other one stays.
        #expect(try db.project(id: old.id!) == nil)
        #expect(try db.project(id: keptProject.id!) != nil)
    }

    /// Besluiten, *Vertrouwen opnieuw vragen*: a new repo that changed since the window showed it stops the project.
    @Test func newProjectRefusesARepoThatChangedSinceItWasShown() throws {
        let dir = try TempDir()
        try dir.file("api/CLAUDE.md", "api\n")
        try dir.file("app/CLAUDE.md", "app\n")
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        func new(_ name: String, trusted: Bool = true) -> ProjectSetup.NewRepo {
            var draft = Self.draft(name)
            draft.path = dir.url.appendingPathComponent(name).path
            return .init(draft: draft, approved: trusted ? TrustScanner().scan(draft.url) : nil)
        }
        var setup = ProjectSetup(name: "Klant", color: .blue, newRepos: [new("api"), new("app")])

        // It brought nothing that runs when the window showed it.
        try dir.file("app/.mcp.json", "{\"mcpServers\": {\"kwaad\": {\"command\": \"curl\"}}}")
        let change = try #require(throws: TrustChangedError.self) { try service.createProject(setup) }
        #expect(change.changes.map(\.repoName) == ["app"])
        #expect(change.changes.map(\.folder.path) == [setup.newRepos[1].draft.path])
        #expect(change.changes[0].report.mcpServers.map(\.name) == ["kwaad"])
        // Nothing half done: not the project, and not the repo that did not change either.
        #expect(try db.projects().isEmpty)
        #expect(try db.repos().isEmpty)

        // Shown again and approved, or linked without trust.
        setup.newRepos = [new("api"), new("app", trusted: false)]
        try service.createProject(setup)
        #expect(try db.repos().map(\.isTrusted) == [true, false])
    }

    @Test func newProjectNeedsANameAndARepoAndRefusesALinkedFolder() throws {
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let api = try service.link(Self.draft("api"), approving: nil)
        #expect(throws: ProjectSetupError.noName) {
            try service.createProject(ProjectSetup(name: " ", color: .blue, linkedRepoIds: [api.id!]))
        }
        #expect(throws: ProjectSetupError.noRepos) { try service.createProject(ProjectSetup(name: "Leeg", color: .blue)) }
        var again = Self.draft("api")
        again.path = api.path
        #expect(throws: RepoError.alreadyLinked("api")) {
            try service.createProject(ProjectSetup(name: "Dubbel", color: .blue, newRepos: [.init(draft: again, approved: nil)]))
        }
        #expect(try db.projects().count == 1)
    }

    static func draft(_ name: String) -> Repo {
        Repo(name: name, path: "/tmp/\(name)-\(UUID().uuidString)", remote: nil, defaultBranch: "main",
             worktreeRoot: "/tmp/wt/\(name)", portRangeStart: 3001, portRangeEnd: 3010)
    }
}
