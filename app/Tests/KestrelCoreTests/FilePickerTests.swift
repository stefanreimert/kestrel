import Foundation
import Testing
@testable import KestrelCore

@Suite struct FilePickerTests {
    private func names(_ query: String, _ paths: [String]) -> [String] {
        FilePicker.search(query, in: paths.map { PickableFile(path: $0) }).map(\.path)
    }

    @Test func listsTrackedNewAndIgnoredFiles() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir, files: [
            ".gitignore": ".env\nsecrets/\nnode_modules/\nlogs/\ncopies/\n",
            "package.json": "{}\n",
            "gone.txt": "x\n",
        ])
        func write(_ path: String, _ contents: String) throws {
            try dir.file("checkout/" + path, contents)
        }
        try write(".env", "PASSWORD=voorbeeld\n")
        try write("new.txt", "x\n")
        try write("secrets/dev/login.txt", "x\n")
        try write("secrets/node_modules/a.js", "x\n")
        try write("node_modules/pkg/index.js", "x\n")
        try write("copies/other/.git", "gitdir: elsewhere\n")
        try write("copies/other/.env", "x\n")
        for number in 0...FilePicker.folderLimit { try write("logs/\(number).log", "x\n") }
        try FileManager.default.removeItem(at: checkout.appendingPathComponent("gone.txt"))

        let files = try await FilePicker.files(in: checkout, git: TestTools.gitService)
        let ignored = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0.isIgnored) })
        #expect(ignored == [
            ".gitignore": false, "package.json": false, "new.txt": false, ".env": true, "secrets/dev/login.txt": true,
        ])
    }

    @Test func findsByNameFirst() {
        let paths = ["src/config/env.ts", ".env.example", ".env", "env/readme.md", "src/app.ts"]
        #expect(names("env", paths) == [".env", ".env.example", "src/config/env.ts", "env/readme.md"])
        #expect(names(".env", paths) == [".env", ".env.example"])
        #expect(names("config env", paths) == ["src/config/env.ts"])
        #expect(names("weg", paths).isEmpty)
    }

    @Test func startsAtTheTop() {
        let files = [
            PickableFile(path: "src/a.ts"), PickableFile(path: "package.json"), PickableFile(path: ".env", isIgnored: true),
        ]
        #expect(FilePicker.search("", in: files).map(\.path) == [".env", "package.json", "src/a.ts"])
        #expect(FilePicker.search("", in: files, limit: 1).count == 1)
    }
}
