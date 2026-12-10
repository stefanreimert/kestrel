import Foundation
import GRDB

/// The SQLite database with its migrations.
///
/// Opening a database file that still needs migrations first copies it to the backup folder.
public final class AppDatabase: Sendable {
    public let writer: any DatabaseWriter

    /// Path of the backup made while opening, if one was needed.
    public let backupFile: URL?

    init(writer: any DatabaseWriter, backupFile: URL?) {
        self.writer = writer
        self.backupFile = backupFile
    }

    /// Opens (or creates) the database at `paths.databaseFile` and runs pending migrations.
    public static func open(paths: AppPaths, now: Date = Date()) throws -> AppDatabase {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.supportDirectory, withIntermediateDirectories: true)
        let existed = fm.fileExists(atPath: paths.databaseFile.path)

        var config = Configuration()
        config.foreignKeysEnabled = true
        let queue = try DatabaseQueue(path: paths.databaseFile.path, configuration: config)

        var backup: URL?
        if existed {
            let (pending, applied) = try queue.read { db in
                (try !migrator.hasCompletedMigrations(db), try migrator.appliedIdentifiers(db))
            }
            if pending {
                try fm.createDirectory(at: paths.backupDirectory, withIntermediateDirectories: true)
                let stamp = Self.stampFormatter.string(from: now)
                let schema = applied.sorted().last ?? "empty"
                let file = paths.backupDirectory.appendingPathComponent("kestrel-\(stamp)-\(schema).sqlite")
                let target = try DatabaseQueue(path: file.path)
                try queue.backup(to: target)
                backup = file
            }
        }
        try migrator.migrate(queue)
        return AppDatabase(writer: queue, backupFile: backup)
    }

    /// Copies the database to `directory` as `kestrel-<stamp>-<label>.sqlite` (before an update swaps the app).
    @discardableResult
    public func backup(to directory: URL, label: String, now: Date = Date()) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("kestrel-\(Self.stampFormatter.string(from: now))-\(label).sqlite")
        let target = try DatabaseQueue(path: file.path)
        try writer.backup(to: target)
        try target.close()
        return file
    }

    /// An empty, migrated in-memory database (for tests and previews).
    public static func inMemory() throws -> AppDatabase {
        var config = Configuration()
        config.foreignKeysEnabled = true
        let queue = try DatabaseQueue(configuration: config)
        try migrator.migrate(queue)
        return AppDatabase(writer: queue, backupFile: nil)
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "repo") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("path", .text).notNull().unique()
                t.column("remote", .text)
                t.column("defaultBranch", .text).notNull()
                t.column("worktreeRoot", .text).notNull()
                t.column("setupScript", .text).notNull().defaults(to: "")
                t.column("portRangeStart", .integer).notNull()
                t.column("portRangeEnd", .integer).notNull()
                t.column("defaultModel", .text).notNull().defaults(to: "opus")
                t.column("allowRules", .text).notNull().defaults(to: "[]")
                t.column("trustedAt", .datetime)
                t.column("trustFingerprint", .text)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "worktree") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("repo", onDelete: .cascade).notNull()
                t.column("path", .text).notNull()
                t.column("branch", .text).notNull()
                t.column("baseBranch", .text).notNull()
                t.column("baseCommit", .text)
                t.column("port", .integer)
                t.column("createdAt", .datetime).notNull()
                t.column("prNumber", .integer)
                t.column("status", .text).notNull()
                t.column("setupState", .text).notNull()
                t.column("setupExitCode", .integer)
                t.column("setupLog", .text).notNull().defaults(to: "")
                t.column("setupDuration", .double)
            }
            try db.create(table: "settings") { t in
                t.primaryKey("id", .integer).check { $0 == 1 }
                t.column("maxParallel", .integer).notNull()
                t.column("claudePath", .text)
                t.column("theme", .text).notNull()
                t.column("keepAwake", .boolean).notNull()
                t.column("updateChannel", .text).notNull()
                t.column("sourcePath", .text)
                t.column("notificationsEnabled", .boolean).notNull()
                t.column("defaultEditor", .text)
                t.column("worktreeBaseDir", .text).notNull()
            }
            // Plain SQL: the record type grows with later migrations, this row must not.
            try db.execute(sql: """
                INSERT INTO settings (id, maxParallel, theme, keepAwake, updateChannel, notificationsEnabled, worktreeBaseDir)
                VALUES (1, 3, 'system', 1, 'releases', 1, '~/.worktrees')
                """)
        }
        migrator.registerMigration("v2") { db in
            try db.create(table: "session") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("worktree", onDelete: .cascade).notNull()
                t.column("claudeSessionId", .text).notNull().unique()
                t.column("title", .text).notNull()
                t.column("model", .text).notNull()
                t.column("permissionMode", .text).notNull()
                t.column("status", .text).notNull()
                t.column("planOnly", .boolean).notNull().defaults(to: false)
                t.column("startedAt", .datetime).notNull()
                t.column("endedAt", .datetime)
                t.column("lastActivityAt", .datetime).notNull()
                t.column("cliStarted", .boolean).notNull().defaults(to: false)
                t.column("pendingMessage", .text)
                t.column("resumeTurn", .boolean).notNull().defaults(to: false)
                t.column("lastError", .text)
                t.column("contextTokens", .integer)
                t.column("contextWindow", .integer)
                t.column("queuedAt", .datetime)
            }
            try db.create(table: "usage") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("session", onDelete: .cascade).notNull()
                t.column("at", .datetime).notNull().indexed()
                t.column("inputTokens", .integer).notNull()
                t.column("outputTokens", .integer).notNull()
                t.column("cacheReadTokens", .integer).notNull()
                t.column("cacheCreationTokens", .integer).notNull()
                t.column("estimatedCostUsd", .double).notNull()
                t.column("rateLimited", .boolean).notNull()
                t.column("durationMs", .integer)
            }
            try db.alter(table: "settings") { t in
                t.add(column: "defaultPermissionMode", .text).notNull().defaults(to: "acceptEdits")
            }
        }
        migrator.registerMigration("v3") { db in
            try db.create(table: "pendingRequest") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("session", onDelete: .cascade).notNull()
                t.column("requestId", .text).notNull()
                t.column("toolUseId", .text)
                t.column("kind", .text).notNull()
                t.column("tool", .text).notNull()
                t.column("input", .text).notNull()
                t.column("details", .text)
                t.column("suggestions", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("answeredAt", .datetime)
                t.column("state", .text).notNull().indexed()
                t.column("answer", .text)
            }
        }
        // Only additive migrations (new tables, columns with a default): *Vorige versie terugzetten* keeps the data.
        migrator.registerMigration("v4") { db in
            try db.alter(table: "worktree") { t in
                t.add(column: "prUrl", .text)
                t.add(column: "cleanupAfterMerge", .boolean).notNull().defaults(to: true)
                t.add(column: "archiveAfterMerge", .boolean).notNull().defaults(to: true)
            }
            try db.alter(table: "repo") { t in
                t.add(column: "devCommand", .text).notNull().defaults(to: "")
            }
            try db.create(table: "reviewComment") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("worktree", onDelete: .cascade).notNull()
                t.column("path", .text).notNull()
                t.column("line", .integer).notNull()
                t.column("side", .text).notNull()
                t.column("lineText", .text).notNull()
                t.column("text", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("sentAt", .datetime)
            }
            try db.create(table: "reviewedFile") { t in
                t.belongsTo("worktree", onDelete: .cascade).notNull()
                t.column("path", .text).notNull()
                t.column("fingerprint", .text).notNull()
                t.primaryKey(["worktreeId", "path"])
            }
        }
        migrator.registerMigration("v5") { db in
            try db.create(table: "seinhuisSettings") { t in
                t.primaryKey("repoId", .integer).references("repo", onDelete: .cascade)
                t.column("autoUpdate", .boolean).notNull().defaults(to: false)
                t.column("numberingRule", .text)
            }
            try db.create(table: "numberSeries") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("repo", onDelete: .cascade).notNull()
                t.column("name", .text).notNull()
                t.column("path", .text).notNull()
                t.column("pattern", .text).notNull()
            }
        }
        // The orchestrator (PLAN, fase 6): goals, their subtasks and the orchestrator's own worktree.
        migrator.registerMigration("v6") { db in
            try db.alter(table: "worktree") { t in
                t.add(column: "isOrchestrator", .boolean).notNull().defaults(to: false)
            }
            try db.alter(table: "seinhuisSettings") { t in
                t.add(column: "orchestratorModel", .text).notNull().defaults(to: ModelChoice.sonnet.rawValue)
            }
            try db.create(table: "orchestratorGoal") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("repo", onDelete: .cascade).notNull()
                t.column("text", .text).notNull()
                // No foreign key: the goal and its log stay when a session goes.
                t.column("sessionId", .integer)
                t.column("status", .text).notNull().indexed()
                t.column("planSummary", .text)
                t.column("summary", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("endedAt", .datetime)
            }
            try db.create(table: "orchestratorTask") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("goal", inTable: "orchestratorGoal", onDelete: .cascade).notNull()
                t.column("number", .integer).notNull()
                t.column("title", .text).notNull()
                t.column("prompt", .text).notNull()
                t.column("step", .integer).notNull().defaults(to: 1)
                t.column("worktreeId", .integer)
                t.column("sessionId", .integer)
                t.column("status", .text).notNull()
                t.column("log", .text).notNull().defaults(to: "[]")
                t.column("createdAt", .datetime).notNull()
            }
        }
        // Images of a message in the queue (SPEC, Besluiten "Afbeeldingen en bestanden in een opdracht").
        migrator.registerMigration("v7") { db in
            try db.create(table: "pendingImage") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("session", onDelete: .cascade).notNull()
                t.column("mediaType", .text).notNull()
                t.column("data", .blob).notNull()
                t.column("pixelWidth", .integer).notNull().defaults(to: 0)
                t.column("pixelHeight", .integer).notNull().defaults(to: 0)
            }
        }
        // Projects and areas (PLAN, fase 7; SPEC, "Projecten en onderdelen"). Every linked repo becomes a project with
        // only *Meerdere onderdelen*, which its goals and worktrees then belong to (besluit T).
        migrator.registerMigration("v8") { db in
            try db.create(table: "project") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("name", .text).notNull()
                t.column("color", .text).notNull().defaults(to: ProjectColor.blue.rawValue)
                t.column("createdAt", .datetime).notNull()
            }
            try db.create(table: "projectRepo") { t in
                // A repo belongs to one project.
                t.primaryKey("repoId", .integer).references("repo", onDelete: .cascade)
                t.belongsTo("project", onDelete: .cascade).notNull()
            }
            try db.create(table: "area") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("project", onDelete: .cascade).notNull()
                t.column("name", .text).notNull()
                t.column("isCross", .boolean).notNull().defaults(to: false)
                t.column("notes", .text).notNull().defaults(to: "")
                t.column("goalBudgetUsd", .double)
                t.column("featureBudgetUsd", .double)
                t.column("orchestratorModel", .text)
                t.column("sortOrder", .integer).notNull().defaults(to: 0)
            }
            try db.create(table: "areaPath") { t in
                t.belongsTo("area", onDelete: .cascade).notNull()
                t.belongsTo("repo", onDelete: .cascade).notNull()
                t.column("path", .text).notNull()
                t.primaryKey(["areaId", "repoId", "path"])
            }
            // Nil (also for rows an older version adds after *Vorige versie terugzetten*) = *Meerdere onderdelen*.
            try db.alter(table: "orchestratorGoal") { t in
                t.add(column: "areaId", .integer).references("area", onDelete: .setNull)
            }
            try db.alter(table: "worktree") { t in
                t.add(column: "areaId", .integer).references("area", onDelete: .setNull)
            }
            // Plain SQL: the record types grow with later migrations.
            let repos = try Row.fetchAll(db, sql: "SELECT id, name, createdAt FROM repo ORDER BY name COLLATE NOCASE, id")
            for (index, repo) in repos.enumerated() {
                let repoId: Int64 = repo["id"]
                let projectId = try Self.insertProject(db, name: repo["name"], color: .next(after: index),
                                                       createdAt: repo["createdAt"], repoIds: [repoId])
                let crossId = try Int64.fetchOne(db, sql: "SELECT id FROM area WHERE projectId = ? AND isCross = 1",
                                                 arguments: [projectId])
                try db.execute(sql: "UPDATE orchestratorGoal SET areaId = ? WHERE repoId = ?", arguments: [crossId, repoId])
                try db.execute(sql: "UPDATE worktree SET areaId = ? WHERE repoId = ? AND isOrchestrator = 0",
                               arguments: [crossId, repoId])
            }
        }
        // The agent tree: one row per subagent or background command (PLAN, fase 8; decision AB).
        migrator.registerMigration("v9") { db in
            try db.create(table: "agentRun") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("session", onDelete: .cascade).notNull()
                t.column("taskId", .text).notNull()
                t.column("parentTaskId", .text)
                t.column("toolUseId", .text)
                t.column("kind", .text).notNull()
                t.column("depth", .integer).notNull().defaults(to: 1)
                t.column("name", .text).notNull()
                t.column("subject", .text).notNull().defaults(to: "")
                t.column("prompt", .text)
                t.column("model", .text)
                t.column("report", .text)
                t.column("status", .text).notNull()
                t.column("isBackground", .boolean).notNull().defaults(to: false)
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
                t.column("cacheReadTokens", .integer).notNull().defaults(to: 0)
                t.column("cacheCreationTokens", .integer).notNull().defaults(to: 0)
                t.column("toolUses", .integer).notNull().defaults(to: 0)
                t.column("estimatedCostUsd", .double)
                t.column("startedAt", .datetime).notNull()
                t.column("endedAt", .datetime)
                t.column("outputFile", .text)
                t.uniqueKey(["sessionId", "taskId"])
            }
            try db.alter(table: "settings") { t in
                t.add(column: "subagentModel", .text).notNull().defaults(to: ModelChoice.haiku.rawValue)
                t.add(column: "maxSubagentDepth", .integer).notNull().defaults(to: 2)
            }
            // The subagent that asks; nil = the main agent.
            try db.alter(table: "pendingRequest") { t in
                t.add(column: "agentId", .text)
            }
        }
        migrator.registerMigration("v10") { db in
            // Phase 9: costs per agent and model, budgets, pausing and Toezicht.
            try db.create(table: "turnCost") { t in
                t.autoIncrementedPrimaryKey("id")
                t.belongsTo("session", onDelete: .cascade).notNull()
                t.column("at", .datetime).notNull().indexed()
                t.column("model", .text).notNull()
                t.column("taskId", .text)
                t.column("costUsd", .double).notNull()
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
                t.column("cacheReadTokens", .integer).notNull().defaults(to: 0)
                t.column("cacheCreationTokens", .integer).notNull().defaults(to: 0)
            }
            // Earlier turns: their cost under the session's model, for the main agent.
            try db.execute(sql: """
                INSERT INTO turnCost (sessionId, at, model, taskId, costUsd, inputTokens, outputTokens, cacheReadTokens, cacheCreationTokens)
                SELECT usage.sessionId, usage.at, session.model, NULL, usage.estimatedCostUsd, usage.inputTokens,
                       usage.outputTokens, usage.cacheReadTokens, usage.cacheCreationTokens
                FROM usage JOIN session ON session.id = usage.sessionId
                """)
            try db.alter(table: "session") { t in
                t.add(column: "costBaseline", .text)
                t.add(column: "pause", .text)
            }
            try db.alter(table: "orchestratorGoal") { t in
                t.add(column: "budgetUsd", .double)
                t.add(column: "modelReason", .text)
                t.add(column: "planQuestion", .text)
                t.add(column: "budgetRequest", .text)
                t.add(column: "mergePlan", .text)
                t.add(column: "pinned", .boolean).notNull().defaults(to: false)
            }
            try db.alter(table: "orchestratorTask") { t in
                t.add(column: "model", .text)
                t.add(column: "budgetUsd", .double)
                t.add(column: "part", .text)
            }
            try db.alter(table: "worktree") { t in
                t.add(column: "budgetUsd", .double)
            }
            try db.alter(table: "settings") { t in
                t.add(column: "goalBudgetUsd", .double).notNull().defaults(to: 25)
                t.add(column: "featureBudgetUsd", .double).notNull().defaults(to: 10)
                t.add(column: "supervision", .text).notNull().defaults(to: "{}")
            }
            try db.create(table: "signal") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("kind", .text).notNull()
                t.column("tone", .text).notNull()
                t.column("subject", .text).notNull().indexed()
                t.column("title", .text).notNull()
                t.column("text", .text).notNull()
                t.column("sessionId", .integer)
                t.column("goalId", .integer)
                t.column("worktreeId", .integer)
                t.column("createdAt", .datetime).notNull()
                t.column("resolvedAt", .datetime)
                t.column("explanation", .text)
            }
            try db.create(table: "supervisorMessage") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("role", .text).notNull()
                t.column("text", .text).notNull()
                t.column("at", .datetime).notNull().indexed()
                t.column("costUsd", .double).notNull().defaults(to: 0)
            }
        }
        migrator.registerMigration("v11") { db in
            // Phase 10: Instellingen › Algemeen, Agents and Meldingen, and the first start, as one JSON column.
            try db.alter(table: "settings") { t in
                t.add(column: "preferences", .text).notNull().defaults(to: "{}")
            }
        }
        return migrator
    }
}

