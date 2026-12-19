import Foundation
import Testing
@testable import KestrelCore

@Suite struct CrashReportTests {
    static let kestrel = "local.kestrel.Kestrel"

    static func text(_ name: String) throws -> String {
        try String(contentsOf: Fixtures.directory.appendingPathComponent("crashes/\(name).ips"), encoding: .utf8)
    }

    static func report(_ name: String) throws -> CrashReport {
        try #require(CrashReport(text(name), file: URL(fileURLWithPath: "/tmp/\(name).ips"), bundleIdentifier: kestrel))
    }

    /// A small report, for what the recorded ones don't have.
    static func made(_ body: String, type: String = "309", bundle: String = kestrel) -> CrashReport? {
        let header = #"{"bug_type":"\#(type)","bundleID":"\#(bundle)","app_version":"1.2.3","timestamp":"2026-12-19 16:45:18.00 +0100"}"#
        return CrashReport(header + "\n" + body, file: URL(fileURLWithPath: "/tmp/made.ips"), bundleIdentifier: kestrel)
    }

    // MARK: Reading

    @Test func readsACrashOfSwift() throws {
        let report = try Self.report("index-out-of-range")
        #expect(report.id == "00000000-0000-0000-0000-000000000001")
        #expect(report.date == ISO8601DateFormatter().date(from: "2026-12-19T15:45:14Z"))
        #expect(report.versionAndBuild == "0.26.1 (366)")
        #expect(report.system == "macOS 27.2.1 (26B131)")
        #expect(report.kind == "Index out of range (EXC_BREAKPOINT, SIGTRAP)")
        #expect(report.message == nil)
        #expect(report.frames.count == 32)
        #expect(report.frames.first?.image == "Kestrel")
        #expect(report.frames.first?.location == nil)
        #expect(report.frames.last?.symbol == "start")
        #expect(report.frames.last?.isOwn == false)
        #expect(report.origin?.symbol == "specialized static TrialCrash.trap(_:)")
        #expect(report.origin?.location == "KestrelApp.swift:166")
    }

    @Test func showsWhereAnExceptionWasThrownInsteadOfTheAbort() throws {
        let report = try Self.report("exception")
        #expect(report.kind == "NSRangeException (EXC_CRASH, SIGABRT)")
        #expect(report.message == "*** -[__NSArray0 objectAtIndex:]: index 3 beyond bounds for empty array")
        #expect(report.frames.first?.symbol == "__exceptionPreprocess")
        #expect(!report.frames.contains { $0.symbol == "abort" })
        #expect(report.origin?.location == "KestrelApp.swift:167")
    }

    @Test func skipsWhatIsNotACrashOfThisApp() throws {
        let text = try Self.text("exception")
        let file = URL(fileURLWithPath: "/tmp/x.ips")
        #expect(CrashReport(text, file: file, bundleIdentifier: "local.kestrel.KestrelTrial") == nil)
        #expect(Self.made("{}", type: "298") == nil)
        #expect(Self.made("{}", bundle: "com.example.Other") == nil)
        #expect(CrashReport("", file: file, bundleIdentifier: Self.kestrel) == nil)
        #expect(CrashReport("no json\nat all", file: file, bundleIdentifier: Self.kestrel) == nil)
        // A report macOS is still writing.
        #expect(CrashReport(String(text.prefix(text.count / 2)), file: file, bundleIdentifier: Self.kestrel) == nil)
    }

