import Foundation
import Testing
@testable import KestrelCore

@Suite struct FileFinderTests {
    /// A worktree with a few files, and a finder that looks in it.
    private let dir: TempDir
    private let finder: FileFinder

    init() throws {
        dir = try TempDir()
        for file in ["request.md", "LICENSE", "docs/plan.md", "src/a.ts", "app/[id]/page.tsx", "met spatie.md", "sub/only.md"] {
            try dir.file(file, "x\n")
        }
        finder = FileFinder(folders: [dir.url.path], home: dir.url.path)
    }

    private func names(_ text: String, prose: Bool = false) -> [String] {
        finder.matches(in: text, prose: prose).map { String(text[$0.range]) }
    }

    @Test func findsNamesAndPaths() {
        let request = dir.url.appendingPathComponent("request.md").path
        for name in ["request.md", "./request.md", "docs/../request.md", "~/request.md", request] {
            #expect(finder.file(name)?.url.path == request, "\(name)")
        }
        #expect(finder.file("met spatie.md") != nil)
        #expect(finder.file(URL(fileURLWithPath: request).absoluteString)?.url.path == request)
    }

    @Test func onlyFilesThatAreThere() {
        for name in ["", "weg.md", "docs", "docs/", "/dev/zero", "https://example.com/request.md", "request.md\0"] {
            #expect(finder.file(name) == nil, "\(name)")
        }
        #expect(FileFinder(folders: [""]).folders.isEmpty)
    }

    @Test func readsTheLine() {
        #expect(finder.file("src/a.ts")?.line == nil)
        for name in ["src/a.ts:12", "src/a.ts:12:4", "src/a.ts:12-20", "src/a.ts#L12", "src/a.ts#L12-L20"] {
            #expect(finder.file(name)?.line == 12, "\(name)")
        }
        #expect(finder.file("weg.ts:12") == nil)
    }

    @Test func looksInTheFoldersInOrder() {
        let finder = FileFinder(folders: [dir.url.path + "/sub", dir.url.path])
        #expect(finder.file("only.md")?.url.path == dir.url.path + "/sub/only.md")
        #expect(finder.file("request.md")?.url.path == dir.url.path + "/request.md")
    }

    @Test func findsNamesInASentence() {
        #expect(names("Zie request.md, docs/plan.md en (src/a.ts:12).", prose: true) == ["request.md", "docs/plan.md", "src/a.ts:12"])
        #expect(names("**request.md**: klaar", prose: true) == ["request.md"])
        #expect(names("‘request.md’ en weg.md", prose: true) == ["request.md"])
        #expect(names("https://example.com/request.md", prose: true).isEmpty)
    }

    @Test func aWordIsNoFileInProse() {
        #expect(names("de LICENSE erbij", prose: true).isEmpty)
        #expect(names("cat LICENSE") == ["LICENSE"])
    }

    @Test func findsNamesInOutput() {
        #expect(names("Read(docs/plan.md)") == ["docs/plan.md"])
        #expect(names("--file=docs/plan.md") == ["docs/plan.md"])
        #expect(names("request.md,docs/plan.md") == ["request.md", "docs/plan.md"])
        #expect(names("[plan](docs/plan.md)") == ["docs/plan.md"])
        // A name with brackets of its own.
        #expect(names("app/[id]/page.tsx") == ["app/[id]/page.tsx"])
        // grep -n
        let grep = finder.matches(in: "src/a.ts:12:import x")
        #expect(grep.map(\.link.line) == [12])
    }

    @Test func findsTheNameUnderAClick() {
        let text = "LICENSE    request.md  docs"
        func name(at offset: Int) -> String? {
            finder.match(in: text, at: text.index(text.startIndex, offsetBy: offset)).map { String(text[$0.range]) }
        }
        #expect(name(at: 0) == "LICENSE")
        #expect(name(at: 6) == "LICENSE")
        #expect(name(at: 8) == nil)
        #expect(name(at: 11) == "request.md")
        #expect(name(at: 24) == nil)
        #expect(finder.match(in: text, at: text.endIndex) == nil)
    }

    @Test func findsAFolder() {
        #expect(finder.folder("docs") == dir.url.path + "/docs")
        #expect(finder.folder("request.md") == nil)
        #expect(finder.folder("weg") == nil)
    }

