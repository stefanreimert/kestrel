import Foundation

public enum WorktreeError: Error, LocalizedError, Equatable {
    case invalidBranchName(String)
    case branchCheckedOut(String, path: String)
    case folderExists(String)
    case uncommittedChanges(Int)
    case unknownBase(String)

    public var errorDescription: String? {
        switch self {
        case .invalidBranchName(let name):
            name.isEmpty ? localized("Geef een branchnaam op.") : localized("‘\(name)’ is geen geldige branchnaam.")
        case .branchCheckedOut(let name, let path):
            localized("\(name) is al uitgecheckt in \(PathFormatting.abbreviate(path)).")
        case .folderExists(let path):
            localized("\(PathFormatting.abbreviate(path)) bestaat al.")
        case .uncommittedChanges(let count):
            count == 1
                ? localized("Er is 1 niet-gecommitte wijziging. Commit of verwijder die eerst; Kestrel gooit geen werk weg.")
                : localized("Er zijn \(count) niet-gecommitte wijzigingen. Commit of verwijder die eerst; Kestrel gooit geen werk weg.")
        case .unknownBase(let ref):
            localized("\(ref) bestaat niet in deze repo. Kies een andere basis.")
        }
    }
}

/// Where a new worktree will come from and go to.
public struct WorktreePlan: Sendable, Equatable {
    public enum Source: Sendable, Equatable {
        /// A new branch starting at `startPoint`.
        case newBranch(startPoint: String)
        /// A local branch that is not checked out anywhere yet.
        case existingBranch
        /// A new local branch that tracks the remote branch of the same name.
        case remoteBranch(String)
    }

    public var branch: String
    public var path: URL
    public var source: Source
    /// The ref status and "ahead" are measured against, e.g. `origin/main`.
    public var compareRef: String
    public var port: Int?

    /// Description of the start point, e.g. "origin/main".
    public var startDescription: String {
        switch source {
        case .newBranch(let startPoint): startPoint
        case .existingBranch: localized("bestaande branch \(branch)")
        case .remoteBranch(let ref): ref
        }
    }
}

/// A row in the repo overview: the main checkout or a worktree Kestrel made.
public struct WorktreeRow: Sendable, Identifiable, Equatable {
    public var path: URL
    public var branch: String?
    /// Nil for the main checkout.
    public var worktree: Worktree?
    /// Nil when git could not read the folder.
    public var status: GitStatus?
    /// The folder is gone from disk.
    public var isMissing: Bool
    /// Clean, and its commits are in the default branch: removing it loses nothing.
    public var canCleanUp: Bool

    public var id: String { path.path }
    public var isMain: Bool { worktree == nil }

    public init(path: URL, branch: String?, worktree: Worktree?, status: GitStatus?, isMissing: Bool, canCleanUp: Bool) {
        self.path = path
        self.branch = branch
        self.worktree = worktree
        self.status = status
        self.isMissing = isMissing
        self.canCleanUp = canCleanUp
    }
}

public struct RemovalResult: Sendable, Equatable {
    /// False when git kept the branch because it is not merged.
    public var branchDeleted: Bool
}

/// Creating, listing and removing worktrees.
public struct WorktreeService: Sendable {
    public let database: AppDatabase
    public let git: GitService
    public var setupRunner = SetupScriptRunner()
    public var ports = PortAllocator()
    public var scanner = TrustScanner()

    public init(database: AppDatabase, git: GitService) {
        self.database = database
        self.git = git
    }

    /// `feat/apple-pay` → `feat-apple-pay`.
    public static func folderName(for branch: String) -> String {
        let mapped = branch.map { ch -> Character in
            ch == "/" || ch == ":" || ch == "\\" || ch == " " ? "-" : ch
        }
        let name = String(mapped).trimmingCharacters(in: CharacterSet(charactersIn: ".-"))
        return name.isEmpty ? "worktree" : name
    }