    @Test func missingAndUnknownFieldsAreNoProblem() throws {
        let empty = try #require(Self.made("{}"))
        #expect(empty.version == "1.2.3")
        #expect(empty.versionAndBuild == "1.2.3")
        #expect(empty.frames.isEmpty)
        #expect(empty.kind == "")
        #expect(empty.origin == nil)
        #expect(empty.issueTitle == "Crash: unknown error")

        let odd = try #require(Self.made(#"""
            {"procName":"Kestrel","faultingThread":7,"usedImages":[{"name":"Kestrel"}],"new":{"a":[1]},
             "exceptionReason":{"name":"see /Users/someone/secret"},"asi":{"libc":["abort() called"],"libswiftCore.dylib":["Fatal error: oops\n"]},
             "threads":[{"frames":[]},{"triggered":true,"frames":[{"imageIndex":0,"imageOffset":42},{"imageIndex":9},
               {"imageIndex":0,"symbol":"f()","sourceFile":"/Users/someone/Sources/A.swift","sourceLine":3}]}]}
            """#))
        #expect(odd.frames.map(\.symbol) == ["+ 42", "?", "f()"])
        #expect(odd.frames.map(\.image) == ["Kestrel", "?", "Kestrel"])
        #expect(odd.origin?.location == "A.swift:3")
        // Only a plain name counts as the reason.
        #expect(odd.reason == nil)
        #expect(odd.message == "Fatal error: oops")
    }

    // MARK: GitHub

    @Test func theIssueHoldsOnlyVersionsErrorAndFunctions() throws {
        for name in ["index-out-of-range", "exception"] {
            let report = try Self.report(name)
            let issue = report.issueTitle + "\n" + report.issueBody()
            #expect(issue.contains("Kestrel 0.26.1 (366) stopped unexpectedly on macOS 27.2.1 (26B131)."))
            #expect(issue.contains(report.kind))
            #expect(issue.contains("KestrelApp.swift:16"))
            for secret in ["FAKE-REPORTER-KEY", "FAKE-BOOT-SESSION", "Mac99", "501", "/Applications", "/Users", "/private",
                           "2026-12-19", report.id, "beyond bounds"] {
                #expect(!issue.contains(secret), "\(name): \(secret)")
            }
        }
        #expect(try Self.report("index-out-of-range").issueTitle == "Crash: Index out of range in KestrelApp.swift")
    }

    @Test func theIssueAddressKeepsItsText() throws {
        let report = try Self.report("exception")
        let repository = try #require(URL(string: "https://github.com/example/kestrel"))
        let url = try #require(report.issueURL(repository: repository))
        #expect(url.absoluteString.hasPrefix("https://github.com/example/kestrel/issues/new?title=Crash%3A%20"))
        let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.first { $0.name == "title" }?.value == report.issueTitle)
        #expect(query.first { $0.name == "body" }?.value == report.issueBody())
    }

    @Test func aLongStackLosesItsEndInTheAddress() throws {
        var report = try Self.report("index-out-of-range")
        report.frames[0].symbol = "+[A b]"
        report.frames += Array(repeating: report.frames[25], count: 300)
        let url = try #require(report.issueURL(repository: URL(string: "https://github.com/example/kestrel")!))
        #expect(url.absoluteString.utf8.count <= CrashReport.longestIssueURL)
        #expect(!url.absoluteString.contains("+"))
        let body = try #require(url.absoluteString.removingPercentEncoding)
        #expect(body.contains("0  Kestrel  +[A b]"))
        #expect(body.contains("KestrelApp.swift:166"))
        #expect(body.contains(" more\n```"))
    }

    // MARK: Agent

    @Test func theAgentGetsTheWholeReport() throws {
        let prompt = try Self.report("exception").agentPrompt
        #expect(prompt.contains("Versie: 0.26.1 (366)\nFout: NSRangeException (EXC_CRASH, SIGABRT)"))
        #expect(prompt.contains("Melding: *** -[__NSArray0 objectAtIndex:]"))
        #expect(prompt.contains("tag v0.26.1"))
        #expect(prompt.contains("KestrelApp.swift:167"))
        #expect(try !Self.report("index-out-of-range").agentPrompt.contains("Melding:"))
        // "closure #1 in …" on the stack is not issue 1.
        #expect(try BranchName.conventional(from: "Crash oplossen", message: Self.report("index-out-of-range").agentPrompt)
                == "fix/crash-oplossen")
    }

    @Test func findsTheRepoKestrelWasBuiltFrom() throws {
        func repo(_ id: Int64, _ path: String, _ remote: String?) -> Repo {
            Repo(id: id, name: "r\(id)", path: path, remote: remote, defaultBranch: "main", worktreeRoot: "~/w",
                 portRangeStart: 3000, portRangeEnd: 3010)
        }
        let other = repo(1, "/src/atlas", "https://github.com/example/atlas.git")
        let clone = repo(2, "/work/kestrel", "git@github.com:Example/kestrel.git")
        let source = repo(3, "/src/kestrel", nil)
        let page = URL(string: "https://github.com/example/kestrel")
        let folder = URL(fileURLWithPath: "/src/kestrel", isDirectory: true)
        #expect(CrashReport.repo(in: [other, clone, source], source: folder, repository: page)?.id == 3)
        #expect(CrashReport.repo(in: [other, clone], source: folder, repository: page)?.id == 2)
        #expect(CrashReport.repo(in: [other], source: folder, repository: page) == nil)
        #expect(CrashReport.repo(in: [other, clone], source: nil, repository: nil) == nil)
    }
}

@Suite struct CrashReportsTests {
    /// Writes a recorded report under another id and time.
    private func write(_ name: String, second: Int, in folder: URL, bundle: String = CrashReportTests.kestrel) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = try CrashReportTests.text("index-out-of-range")
            .replacingOccurrences(of: "00000000-0000-0000-0000-000000000001", with: "id-\(second)")
            .replacingOccurrences(of: "16:45:14", with: "16:45:\(second)")
            .replacingOccurrences(of: CrashReportTests.kestrel, with: bundle)
        try text.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    @Test func listsTheNewestFirstAlsoFromRetired() throws {
        let dir = try TempDir()
        let retired = dir.url.appendingPathComponent("Retired")
        try write("Kestrel-2026-12-19-164520.ips", second: 20, in: dir.url)
        try write("Kestrel-2026-12-19-164540.ips", second: 40, in: dir.url)
        try write("Kestrel-2026-12-19-164530.ips", second: 30, in: retired)
        // The same report again, another copy of Kestrel, another process and a file that isn't a report.
        try write("Kestrel-2026-12-19-164531.ips", second: 30, in: dir.url)
        try write("Kestrel-2026-12-19-164550.ips", second: 50, in: dir.url, bundle: "local.kestrel.KestrelTrial")
        try write("Other-2026-12-19-164555.ips", second: 55, in: dir.url)
        try "half".write(to: dir.url.appendingPathComponent("Kestrel-2026-12-19-164559.ips"), atomically: true, encoding: .utf8)

        let reports = CrashReports(folder: dir.url, bundleIdentifier: CrashReportTests.kestrel)
        #expect(reports.newest().map(\.id) == ["id-40", "id-30", "id-20"])
        #expect(reports.newest(1).map(\.id) == ["id-40"])
        let none = CrashReports(folder: dir.url.appendingPathComponent("none"), bundleIdentifier: CrashReportTests.kestrel)
        #expect(none.newest().isEmpty)
    }

    @Test func tellsAboutACrashOnce() throws {
        let report = try CrashReportTests.report("index-out-of-range")
        var older = report
        older.id = "older"
        older.date = report.date.addingTimeInterval(-3600)
        let soon = report.date.addingTimeInterval(60)
        #expect(CrashReports.unseen(in: [older, report], after: nil, now: soon)?.id == report.id)
        #expect(CrashReports.unseen(in: [report, older], after: older.date, now: soon)?.id == report.id)
        #expect(CrashReports.unseen(in: [report, older], after: report.date, now: soon) == nil)
        // Long ago, and never told: in Instellingen, but not "de vorige keer".
        #expect(CrashReports.unseen(in: [report], after: nil, now: report.date.addingTimeInterval(2 * 24 * 3600)) == nil)
        #expect(CrashReports.unseen(in: [], after: nil, now: soon) == nil)
    }

    @Test func theSeenCrashIsKeptInThePreferences() throws {
        var preferences = AppPreferences()
        #expect(preferences.seenCrash == nil)
        preferences.seenCrash = try CrashReportTests.report("exception").date
        let stored = try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(preferences))
        #expect(stored == preferences)
        #expect(try JSONDecoder().decode(AppPreferences.self, from: Data("{}".utf8)).seenCrash == nil)
    }
}
