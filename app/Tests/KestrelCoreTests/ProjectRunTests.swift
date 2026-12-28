import Foundation
import GRDB
import Testing
@testable import KestrelCore

/// *Project draaien* (Besluiten): the repo's own folder goes to the newest default branch when that is safe, and gets its
/// setup script when it needs one.
@Suite struct ProjectRunTests {
    struct Fixture {
        let dir: TempDir
        let checkout: URL
        let db: AppDatabase
        var repo: Repo
        let service: WorktreeService

        func git(_ args: String...) async throws { try await TestTools.git(args, in: checkout) }

        func commit(_ file: String, in folder: URL) async throws {
            try "\(file)\n".write(to: folder.appendingPathComponent(file), atomically: true, encoding: .utf8)
            try await TestTools.git(["add", "-A"], in: folder)
            try await TestTools.git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-q", "-m", file], in: folder)
        }

        /// A commit on origin's main that the user's folder does not have.
        func pushElsewhere(_ file: String) async throws {
            let seed = dir.url.appendingPathComponent("seed")
            try await commit(file, in: seed)
            try await TestTools.git(["push", "-q", "origin", "main"], in: seed)
        }

        func has(_ file: String) -> Bool { FileManager.default.fileExists(atPath: checkout.appendingPathComponent(file).path) }

        func head() async throws -> String { try await TestTools.gitService.headCommit(checkout) }
    }

    func makeFixture(setupScript: String = "") async throws -> Fixture {
        let dir = try TempDir()
        let (checkout, _) = try await TestTools.makeRepoWithRemote(in: dir)
        let db = try AppDatabase.inMemory()
        let repos = RepoService(database: db, git: TestTools.gitService)
        let inspection = try await repos.inspect(checkout)
        var draft = try repos.draft(for: inspection)
        draft.worktreeRoot = dir.url.appendingPathComponent("worktrees").path
        draft.setupScript = setupScript
        let repo = try repos.link(draft, approving: inspection.trust)
        var service = WorktreeService(database: db, git: TestTools.gitService)
        service.ports = PortAllocator(isFree: { _ in true })
        return Fixture(dir: dir, checkout: checkout, db: db, repo: repo, service: service)
    }

    // MARK: Updating the folder

    @Test func aCleanFolderGoesToTheNewestMain() async throws {
        let f = try await makeFixture()
        #expect(try await f.service.updateCheckout(f.repo) == .current)
        try await f.pushElsewhere("een.txt")
        try await f.pushElsewhere("twee.txt")
        #expect(try await f.service.updateCheckout(f.repo) == .updated(commits: 2))
        #expect(f.has("een.txt") && f.has("twee.txt"))
        #expect(try await TestTools.gitService.currentBranch(f.checkout) == "main")
    }

    @Test func uncommittedWorkKeepsTheFolderAsItIs() async throws {
        let f = try await makeFixture()
        let before = try await f.head()
        try "wip\n".write(to: f.checkout.appendingPathComponent("wip.txt"), atomically: true, encoding: .utf8)
        // Nothing to update: then the work is no reason for a warning.
        #expect(try await f.service.updateCheckout(f.repo) == .current)
        try await f.pushElsewhere("een.txt")
        #expect(try await f.service.updateCheckout(f.repo) == .kept(.uncommitted(files: 1)))
        #expect(try await f.head() == before && f.has("wip.txt") && !f.has("een.txt"))
    }

    @Test func anotherBranchAndOwnCommitsStay() async throws {
        let f = try await makeFixture()
        try await f.pushElsewhere("een.txt")
        try await f.git("switch", "-q", "-c", "proef")
        #expect(try await f.service.updateCheckout(f.repo) == .kept(.otherBranch("proef")))
        try await f.git("switch", "-q", "--detach")
        #expect(try await f.service.updateCheckout(f.repo) == .kept(.otherBranch(nil)))
        try await f.git("switch", "-q", "main")
        try await f.commit("eigen.txt", in: f.checkout)
        let own = try await f.head()
        // No merge commit in the user's own folder.
        #expect(try await f.service.updateCheckout(f.repo) == .kept(.ownCommits(1)))
        #expect(try await f.head() == own && !f.has("een.txt"))
    }

