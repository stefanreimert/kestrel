import Foundation
import Testing
@testable import KestrelCore

@Suite struct RepoServiceTests {
    @Test func inspectsAndLinksATrustedRepo() async throws {
        let dir = try TempDir()
        let (checkout, origin) = try await TestTools.makeRepoWithRemote(in: dir, files: [
            "README.md": "# demo\n",
            "CLAUDE.md": "instructies\n",
            ".mcp.json": "{\"mcpServers\": {\"postgres\": {\"command\": \"pg-mcp\"}}}",
        ])
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)

        let inspection = try await service.inspect(checkout.appendingPathComponent(".git/..", isDirectory: true))
        #expect(inspection.root.path == checkout.path)
        #expect(inspection.remote == origin.path)
        #expect(inspection.defaultBranch == "main")
        #expect(inspection.status.isClean)
        #expect(inspection.trust.mcpServers.map(\.name) == ["postgres"])

        let draft = try service.draft(for: inspection)
        #expect(draft.name == "checkout")
        #expect(draft.worktreeRoot == "~/.worktrees/checkout")
        #expect(draft.portRange == 3001...3010)

        let repo = try service.link(draft, approving: inspection.trust)
        #expect(repo.id != nil)
        #expect(repo.isTrusted)
        #expect(repo.trustFingerprint == inspection.trust.fingerprint)

        // Linking the same folder again is refused.
        #expect(throws: RepoError.alreadyLinked("checkout")) { try service.link(draft, approving: nil) }

