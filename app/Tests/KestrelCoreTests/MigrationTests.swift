import Foundation
import GRDB
import Testing
@testable import KestrelCore

/// Migration `v12`: the schema of the revised design (spec, *Datamodel*).
@Suite struct MigrationTests {
    @Test func theFirstDesignKeepsReposProjectsSettingsAndWorktrees() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        try Self.makeFirstDesign(at: paths)

        let db = try AppDatabase.open(paths: paths)
        let backup = try #require(db.backupFile)
        #expect(backup.lastPathComponent.hasSuffix("-v11.sqlite"))

        // Repos, with *Worktrees automatisch bijwerken* moved onto the repo.
        let repos = try db.repos()
        #expect(repos.map(\.name) == ["admin", "rides"])
        let rides = try #require(repos.first { $0.name == "rides" })
        let admin = try #require(repos.first { $0.name == "admin" })
        // The column stays, unused since `v14` (Besluiten, *Bijwerken met main*); every repo merges.
        let autoUpdate = try db.writer.read { try Dictionary(uniqueKeysWithValues:
            Row.fetchAll($0, sql: "SELECT name, autoUpdate FROM repo").map { ($0["name"] as String, $0["autoUpdate"] as Bool) }) }
        #expect(autoUpdate == ["rides": true, "admin": false])
        #expect(repos.allSatisfy { $0.updateMethod == .merge })
        #expect(rides.allowRules == ["Bash(npm test)"])
        #expect(rides.devCommand == "npm run dev" && rides.setupScript == "npm ci")
        #expect(rides.isTrusted && !admin.isTrusted)
        #expect(rides.defaultModel == .sonnet && admin.defaultBranch == "develop")

        // Projects with their repos.
        let projects = try db.projects()
        #expect(projects.map(\.name) == ["Busmij"])
        #expect(projects.first?.id == 7 && projects.first?.color == .green)
        #expect(try db.repos(projectId: 7).map(\.name) == ["admin", "rides"])

        // Settings, without the budgets and the subagent options.
        let settings = try db.settings()
        #expect(settings.maxParallel == 5 && settings.theme == .dark)
        #expect(settings.supervision.model == .haiku)
        #expect(settings.preferences.featureModel == .opus)

        // Worktrees that are still there become main agents without a session; removed ones and the checkout of the
        // former orchestrator go.
        let ridesWorktrees = try db.worktrees(repoId: rides.id!)
        #expect(ridesWorktrees.map(\.id) == [1, 2])
        #expect(ridesWorktrees.allSatisfy { $0.parentWorktreeId == nil && $0.name.isEmpty && $0.mergedIntoParentAt == nil })
        #expect(ridesWorktrees[0].port == 3001 && ridesWorktrees[0].setupState == .succeeded)
        #expect(ridesWorktrees[1].prNumber == 12 && ridesWorktrees[1].status == .prOpen)
        #expect(ridesWorktrees[1].prUrl == "https://github.com/me/rides/pull/12")
        #expect(try db.worktrees(repoId: admin.id!).map(\.status) == [.merged])
        #expect(try db.worktree(id: 3) == nil)
        #expect(try db.worktree(id: 4) == nil)
        #expect(try db.takenPorts() == [3001, 3002, 3011])

        // Review comments and *Bekeken* stay with the worktrees that stay.
        let comments = try db.writer.read { db in try String.fetchAll(db, sql: "SELECT text FROM reviewComment") }
        #expect(comments == ["Waarom?"])
        let reviewed = try db.writer.read { db in try String.fetchAll(db, sql: "SELECT path FROM reviewedFile") }
        #expect(reviewed == ["a.swift"])

        // Everything else starts anew.
        #expect(try db.sessions().isEmpty)
        #expect(try db.turnCosts().isEmpty)
        #expect(try db.openRequests().isEmpty)
        #expect(try db.signals(resolvedSince: .distantPast).isEmpty)
        #expect(try db.supervisorMessages(since: .distantPast).isEmpty)
        let gone = ["orchestratorGoal", "orchestratorTask", "area", "areaPath", "numberSeries", "seinhuisSettings"]
        let left = try db.writer.read { db in try gone.filter { try db.tableExists($0) } }
        #expect(left.isEmpty)
        #expect(try db.writer.read { db in try db.tableExists("agentEvent") })
        #expect(try db.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM usage") } == 0)
        #expect(try db.writer.read { db in try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM pendingImage") } == 0)