    @Test func withoutOriginTheFolderStillStarts() async throws {
        var f = try await makeFixture()
        try FileManager.default.removeItem(at: f.dir.url.appendingPathComponent("origin.git"))
        let update = try await f.service.updateCheckout(f.repo)
        guard case .kept(.failed(let message)) = update else {
            Issue.record("\(update)")
            return
        }
        #expect(!message.isEmpty && update.isKept)
        #expect(try await f.service.prepareRun(f.repo).isReady)
        f.repo.remote = nil
        #expect(try await f.service.updateCheckout(f.repo) == .kept(.noRemote))
    }

    @Test func theNoteSaysWhatHappened() {
        #expect(CheckoutUpdate.current.note(branch: "main") == "Je map heeft de nieuwste main.")
        #expect(CheckoutUpdate.updated(commits: 1).note(branch: "main") == "Je map is bijgewerkt met 1 commit van main.")
        #expect(CheckoutUpdate.updated(commits: 56).note(branch: "main") == "Je map is bijgewerkt met 56 commits van main.")
        #expect(CheckoutUpdate.kept(.otherBranch("proef")).note(branch: "main") == "Je map is niet bijgewerkt: hij staat op proef, niet op main.")
        #expect(CheckoutUpdate.kept(.uncommitted(files: 3)).note(branch: "main").contains("3 bestanden"))
        #expect(!CheckoutUpdate.updated(commits: 1).isKept)
    }

    // MARK: Setup

    @Test func theSetupScriptRunsOncePerCommitAndScript() async throws {
        var f = try await makeFixture(setupScript: "echo \"$PORT $WORKTREE\"; echo x >> \"$REPO_ROOT/../runs.txt\"")
        func runs() -> Int {
            let text = try? String(contentsOf: f.dir.url.appendingPathComponent("runs.txt"), encoding: .utf8)
            return text?.split(separator: "\n").count ?? 0
        }
        let events = LineCollector()
        let first = try await f.service.prepareRun(f.repo) { event in
            switch event {
            case .updating: events.add("updating")
            case .settingUp: events.add("settingUp")
            case .line(let line): events.add(line)
            }
        }
        #expect(first.isReady && first.checkout.isCheckout && first.checkout.port == 3001)
        #expect(events.all == ["updating", "settingUp", "3001 \(f.repo.url.path)"])
        #expect(runs() == 1)

        // The same commit again: straight to the server.
        let again = try await f.service.prepareRun(f.repo)
        #expect(again.isReady && again.checkout.id == first.checkout.id && again.checkout.port == 3001 && runs() == 1)

        // A new commit, and a script the user changed.
        try await f.pushElsewhere("een.txt")
        #expect(try await f.service.prepareRun(f.repo).update == .updated(commits: 1))
        #expect(runs() == 2)
        f.repo.setupScript += "\ntrue"
        #expect(try await f.service.prepareRun(f.repo).isReady && runs() == 3)
        #expect(try f.db.checkout(repoId: f.repo.id!)?.setupStamp?.hasPrefix(try await f.head()) == true)
    }

    @Test func aFailedSetupStopsTheStartUntilItSucceeds() async throws {
        var f = try await makeFixture(setupScript: "echo stuk; exit 3")
        let failed = try await f.service.prepareRun(f.repo)
        #expect(!failed.isReady && failed.checkout.setupLog == "stuk" && failed.checkout.setupExitCode == 3)
        #expect(failed.checkout.setupStamp == nil)
        // It tries again, and an emptied script is no reason to stop.
        #expect(try await !f.service.prepareRun(f.repo).isReady)
        f.repo.setupScript = " "
        let without = try await f.service.prepareRun(f.repo)
        #expect(without.isReady && without.checkout.setupState == .skipped)
    }