    /// The ref new branches start from: `origin/<default>` when it exists, else the local default branch.
    public func defaultStartPoint(for repo: Repo) async -> String {
        let remote = "origin/\(repo.defaultBranch)"
        if (try? await git.refExists(remote, in: repo.url)) == true { return remote }
        return repo.defaultBranch
    }

    /// What a new agent can start from (*vanaf main*): the default start point first, then the branches
    /// on origin as `origin/<name>`, then local branches that origin does not have; newest commit first.
    public func bases(for repo: Repo) async -> [String] {
        let start = await defaultStartPoint(for: repo)
        var result = [start]
        let remote = ((try? await git.remoteBranches(repo.url)) ?? []).map(\.name)
        for name in remote where name != repo.defaultBranch {
            result.append("origin/" + name)
        }
        let onOrigin = Set(remote)
        for name in (try? await git.localBranches(repo.url)) ?? [] where name != repo.defaultBranch && !onOrigin.contains(name) {
            result.append(name)
        }
        return result
    }

    /// Validates the branch and works out folder, start point and port. Changes nothing.
    /// `startPoint`: where a new branch starts and what it is compared with; nil for the default start point.
    public func plan(repo: Repo, branch rawBranch: String, startPoint: String? = nil) async throws -> WorktreePlan {
        let branch = rawBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard try await git.isValidBranchName(branch, in: repo.url) else {
            throw WorktreeError.invalidBranchName(branch)
        }
        let path = repo.worktreeRootURL.appendingPathComponent(Self.folderName(for: branch), isDirectory: true)
        if FileManager.default.fileExists(atPath: path.path) {
            throw WorktreeError.folderExists(path.path)
        }
        let compareRef: String
        if let startPoint {
            guard try await git.refExists(startPoint, in: repo.url) else { throw WorktreeError.unknownBase(startPoint) }
            compareRef = startPoint
        } else {
            compareRef = await defaultStartPoint(for: repo)
        }
        let source: WorktreePlan.Source
        if try await git.branchExists(branch, in: repo.url) {
            if let holder = try await git.listWorktrees(repo.url).first(where: { $0.branch == branch }) {
                throw WorktreeError.branchCheckedOut(branch, path: holder.path)
            }
            source = .existingBranch
        } else if try await git.refExists("origin/\(branch)", in: repo.url) {
            source = .remoteBranch("origin/\(branch)")
        } else {
            source = .newBranch(startPoint: compareRef)
        }
        let port = ports.allocate(in: repo.portRange, taken: try database.takenPorts())
        return WorktreePlan(branch: branch, path: path, source: source, compareRef: compareRef, port: port)
    }

    /// A new branch for `title`, e.g. `feat/WEB-48-valuta-omrekening` (Besluiten, *Namen van branch, commit en PR*),
    /// or with `prefix` the words of the title after it. With -2, -3, … when a branch or folder of that name exists.
    public func freeBranch(for title: String, message: String = "", in repo: Repo, prefix: String? = nil) async throws -> String {
        let base: String
        if let prefix {
            let suggested = BranchName.suggest(from: title, prefix: prefix)
            base = suggested.isEmpty ? prefix + "agent" : suggested
        } else {
            base = BranchName.conventional(from: title, message: message)
        }
        for attempt in 1...20 {
            let branch = attempt == 1 ? base : "\(base)-\(attempt)"
            do {
                if case .newBranch = try await plan(repo: repo, branch: branch).source { return branch }
            } catch WorktreeError.folderExists, WorktreeError.branchCheckedOut {
                continue
            }
        }
        throw WorktreeError.folderExists(repo.worktreeRootURL.appendingPathComponent(base).path)
    }

    public struct Created: Sendable {
        public var worktree: Worktree
        /// Set when `git fetch` failed and the worktree started from the last fetched state.
        public var fetchWarning: String?
    }

