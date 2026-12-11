import Foundation
import GRDB

// The schema of the revised design (spec, *Datamodel*; PLAN, fase 6, herzien, taak 2). Migrations v1–v11 of the first
// design became the one migration `v12`: a new database gets this schema at once; an older one keeps its repos,
// projects, settings and the worktrees that are still there, and loses the rest (Besluiten, *Overstap*). The backup
// made before migrating still has everything.

extension AppDatabase {
    /// Every table of the first design, children before parents. `v12` drops these (and only these: a table Kestrel
    /// does not know stays).
    static let tablesBeforeV12 = [
        "pendingImage", "pendingRequest", "usage", "turnCost", "agentRun", "signal", "supervisorMessage",
        "reviewComment", "reviewedFile", "orchestratorTask", "orchestratorGoal", "session", "areaPath", "area",
        "numberSeries", "seinhuisSettings", "worktree", "projectRepo", "project", "settings", "repo",
    ]

    static func migrateToV12(_ db: Database) throws {
        let carried = try db.tableExists("repo") ? try CarriedOver(reading: db) : nil
        for table in tablesBeforeV12 {
            try db.execute(sql: "DROP TABLE IF EXISTS \(table)")
        }
        try createSchema(db)
        if let carried {
            try carried.write(to: db)
        }
        if try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM settings") == 0 {
            // Plain SQL: the record type grows with later migrations, this row must not. Only a new database gets
            // this row, so changing a default here (maxParallel 6 since 0.13.2) leaves existing settings alone.
            try db.execute(sql: """
                INSERT INTO settings (id, maxParallel, theme, keepAwake, updateChannel, notificationsEnabled, worktreeBaseDir)
                VALUES (1, 6, 'system', 1, 'releases', 1, '~/.worktrees')
                """)
        }
    }

    static func createSchema(_ db: Database) throws {
        try db.create(table: "repo") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("name", .text).notNull()
            t.column("path", .text).notNull().unique()
            t.column("remote", .text)
            t.column("defaultBranch", .text).notNull()
            t.column("worktreeRoot", .text).notNull()
            t.column("setupScript", .text).notNull().defaults(to: "")
            t.column("devCommand", .text).notNull().defaults(to: "")
            t.column("portRangeStart", .integer).notNull()
            t.column("portRangeEnd", .integer).notNull()
            t.column("defaultModel", .text).notNull().defaults(to: "opus")
            t.column("allowRules", .text).notNull().defaults(to: "[]")
            t.column("trustedAt", .datetime)
            t.column("trustFingerprint", .text)
            t.column("autoUpdate", .boolean).notNull().defaults(to: false)
            t.column("createdAt", .datetime).notNull()
        }
        try db.create(table: "project") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("name", .text).notNull()
            t.column("color", .text).notNull().defaults(to: "blue")
            t.column("createdAt", .datetime).notNull()
        }
        try db.create(table: "projectRepo") { t in
            // A repo belongs to one project.
            t.primaryKey("repoId", .integer).references("repo", onDelete: .cascade)
            t.belongsTo("project", onDelete: .cascade).notNull()
        }
        try db.create(table: "worktree") { t in
            t.autoIncrementedPrimaryKey("id")
            t.belongsTo("repo", onDelete: .cascade).notNull()
            // Nil = the worktree of a main agent; set = of an agent he delegated to.
            t.belongsTo("parentWorktree", inTable: "worktree", onDelete: .setNull)
            t.column("name", .text).notNull().defaults(to: "")
            t.column("path", .text).notNull()
            t.column("branch", .text).notNull()
            t.column("baseBranch", .text).notNull()
            t.column("baseCommit", .text)
            t.column("port", .integer)
            t.column("createdAt", .datetime).notNull()
            t.column("prNumber", .integer)
            t.column("prUrl", .text)
            t.column("status", .text).notNull()
            t.column("setupState", .text).notNull()
            t.column("setupExitCode", .integer)
            t.column("setupLog", .text).notNull().defaults(to: "")
            t.column("setupDuration", .double)
            t.column("cleanupAfterMerge", .boolean).notNull().defaults(to: true)
            t.column("archiveAfterMerge", .boolean).notNull().defaults(to: true)
            t.column("mergedIntoParentAt", .datetime)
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
        try db.create(table: "session") { t in
            t.autoIncrementedPrimaryKey("id")
            t.belongsTo("worktree", onDelete: .cascade).notNull()
            t.column("claudeSessionId", .text).notNull().unique()
            t.column("title", .text).notNull()
            t.column("model", .text).notNull()
            t.column("effort", .text)
            t.column("permissionMode", .text).notNull()
            t.column("status", .text).notNull()
            t.column("startedAt", .datetime).notNull()
            t.column("endedAt", .datetime)
            t.column("lastActivityAt", .datetime).notNull()
            t.column("queuedAt", .datetime)
            t.column("cliStarted", .boolean).notNull().defaults(to: false)
            t.column("pendingMessage", .text)
            t.column("resumeTurn", .boolean).notNull().defaults(to: false)
            t.column("lastError", .text)
            t.column("contextTokens", .integer)
            t.column("contextWindow", .integer)
            t.column("costBaseline", .text)
            t.column("pause", .text)
        }
        try db.create(table: "pendingImage") { t in
            t.autoIncrementedPrimaryKey("id")
            t.belongsTo("session", onDelete: .cascade).notNull()
            t.column("mediaType", .text).notNull()
            t.column("data", .blob).notNull()
            t.column("pixelWidth", .integer).notNull().defaults(to: 0)
            t.column("pixelHeight", .integer).notNull().defaults(to: 0)
        }
        try db.create(table: "agentEvent") { t in
            t.autoIncrementedPrimaryKey("id")
            t.belongsTo("worktree", onDelete: .cascade).notNull()
            t.column("kind", .text).notNull()
            t.column("text", .text).notNull()
            t.column("createdAt", .datetime).notNull()
            t.column("deliveredAt", .datetime)
        }
        try db.create(table: "pendingRequest") { t in
            t.autoIncrementedPrimaryKey("id")
            t.belongsTo("session", onDelete: .cascade).notNull()
            t.column("requestId", .text).notNull()
            t.column("toolUseId", .text)
            // Why auto mode asks after 3 blocks in a row; nil for other requests.
            t.column("reason", .text)
            // The subagent that asks; nil = the agent itself.
            t.column("agentId", .text)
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
        try db.create(table: "signal") { t in
            t.autoIncrementedPrimaryKey("id")
            t.column("kind", .text).notNull()
            t.column("tone", .text).notNull()
            t.column("subject", .text).notNull().indexed()
            t.column("title", .text).notNull()
            t.column("text", .text).notNull()
            t.column("sessionId", .integer)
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
            // Instellingen › Toezicht, and Algemeen, Agents and Meldingen: JSON, so new fields need no migration.
            t.column("supervision", .text).notNull().defaults(to: "{}")
            t.column("preferences", .text).notNull().defaults(to: "{}")
        }
    }
}