// MARK: - Reads and writes

extension AppDatabase {
    public func settings() throws -> AppSettings {
        try writer.read { db in try AppSettings.fetchOne(db, key: 1) } ?? AppSettings()
    }

    public func save(_ settings: AppSettings) throws {
        var copy = settings
        copy.id = 1
        try writer.write { db in try copy.save(db) }
    }

    public func repos() throws -> [Repo] {
        try writer.read { db in try Repo.order(Column("name").collating(.localizedCaseInsensitiveCompare)).fetchAll(db) }
    }

    public func repo(id: Int64) throws -> Repo? {
        try writer.read { db in try Repo.fetchOne(db, key: id) }
    }

    @discardableResult
    public func insert(_ repo: Repo) throws -> Repo {
        var copy = repo
        try writer.write { db in try copy.insert(db) }
        return copy
    }

    public func update(_ repo: Repo) throws {
        try writer.write { db in try repo.update(db) }
    }

    /// Removes the repo with its worktrees and sessions; a project left without repos goes too.
    public func deleteRepo(id: Int64) throws {
        try writer.write { db in
            let projectId = try Int64.fetchOne(db, sql: "SELECT projectId FROM projectRepo WHERE repoId = ?", arguments: [id])
            _ = try Repo.deleteOne(db, key: id)
            if let projectId, try ProjectRepo.filter(Column("projectId") == projectId).fetchCount(db) == 0 {
                _ = try Project.deleteOne(db, key: projectId)
            }
        }
    }