    @Test func addressKeepsTheLine() {
        let link = FileLink(url: URL(fileURLWithPath: "/tmp/met spatie#1.md"), line: 12)
        #expect(link.address.isFileURL)
        #expect(FileLink(address: link.address) == link)
        #expect(FileLink(address: URL(fileURLWithPath: "/tmp/a.md")) == FileLink(url: URL(fileURLWithPath: "/tmp/a.md")))
        #expect(FileLink(address: URL(string: "https://example.com")!) == nil)
    }
}

@Suite struct FileContentsTests {
    @Test func readsText() throws {
        let dir = try TempDir()
        try dir.file("a.md", "# Één\n")
        try dir.file("leeg.md", "")
        #expect(FileContents.read(dir.url.appendingPathComponent("a.md")) == .text("# Één\n", isCut: false))
        #expect(FileContents.read(dir.url.appendingPathComponent("leeg.md")) == .text("", isCut: false))
        #expect(FileContents.read(dir.url.appendingPathComponent("weg.md")) == .unreadable)
    }

    @Test func cutsALongFileAtALine() throws {
        let dir = try TempDir()
        try dir.file("lang.txt", "één\ntwee\ndrie\n")
        #expect(FileContents.read(dir.url.appendingPathComponent("lang.txt"), limit: 12) == .text("één\ntwee", isCut: true))
    }

    @Test func seesWhatIsNoText() throws {
        let dir = try TempDir()
        let file = dir.url.appendingPathComponent("a.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0, 1]).write(to: file)
        #expect(FileContents.read(file) == .binary)
    }

    @Test func knowsWhatMayRun() throws {
        let dir = try TempDir()
        try dir.file("a.md", "x")
        try dir.file("b.command", "x")
        try dir.file("c", "#!/bin/sh")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.url.path + "/c")
        #expect(!FileContents.mayRun(dir.url.appendingPathComponent("a.md")))
        #expect(FileContents.mayRun(dir.url.appendingPathComponent("b.command")))
        #expect(FileContents.mayRun(dir.url.appendingPathComponent("c")))
        #expect(!FileContents.mayRun(dir.url))
    }
}

@Suite struct TerminalRowsTests {
    private func row(_ text: String, wrapped: Bool = false, widths: [Int]? = nil) -> TerminalRows.Row {
        TerminalRows.Row(text: text, isWrapped: wrapped, cellWidths: widths ?? Array(repeating: 1, count: text.count))
    }

    private func character(_ rows: TerminalRows, _ row: Int, _ column: Int) -> Character? {
        rows.line(row: row, column: column).map { $0.text[$0.index] }
    }

    @Test func findsTheCell() {
        let rows = TerminalRows([row("ls"), row("a.md b.md")])
        #expect(rows.line(row: 1, column: 5)?.text == "a.md b.md")
        #expect(character(rows, 1, 5) == "b")
        #expect(character(rows, 0, 2) == nil)
        #expect(character(rows, 2, 0) == nil)
        #expect(character(rows, 0, -1) == nil)
    }

    @Test func joinsAWrappedLine() {
        let rows = TerminalRows([row("$ x"), row("docs/re"), row("quest.", wrapped: true), row("md", wrapped: true), row("$")])
        #expect(rows.line(row: 1, column: 0)?.text == "docs/request.md")
        #expect(rows.line(row: 3, column: 1)?.text == "docs/request.md")
        #expect(character(rows, 2, 0) == "q")
        #expect(character(rows, 3, 1) == "d")
    }

    @Test func countsWideCharacters() {
        // "日" takes two cells.
        let rows = TerminalRows([row("日 a.md", widths: [2, 0, 1, 1, 1, 1, 1])])
        #expect(character(rows, 0, 1) == "日")
        #expect(character(rows, 0, 3) == "a")
    }
}

@Suite struct ProcessFolderTests {
    @Test func readsTheFolderOfAProcess() throws {
        let dir = try TempDir()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["60"]
        process.currentDirectoryURL = dir.url
        try process.run()
        defer { process.terminate() }
        #expect(ProcessFolder.current(of: process.processIdentifier) == dir.url.path)
        #expect(ProcessFolder.current(of: 0) == nil)
    }
}
