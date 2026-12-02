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

        let repo = try service.link(draft, trusted: true)
        #expect(repo.id != nil)
        #expect(repo.isTrusted)
        #expect(repo.trustFingerprint == inspection.trust.fingerprint)

        // Linking the same folder again is refused.
        #expect(throws: RepoError.alreadyLinked("checkout")) { try service.link(draft, trusted: false) }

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

        var repo = try service.link(draft, trusted: false)
        #expect(!repo.isTrusted)
        #expect(repo.trustFingerprint == nil)

        repo = try service.setTrusted(repo, true)
        #expect(try db.repo(id: repo.id!)?.isTrusted == true)
        repo = try service.setTrusted(repo, false)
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
}
