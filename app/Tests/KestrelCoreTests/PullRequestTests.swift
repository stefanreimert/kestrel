import Foundation
import Testing
@testable import KestrelCore

/// A fake `gh` that logs its arguments and answers from files in its folder, so tests need no GitHub.
struct FakeGh {
    let dir: URL
    let executable: URL
    let log: URL

    /// `create` is what `gh pr create` prints; `view`, `checks` and their exit codes come from files that tests
    /// can change between calls.
    init(in temp: TempDir, create: String = "https://github.com/example/demo/pull/7", createExit: Int32 = 0) throws {
        dir = temp.url.appendingPathComponent("fake-gh", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        executable = dir.appendingPathComponent("gh")
        log = dir.appendingPathComponent("log")
        let script = """
        #!/bin/sh
        dir='\(dir.path)'
        printf 'gh' >> "$dir/log"
        for arg in "$@"; do printf ' [%s]' "$arg" >> "$dir/log"; done
        printf '\\n' >> "$dir/log"
        case "$1 $2" in
          "pr create") printf '%s\\n' '\(create)'; exit \(createExit) ;;
          "pr view") cat "$dir/view.json"; exit 0 ;;
          "pr checks") cat "$dir/checks.out"; cat "$dir/checks.err" >&2 2>/dev/null; exit "$(cat "$dir/checks.exit" 2>/dev/null || echo 0)" ;;
          "api user") echo tester; exit 0 ;;
          "pr merge") cat "$dir/merge-$3.err" >&2 2>/dev/null; exit "$(cat "$dir/merge-$3.exit" 2>/dev/null || echo 0)" ;;
          "pr list")
            state=open; prev=''
            for arg in "$@"; do [ "$prev" = "--state" ] && state="$arg"; prev="$arg"; done
            cat "$dir/list-$state.err" >&2 2>/dev/null
            cat "$dir/list-$state.json" 2>/dev/null || echo '[]'
            exit "$(cat "$dir/list-$state.exit" 2>/dev/null || echo 0)" ;;
        esac
        echo "unknown command $1 $2" >&2
        exit 1
        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try view(state: "OPEN")
        try checks("[]")
    }

    var service: GhService { GhService(gh: executable) }

    func view(state: String, number: Int = 7) throws {
        let merged = state == "MERGED" ? "\"2026-12-03T10:00:00Z\"" : "null"
        try """
        {"isDraft":false,"mergedAt":\(merged),"number":\(number),"state":"\(state)","title":"Add login","url":"https://github.com/example/demo/pull/\(number)"}
        """.write(to: dir.appendingPathComponent("view.json"), atomically: true, encoding: .utf8)
    }

    func checks(_ out: String, err: String = "", exit: Int = 0) throws {
        try out.write(to: dir.appendingPathComponent("checks.out"), atomically: true, encoding: .utf8)
        try err.write(to: dir.appendingPathComponent("checks.err"), atomically: true, encoding: .utf8)
        try String(exit).write(to: dir.appendingPathComponent("checks.exit"), atomically: true, encoding: .utf8)
    }

    /// Makes `gh pr merge <number>` fail with `message`; nil lets it succeed again.
    func failMerge(_ number: Int, _ message: String?) throws {
        let err = dir.appendingPathComponent("merge-\(number).err"), exit = dir.appendingPathComponent("merge-\(number).exit")
        if let message {
            try message.write(to: err, atomically: true, encoding: .utf8)
            try "1".write(to: exit, atomically: true, encoding: .utf8)
        } else {
            try? FileManager.default.removeItem(at: err)
            try? FileManager.default.removeItem(at: exit)
        }
    }

    /// What `gh pr list --state <state>` prints.
    func pullRequests(_ json: String, state: String = "open") throws {
        try json.write(to: dir.appendingPathComponent("list-\(state).json"), atomically: true, encoding: .utf8)
    }

    /// Makes `gh pr list --state <state>` fail with `message` on stderr.
    func failList(_ message: String, state: String = "open") throws {
        try message.write(to: dir.appendingPathComponent("list-\(state).err"), atomically: true, encoding: .utf8)
        try "1".write(to: dir.appendingPathComponent("list-\(state).exit"), atomically: true, encoding: .utf8)
        try "".write(to: dir.appendingPathComponent("list-\(state).json"), atomically: true, encoding: .utf8)
    }

    /// One entry per call: `gh [arg] [arg] …` (arguments may span lines).
    var calls: [String] {
        var text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        if text.hasSuffix("\n") { text.removeLast() }
        guard !text.isEmpty else { return [] }
        return text.components(separatedBy: "\ngh").enumerated().map { $0.offset == 0 ? $0.element : "gh" + $0.element }
    }
}

/// Collects the names a branch got.
actor Names {
    private(set) var all: [String] = []

    func add(_ name: String) { all.append(name) }
}

/// Collects progress callbacks from any thread.
final class StepLog: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [(PullRequestStep, PullRequestStepState)] = []

    func record(_ step: PullRequestStep, _ state: PullRequestStepState) {
        lock.withLock { entries.append((step, state)) }
    }

    var all: [(PullRequestStep, PullRequestStepState)] { lock.withLock { entries } }
    var final: [PullRequestStep: PullRequestStepState] {
        Dictionary(all.filter { $0.1 != .running }, uniquingKeysWith: { _, last in last })
    }
}

@Suite struct PullRequestServiceTests {
    /// A checkout on branch `feat/login` with one uncommitted change, and the service with a fake gh.
    private func fixture(_ dir: TempDir, create: String = "https://github.com/example/demo/pull/7", createExit: Int32 = 0)
        async throws -> (checkout: URL, origin: URL, gh: FakeGh, service: PullRequestService)
    {
        let (checkout, origin) = try await TestTools.makeRepoWithRemote(in: dir)
        try await TestTools.git(["checkout", "-q", "-b", "feat/login"], in: checkout)
        try await TestTools.git(["config", "user.name", "Test"], in: checkout)
        try await TestTools.git(["config", "user.email", "test@example.invalid"], in: checkout)
        try "login\n".write(to: checkout.appendingPathComponent("login.txt"), atomically: true, encoding: .utf8)
        let gh = try FakeGh(in: dir, create: create, createExit: createExit)
        return (checkout, origin, gh, PullRequestService(git: TestTools.gitService, gh: gh.service))
    }

    @Test func commitsPushesAndOpensThePullRequestInOrder() async throws {
        let dir = try TempDir()
        let f = try await fixture(dir)
        let steps = StepLog()
        let draft = PullRequestDraft(
            commitMessage: "Add login\n\nWith a form.", title: "Add login", body: "## What\n\nA login form.", base: "main",
            reviewers: PullRequestDraft.names("anna, bob"), labels: ["feature", "ui"], isDraft: true)

        let info = try await f.service.create(draft, in: f.checkout, branch: "feat/login") { steps.record($0, $1) }

        #expect(info.number == 7)
        #expect(info.url == "https://github.com/example/demo/pull/7")
        #expect(info.state == .open)
        #expect(steps.all.map(\.0) == [.commit, .commit, .push, .push, .create, .create])
        #expect(steps.final[.push] == .done("origin/feat/login"))
        #expect(steps.final[.create] == .done("#7"))
        guard case .done(let commit) = steps.final[.commit] else { Issue.record("commit not done"); return }
        #expect(commit.hasPrefix("Commit "))

        // Committed everything, pushed with upstream.
        let message = try await TestTools.git(["log", "-1", "--format=%B"], in: f.checkout)
        #expect(message.trimmingCharacters(in: .whitespacesAndNewlines) == "Add login\n\nWith a form.")
        #expect(try await TestTools.git(["status", "--porcelain"], in: f.checkout).isEmpty)
        let pushed = try await TestTools.git(["rev-parse", "feat/login"], in: f.origin)
        let local = try await TestTools.git(["rev-parse", "HEAD"], in: f.checkout)
        #expect(pushed == local)
        let upstream = try await TestTools.git(["rev-parse", "--abbrev-ref", "@{upstream}"], in: f.checkout)
        #expect(upstream.trimmingCharacters(in: .whitespacesAndNewlines) == "origin/feat/login")

        #expect(f.gh.calls == [
            "gh [pr] [create] [--base] [main] [--head] [feat/login] [--title] [Add login] [--body] [## What\n\nA login form.] "
                + "[--reviewer] [anna,bob] [--label] [feature] [--label] [ui] [--draft]",
        ])
    }

    /// A new name before the first push (Besluiten, *Namen van branch, commit en PR*).
    @Test func aNewNameBeforeTheFirstPush() async throws {
        let dir = try TempDir()
        let f = try await fixture(dir)
        let names = Names()
        let steps = StepLog()
        let draft = PullRequestDraft(commitMessage: "feat(WEB-48): Add login", title: "feat(WEB-48): Add login", body: "",
                                     base: "main", branch: "feat/WEB-48-login")

        _ = try await f.service.create(draft, in: f.checkout, branch: "feat/login", renamed: { await names.add($0) },
                                       progress: { steps.record($0, $1) })

        #expect(await names.all == ["feat/WEB-48-login"])
        #expect(steps.final[.push] == .done("origin/feat/WEB-48-login"))
        let current = try await TestTools.git(["branch", "--show-current"], in: f.checkout)
        #expect(current.trimmingCharacters(in: .whitespacesAndNewlines) == "feat/WEB-48-login")
        #expect(try await TestTools.gitService.branchExists("feat/WEB-48-login", in: f.origin))
        #expect(try await !TestTools.gitService.branchExists("feat/login", in: f.origin))
        #expect(f.gh.calls.first?.contains("[--head] [feat/WEB-48-login] [--title] [feat(WEB-48): Add login]") == true)
    }

    /// Once origin has the branch, its name is fixed.
    @Test func aBranchOnOriginKeepsItsName() async throws {
        let dir = try TempDir()
        let f = try await fixture(dir)
        try await TestTools.git(["push", "-q", "origin", "HEAD:refs/heads/feat/login"], in: f.checkout)
        let steps = StepLog()
        let draft = PullRequestDraft(commitMessage: "fix: Login", title: "fix: Login", body: "", base: "main", branch: "fix/login")

        await #expect(throws: GhError.self) {
            _ = try await f.service.create(draft, in: f.checkout, branch: "feat/login") { steps.record($0, $1) }
        }
        #expect(steps.final[.push] == .failed("feat/login staat al op origin en houdt zijn naam."))
        #expect(steps.final[.create] == nil)
        let current = try await TestTools.git(["branch", "--show-current"], in: f.checkout)
        #expect(current.trimmingCharacters(in: .whitespacesAndNewlines) == "feat/login")

        // A pull request fixes it too; a name that is taken is refused.
        await #expect(throws: GhError.self) {
            try await f.service.rename("feat/login", to: "fix/login", in: f.checkout, hasPullRequest: true)
        }
        try await TestTools.git(["branch", "fix/taken"], in: f.checkout)
        await #expect(throws: GhError.self) {
            try await f.service.rename("feat/login", to: "fix/taken", in: f.checkout, hasPullRequest: false)
        }
        await #expect(throws: GhError.self) {
            try await f.service.rename("feat/login", to: "fix/..", in: f.checkout, hasPullRequest: false)
        }
    }

    @Test func nothingToCommitSkipsTheCommit() async throws {
        let dir = try TempDir()
        let f = try await fixture(dir)
        try FileManager.default.removeItem(at: f.checkout.appendingPathComponent("login.txt"))
        let steps = StepLog()
        let draft = PullRequestDraft(commitMessage: "", title: "Docs", body: "", base: "main")
        _ = try await f.service.create(draft, in: f.checkout, branch: "feat/login") { steps.record($0, $1) }
        #expect(steps.final[.commit] == .skipped("Niets te committen"))
        #expect(steps.final[.create] == .done("#7"))
        #expect(f.gh.calls.first?.contains("[--reviewer]") == false)
        #expect(f.gh.calls.first?.contains("[--draft]") == false)
    }

    @Test func emptyCommitMessageStopsBeforePushing() async throws {
        let dir = try TempDir()
        let f = try await fixture(dir)
        let steps = StepLog()
        let draft = PullRequestDraft(commitMessage: "  \n", title: "T", body: "", base: "main")
        await #expect(throws: GhError.self) {
            _ = try await f.service.create(draft, in: f.checkout, branch: "feat/login") { steps.record($0, $1) }
        }
        #expect(steps.final[.commit] == .failed("Het commit-bericht is leeg."))
        #expect(steps.final[.push] == nil)
        #expect(f.gh.calls.isEmpty)
    }

    @Test func failingPushStopsBeforeThePullRequest() async throws {
        let dir = try TempDir()
        let f = try await fixture(dir)
        try await TestTools.git(["remote", "set-url", "origin", dir.url.appendingPathComponent("missing.git").path], in: f.checkout)
        let steps = StepLog()
        let draft = PullRequestDraft(commitMessage: "Add login", title: "Add login", body: "", base: "main")
        await #expect(throws: (any Error).self) {
            _ = try await f.service.create(draft, in: f.checkout, branch: "feat/login") { steps.record($0, $1) }
        }
        guard case .done = steps.final[.commit], case .failed = steps.final[.push] else {
            Issue.record("unexpected steps \(steps.final)")
            return
        }
        #expect(steps.final[.create] == nil)
        #expect(f.gh.calls.isEmpty)
    }

    @Test func existingPullRequestIsReused() async throws {
        let dir = try TempDir()
        let f = try await fixture(
            dir, create: "a pull request for branch \"feat/login\" into branch \"main\" already exists:\nhttps://github.com/example/demo/pull/3",
            createExit: 1)
        let steps = StepLog()
        let info = try await f.service.create(
            PullRequestDraft(commitMessage: "x", title: "x", body: "", base: "main"), in: f.checkout, branch: "feat/login"
        ) { steps.record($0, $1) }
        #expect(info.number == 3)
        #expect(steps.final[.create] == .done("Bestond al: #3"))
    }

    /// A worktree fetched from GitHub (or one whose PR is open): commit and push go into that PR, and
    /// `gh pr create` is not run, since with another base it would open a second PR (NOTES, *Ophalen van GitHub*).
    @Test func anOpenPullRequestGetsTheNewCommits() async throws {
        let dir = try TempDir()
        let f = try await fixture(dir)
        let steps = StepLog()
        let info = try await f.service.create(
            PullRequestDraft(commitMessage: "More login", title: "Not used", body: "", base: "develop"), in: f.checkout,
            branch: "feat/login", existing: 7
        ) { steps.record($0, $1) }
        #expect(info.number == 7)
        #expect(info.title == "Add login")
        #expect(steps.final[.create] == .done("#7 bijgewerkt"))
        if case .done = steps.final[.commit] {} else { Issue.record("expected a commit") }
        #expect(steps.final[.push] == .done("origin/feat/login"))
        #expect(!f.gh.calls.contains { $0.hasPrefix("gh [pr] [create]") })
        #expect(f.gh.calls.contains { $0.hasPrefix("gh [pr] [view] [7]") })
        let pushed = try await TestTools.git(["log", "-1", "--format=%s", "feat/login"], in: f.origin)
        #expect(pushed.trimmingCharacters(in: .whitespacesAndNewlines) == "More login")
    }

    /// After a rebase origin has the old commits: the push takes a lease on origin's tip (Besluiten, *Rebase*).
    @Test func aRebasedBranchIsPushedWithALease() async throws {
        let dir = try TempDir()
        let f = try await fixture(dir)
        let draft = PullRequestDraft(commitMessage: "Add login", title: "Add login", body: "", base: "main")
        _ = try await f.service.create(draft, in: f.checkout, branch: "feat/login") { _, _ in }
        try await TestTools.git(["checkout", "-q", "main"], in: f.checkout)
        try "main\n".write(to: f.checkout.appendingPathComponent("main.txt"), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "-A"], in: f.checkout)
        try await TestTools.git(["commit", "-q", "-m", "Main moves on"], in: f.checkout)
        try await TestTools.git(["checkout", "-q", "feat/login"], in: f.checkout)
        #expect(try await TestTools.gitService.rebase(onto: "main", in: f.checkout) == .merged)

        let steps = StepLog()
        _ = try await f.service.create(draft, in: f.checkout, branch: "feat/login", existing: 7) { steps.record($0, $1) }
        #expect(steps.final[.push] == .done("origin/feat/login, herschreven na rebase"))
        let pushed = try await TestTools.git(["rev-parse", "feat/login"], in: f.origin)
        let local = try await TestTools.git(["rev-parse", "HEAD"], in: f.checkout)
        #expect(pushed == local)
    }

    /// Work on origin that the branch does not have is never pushed away: git refuses the plain push.
    @Test func aBranchMissingWorkOfOriginIsNotForced() async throws {
        let dir = try TempDir()
        let f = try await fixture(dir)
        let draft = PullRequestDraft(commitMessage: "Add login", title: "Add login", body: "", base: "main")
        _ = try await f.service.create(draft, in: f.checkout, branch: "feat/login") { _, _ in }
        try "elders\n".write(to: f.checkout.appendingPathComponent("other.txt"), atomically: true, encoding: .utf8)
        try await TestTools.git(["add", "-A"], in: f.checkout)
        try await TestTools.git(["commit", "-q", "-m", "Work of someone else"], in: f.checkout)
        try await TestTools.git(["push", "-q", "origin", "feat/login"], in: f.checkout)
        try await TestTools.git(["reset", "-q", "--hard", "HEAD~1"], in: f.checkout)
        try "eigen\n".write(to: f.checkout.appendingPathComponent("own.txt"), atomically: true, encoding: .utf8)
        let onOrigin = try await TestTools.git(["rev-parse", "feat/login"], in: f.origin)
        #expect(try await TestTools.gitService.rewrittenRemoteTip(branch: "feat/login", in: f.checkout) == nil)

        let steps = StepLog()
        await #expect(throws: (any Error).self) {
            _ = try await f.service.create(PullRequestDraft(commitMessage: "Own work", title: "x", body: "", base: "main"),
                                           in: f.checkout, branch: "feat/login", existing: 7) { steps.record($0, $1) }
        }
        guard case .failed = steps.final[.push] else { Issue.record("push should fail: \(steps.final)"); return }
        #expect(try await TestTools.git(["rev-parse", "feat/login"], in: f.origin) == onOrigin)
    }

    @Test func aClosedPullRequestGetsANewOne() async throws {
        let dir = try TempDir()
        let f = try await fixture(dir, create: "https://github.com/example/demo/pull/8")
        try f.gh.view(state: "CLOSED")
        let steps = StepLog()
        let info = try await f.service.create(
            PullRequestDraft(commitMessage: "x", title: "Again", body: "", base: "main"), in: f.checkout, branch: "feat/login",
            existing: 7
        ) { steps.record($0, $1) }
        #expect(info.number == 8)
        #expect(steps.final[.create] == .done("#8"))
        #expect(f.gh.calls.contains { $0.hasPrefix("gh [pr] [create]") })
    }

    @Test func viewAndChecks() async throws {
        let dir = try TempDir()
        let gh = try FakeGh(in: dir)
        let service = PullRequestService(git: TestTools.gitService, gh: gh.service)

        try gh.view(state: "MERGED")
        let info = try await service.view(7, in: dir.url)
        #expect(info.state == .merged)
        #expect(info.mergedAt != nil)
        #expect(info.title == "Add login")

        // Pending checks: exit code 8, but the JSON counts.
        try gh.checks("""
        [{"bucket":"pass","link":"https://example.invalid/1","name":"build","state":"SUCCESS","workflow":"CI"},
         {"bucket":"pending","link":"","name":"test","state":"IN_PROGRESS","workflow":"CI","extra":1},
         {"bucket":"skipping","name":"deploy","state":"SKIPPED"}]
        """, exit: 8)
        let checks = try await service.checks(7, in: dir.url)
        #expect(checks.map(\.bucket) == [.pass, .pending, .skipping])
        #expect(ChecksSummary(checks) == .pending(done: 1, total: 2))

        try gh.checks("", err: "no checks reported on the 'feat/login' branch", exit: 1)
        #expect(try await service.checks(7, in: dir.url).isEmpty)

        try gh.checks("", err: "HTTP 502: bad gateway", exit: 1)
        await #expect(throws: GhError.self) { _ = try await service.checks(7, in: dir.url) }

        #expect(await service.login(in: dir.url) == "tester")
    }

    @Test func pullRequestURLs() {
        #expect(PullRequestService.pullRequestURL(in: "Creating…\nhttps://github.com/a/b/pull/12\n") == "https://github.com/a/b/pull/12")
        #expect(PullRequestService.pullRequestURL(in: "nothing here") == nil)
        #expect(PullRequestService.number(from: "https://github.com/a/b/pull/12") == 12)
        #expect(PullRequestDraft.names(" anna,bob  carol ,") == ["anna", "bob", "carol"])
    }
}

@Suite struct ChecksSummaryTests {
    let pass = CheckRun(name: "build", state: "SUCCESS", bucket: .pass, link: "https://example.invalid/b", workflow: "CI")
    let fail = CheckRun(name: "test", state: "FAILURE", bucket: .fail, link: "https://example.invalid/t", workflow: "CI")
    let cancel = CheckRun(name: "lint", state: "CANCELLED", bucket: .cancel)
    let skip = CheckRun(name: "deploy", state: "SKIPPED", bucket: .skipping)

    @Test func summaries() {
        #expect(ChecksSummary([]) == .none)
        #expect(ChecksSummary([skip]) == .none)
        #expect(ChecksSummary([pass, skip]) == .passed(1))
        #expect(ChecksSummary([pass, fail, cancel]) == .failed(["test", "lint"]))
        #expect(ChecksSummary([pass]).text == "Controle geslaagd")
        #expect(ChecksSummary([pass, pass]).text == "2 controles geslaagd")
        #expect(ChecksSummary([fail]).text == "test mislukt")
        #expect(ChecksSummary([fail, cancel]).text == "2 controles mislukt")
    }

    @Test func failureMessageForClaude() {
        #expect(ChecksSummary.failureMessage([pass, fail, cancel], pullRequest: 7) == """
        De CI van pull request #7 is rood:

        - CI › test: https://example.invalid/t
        - lint

        Zoek de oorzaak (bijvoorbeeld met `gh run view --log-failed`), los het op en commit de oplossing.
        """)
    }
}

@Suite struct PullRequestProposalTests {
    @Test func parsesClaudesAnswer() throws {
        let answer = """
        Hier is mijn voorstel:

        **COMMIT:**
        ```
        Add login form

        Validates the email address.
        ```
        **TITEL:**
        Add login form
        **BESCHRIJVING:**
        ## Wat
        - Een loginformulier

        ## Getest
        `npm test`
        """
        let parsed = try #require(PullRequestProposal.parse(answer))
        #expect(parsed.commit == "Add login form\n\nValidates the email address.")
        #expect(parsed.title == "Add login form")
        #expect(parsed.body == "## Wat\n- Een loginformulier\n\n## Getest\n`npm test`")
        #expect(parsed.kind == nil && parsed.issue == nil)
    }

    /// Kind and issue (Besluiten, *Commit- en PR-tekst*): an issue Claude does not know stays empty.
    @Test func kindAndIssue() throws {
        let answer = """
        SOORT:
        refactor
        ISSUE:
        WEB-48
        TITEL:
        Routing omzetten naar react-router v6
        COMMIT:
        Routing omzetten

        Alle routes in één bestand.
        BESCHRIJVING:
        Wat er verandert.

        Issue: WEB-48
        """
        let parsed = try #require(PullRequestProposal.parse(answer))
        #expect(parsed.kind == .refactor)
        #expect(parsed.issue == IssueRef("WEB-48"))
        #expect(parsed.title == "Routing omzetten naar react-router v6")
        #expect(parsed.commit == "Routing omzetten\n\nAlle routes in één bestand.")
        // `Issue: WEB-48` in the description is text, not a new section.
        #expect(parsed.body == "Wat er verandert.\n\nIssue: WEB-48")

        let empty = try #require(PullRequestProposal.parse("SOORT: fix\nISSUE:\n(leeg)\nTITEL:\nRound discounts\nCOMMIT:\nRound discounts"))
        #expect(empty.kind == .fix && empty.issue == nil)
        let none = try #require(PullRequestProposal.parse("SOORT:\nfix\nISSUE:\ngeen\nTITEL:\nx\nCOMMIT:\nx"))
        #expect(none.issue == nil)

        // A prefix that Claude put in the title anyway counts, and goes out of title and commit.
        let prefixed = try #require(PullRequestProposal.parse("TITEL:\nfix(#48): Round discounts\nCOMMIT:\nfix(#48): Round discounts\n\nUse cents."))
        #expect(prefixed.kind == .fix && prefixed.issue == IssueRef("#48"))
        #expect(prefixed.title == "Round discounts")
        #expect(prefixed.commit == "Round discounts\n\nUse cents.")
    }

    @Test func issueLineInTheDescription() {
        #expect(PullRequestProposal.body("Wat.", issue: IssueRef("#48")) == "Wat.\n\nCloses #48")
        #expect(PullRequestProposal.body("Wat.\n\nCloses #48", issue: IssueRef("#48")) == "Wat.\n\nCloses #48")
        #expect(PullRequestProposal.body("Wat.\n\nCloses #4", issue: IssueRef("#48"), replacing: IssueRef("#4")) == "Wat.\n\nCloses #48")
        #expect(PullRequestProposal.body("Wat.\n\nIssue: WEB-48", issue: nil, replacing: IssueRef("WEB-48")) == "Wat.")
        #expect(PullRequestProposal.body("", issue: IssueRef("WEB-1")) == "Issue: WEB-1")
    }

    @Test func missingMarkers() {
        #expect(PullRequestProposal.parse("Ik weet het niet") == nil)
        #expect(PullRequestProposal.parse("COMMIT:\nx\n") == nil)
        let minimal = PullRequestProposal.parse("commit:\nFix\ntitel:\nFix it\nand more")
        #expect(minimal?.title == "Fix it")
        #expect(minimal?.body == "")
        let prompt = PullRequestProposal.prompt(base: "main", branch: "feat/x")
        #expect(prompt.contains("(branch feat/x, naar main)"))
        #expect(prompt.contains("\nSOORT:\n") && prompt.contains("\nISSUE:\n"))
        #expect(prompt.contains("anders leeg laten"))
        #expect(prompt.contains("feat, fix, refactor, perf, test, docs, build, ci, chore"))
    }
}

@MainActor @Suite struct PullRequestMonitorTests {
    private func setup(_ dir: TempDir) async throws -> (db: AppDatabase, gh: FakeGh, monitor: PullRequestMonitor, worktree: Worktree) {
        let db = try AppDatabase.inMemory()
        let gh = try FakeGh(in: dir)
        let repo = try db.insert(Repo(
            name: "demo", path: dir.url.path, remote: nil, defaultBranch: "main", worktreeRoot: dir.url.path,
            portRangeStart: 3000, portRangeEnd: 3010))
        let worktree = try db.insert(Worktree(
            repoId: repo.id!, path: dir.url.path, branch: "feat/login", baseBranch: "origin/main", port: nil, prNumber: 7,
            status: .prOpen, setupState: .skipped))
        let monitor = PullRequestMonitor(database: db, service: PullRequestService(git: TestTools.gitService, gh: gh.service))
        return (db, gh, monitor, worktree)
    }

    /// A worktree whose folder is gone, or is no worktree any more after a removal that failed halfway, still hears
    /// that its pull request was merged: `gh` then runs in the repo's own folder.
    @Test func noticesAMergeWhenTheFolderIsGone() async throws {
        let dir = try TempDir()
        let s = try await setup(dir)
        var gone = s.worktree
        gone.path = dir.url.appendingPathComponent("weg").path
        try s.db.update(gone)
        var merged: [Worktree] = []
        s.monitor.onMerged = { worktree, _ in
            merged.append(worktree)
            return nil
        }
        try s.gh.view(state: "MERGED")

        await s.monitor.refresh(gone.id!)
        #expect(merged.map(\.id) == [gone.id])
        #expect(s.monitor.statuses[gone.id!]?.error == nil)
        #expect(try s.db.worktree(id: gone.id!)?.status == .merged)
    }

    @Test func followsChecksAndMerge() async throws {
        let dir = try TempDir()
        let s = try await setup(dir)
        let id = s.worktree.id!
        var failed: [[CheckRun]] = []
        var merged: [Worktree] = []
        s.monitor.onChecksFailed = { _, checks in failed.append(checks) }
        s.monitor.onMerged = { worktree, info in
            #expect(info.state == .merged)
            merged.append(worktree)
            return "Opgeruimd"
        }

        try s.gh.checks(#"[{"bucket":"fail","name":"test","state":"FAILURE","workflow":"CI"}]"#, exit: 1)
        await s.monitor.refreshAll()
        #expect(s.monitor.statuses[id]?.summary == .failed(["test"]))
        #expect(failed.count == 1)
        await s.monitor.refresh(id)
        #expect(failed.count == 1, "only when the checks turn red, not on every refresh")

        try s.gh.checks(#"[{"bucket":"pass","name":"test","state":"SUCCESS","workflow":"CI"}]"#)
        try s.gh.view(state: "MERGED")
        await s.monitor.refreshAll()
        #expect(s.monitor.statuses[id]?.summary == .passed(1))
        #expect(try s.db.worktree(id: id)?.status == .merged)
        #expect(merged.map(\.id) == [id])
        #expect(s.monitor.mergeNotes[id] == "Opgeruimd")

        // A merged worktree is no longer followed, and merging is handled once.
        let before = s.gh.calls.count
        await s.monitor.refreshAll()
        #expect(s.gh.calls.count == before)
        await s.monitor.refresh(id)
        #expect(merged.count == 1)
    }

    @Test func closedAndReopened() async throws {
        let dir = try TempDir()
        let s = try await setup(dir)
        let id = s.worktree.id!
        try s.gh.view(state: "CLOSED")
        await s.monitor.refresh(id)
        #expect(try s.db.worktree(id: id)?.status == .active)
        #expect(try s.db.worktree(id: id)?.prNumber == 7)

        try s.gh.view(state: "OPEN")
        await s.monitor.refresh(id)
        #expect(try s.db.worktree(id: id)?.status == .prOpen)
    }

    @Test func errorsKeepTheLastStatus() async throws {
        let dir = try TempDir()
        let s = try await setup(dir)
        let id = s.worktree.id!
        await s.monitor.refresh(id)
        #expect(s.monitor.statuses[id]?.error == nil)
        try "not json".write(to: s.gh.dir.appendingPathComponent("view.json"), atomically: true, encoding: .utf8)
        await s.monitor.refresh(id)
        #expect(s.monitor.statuses[id]?.error != nil)
        #expect(s.monitor.statuses[id]?.info.number == 7)
        #expect(try s.db.worktree(id: id)?.status == .prOpen)
    }

    @Test func createRemembersThePullRequest() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir)
        try await TestTools.git(["checkout", "-q", "-b", "feat/login"], in: checkout)
        try await TestTools.git(["config", "user.name", "Test"], in: checkout)
        try await TestTools.git(["config", "user.email", "test@example.invalid"], in: checkout)
        try "x\n".write(to: checkout.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
        let s = try await setup(dir)
        var worktree = s.worktree
        worktree.path = checkout.path
        worktree.status = .active
        worktree.prNumber = nil
        try s.db.update(worktree)

        let info = try await s.monitor.create(
            PullRequestDraft(commitMessage: "Add x", title: "Add x", body: "", base: "main"), for: worktree,
            cleanupAfterMerge: false, archiveAfterMerge: true, progress: { _, _ in })
        #expect(info.number == 7)
        let stored = try #require(try s.db.worktree(id: worktree.id!))
        #expect(stored.status == .prOpen)
        #expect(stored.prNumber == 7)
        #expect(stored.prUrl == "https://github.com/example/demo/pull/7")
        #expect(!stored.cleanupAfterMerge)
        #expect(stored.archiveAfterMerge)
        #expect(s.monitor.statuses[worktree.id!]?.info.number == 7)
    }
}

@MainActor extension PullRequestMonitorTests {
    @Test func createKeepsTheNewBranchName() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir)
        try await TestTools.git(["checkout", "-q", "-b", "kestrel/login"], in: checkout)
        try await TestTools.git(["config", "user.name", "Test"], in: checkout)
        try await TestTools.git(["config", "user.email", "test@example.invalid"], in: checkout)
        try "x\n".write(to: checkout.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
        let s = try await setup(dir)
        var worktree = s.worktree
        worktree.path = checkout.path
        worktree.branch = "kestrel/login"
        worktree.status = .active
        worktree.prNumber = nil
        try s.db.update(worktree)
        var renamed: [String] = []
        s.monitor.onBranchRenamed = { renamed.append($0.branch) }

        _ = try await s.monitor.create(
            PullRequestDraft(commitMessage: "feat: Login", title: "feat: Login", body: "", base: "main", branch: "feat/login"),
            for: worktree, cleanupAfterMerge: true, archiveAfterMerge: true, progress: { _, _ in })
        #expect(try s.db.worktree(id: worktree.id!)?.branch == "feat/login")
        #expect(renamed == ["feat/login"])
    }

    @Test func createUpdatesTheOpenPullRequestOfTheWorktree() async throws {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir)
        try await TestTools.git(["checkout", "-q", "-b", "feat/login"], in: checkout)
        try await TestTools.git(["config", "user.name", "Test"], in: checkout)
        try await TestTools.git(["config", "user.email", "test@example.invalid"], in: checkout)
        try "x\n".write(to: checkout.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
        let s = try await setup(dir)
        var worktree = s.worktree
        worktree.path = checkout.path
        try s.db.update(worktree)

        let info = try await s.monitor.create(
            PullRequestDraft(commitMessage: "Add x", title: "Add x", body: "", base: "main"), for: worktree,
            cleanupAfterMerge: true, archiveAfterMerge: true, progress: { _, _ in })
        #expect(info.number == 7)
        #expect(!s.gh.calls.contains { $0.hasPrefix("gh [pr] [create]") })
        let stored = try #require(try s.db.worktree(id: worktree.id!))
        #expect(stored.status == .prOpen)
        #expect(stored.prNumber == 7)
    }
}

@MainActor @Suite struct AskClaudeTests {
    @Test func askReturnsTheAnswerOfTheTurn() async throws {
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"))
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Zeg hallo", model: .haiku).id!
        // Busy with the first turn: no question in between.
        #expect(await h.manager.ask("Voorstel?", sessionId: id) == nil)
        try await h.wait("first turn") { h.status(id) == .idle && h.manager.runtime(id)?.turnActive == false }

        let answer = await h.manager.ask("Voorstel?", sessionId: id)
        #expect(answer == "HALLO")
        #expect(h.sentLines.count == 2)
        await h.manager.shutdown()
    }

    @Test func askGivesUpWhenTheProcessStops() async throws {
        // Only the first turn: the process stops when the question arrives.
        let lines = try Fixtures.lines("basic-two-turns.jsonl")
        let firstResult = try #require(lines.firstIndex { $0.contains(#""type":"result""#) })
        let h = try await SessionHarness(fixture: Fixtures.cli("basic-two-turns.jsonl"), environment: ["FAKE_CLAUDE_EXIT": "1"])
        let oneTurn = try h.fixture("one-turn.jsonl", Array(lines[...firstResult]))
        h.configuration.extraEnvironment["FAKE_CLAUDE_FIXTURE"] = oneTurn.path
        h.restart()
        h.manager.reload()
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "Zeg hallo", model: .haiku).id!
        try await h.wait("first turn") { h.manager.runtime(id)?.turnActive == false && h.status(id) != .running }
        let answer = await h.manager.ask("Voorstel?", sessionId: id, timeout: .seconds(20))
        #expect(answer == nil)
        await h.manager.shutdown()
    }
}

@MainActor @Suite struct MergeCleanupTests {
    let basic = Fixtures.cli("basic-two-turns.jsonl")

    private func cleanup(_ h: SessionHarness) -> MergeCleanup {
        MergeCleanup(
            database: h.database, sessions: h.manager, worktrees: WorktreeService(database: h.database, git: TestTools.gitService),
            git: TestTools.gitService)
    }

    private func branchExists(_ name: String, _ h: SessionHarness) async throws -> Bool {
        let repo = try #require(try h.database.repo(id: h.worktrees[0].repoId))
        return try await TestTools.gitService.branchExists(name, in: repo.url)
    }

    @Test func archivesSessionsAndRemovesACleanWorktree() async throws {
        let h = try await SessionHarness(fixture: basic)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("idle") { h.status(id) == .idle && h.manager.runtime(id)?.hasProcess == true }

        let note = await cleanup(h).run(h.worktrees[0], mergedHead: nil)
        #expect(note == "Sessie gearchiveerd. Worktree en branch feat-0 opgeruimd.")
        #expect(h.status(id) == .done)
        #expect(h.manager.runtime(id)?.hasProcess != true)
        #expect(!FileManager.default.fileExists(atPath: h.worktrees[0].path))
        #expect(try await !branchExists("feat-0", h))
        #expect(try h.database.worktree(id: h.worktreeId)?.status == .removed)
        await h.manager.shutdown()
    }

    @Test func neverRemovesUncommittedWork() async throws {
        let h = try await SessionHarness(fixture: basic)
        let id = try h.manager.startSession(worktreeId: h.worktreeId, prompt: "hoi", model: .haiku).id!
        try await h.wait("idle") { h.status(id) == .idle }
        try "werk\n".write(to: h.worktrees[0].url.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        var worktree = h.worktrees[0]
        worktree.archiveAfterMerge = false

        let note = await cleanup(h).run(worktree, mergedHead: nil)
        #expect(note == "Worktree niet opgeruimd: er is 1 niet-gecommitte wijziging. Kestrel gooit geen werk weg.")
        #expect(FileManager.default.fileExists(atPath: worktree.url.appendingPathComponent("notes.txt").path))
        #expect(h.status(id) != .done, "the session stays, so the work can be finished")
        #expect(try await branchExists("feat-0", h))

        worktree.archiveAfterMerge = true
        let second = await cleanup(h).run(worktree, mergedHead: nil)
        #expect(second?.hasPrefix("Sessie gearchiveerd. Worktree niet opgeruimd") == true)
        #expect(h.status(id) == .done)
        #expect(FileManager.default.fileExists(atPath: worktree.path))
        await h.manager.shutdown()
    }

    /// A folder git no longer knows (a removal that failed halfway) stays with its files, and the note says why.
    @Test func keepsAFolderGitNoLongerKnows() async throws {
        let h = try await SessionHarness(fixture: basic)
        let repo = try #require(try h.database.repo(id: h.worktrees[0].repoId))
        let log = h.worktrees[0].url.appendingPathComponent("dev.log")
        try await TestTools.git(["worktree", "remove", h.worktrees[0].path], in: repo.url)
        try FileManager.default.createDirectory(at: h.worktrees[0].url, withIntermediateDirectories: true)
        try "x".write(to: log, atomically: true, encoding: .utf8)

        let note = try #require(await cleanup(h).run(h.worktrees[0], mergedHead: nil))
        #expect(note.hasPrefix("Worktree niet opgeruimd: In "))
        #expect(note.contains("staat nog 1 bestand"))
        #expect(FileManager.default.fileExists(atPath: log.path))
        #expect(try h.database.worktree(id: h.worktreeId)?.status != .removed)
    }

    @Test func squashMergedBranchGoesOnlyAtTheMergedCommit() async throws {
        let h = try await SessionHarness(fixture: basic, worktreeCount: 2)
        for worktree in h.worktrees {
            try "x\n".write(to: worktree.url.appendingPathComponent("x.txt"), atomically: true, encoding: .utf8)
            try await TestTools.git(["add", "-A"], in: worktree.url)
            try await TestTools.git(["-c", "user.name=T", "-c", "user.email=t@example.invalid", "commit", "-qm", "x"], in: worktree.url)
        }
        let tip0 = try await TestTools.git(["rev-parse", "HEAD"], in: h.worktrees[0].url).trimmingCharacters(in: .whitespacesAndNewlines)

        let note = await cleanup(h).run(h.worktrees[0], mergedHead: tip0)
        #expect(note == "Worktree en branch feat-0 opgeruimd.")
        #expect(try await !branchExists("feat-0", h))

        // GitHub merged an older commit: the newer local work stays on the branch.
        let other = await cleanup(h).run(h.worktrees[1], mergedHead: "0000000000000000000000000000000000000000")
        #expect(other == "Worktree opgeruimd; branch feat-1 bewaard, want git ziet hem niet als gemerged.")
        #expect(try await branchExists("feat-1", h))

        // Nothing asked: nothing done.
        var nothing = h.worktrees[1]
        nothing.cleanupAfterMerge = false
        nothing.archiveAfterMerge = false
        #expect(await cleanup(h).run(nothing, mergedHead: nil) == nil)
        await h.manager.shutdown()
    }
}