    /// Worktrees of a repo that have not been removed, oldest first. The orchestrator's checkout is not one of them.
    public func worktrees(repoId: Int64) throws -> [Worktree] {
        try writer.read { db in
            try Worktree
                .filter(Column("repoId") == repoId && Column("status") != WorktreeState.removed.rawValue)
                .filter(Column("isOrchestrator") == false)
                .order(Column("createdAt"))
                .fetchAll(db)
        }
    }

    /// The orchestrator's checkout of the repo, if it was made and not removed.
    public func orchestratorWorktree(repoId: Int64) throws -> Worktree? {
        try writer.read { db in
            try Worktree
                .filter(Column("repoId") == repoId && Column("status") != WorktreeState.removed.rawValue)
                .filter(Column("isOrchestrator") == true)
                .fetchOne(db)
        }
    }

    /// Ports held by worktrees that have not been removed, across all repos.
    public func takenPorts() throws -> Set<Int> {
        try writer.read { db in
            let ports = try Int.fetchAll(db, sql: "SELECT port FROM worktree WHERE port IS NOT NULL AND status != ?", arguments: [WorktreeState.removed.rawValue])
            return Set(ports)
        }
    }

    /// Worktrees whose setup script was still running, e.g. because the app quit.
    public func worktrees(setupState: SetupState) throws -> [Worktree] {
        try writer.read { db in try Worktree.filter(Column("setupState") == setupState.rawValue).fetchAll(db) }
    }

