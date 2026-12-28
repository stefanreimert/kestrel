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
                // The newest applied migration, so that v11 comes after v9.
                let schema = applied.max { ($0.count, $0) < ($1.count, $1) } ?? "empty"
                let file = paths.backupDirectory.appendingPathComponent("kestrel-\(stamp)-\(schema).sqlite")
                let target = try DatabaseQueue(path: file.path)
                try queue.backup(to: target)
                backup = file
            }
        }
        try migrator.migrate(queue)
        // Only after the migration worked: until then every backup may be needed.
        if let backup { pruneBackups(in: paths.backupDirectory, keeping: backup) }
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
        Self.pruneBackups(in: directory, keeping: file)
        return file
    }

    static let keptBackups = 10

    /// Removes all but the newest backups, by the time in their name. Other files in the folder stay, and so does
    /// `newest`, the one just made. A backup that cannot be removed is no reason to stop an update or a start.
    private static func pruneBackups(in directory: URL, keeping newest: URL) {
        let fm = FileManager.default
        let names = ((try? fm.contentsOfDirectory(atPath: directory.path)) ?? []).filter {
            $0.range(of: #"^kestrel-\d{8}-\d{6}-.+\.sqlite$"#, options: .regularExpression) != nil
        }
        let older = names.filter { $0 != newest.lastPathComponent }.sorted(by: >)
        for name in older.dropFirst(keptBackups - 1) {
            try? fm.removeItem(at: directory.appendingPathComponent(name))
        }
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
        // The schema of the revised design; v1–v11 of the first design became this one migration
        // (AppDatabase+Schema.swift). From here on migrations only add again (spec, *Datamodel*).
        migrator.registerMigration("v12") { db in
            try migrateToV12(db)
        }
        // The project chat (Besluiten, *Projectchat*): a session of a project, and the agents it proposes.
        migrator.registerMigration("v13") { db in
            try db.alter(table: "session") { t in
                t.add(column: "projectId", .integer).references("project", onDelete: .cascade)
            }
            try db.create(table: "agentProposal") { t in
                t.primaryKey("toolUseId", .text)
                t.belongsTo("session", onDelete: .cascade).notNull()
                t.column("name", .text).notNull()
                t.column("prompt", .text).notNull()
                t.column("repoId", .integer).references("repo", onDelete: .setNull)
                t.column("base", .text)
                t.column("state", .text).notNull()
                t.column("worktreeId", .integer).references("worktree", onDelete: .setNull)
                t.column("createdAt", .datetime).notNull()
                t.column("decidedAt", .datetime)
            }
        }
        // Updating with main only by your choice, by merge or rebase per repo (Besluiten, *Bijwerken met main*).
        // `repo.autoUpdate` stays unused.
        migrator.registerMigration("v14") { db in
            try db.alter(table: "repo") { t in
                t.add(column: "updateMethod", .text).notNull().defaults(to: UpdateMethod.merge.rawValue)
            }
        }
        // The skills of *Nalopen* per repo (Besluiten, *Nalopen*); empty means the defaults.
        migrator.registerMigration("v15") { db in
            try db.alter(table: "repo") { t in
                t.add(column: "reviewSkills", .text).notNull().defaults(to: "")
            }
        }
        // The last subscription limits and the wait at the limit, kept over a restart (`LimitState`, one row).
        migrator.registerMigration("v16") { db in
            try db.create(table: "limitState") { t in
                t.primaryKey("id", .integer)
                t.column("status", .text)
                t.column("resetsAt", .datetime)
                t.column("fiveHourUtilization", .double)
                t.column("fiveHourResetsAt", .datetime)
                t.column("sevenDayUtilization", .double)
                t.column("sevenDayResetsAt", .datetime)
                t.column("pausedUntil", .datetime)
            }
        }
        // The 5-hour window Toezicht warned about, so a restart does not warn again (`LimitState.limitWarnedFor`).
        migrator.registerMigration("v17") { db in
            try db.alter(table: "limitState") { t in
                t.add(column: "limitWarnedFor", .datetime)
            }
        }
        // Who cut an agent's last turn short, so its work is not taken for done (`Session.cutShort`).
        migrator.registerMigration("v18") { db in
            try db.alter(table: "session") { t in
                t.add(column: "cutShort", .text)
            }
        }
        // The model and effort the project chat advises for an agent, and why (Besluiten, *Modelkeuze per opdracht*).
        migrator.registerMigration("v19") { db in
            try db.alter(table: "agentProposal") { t in
                t.add(column: "model", .text)
                t.add(column: "effort", .text)
                t.add(column: "modelReason", .text)
            }
        }
        // The connection a session waits for a login of (Besluiten, *Koppelingen en inloggen*).
        migrator.registerMigration("v20") { db in
            try db.alter(table: "session") { t in
                t.add(column: "loginRequest", .text)
            }
        }
        // Every version of what a repo brings along that the user approved (Besluiten, *Vertrouwen opnieuw vragen*).
        migrator.registerMigration("v21") { db in
            try db.alter(table: "repo") { t in
                t.add(column: "approvedFingerprints", .text).notNull().defaults(to: "[]")
            }
            try db.execute(sql: """
                UPDATE repo SET approvedFingerprints = json_array(trustFingerprint)
                WHERE trustedAt IS NOT NULL AND trustFingerprint IS NOT NULL
                """)
            // An older Kestrel (*Vorige versie terugzetten*) does not know the column. Withdrawing trust there must
            // clear it too, or those versions would count again once the repo is trusted anew.
            try db.execute(sql: """
                CREATE TRIGGER repoTrustWithdrawn AFTER UPDATE OF trustedAt ON repo
                WHEN NEW.trustedAt IS NULL AND NEW.approvedFingerprints <> '[]'
                BEGIN
                    UPDATE repo SET approvedFingerprints = '[]' WHERE id = NEW.id;
                END
                """)
        }
        // The messages the project chat writes for agents (Besluiten, *Projectchat stuurt berichten*).
        migrator.registerMigration("v22") { db in
            try db.create(table: "agentMessage") { t in
                t.primaryKey("toolUseId", .text)
                t.belongsTo("session", onDelete: .cascade).notNull()
                t.column("worktreeId", .integer).references("worktree", onDelete: .setNull)
                t.column("agentName", .text).notNull()
                t.column("text", .text).notNull()
                t.column("state", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("decidedAt", .datetime)
            }
        }
        // What each project's chat may read (Besluiten, *Projectchat leest GitHub en koppelingen*).
        migrator.registerMigration("v23") { db in
            try db.create(table: "projectConnection") { t in
                t.primaryKey {
                    t.belongsTo("project", onDelete: .cascade)
                    t.column("connection", .text)
                }
                t.column("allowedAt", .datetime).notNull()
            }
            try db.alter(table: "pendingRequest") { t in
                t.add(column: "connection", .text)
            }
        }
        // What each project's chat may always do (Besluiten, *Projectchat werkt met koppelingen*).
        migrator.registerMigration("v24") { db in
            try db.create(table: "projectRule") { t in
                t.primaryKey {
                    t.belongsTo("project", onDelete: .cascade)
                    t.column("rule", .text)
                }
                t.column("connection", .text)
                t.column("allowedAt", .datetime).notNull()
            }
            try db.alter(table: "pendingRequest") { t in
                t.add(column: "server", .text)
            }
        }
        // Whether a project's agents hand bounded work to helper agents, and whether a conversation began with them
        // (Besluiten, *Vaste hulpagents*).
        migrator.registerMigration("v25") { db in
            try db.alter(table: "project") { t in
                t.add(column: "usesHelpers", .boolean).notNull().defaults(to: true)
            }
            try db.alter(table: "session") { t in
                t.add(column: "usesHelpers", .boolean)
            }
        }
        // What the setup script of a repo's own folder last ran for (Besluiten, *Project draaien*).
        migrator.registerMigration("v26") { db in
            try db.alter(table: "worktree") { t in
                t.add(column: "setupStamp", .text)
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

    /// The delegated agents of a main agent, removed ones included, oldest first.
    public func delegatedAgents(of mainWorktreeId: Int64) throws -> [Worktree] {
        try writer.read { db in
            try Worktree
                .filter(Column("parentWorktreeId") == mainWorktreeId)
                .order(Column("createdAt"), Column("id"))
                .fetchAll(db)
        }
    }

    /// All worktree records of a repo, removed ones included; not its checkout.
    public func worktreeCount(repoId: Int64) throws -> Int {
        try writer.read { db in
            try Worktree.filter(Column("repoId") == repoId && Column("status") != WorktreeState.checkout.rawValue)
                .fetchCount(db)
        }
    }

    /// Worktrees of a repo that have not been removed, oldest first; not its checkout (the project chat's folder).
    public func worktrees(repoId: Int64) throws -> [Worktree] {
        try writer.read { db in
            try Worktree
                .filter(Column("repoId") == repoId
                    && ![WorktreeState.removed.rawValue, WorktreeState.checkout.rawValue].contains(Column("status")))
                .order(Column("createdAt"))
                .fetchAll(db)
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

    public func limitState() throws -> LimitState? {
        try writer.read { db in try LimitState.fetchOne(db, key: 1) }
    }

    public func save(_ state: LimitState) throws {
        var copy = state
        copy.id = 1
        try writer.write { db in try copy.save(db) }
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
            for var request in try query.filter(Column("tool") == ServerQuestion.tool).fetchAll(db) {
                request.forgetAddress()
                try request.update(db)
            }
            return try query.updateAll(db, Column("state").set(to: PendingRequest.State.expired.rawValue),
                                       Column("answeredAt").set(to: date))
        }
    }
}