    /// Fetches, adds the worktree and records it. The setup script runs separately with `runSetup`.
    public func create(repo: Repo, branch: String, startPoint: String? = nil, fetch: Bool = true) async throws -> Created {
        guard let repoId = repo.id else { throw RepoError.notARepository(repo.path) }
        var warning: String?
        if fetch, repo.remote != nil {
            do {
                try await git.fetch(repo.url)
            } catch {
                warning = localized("Ophalen van origin is mislukt; de worktree start vanaf de laatst opgehaalde stand. (\(String(describing: error)))")
            }
        }
        let plan = try await plan(repo: repo, branch: branch, startPoint: startPoint)
        try FileManager.default.createDirectory(at: repo.worktreeRootURL, withIntermediateDirectories: true)
        switch plan.source {
        case .newBranch(let startPoint):
            try await git.addWorktree(repo: repo.url, path: plan.path, newBranch: plan.branch, startPoint: startPoint)
        case .existingBranch:
            try await git.addWorktree(repo: repo.url, path: plan.path, existingBranch: plan.branch)
        case .remoteBranch(let ref):
            try await git.addWorktree(repo: repo.url, path: plan.path, newBranch: plan.branch, startPoint: ref)
        }
        let head = try? await git.headCommit(plan.path)
        let hasScript = !repo.setupScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let record = try database.insert(Worktree(
            repoId: repoId, path: plan.path.path, branch: plan.branch, baseBranch: plan.compareRef,
            baseCommit: head, port: plan.port, setupState: hasScript ? .pending : .skipped))
        return Created(worktree: record, fetchWarning: warning)
    }

    /// The repo's own folder as the place of the project chat (Besluiten, *Projectchat*): one record per repo, made
    /// the first time. No branch, port or setup script of its own; it is never shown as a worktree.
    public func checkout(for repo: Repo) async throws -> Worktree {
        guard let repoId = repo.id else { throw RepoError.notARepository(repo.path) }
        if let existing = try database.checkout(repoId: repoId) { return existing }
        let branch = (try? await git.listWorktrees(repo.url))?.first?.branch ?? repo.defaultBranch
        let base = await defaultStartPoint(for: repo)
        if let existing = try database.checkout(repoId: repoId) { return existing }
        return try database.insert(Worktree(repoId: repoId, path: repo.path, branch: branch, baseBranch: base, port: nil,
                                            status: .checkout, setupState: .skipped))
    }