    public func worktree(id: Int64) throws -> Worktree? {
        try writer.read { db in try Worktree.fetchOne(db, key: id) }
    }

    @discardableResult
    public func insert(_ worktree: Worktree) throws -> Worktree {
        var copy = worktree
        try writer.write { db in try copy.insert(db) }
        return copy
    }

    public func update(_ worktree: Worktree) throws {
        try writer.write { db in try worktree.update(db) }
    }

    // MARK: Sessions

    /// All sessions, oldest first.
    public func sessions() throws -> [Session] {
        try writer.read { db in try Session.order(Column("startedAt"), Column("id")).fetchAll(db) }
    }

    public func session(id: Int64) throws -> Session? {
        try writer.read { db in try Session.fetchOne(db, key: id) }
    }

    @discardableResult
    public func insert(_ session: Session) throws -> Session {
        var copy = session
        try writer.write { db in try copy.insert(db) }
        return copy
    }

    public func update(_ session: Session) throws {
        try writer.write { db in try session.update(db) }
    }

    /// Images of the message that waits for the session's next process, in the order they were added.
    public func pendingImages(sessionId: Int64) throws -> [PromptImage] {
        try writer.read { db in
            try PendingImageRecord.filter(Column("sessionId") == sessionId).order(Column("id")).fetchAll(db).map(\.image)
        }
    }