        // The backup still has all of it.
        let copy = try DatabaseQueue(path: backup.path)
        #expect(try copy.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM orchestratorGoal") } == 1)
        #expect(try copy.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM session") } == 1)

        // New rows do not collide with the kept ids.
        let next = try db.insert(Worktree(repoId: rides.id!, path: "/tmp/wt/rides/e", branch: "kestrel/e",
                                          baseBranch: "origin/main", port: 3003))
        #expect(next.id == 6)

        let again = try AppDatabase.open(paths: paths)
        #expect(again.backupFile == nil)
    }

    /// Whichever way a database got here, it has the same schema as a new one.
    @Test func aMigratedDatabaseHasTheSameSchemaAsANewOne() throws {
        let fresh = try AppDatabase.inMemory()
        let expected = try fresh.writer.read(Self.schema)
        #expect(expected.contains { $0.hasPrefix("agentEvent ") })

        for version in ["v1", "v5", "v7", "v11"] {
            let dir = try TempDir()
            let paths = AppPaths(supportDirectory: dir.url)
            try LegacyDatabase.make(at: paths.databaseFile.path, upTo: version).close()
            let db = try AppDatabase.open(paths: paths)
            #expect(try db.writer.read(Self.schema) == expected, "from \(version)")
        }
    }

    @Test func aDatabaseWithOnlyReposGetsAProjectPerRepo() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let old = try LegacyDatabase.make(at: paths.databaseFile.path, upTo: "v2")
        try old.write { db in
            try db.execute(sql: """
                INSERT INTO repo (name, path, defaultBranch, worktreeRoot, portRangeStart, portRangeEnd, createdAt)
                VALUES ('beta', '/tmp/beta', 'main', '/tmp/wt/beta', 3001, 3010, '2026-12-01 08:00:00'),
                       ('Alpha', '/tmp/alpha', 'main', '/tmp/wt/alpha', 3011, 3020, '2026-12-01 08:00:00');
                UPDATE settings SET maxParallel = 4;
                """)
        }
        try old.close()

        let db = try AppDatabase.open(paths: paths)
        #expect(try db.projects().map(\.name) == ["Alpha", "beta"])
        #expect(try db.projects().map(\.color) == [.blue, .green])
        #expect(try db.repos().allSatisfy { $0.updateMethod == .merge })
        // `v15`: no skills chosen, so *Nalopen* shows the defaults.
        #expect(try db.repos().allSatisfy { $0.reviewSkills.isEmpty && $0.reviewSkillNames == ["code-review"] })
        #expect(try db.settings().maxParallel == 4)
    }

    /// The default went from 3 to 6 agents at once in 0.13.2; a database that has its settings keeps them, also 3.
    @Test func anExistingDatabaseKeepsItsNumberOfAgents() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        try LegacyDatabase.make(at: paths.databaseFile.path).close()

        let db = try AppDatabase.open(paths: paths)
        #expect(try db.settings().maxParallel == 3)
    }

    /// `v21` keeps the one version a repo was trusted with, so the update asks for nothing again.
    @Test func theTrustedVersionBecomesTheFirstApprovedOne() throws {
        let dir = try TempDir()
        let paths = AppPaths(supportDirectory: dir.url)
        let old = try DatabaseQueue(path: paths.databaseFile.path)
        try AppDatabase.migrator.migrate(old, upTo: "v20")
        try old.write { db in
            try db.execute(sql: """
                INSERT INTO repo (name, path, defaultBranch, worktreeRoot, portRangeStart, portRangeEnd, createdAt, trustedAt, trustFingerprint)
                VALUES ('a', '/tmp/a', 'main', '/tmp/wt/a', 3001, 3010, '2026-12-01 08:00:00', '2026-12-02 08:00:00', 'one'),
                       ('b', '/tmp/b', 'main', '/tmp/wt/b', 3011, 3020, '2026-12-01 08:00:00', NULL, NULL),
                       ('c', '/tmp/c', 'main', '/tmp/wt/c', 3021, 3030, '2026-12-01 08:00:00', '2026-12-02 08:00:00', NULL);
                """)
        }
        try old.close()

        let db = try AppDatabase.open(paths: paths)
        #expect(db.backupFile?.lastPathComponent.hasSuffix("-v20.sqlite") == true)
        let repos = try db.repos()
        #expect(repos.map(\.approvedFingerprints) == [["one"], [], []])
        #expect(repos.map(\.trustFingerprint) == ["one", nil, nil])
        #expect(repos.map { $0.hasApproved("one", local: []) } == [true, false, false])
        #expect(repos.map(\.isTrusted) == [true, false, true])
    }

    /// An older Kestrel (*Vorige versie terugzetten*) writes only `trustedAt` and `trustFingerprint`.
    @Test func anOlderKestrelCanApproveAndWithdrawTrust() throws {
        let db = try AppDatabase.inMemory()
        var repo = Repo(name: "r", path: "/tmp/r", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/w",
                        portRangeStart: 3001, portRangeEnd: 3010)
        repo.approve("one", local: [], at: Date())
        repo = try db.insert(repo)
        let id = try #require(repo.id)
        func olderKestrel(_ trust: String) throws -> Repo {
            try db.writer.write { try $0.execute(sql: "UPDATE repo SET \(trust)") }
            return try #require(try db.repo(id: id))
        }

        repo = try olderKestrel("trustedAt = '2026-12-23 08:00:00', trustFingerprint = 'two'")
        #expect(repo.hasApproved("one", local: []) && repo.hasApproved("two", local: []))
        repo.approve("three", local: [], at: Date())
        #expect(repo.approvedFingerprints == ["one", "two", "three"])
        try db.update(repo)

        // Withdrawn there: nothing of before counts once it is trusted anew.
        repo = try olderKestrel("trustedAt = NULL, trustFingerprint = NULL")
        #expect(repo.approvedFingerprints.isEmpty)
        repo = try olderKestrel("trustedAt = '2026-12-23 09:00:00', trustFingerprint = 'four'")
        #expect(repo.hasApproved("four", local: []) && !repo.hasApproved("one", local: []) && !repo.hasApproved("three", local: []))
    }

    @Test func aDelegatedWorktreeKnowsItsMainAgent() throws {
        let db = try AppDatabase.inMemory()
        let repo = try db.insert(Repo(name: "r", path: "/tmp/r", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/w",
                                      portRangeStart: 3000, portRangeEnd: 3010))
        let main = try db.insert(Worktree(repoId: repo.id!, path: "/tmp/w/hoofd", branch: "kestrel/hoofd",
                                          baseBranch: "origin/main", port: 3000))
        var delegated = Worktree(repoId: repo.id!, path: "/tmp/w/tests", branch: "kestrel/hoofd-tests",
                                 baseBranch: "kestrel/hoofd", port: 3001)
        delegated.parentWorktreeId = main.id
        delegated.name = "tests"
        delegated = try db.insert(delegated)
        #expect(main.parentWorktreeId == nil && main.name.isEmpty)

        let merged = Date(timeIntervalSince1970: 1_800_000_000)
        delegated.mergedIntoParentAt = merged
        try db.update(delegated)
        let read = try #require(try db.worktree(id: delegated.id!))
        #expect(read.parentWorktreeId == main.id && read.name == "tests")
        #expect(read.mergedIntoParentAt == merged)

        // Without its main agent's row it becomes a main agent itself, rather than disappearing.
        _ = try db.writer.write { db in try Worktree.deleteOne(db, key: main.id) }
        #expect(try db.worktree(id: delegated.id!)?.parentWorktreeId == nil)
    }

    @Test func effortIsSavedPerSession() throws {
        let db = try AppDatabase.inMemory()
        let repo = try db.insert(Repo(name: "r", path: "/tmp/r", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/w",
                                      portRangeStart: 3000, portRangeEnd: 3010))
        let worktree = try db.insert(Worktree(repoId: repo.id!, path: "/tmp/w/a", branch: "a", baseBranch: "main", port: nil))
        var session = try db.insert(Session(worktreeId: worktree.id!, title: "t", model: .sonnet, permissionMode: .auto))
        #expect(try db.session(id: session.id!)?.effort == nil)
        session.effort = .xhigh
        try db.update(session)
        #expect(try db.session(id: session.id!)?.effort == .xhigh)
        #expect(EffortLevel.allCases.map(\.rawValue) == ["low", "medium", "high", "xhigh", "max"])
    }

    @Test func agentEventsWaitUntilTheMainAgentIsTold() throws {
        let db = try AppDatabase.inMemory()
        let repo = try db.insert(Repo(name: "r", path: "/tmp/r", remote: nil, defaultBranch: "main", worktreeRoot: "/tmp/w",
                                      portRangeStart: 3000, portRangeEnd: 3010))
        let main = try db.insert(Worktree(repoId: repo.id!, path: "/tmp/w/a", branch: "a", baseBranch: "main", port: nil))
        let other = try db.insert(Worktree(repoId: repo.id!, path: "/tmp/w/b", branch: "b", baseBranch: "main", port: nil))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try db.insert(AgentEventRecord(worktreeId: main.id!, kind: .turnDone, text: "tests is klaar", createdAt: start))
        try db.insert(AgentEventRecord(worktreeId: main.id!, kind: .mainChanged, text: "main kreeg 2 commits",
                                       createdAt: start.addingTimeInterval(3)))
        try db.insert(AgentEventRecord(worktreeId: other.id!, kind: .ci, text: "CI rood", createdAt: start))

        #expect(try db.undeliveredAgentEvents(worktreeId: main.id!).map(\.kind) == [.turnDone, .mainChanged])
        try db.markAgentEventsDelivered(ids: [first.id!], at: start.addingTimeInterval(10))
        #expect(try db.undeliveredAgentEvents(worktreeId: main.id!).map(\.text) == ["main kreeg 2 commits"])
        #expect(try db.undeliveredAgentEvents(worktreeId: other.id!).count == 1)

        try db.deleteRepo(id: repo.id!)
        #expect(try db.undeliveredAgentEvents(worktreeId: other.id!).isEmpty)
    }

    // MARK: Helpers

    /// Every table with its columns, foreign keys and indexes, one line each.
    static func schema(_ db: Database) throws -> [String] {
        let tables = try String.fetchAll(db, sql: """
            SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name != 'grdb_migrations'
            ORDER BY name
            """)
        var lines: [String] = []
        for table in tables {
            for row in try Row.fetchAll(db, sql: "PRAGMA table_info(\(table))") {
                let name: String = row["name"], type: String = row["type"]
                let notNull: Bool = row["notnull"], pk: Int = row["pk"]
                let value: String? = row["dflt_value"]
                lines.append("\(table) \(name) \(type) notnull=\(notNull) default=\(value ?? "-") pk=\(pk)")
            }
            for row in try Row.fetchAll(db, sql: "PRAGMA foreign_key_list(\(table))") {
                let parent: String = row["table"], from: String = row["from"], onDelete: String = row["on_delete"]
                lines.append("\(table) fk \(from) -> \(parent) on delete \(onDelete)")
            }
            for row in try Row.fetchAll(db, sql: "PRAGMA index_list(\(table))") {
                let name: String = row["name"], unique: Bool = row["unique"]
                let columns = try String.fetchAll(db, sql: "SELECT name FROM pragma_index_info(?)", arguments: [name])
                lines.append("\(table) index \(columns.joined(separator: ",")) unique=\(unique)")
            }
        }
        return lines
    }

    /// A database of the first design (v11) with a bit of everything in it.
    static func makeFirstDesign(at paths: AppPaths) throws {
        let old = try LegacyDatabase.make(at: paths.databaseFile.path)
        try old.write { db in
            try db.execute(sql: """
                INSERT INTO repo (id, name, path, remote, defaultBranch, worktreeRoot, setupScript, portRangeStart,
                                  portRangeEnd, defaultModel, allowRules, trustedAt, createdAt, devCommand)
                VALUES (1, 'rides', '/tmp/rides', 'git@github.com:me/rides.git', 'main', '/tmp/wt/rides', 'npm ci', 3001,
                        3010, 'sonnet', '["Bash(npm test)"]', '2026-12-01 09:00:00.000', '2026-12-01 08:00:00.000', 'npm run dev'),
                       (2, 'admin', '/tmp/admin', NULL, 'develop', '/tmp/wt/admin', '', 3011, 3020, 'opus', '[]', NULL,
                        '2026-12-01 08:00:00.000', '');
                INSERT INTO seinhuisSettings (repoId, autoUpdate, numberingRule) VALUES (1, 1, 'Gebruik issues.');
                INSERT INTO numberSeries (repoId, name, path, pattern) VALUES (1, 'Bugs', 'BUGS.md', 'B-(\\d+)');
                INSERT INTO project (id, name, color, createdAt) VALUES (7, 'Busmij', 'green', '2026-12-02 08:00:00.000');
                INSERT INTO projectRepo (repoId, projectId) VALUES (1, 7), (2, 7);
                INSERT INTO area (id, projectId, name, isCross, notes, sortOrder) VALUES (1, 7, 'Meerdere onderdelen', 1, '', 0);
                INSERT INTO areaPath (areaId, repoId, path) VALUES (1, 1, 'src');
                UPDATE settings SET maxParallel = 5, theme = 'dark', goalBudgetUsd = 40, subagentModel = 'sonnet',
                    maxSubagentDepth = 3, defaultPermissionMode = 'plan', supervision = '{"model":"haiku"}',
                    preferences = '{"featureModel":"opus"}';
                INSERT INTO worktree (id, repoId, path, branch, baseBranch, createdAt, status, setupState, port, prNumber,
                                      prUrl, areaId, budgetUsd, isOrchestrator)
                VALUES (1, 1, '/tmp/wt/rides/a', 'kestrel/a', 'origin/main', '2026-12-03 08:00:00.000', 'active', 'succeeded',
                        3001, NULL, NULL, 1, 10, 0),
                       (2, 1, '/tmp/wt/rides/b', 'kestrel/b', 'origin/main', '2026-12-03 09:00:00.000', 'prOpen', 'succeeded',
                        3002, 12, 'https://github.com/me/rides/pull/12', NULL, NULL, 0),
                       (3, 1, '/tmp/wt/rides/c', 'kestrel/c', 'origin/main', '2026-12-03 10:00:00.000', 'removed', 'succeeded',
                        3003, NULL, NULL, NULL, NULL, 0),
                       (4, 1, '/tmp/wt/rides/_orchestrator', '_orchestrator', 'origin/main', '2026-12-03 07:00:00.000', 'active',
                        'skipped', NULL, NULL, NULL, NULL, NULL, 1),
                       (5, 2, '/tmp/wt/admin/d', 'kestrel/d', 'origin/develop', '2026-12-03 08:00:00.000', 'merged', 'succeeded',
                        3011, 3, NULL, NULL, NULL, 0);
                INSERT INTO session (id, worktreeId, claudeSessionId, title, model, permissionMode, status, planOnly, startedAt,
                                     lastActivityAt)
                VALUES (1, 1, 'abc', 't', 'opus', 'acceptEdits', 'idle', 0, '2026-12-03 08:00:00.000', '2026-12-03 08:00:00.000');
                INSERT INTO usage (sessionId, at, inputTokens, outputTokens, cacheReadTokens, cacheCreationTokens,
                                   estimatedCostUsd, rateLimited)
                VALUES (1, '2026-12-03 09:00:00.000', 1, 2, 3, 4, 0.75, 0);
                INSERT INTO turnCost (sessionId, at, model, costUsd) VALUES (1, '2026-12-03 09:00:00.000', 'claude-opus-5-5', 0.75);
                INSERT INTO pendingRequest (sessionId, requestId, kind, tool, input, suggestions, createdAt, state)
                VALUES (1, 'r1', 'model', 'Agent', '{}', '[]', '2026-12-03 09:00:00.000', 'open');
                INSERT INTO pendingImage (sessionId, mediaType, data) VALUES (1, 'image/png', x'00');
                INSERT INTO agentRun (sessionId, taskId, kind, name, status, startedAt)
                VALUES (1, 't1', 'agent', 'Explore', 'done', '2026-12-03 09:00:00.000');
                INSERT INTO orchestratorGoal (id, repoId, text, status, createdAt, areaId)
                VALUES (1, 1, 'Iets bouwen', 'running', '2026-12-03 08:00:00.000', 1);
                INSERT INTO orchestratorTask (goalId, number, title, prompt, worktreeId, status, createdAt)
                VALUES (1, 1, 'Deel', 'doe het', 1, 'running', '2026-12-03 08:00:00.000');
                INSERT INTO signal (kind, tone, subject, title, text, goalId, createdAt)
                VALUES ('budgetWarning', 'warn', 'goal:1', 'Budget', 'bijna op', 1, '2026-12-03 09:00:00.000');
                INSERT INTO supervisorMessage (role, text, at) VALUES ('report', 'Dagrapport', '2026-12-03 17:00:00.000');
                INSERT INTO reviewComment (worktreeId, path, line, side, lineText, text, createdAt)
                VALUES (1, 'a.swift', 3, 'new', 'let x = 1', 'Waarom?', '2026-12-03 09:00:00.000'),
                       (3, 'b.swift', 1, 'new', 'x', 'weg', '2026-12-03 09:00:00.000');
                INSERT INTO reviewedFile (worktreeId, path, fingerprint) VALUES (2, 'a.swift', 'f1'), (4, 'o.swift', 'f2');
                """)
        }
        try old.close()
    }
}