/// What `v12` keeps of a database of the first design, read before its tables go.
struct CarriedOver {
    var repos: [Row]
    /// `seinhuisSettings.autoUpdate` per repo; it moves to the repo.
    var autoUpdate: [Int64: Bool]
    var projects: [Row]
    var projectRepos: [Row]
    var settings: Row?
    /// Worktrees that are still there: not removed, and not the checkout of the former orchestrator. They become main
    /// agents without a session.
    var worktrees: [Row]
    var reviewComments: [Row]
    var reviewedFiles: [Row]

    init(reading db: Database) throws {
        func all(_ table: String, _ sql: String) throws -> [Row] {
            try db.tableExists(table) ? try Row.fetchAll(db, sql: sql) : []
        }
        repos = try all("repo", "SELECT * FROM repo ORDER BY id")
        autoUpdate = [:]
        for row in try all("seinhuisSettings", "SELECT repoId, autoUpdate FROM seinhuisSettings") {
            autoUpdate[row["repoId"]] = row["autoUpdate"]
        }
        projects = try all("project", "SELECT * FROM project ORDER BY id")
        projectRepos = try all("projectRepo", "SELECT * FROM projectRepo")
        settings = try all("settings", "SELECT * FROM settings WHERE id = 1").first

        var keep = "status != 'removed'"
        if try db.tableExists("worktree"), try db.columns(in: "worktree").contains(where: { $0.name == "isOrchestrator" }) {
            keep += " AND isOrchestrator = 0"
        }
        worktrees = try all("worktree", "SELECT * FROM worktree WHERE \(keep) ORDER BY id")
        let ids = Set(worktrees.map { $0["id"] as Int64 })
        reviewComments = try all("reviewComment", "SELECT * FROM reviewComment ORDER BY id")
            .filter { ids.contains($0["worktreeId"]) }
        reviewedFiles = try all("reviewedFile", "SELECT * FROM reviewedFile")
            .filter { ids.contains($0["worktreeId"]) }
    }

    func write(to db: Database) throws {
        for repo in repos {
            let id: Int64 = repo["id"]
            try Self.insert(db, into: "repo", repo, extra: ["autoUpdate": autoUpdate[id] ?? false])
        }
        for project in projects { try Self.insert(db, into: "project", project) }
        for link in projectRepos { try Self.insert(db, into: "projectRepo", link) }
        if let settings { try Self.insert(db, into: "settings", settings) }
        for worktree in worktrees { try Self.insert(db, into: "worktree", worktree) }
        for comment in reviewComments { try Self.insert(db, into: "reviewComment", comment) }
        for file in reviewedFiles { try Self.insert(db, into: "reviewedFile", file) }

        // A database from before projects (v7 or older): every repo becomes a project of its own (besluit T).
        let orphans = try Row.fetchAll(db, sql: """
            SELECT id, name, createdAt FROM repo WHERE id NOT IN (SELECT repoId FROM projectRepo)
            ORDER BY name COLLATE NOCASE, id
            """)
        var count = try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM project") ?? 0
        for repo in orphans {
            _ = try AppDatabase.insertProject(db, name: repo["name"], color: .next(after: count),
                                              createdAt: repo["createdAt"], repoIds: [repo["id"]])
            count += 1
        }
    }

    /// Inserts the columns of `row` that `table` still has, plus `extra`; a column it lacks keeps its default.
    private static func insert(_ db: Database, into table: String, _ row: Row,
                               extra: [String: any DatabaseValueConvertible] = [:]) throws {
        let columns = Set(try db.columns(in: table).map(\.name))
        var values: [String: DatabaseValue] = [:]
        for (name, value) in row where columns.contains(name) {
            values[name] = value
        }
        for (name, value) in extra where columns.contains(name) {
            values[name] = value.databaseValue
        }
        let names = values.keys.sorted()
        let list = names.map { "\"\($0)\"" }.joined(separator: ", ")
        let marks = Array(repeating: "?", count: names.count).joined(separator: ", ")
        try db.execute(sql: "INSERT INTO \(table) (\(list)) VALUES (\(marks))",
                       arguments: StatementArguments(names.map { values[$0]! }))
    }
}