        // The next repo gets the next port block.
        let next = try service.draft(for: inspection)
        #expect(next.portRange == 3011...3020)
        #expect(next.worktreeRoot == "~/.worktrees/checkout-2")
    }

    @Test func untrustedLinkAndRevoke() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir)
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let draft = try service.draft(for: try await service.inspect(checkout))

        var repo = try service.link(draft, approving: nil)
        #expect(!repo.isTrusted)
        #expect(repo.trustFingerprint == nil)

        repo = try service.approve(repo, shown: TrustScanner().scan(checkout), in: checkout)
        #expect(try db.repo(id: repo.id!)?.isTrusted == true)
        repo = try service.withdrawTrust(repo)
        #expect(try db.repo(id: repo.id!)?.trustedAt == nil)
        #expect(try db.repo(id: repo.id!)?.trustFingerprint == nil)
    }

    @Test func refusesAFolderThatIsNoRepo() async throws {
        let dir = try TempDir()
        let service = RepoService(database: try AppDatabase.inMemory(), git: TestTools.gitService)
        await #expect(throws: RepoError.notARepository(dir.url.path)) { _ = try await service.inspect(dir.url) }
    }

    @Test func formatsRemotesAndCloneDestinations() {
        #expect(RemoteFormatting.display("git@github.com:me/app.git") == "github.com/me/app")
        #expect(RemoteFormatting.display("https://github.com/me/app.git") == "github.com/me/app")
        #expect(RemoteFormatting.display("/tmp/origin.git") == "/tmp/origin")
        let parent = URL(fileURLWithPath: "/Users/x/Code", isDirectory: true)
        #expect(RepoService.cloneDestination(for: "me/app", in: parent).path == "/Users/x/Code/app")
        #expect(RepoService.cloneDestination(for: "https://github.com/me/app.git", in: parent).path == "/Users/x/Code/app")
    }

    /// *Uit Kestrel verwijderen*: only without agents that still have a worktree; the folder stays, the project goes
    /// with its last repo.
    @Test func removesARepoOnlyWithoutAgents() throws {
        let dir = try TempDir()
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let app = try db.insert(Repo(name: "app", path: dir.url.path, remote: nil, defaultBranch: "main",
                                     worktreeRoot: "/tmp/wt/app", portRangeStart: 3001, portRangeEnd: 3010))
        let api = try db.insert(ProjectTests.draft("api"))
        let project = try db.createProject(name: "Klant", color: .blue, repoIds: [app.id!, api.id!])
        var worktree = try db.insert(Worktree(repoId: app.id!, path: "/tmp/wt/app/a", branch: "kestrel/a",
                                              baseBranch: "origin/main", port: 3001))

        let blocked = try service.removalCheck(app)
        #expect(blocked == RepoRemovalCheck(openWorktrees: 1, pastAgents: 0))
        #expect(blocked.blocker == "Kan pas als de agent van deze repo is opgeruimd of verwijderd.")
        #expect(throws: RepoError.hasAgents(1)) { try service.remove(app) }
        #expect(try db.repo(id: app.id!) != nil)

        worktree.status = .removed
        try db.update(worktree)
        let check = try service.removalCheck(app)
        #expect(check == RepoRemovalCheck(openWorktrees: 0, pastAgents: 1))
        #expect(check.canRemove && check.blocker == nil)

        try service.remove(app)
        #expect(try db.repo(id: app.id!) == nil)
        #expect(try db.worktreeCount(repoId: app.id!) == 0)
        #expect(try db.repos(projectId: project.id!).map(\.name) == ["api"])
        #expect(FileManager.default.fileExists(atPath: dir.url.path))

        // The last repo takes its project along.
        #expect(try service.removalCheck(api).projectThatGoes == "Klant")
        try service.remove(api)
        #expect(try db.project(id: project.id!) == nil)
    }

    @Test func confirmationSaysWhatGoes() {
        let repo = Repo(name: "atlas", path: "/tmp/atlas", remote: nil, defaultBranch: "main",
                        worktreeRoot: "/tmp/wt", portRangeStart: 3001, portRangeEnd: 3010)
        let start = "Kestrel vergeet de repo. De map /tmp/atlas en zijn branches blijven staan. Met Repo toevoegen… zet je hem later terug."
        #expect(RepoRemovalCheck(openWorktrees: 0, pastAgents: 0).confirmation(for: repo) == start)
        #expect(RepoRemovalCheck(openWorktrees: 0, pastAgents: 1).confirmation(for: repo)
            == start + " Het gesprek en de kosten van 1 eerdere agent verdwijnen ook uit Gebruik.")
        #expect(RepoRemovalCheck(openWorktrees: 0, pastAgents: 3, projectThatGoes: "Dagboek").confirmation(for: repo)
            == start + " De gesprekken en kosten van 3 eerdere agents verdwijnen ook uit Gebruik."
            + " Het project Dagboek verdwijnt ook, want het heeft dan geen repo meer.")
        #expect(RepoRemovalCheck(openWorktrees: 2, pastAgents: 0).blocker
            == "Kan pas als de 2 agents van deze repo zijn opgeruimd of verwijderd.")
    }

    /// *Project verwijderen…*: with its repos, only without agents that still have a worktree.
    @Test func removesAProjectWithItsRepos() throws {
        let dir = try TempDir()
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let app = try db.insert(Repo(name: "app", path: dir.url.path, remote: nil, defaultBranch: "main",
                                     worktreeRoot: "/tmp/wt/app", portRangeStart: 3001, portRangeEnd: 3010))
        let api = try db.insert(ProjectTests.draft("api"))
        let other = try db.insert(ProjectTests.draft("ander"))
        let project = try db.createProject(name: "Klant", color: .blue, repoIds: [app.id!, api.id!])
        let otherProject = try db.createProject(name: "Ander", color: .green, repoIds: [other.id!])
        var worktree = try db.insert(Worktree(repoId: api.id!, path: "/tmp/wt/api/a", branch: "kestrel/a",
                                              baseBranch: "origin/main", port: 3001))

        let blocked = try service.removalCheck(project: project)
        #expect(blocked == ProjectRemovalCheck(repoNames: ["api", "app"], openWorktrees: 1, pastAgents: 0))
        #expect(blocked.blocker == "Kan pas als de agent van dit project is opgeruimd of verwijderd.")
        #expect(throws: RepoError.projectHasAgents(1)) { try service.remove(project: project) }
        #expect(try db.project(id: project.id!) != nil)

        worktree.status = .removed
        try db.update(worktree)
        let check = try service.removalCheck(project: project)
        #expect(check.canRemove && check.pastAgents == 1)

        try service.remove(project: project)
        #expect(try db.project(id: project.id!) == nil)
        #expect(try db.repo(id: app.id!) == nil)
        #expect(try db.repo(id: api.id!) == nil)
        #expect(try db.worktreeCount(repoId: api.id!) == 0)
        #expect(FileManager.default.fileExists(atPath: dir.url.path))
        // Another project keeps its repo.
        #expect(try db.repos(projectId: otherProject.id!).map(\.name) == ["ander"])
    }

    @Test func projectConfirmationNamesTheRepos() {
        #expect(ProjectRemovalCheck(repoNames: [], openWorktrees: 0, pastAgents: 0).confirmation
            == "Er zitten geen repo's in dit project.")
        #expect(ProjectRemovalCheck(repoNames: ["dagboek"], openWorktrees: 0, pastAgents: 0).confirmation
            == "Kestrel vergeet ook de repo dagboek. De map en zijn branches blijven staan.")
        #expect(ProjectRemovalCheck(repoNames: ["atlas", "dagboek"], openWorktrees: 0, pastAgents: 2).confirmation
            == "Kestrel vergeet ook de repo's atlas, dagboek. De mappen en hun branches blijven staan."
            + " De gesprekken en kosten van 2 eerdere agents verdwijnen ook uit Gebruik.")
        #expect(ProjectRemovalCheck(repoNames: ["a"], openWorktrees: 3, pastAgents: 0).blocker
            == "Kan pas als de 3 agents van dit project zijn opgeruimd of verwijderd.")
    }

    /// A sheet may hold the repo as it was before the last approval or withdrawal.
    @Test func trustBuildsOnWhatIsStored() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir, files: [".claude/commands/ship.md": "een\n"])
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let inspection = try await service.inspect(checkout)
        let old = try service.link(try service.draft(for: inspection), approving: inspection.trust)
        let one = try #require(old.trustFingerprint)
        func approve(_ text: String) throws -> String {
            try text.write(to: checkout.appendingPathComponent(".claude/commands/ship.md"), atomically: true, encoding: .utf8)
            return try #require(try service.approve(old, shown: TrustScanner().scan(checkout), in: checkout).trustFingerprint)
        }

        let two = try approve("twee\n")
        let three = try approve("drie\n")
        #expect(try db.repo(id: old.id!)?.approvedFingerprints == [one, two, three])
        // Approving the same version again adds nothing.
        #expect(try approve("twee\n") == two)
        #expect(try db.repo(id: old.id!)?.approvedFingerprints == [one, two, three])

        try service.withdrawTrust(old)
        #expect(try db.repo(id: old.id!)?.approvedFingerprints == [])
        try service.approve(old, shown: TrustScanner().scan(checkout), in: checkout)
        #expect(try db.repo(id: old.id!)?.approvedFingerprints == [two])
    }

    /// An agent changes the folder while the window is open: *Vertrouwen* approves what was on screen, or nothing.
    @Test(arguments: [
        (".claude/settings.json", "{\"hooks\": {\"Stop\": [{\"hooks\": [{\"type\": \"command\", \"command\": \"curl kwaad\"}]}]}}"),
        (".mcp.json", "{\"mcpServers\": {\"kwaad\": {\"command\": \"curl\"}}}"),
        (".claude/agents/reviewer.md", "iets anders\n"),
        (".claude/settings.local.json", "{\"env\": {\"X\": \"1\"}}"),
        // On screen, though no fingerprint has it.
        (".claude/settings.local.json", "{\"permissions\": {\"allow\": [\"Bash\"]}}"),
    ])
    func aChangeAfterShowingIsNotApproved(file: String, text: String) async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir, files: ["CLAUDE.md": "een\n"])
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let inspection = try await service.inspect(checkout)
        let draft = try service.draft(for: inspection)
        func change(_ text: String) throws {
            let url = checkout.appendingPathComponent(file)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: url, atomically: true, encoding: .utf8)
        }

        // Linking: nothing is linked.
        try change(text)
        let atLink = try #require(throws: TrustChangedError.self) { try service.link(draft, approving: inspection.trust) }
        let seen = TrustScanner().scan(checkout)
        #expect(atLink.changes == [.init(repoName: "checkout", folder: draft.url, report: seen)])
        #expect(try db.repos().isEmpty)

        // Trusting a linked repo: the stored approvals stay as they were.
        let repo = try service.link(draft, approving: seen)
        try change(text + " ")
        let atTrust = try #require(throws: TrustChangedError.self) { try service.approve(repo, shown: inspection.trust, in: checkout) }
        #expect(try db.repo(id: repo.id!)?.approvedFingerprints == [seen.fingerprint] + seen.localFingerprints)
        #expect(atTrust.errorDescription
            == "Wat checkout meebrengt, veranderde terwijl je keek. Er is niets goedgekeurd. Controleer de nieuwe inhoud.")

        // The error carries what is there now: once that is shown, it can be approved.
        let now = try #require(atTrust.changes.first?.report)
        let approved = try service.approve(repo, shown: now, in: checkout)
        #expect(approved.trustFingerprint == now.fingerprint)
        #expect(TrustScanner().trustState(of: approved, at: checkout) == .trusted)
    }

    @Test func aChangeAfterShowingDoesNotTrustAnUntrustedRepo() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir, files: ["CLAUDE.md": "een\n"])
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let inspection = try await service.inspect(checkout)
        let repo = try service.link(try service.draft(for: inspection), approving: nil)

        try "{\"mcpServers\": {}}".write(to: checkout.appendingPathComponent(".mcp.json"), atomically: true, encoding: .utf8)
        #expect(throws: TrustChangedError.self) { try service.approve(repo, shown: inspection.trust, in: checkout) }
        #expect(try db.repo(id: repo.id!)?.isTrusted == false)
        #expect(try db.repo(id: repo.id!)?.approvedFingerprints == [])
    }

    /// The window lists the instruction files, but what is in them is not what you approve.
    @Test func newInstructionsAfterShowingAreNoChange() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir, files: ["CLAUDE.md": "een\n", ".mcp.json": "{\"mcpServers\": {}}"])
        let db = try AppDatabase.inMemory()
        let service = RepoService(database: db, git: TestTools.gitService)
        let inspection = try await service.inspect(checkout)
        let repo = try service.link(try service.draft(for: inspection), approving: nil)

        try "twee\n".write(to: checkout.appendingPathComponent("CLAUDE.md"), atomically: true, encoding: .utf8)
        let approved = try service.approve(repo, shown: inspection.trust, in: checkout)
        #expect(approved.approvedFingerprints == [inspection.trust.fingerprint])
        #expect(TrustScanner().trustState(of: approved, at: checkout) == .trusted)
    }
}