    public func appendPendingImages(_ images: [PromptImage], sessionId: Int64) throws {
        guard !images.isEmpty else { return }
        try writer.write { db in
            for image in images {
                var record = PendingImageRecord(sessionId: sessionId, image: image)
                try record.insert(db)
            }
        }
    }

    public func deletePendingImages(sessionId: Int64) throws {
        _ = try writer.write { db in try PendingImageRecord.filter(Column("sessionId") == sessionId).deleteAll(db) }
    }

    @discardableResult
    public func insert(_ usage: UsageRecord) throws -> UsageRecord {
        var copy = usage
        try writer.write { db in try copy.insert(db) }
        return copy
    }

    public func insert(_ costs: [TurnCostRecord]) throws {
        guard !costs.isEmpty else { return }
        try writer.write { db in
            for var cost in costs { try cost.insert(db) }
        }
    }

    /// Every turn's cost per agent and model since `date` (all of them without one).
    public func turnCosts(since date: Date? = nil) throws -> [TurnCostRecord] {
        try writer.read { db in
            var request = TurnCostRecord.all()
            if let date { request = request.filter(Column("at") >= date) }
            return try request.order(Column("at")).fetchAll(db)
        }
    }

    public func usage(sessionId: Int64) throws -> [UsageRecord] {
        try writer.read { db in try UsageRecord.filter(Column("sessionId") == sessionId).order(Column("at")).fetchAll(db) }
    }

