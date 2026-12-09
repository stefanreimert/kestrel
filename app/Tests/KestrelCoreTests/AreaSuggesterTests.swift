import Foundation
import Testing
@testable import KestrelCore

/// Suggesting areas from a repo's folders (PLAN, fase 7 task 2).
@Suite struct AreaSuggesterTests {
    static let repo = URL(fileURLWithPath: "/tmp/fietsverhuur", isDirectory: true)

    static func files(_ folders: [String: Int], extra: [String] = []) -> [String] {
        folders.flatMap { folder, count in (1...count).map { "\(folder)/file\($0).ts" } } + extra
    }

    /// The example from the design: `src/…` and `api/…` with the same names become one area; `shared` is not ticked.
    @Test func foldersUnderSourceFoldersBecomeAreas() {
        let files = Self.files([
            "src/customers": 3, "api/customers": 3, "src/rentals": 4, "api/rentals": 3, "src/payments": 3,
            "src/fleet": 3, "api/fleet": 3, "src/shared": 5,
        ], extra: ["README.md", "package.json", ".github/workflows/ci.yml"])
        let suggestions = AreaSuggester.suggest([(Self.repo, files)])
        #expect(suggestions.map(\.name) == ["Rentals", "Customers", "Fleet", "Shared", "Payments"])
        #expect(suggestions.map(\.fileCount) == [7, 6, 6, 5, 3])
        #expect(suggestions.map(\.selected) == [true, true, true, false, true])
        #expect(suggestions[1].folders.map(\.path) == ["api/customers", "src/customers"])
        #expect(suggestions[1].folders.allSatisfy { $0.repo == Self.repo })
    }

    @Test func smallAndVendoredFoldersAreSkipped() {
        let files = Self.files(["src/users": 4, "src/tiny": 2, "src/node_modules/left-pad": 9, "node_modules/react": 20])
        #expect(AreaSuggester.suggest([(Self.repo, files)]).map(\.name) == ["Users"])
    }

    /// `app/Sources/<target>` in a Swift package: a source folder inside a source folder is looked into.
    @Test func sourceFoldersInsideSourceFoldersAreLookedInto() {
        let files = Self.files([
            "app/Sources/KestrelCore": 5, "app/Sources/Kestrel": 4, "app/Tests/KestrelCoreTests": 3,
            "docs": 3,
        ], extra: ["app/Package.swift"])
        let suggestions = AreaSuggester.suggest([(Self.repo, files)])
        #expect(suggestions.map(\.name) == ["KestrelCore", "Kestrel", "Tests"])
        #expect(suggestions.map(\.selected) == [true, true, false])
        #expect(suggestions[0].folders.map(\.path) == ["app/Sources/KestrelCore"])
    }

    @Test func withoutSourceFoldersTheTopFoldersAreSuggested() {
        let files = Self.files(["billing": 3, "users": 4, "docs": 3, ".hidden": 5])
        let suggestions = AreaSuggester.suggest([(Self.repo, files)])
        #expect(suggestions.map(\.name) == ["Users", "Billing", "Docs"])
        #expect(suggestions.map(\.selected) == [true, true, false])
    }

    @Test func foldersWithTheSameNameInTwoReposBecomeOneArea() {
        let app = URL(fileURLWithPath: "/tmp/busmij-app", isDirectory: true)
        let api = URL(fileURLWithPath: "/tmp/busmij-api", isDirectory: true)
        let suggestions = AreaSuggester.suggest([
            (app, Self.files(["src/users": 3, "src/ritten": 5])),
            (api, Self.files(["internal/users": 4])),
        ])
        #expect(suggestions.map(\.name) == ["Users", "Ritten"])
        #expect(suggestions[0].folders == [.init(repo: app, path: "src/users"), .init(repo: api, path: "internal/users")])
        #expect(suggestions[0].fileCount == 7)
    }

    @Test func namesReadLikeNames() {
        #expect(AreaSuggester.displayName(for: "ride_planning") == "Ride planning")
        #expect(AreaSuggester.displayName(for: "user-accounts") == "User accounts")
        #expect(AreaSuggester.displayName(for: "KestrelCore") == "KestrelCore")
    }

    @Test func readsTheTrackedFilesOfARealRepo() async throws {
        let dir = try TempDir()
        var files: [String: String] = ["README.md": "# demo\n"]
        for name in ["a", "b", "c"] {
            files["src/users/\(name).swift"] = "// \(name)\n"
            files["src/rides/\(name).swift"] = "// \(name)\n"
        }
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir, files: files)
        // An untracked folder does not count.
        try dir.file("checkout/src/scratch/a.txt", "a")
        try dir.file("checkout/src/scratch/b.txt", "b")
        try dir.file("checkout/src/scratch/c.txt", "c")
        let suggestions = await AreaSuggester.suggest(repos: [checkout], git: TestTools.gitService)
        #expect(suggestions.map(\.name) == ["Rides", "Users"])
    }
}