    /// Runs the repo's setup script in the worktree and stores log, exit code and duration.
    @discardableResult
    public func runSetup(_ worktree: Worktree, repo: Repo, onLine: (@Sendable (String) -> Void)? = nil) async throws -> Worktree {
        var record = worktree
        guard !repo.setupScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            record.setupState = .skipped
            try database.update(record)
            return record
        }
        record.setupState = .running
        record.setupLog = ""
        record.setupExitCode = nil
        record.setupDuration = nil
        try database.update(record)
        do {
            let result = try await setupRunner.run(
                script: repo.setupScript, worktree: worktree.url, repoRoot: repo.url, port: worktree.port, onLine: onLine)
            record.setupState = result.succeeded ? .succeeded : .failed
            record.setupExitCode = Int(result.exitCode)
            record.setupLog = result.log
            record.setupDuration = result.duration
        } catch {
            record.setupState = .failed
            record.setupLog = localized("Het setup-script kon niet starten: \(String(describing: error))")
        }
        try database.update(record)
        return record
    }

    /// Marks setups that were still running when the app quit as failed.
    public func recoverInterruptedSetups() throws {
        for var worktree in try database.worktrees(setupState: .running) {
            worktree.setupState = .failed
            worktree.setupLog += (worktree.setupLog.isEmpty ? "" : "\n") + localized("Onderbroken: Kestrel werd afgesloten terwijl het setup-script liep.")
            try database.update(worktree)
        }
    }

    /// The main checkout followed by the worktrees Kestrel made, each with its git status.
    public func rows(for repo: Repo) async throws -> [WorktreeRow] {
        guard let repoId = repo.id else { return [] }
        let listed = (try? await git.listWorktrees(repo.url)) ?? []
        let listedPaths = Set(listed.map(\.path))
        let mainBranch = listed.first?.branch
        var rows: [WorktreeRow] = [WorktreeRow(
            path: repo.url, branch: mainBranch, worktree: nil,
            status: try? await git.status(repo.url, compareRef: nil), isMissing: false, canCleanUp: false)]

        for worktree in try database.worktrees(repoId: repoId) {
            let exists = FileManager.default.fileExists(atPath: worktree.path)
            let status = exists ? try? await git.status(worktree.url, compareRef: worktree.baseBranch) : nil
            var canCleanUp = false
            if let status, status.isClean, status.ahead == 0 {
                if worktree.status == .merged {
                    canCleanUp = true
                } else if let base = worktree.baseCommit, let head = try? await git.headCommit(worktree.url) {
                    // HEAD moved on and is now part of the default branch.
                    canCleanUp = head != base
                }
            }
            rows.append(WorktreeRow(
                path: worktree.url, branch: worktree.branch, worktree: worktree, status: status,
                isMissing: !exists || !listedPaths.contains(worktree.path), canCleanUp: canCleanUp))
        }
        return rows
    }

    /// Removes the worktree folder (never with uncommitted changes) and deletes its branch when it is merged.
    /// `mergedHead`: the head commit of the pull request GitHub merged; with it a squash-merged branch can go too.
    /// `evenIfUnmerged`: *Verwijderen*, after the user confirmed; the branch goes as well, merged or not, except the
    /// repo's default branch.
    @discardableResult
    public func remove(
        _ worktree: Worktree, repo: Repo, mergedHead: String? = nil, evenIfUnmerged: Bool = false
    ) async throws -> RemovalResult {
        if FileManager.default.fileExists(atPath: worktree.path) {
            let status = try await git.status(worktree.url, compareRef: nil)
            guard status.isClean else { throw WorktreeError.uncommittedChanges(status.changedFiles) }
            try await git.removeWorktree(repo: repo.url, path: worktree.url)
        } else {
            try await git.pruneWorktrees(repo.url)
        }
        return try await finishRemoval(worktree, repo: repo, mergedHead: mergedHead, evenIfUnmerged: evenIfUnmerged)
    }

    /// Removes the worktree folder with its uncommitted changes, after the user confirmed it: *Toch weggooien* in
    /// Opruimen, where the branch only goes when it is merged so no commit is lost, and the second confirmation of
    /// *Verwijderen…* of an agent (`evenIfUnmerged`), where the branch goes as well, except the repo's default branch.
    @discardableResult
    public func removeDiscardingChanges(
        _ worktree: Worktree, repo: Repo, mergedHead: String? = nil, evenIfUnmerged: Bool = false
    ) async throws -> RemovalResult {
        if FileManager.default.fileExists(atPath: worktree.path) {
            try await git.forceRemoveWorktree(repo: repo.url, path: worktree.url)
        } else {
            try await git.pruneWorktrees(repo.url)
        }
        return try await finishRemoval(worktree, repo: repo, mergedHead: mergedHead, evenIfUnmerged: evenIfUnmerged)
    }

    /// Once the folder is gone: deletes the branch as asked and marks the worktree removed.
    private func finishRemoval(_ worktree: Worktree, repo: Repo, mergedHead: String?, evenIfUnmerged: Bool) async throws -> RemovalResult {
        var deleted: Bool
        if evenIfUnmerged, worktree.branch != repo.defaultBranch {
            try await git.deleteBranchEvenIfUnmerged(worktree.branch, in: repo.url)
            deleted = true
        } else {
            deleted = try await git.deleteMergedBranch(worktree.branch, in: repo.url)
        }
        if !deleted, let mergedHead {
            deleted = try await git.deleteBranch(worktree.branch, ifAt: mergedHead, in: repo.url)
        }
        var record = worktree
        record.status = .removed
        try database.update(record)
        return RemovalResult(branchDeleted: deleted)
    }

    /// Whether `worktree` still brings along what the repo had when it was trusted.
    public func trustState(of worktree: Worktree, repo: Repo) -> TrustState {
        scanner.trustState(of: repo, at: worktree.url)
    }
}