    /// *Stop* during the script: also what the script started, or the shell waits for it.
    @Test func cancellingStopsTheScriptAndItsCommand() async throws {
        let f = try await makeFixture(setupScript: "echo $$ > \"$REPO_ROOT/../pid.txt\"\n/bin/sleep 120\necho klaar")
        let pidFile = f.dir.url.appendingPathComponent("pid.txt")
        let service = f.service, repo = f.repo
        let run = Task { try await service.prepareRun(repo) }
        let deadline = ContinuousClock.now + TestTools.patience
        var children: Set<LeftoverProcesses.Identity> = []
        while children.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
            if let text = try? String(contentsOf: pidFile, encoding: .utf8), let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                children = LeftoverProcesses.descendants(of: pid)
            }
        }
        #expect(!children.isEmpty)
        run.cancel()
        await #expect(throws: CancellationError.self) { try await run.value }
        while children.contains(where: { kill($0.pid, 0) == 0 }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(children.allSatisfy { kill($0.pid, 0) != 0 })
        #expect(try f.db.checkout(repoId: f.repo.id!)?.setupState == .failed)
    }

    /// `v26`: a checkout from before it has no setup to its name, so the script runs at the first start.
    @Test func anExistingCheckoutHasNoSetupYet() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let old = try DatabaseQueue(path: paths.databaseFile.path)
        try AppDatabase.migrator.migrate(old, upTo: "v25")
        try old.write { db in
            try db.execute(sql: """
                INSERT INTO repo (id, name, path, defaultBranch, worktreeRoot, portRangeStart, portRangeEnd, createdAt)
                VALUES (1, 'r', '/tmp/r', 'main', '/tmp/w', 3001, 3010, '2026-12-01 08:00:00');
                INSERT INTO worktree (id, repoId, path, branch, baseBranch, createdAt, status, setupState, setupLog)
                VALUES (1, 1, '/tmp/r', 'main', 'origin/main', '2026-12-01 08:00:00', 'checkout', 'skipped', '');
                """)
        }
        try old.close()
        let checkout = try #require(try AppDatabase.open(paths: paths).checkout(repoId: 1))
        #expect(checkout.setupStamp == nil && checkout.port == nil && checkout.setupState == .skipped)
    }

    // MARK: State

    @Test func onlyARunningServerHasAnAddress() {
        #expect(ProjectRunState.running(port: 3021).address?.absoluteString == "http://localhost:3021")
        #expect(ProjectRunState.running(port: nil).address == nil && ProjectRunState.starting(port: 3021).address == nil)
        for state in [ProjectRunState.off, .setupFailed, .stopped, .failed("x")] { #expect(state.canStart) }
        for state in [ProjectRunState.updating, .settingUp, .searching, .confirm("x"), .starting(port: 1), .running(port: 1)] {
            #expect(!state.canStart)
        }
    }
}

extension ProjectChatTests {
    /// `run_project`: the card starts nothing by itself, and Claude hears what the user sees.
    @Test func runProjectSaysWhatTheCardShows() async throws {
        let s = try await setup()
        let checkout = try await s.host.worktrees.checkout(for: s.repo)
        let chat = try s.h.manager.startSession(worktreeId: checkout.id!, prompt: "Vraag", model: .haiku, held: true,
                                                projectId: s.projectId)
        @MainActor final class Shown {
            var state = ProjectRunState.off
            var asked: [String] = []
        }
        let shown = Shown()
        s.chat.runState = { repo in
            shown.asked.append(repo.name)
            return shown.state
        }
        func run(_ arguments: JSONValue = [:]) async -> (text: String, isError: Bool) {
            resultText(await s.chat.handleMCP(message: toolsCall("run_project", arguments, toolUseId: "toolu_r"), sessionId: chat.id!))
        }

        let off = await run()
        #expect(!off.isError && off.text.contains("Er draait nog niets") && off.text.contains("Setup-script: geen"))
        #expect(off.text.contains("Startcommando: nog geen"))
        var other = s.other
        other.devCommand = "pnpm dev:local"
        other.setupScript = "bash scripts/setup.sh"
        try s.h.database.update(other)
        shown.state = .running(port: 3021)
        let running = await run(["repo": "EXTRA"])
        #expect(running.text.contains("http://localhost:3021") && running.text.contains("pnpm dev:local") && running.text.contains("scripts/setup.sh"))
        shown.state = .settingUp
        #expect(await run().text.contains("wordt net gestart"))
        shown.state = .confirm("make dev")
        #expect(await run().text.contains("make dev"))
        #expect(shown.asked == [s.repo.name, "extra", s.repo.name, s.repo.name])

        let unknown = await run(["repo": "elders"])
        #expect(unknown.isError && unknown.text.contains("demo, extra"))
        #expect(ProjectChat.role(project: "Demo", repo: s.repo, others: []).contains(ProjectChat.runLine))
        await s.h.manager.shutdown()
    }
}