    /// Tokens of all turns of a session together.
    public func totalUsage(sessionId: Int64) throws -> TokenUsage {
        try usage(sessionId: sessionId).reduce(TokenUsage()) { $0 + $1.tokens }
    }

    // MARK: Pending requests

    @discardableResult
    public func insert(_ request: PendingRequest) throws -> PendingRequest {
        var copy = request
        try writer.write { db in try copy.insert(db) }
        return copy
    }

    public func update(_ request: PendingRequest) throws {
        try writer.write { db in try request.update(db) }
    }

    public func pendingRequests(sessionId: Int64) throws -> [PendingRequest] {
        try writer.read { db in
            try PendingRequest.filter(Column("sessionId") == sessionId).order(Column("createdAt"), Column("id")).fetchAll(db)
        }
    }

    public func openRequests() throws -> [PendingRequest] {
        try writer.read { db in
            try PendingRequest.filter(Column("state") == PendingRequest.State.open.rawValue).order(Column("createdAt")).fetchAll(db)
        }
    }

    /// Marks open requests as *vervallen*: their process is gone (all of them at launch, or one session's).
    @discardableResult
    public func expireOpenRequests(sessionId: Int64? = nil, at date: Date = Date()) throws -> Int {
        try writer.write { db in
            var query = PendingRequest.filter(Column("state") == PendingRequest.State.open.rawValue)
            if let sessionId { query = query.filter(Column("sessionId") == sessionId) }
            return try query.updateAll(db, Column("state").set(to: PendingRequest.State.expired.rawValue),
                                       Column("answeredAt").set(to: date))
        }
    }

