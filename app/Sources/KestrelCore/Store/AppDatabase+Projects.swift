import Foundation
import GRDB

// MARK: - Projects (Besluiten, *Project en repo's*)

extension AppDatabase {
    /// Inserts a project with its repos; returns the project's id. Plain SQL, because migration `v12` uses it too.
    static func insertProject(_ db: Database, name: String, color: ProjectColor, createdAt: Date,
                              repoIds: [Int64]) throws -> Int64 {
        try db.execute(sql: "INSERT INTO project (name, color, createdAt) VALUES (?, ?, ?)",
                       arguments: [name, color.rawValue, createdAt])
        let projectId = db.lastInsertedRowID
        for repoId in repoIds {
            try db.execute(sql: "INSERT INTO projectRepo (repoId, projectId) VALUES (?, ?)", arguments: [repoId, projectId])
        }
        return projectId
    }

    // MARK: Projects

    /// All projects by name.
    public func projects() throws -> [Project] {
        try writer.read { db in
            try Project.order(Column("name").collating(.localizedCaseInsensitiveCompare), Column("id")).fetchAll(db)
        }
    }

    public func project(id: Int64) throws -> Project? {
        try writer.read { db in try Project.fetchOne(db, key: id) }
    }

    /// The project a repo belongs to.
    public func project(repoId: Int64) throws -> Project? {
        try writer.read { db in
            try Project.fetchOne(db, sql: """
                SELECT project.* FROM project JOIN projectRepo ON projectRepo.projectId = project.id
                WHERE projectRepo.repoId = ?
                """, arguments: [repoId])
        }
    }

    /// Makes a project with these repos. A repo that belonged to another project moves.
    @discardableResult
    public func createProject(name: String, color: ProjectColor, repoIds: [Int64] = [], now: Date = Date()) throws -> Project {
        try writer.write { db in
            try ProjectRepo.filter(repoIds.contains(Column("repoId"))).deleteAll(db)
            let id = try Self.insertProject(db, name: name, color: color, createdAt: now, repoIds: repoIds)
            return try Project.fetchOne(db, key: id)!
        }
    }

    public func update(_ project: Project) throws {
        try writer.write { db in try project.update(db) }
    }

    /// Removes the project; its repos stay and have no project until they get one.
    public func deleteProject(id: Int64) throws {
        _ = try writer.write { db in try Project.deleteOne(db, key: id) }
    }

    /// Removes the project with its repos, and so their worktree records and sessions.
    public func deleteProjectAndRepos(id: Int64) throws {
        try writer.write { db in
            let repoIds = try Int64.fetchAll(db, sql: "SELECT repoId FROM projectRepo WHERE projectId = ?", arguments: [id])
            for repoId in repoIds { _ = try Repo.deleteOne(db, key: repoId) }
            _ = try Project.deleteOne(db, key: id)
        }
    }

    /// Repos of a project by name.
    public func repos(projectId: Int64) throws -> [Repo] {
        try writer.read { db in
            try Repo.fetchAll(db, sql: """
                SELECT repo.* FROM repo JOIN projectRepo ON projectRepo.repoId = repo.id
                WHERE projectRepo.projectId = ? ORDER BY repo.name COLLATE NOCASE, repo.id
                """, arguments: [projectId])
        }
    }

    /// Puts a repo in a project (and out of the project it was in).
    public func addRepo(_ repoId: Int64, toProject projectId: Int64) throws {
        try writer.write { db in try ProjectRepo(projectId: projectId, repoId: repoId).save(db) }
    }

    /// Gives every repo without a project (linked by an older version, after *Vorige versie terugzetten*) a project of
    /// its own. Returns the new projects.
    @discardableResult
    public func adoptReposWithoutProject(now: Date = Date()) throws -> [Project] {
        try writer.write { db in
            let orphans = try Repo.fetchAll(db, sql: """
                SELECT * FROM repo WHERE id NOT IN (SELECT repoId FROM projectRepo) ORDER BY name COLLATE NOCASE, id
                """)
            var count = try Project.fetchCount(db)
            var made: [Project] = []
            for repo in orphans {
                guard let repoId = repo.id else { continue }
                let id = try Self.insertProject(db, name: repo.name, color: .next(after: count), createdAt: now,
                                                repoIds: [repoId])
                count += 1
                if let project = try Project.fetchOne(db, key: id) { made.append(project) }
            }
            return made
        }
    }
}
