import Foundation
import GRDB

// MARK: - Projects and areas (PLAN, fase 7)

extension AppDatabase {
    /// Inserts a project with its repos and its *Meerdere onderdelen*; returns the project's id. Plain SQL, because
    /// migration `v8` uses it too.
    static func insertProject(_ db: Database, name: String, color: ProjectColor, createdAt: Date,
                              repoIds: [Int64]) throws -> Int64 {
        try db.execute(sql: "INSERT INTO project (name, color, createdAt) VALUES (?, ?, ?)",
                       arguments: [name, color.rawValue, createdAt])
        let projectId = db.lastInsertedRowID
        for repoId in repoIds {
            try db.execute(sql: "INSERT INTO projectRepo (repoId, projectId) VALUES (?, ?)", arguments: [repoId, projectId])
        }
        try db.execute(sql: "INSERT INTO area (projectId, name, isCross, notes, sortOrder) VALUES (?, ?, 1, '', 0)",
                       arguments: [projectId, Area.crossName])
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

    /// Makes a project with these repos and its *Meerdere onderdelen*. A repo that belonged to another project moves.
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

    /// Removes the project and its areas; its repos stay and have no project until they get one.
    public func deleteProject(id: Int64) throws {
        _ = try writer.write { db in try Project.deleteOne(db, key: id) }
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
    /// its own with only *Meerdere onderdelen*. Returns the new projects.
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

    // MARK: Areas

    /// Areas of a project in sidebar order: the user's areas, then *Meerdere onderdelen*.
    public func areas(projectId: Int64) throws -> [Area] {
        try writer.read { db in
            try Area.filter(Column("projectId") == projectId)
                .order(Column("isCross"), Column("sortOrder"), Column("name").collating(.localizedCaseInsensitiveCompare), Column("id"))
                .fetchAll(db)
        }
    }

    public func area(id: Int64) throws -> Area? {
        try writer.read { db in try Area.fetchOne(db, key: id) }
    }

    /// The project's *Meerdere onderdelen*.
    public func crossArea(projectId: Int64) throws -> Area? {
        try writer.read { db in
            try Area.filter(Column("projectId") == projectId && Column("isCross") == true).order(Column("id")).fetchOne(db)
        }
    }

    /// Adds an area at the end of the project's list.
    @discardableResult
    public func insert(_ area: Area) throws -> Area {
        var copy = area
        try writer.write { db in
            if copy.sortOrder == 0, !copy.isCross {
                let last = try Int.fetchOne(db, sql: "SELECT MAX(sortOrder) FROM area WHERE projectId = ? AND isCross = 0",
                                            arguments: [copy.projectId]) ?? 0
                copy.sortOrder = last + 1
            }
            try copy.insert(db)
        }
        return copy
    }

    public func update(_ area: Area) throws {
        try writer.write { db in try area.update(db) }
    }

    /// Removes an area; its goals and worktrees fall back to *Meerdere onderdelen* (`areaId` becomes nil).
    /// *Meerdere onderdelen* itself stays.
    public func deleteArea(id: Int64) throws {
        try writer.write { db in
            guard let area = try Area.fetchOne(db, key: id), !area.isCross else { return }
            try area.delete(db)
        }
    }

    /// Paths of an area, by repo and path.
    public func paths(areaId: Int64) throws -> [AreaPath] {
        try writer.read { db in
            try AreaPath.filter(Column("areaId") == areaId).order(Column("repoId"), Column("path")).fetchAll(db)
        }
    }

    /// Paths of every area of a project, by area id.
    public func paths(projectId: Int64) throws -> [Int64: [AreaPath]] {
        try writer.read { db in
            let rows = try AreaPath.fetchAll(db, sql: """
                SELECT areaPath.* FROM areaPath JOIN area ON area.id = areaPath.areaId
                WHERE area.projectId = ? ORDER BY areaPath.repoId, areaPath.path
                """, arguments: [projectId])
            return Dictionary(grouping: rows, by: \.areaId)
        }
    }

    /// Replaces the paths of an area.
    public func setPaths(_ paths: [AreaPath], areaId: Int64) throws {
        try writer.write { db in
            try AreaPath.filter(Column("areaId") == areaId).deleteAll(db)
            for path in paths {
                var copy = path
                copy.areaId = areaId
                try copy.save(db)
            }
        }
    }

    /// The area a goal works in; *Meerdere onderdelen* of its repo's project when it has none (or it was removed).
    public func area(of goal: OrchestratorGoal) throws -> Area? {
        try area(id: goal.areaId, repoId: goal.repoId)
    }

    /// The area a worktree belongs to; *Meerdere onderdelen* of its repo's project when it has none.
    public func area(of worktree: Worktree) throws -> Area? {
        try area(id: worktree.areaId, repoId: worktree.repoId)
    }

    private func area(id: Int64?, repoId: Int64) throws -> Area? {
        if let id, let area = try area(id: id) { return area }
        guard let projectId = try project(repoId: repoId)?.id else { return nil }
        return try crossArea(projectId: projectId)
    }
}