    // MARK: Orchestrator settings

    /// The orchestrator options of a repo; the defaults when none were saved.
    /// The repo's orchestrator options; a repo that never saved its own gets the standard model of Instellingen ›
    /// Agents.
    public func orchestratorSettings(repoId: Int64) throws -> OrchestratorSettings {
        if let stored = try writer.read({ db in try OrchestratorSettings.fetchOne(db, key: repoId) }) { return stored }
        return OrchestratorSettings(repoId: repoId, orchestratorModel: try settings().preferences.orchestratorModel)
    }

    public func save(_ settings: OrchestratorSettings) throws {
        try writer.write { db in try settings.save(db) }
    }

    // MARK: Orchestrator goals

    @discardableResult
    public func insert(_ goal: OrchestratorGoal) throws -> OrchestratorGoal {
        var copy = goal
        try writer.write { db in try copy.insert(db) }
        return copy
    }

    public func update(_ goal: OrchestratorGoal) throws {
        try writer.write { db in try goal.update(db) }
    }

    public func goal(id: Int64) throws -> OrchestratorGoal? {
        try writer.read { db in try OrchestratorGoal.fetchOne(db, key: id) }
    }

    /// The goal whose orchestrator session this is (also a goal that ended).
    public func goal(sessionId: Int64) throws -> OrchestratorGoal? {
        try writer.read { db in try OrchestratorGoal.filter(Column("sessionId") == sessionId).fetchOne(db) }
    }

    /// Goals of a repo, newest first.
    public func goals(repoId: Int64) throws -> [OrchestratorGoal] {
        try writer.read { db in
            try OrchestratorGoal.filter(Column("repoId") == repoId).order(Column("createdAt").desc, Column("id").desc).fetchAll(db)
        }
    }

    /// Goals that are not done or stopped, across repos.
    public func activeGoals() throws -> [OrchestratorGoal] {
        try writer.read { db in
            try OrchestratorGoal
                .filter([GoalStatus.done.rawValue, GoalStatus.stopped.rawValue].contains(Column("status")) == false)
                .order(Column("createdAt"))
                .fetchAll(db)
        }
    }

    @discardableResult
    public func insert(_ task: OrchestratorTask) throws -> OrchestratorTask {
        var copy = task
        try writer.write { db in try copy.insert(db) }
        return copy
    }

    public func update(_ task: OrchestratorTask) throws {
        try writer.write { db in try task.update(db) }
    }

    public func delete(_ task: OrchestratorTask) throws {
        _ = try writer.write { db in try task.delete(db) }
    }

    /// Subtasks of a goal by number.
    public func tasks(goalId: Int64) throws -> [OrchestratorTask] {
        try writer.read { db in
            try OrchestratorTask.filter(Column("goalId") == goalId).order(Column("number"), Column("part"), Column("id")).fetchAll(db)
        }
    }
}
