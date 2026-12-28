import Foundation

public enum WorktreeError: Error, LocalizedError, Equatable {
    case invalidBranchName(String)
    case branchCheckedOut(String, path: String)
    case folderExists(String)
    case uncommittedChanges(Int)
    case unknownBase(String)
    /// The folder is no worktree any more (a removal that failed halfway) and still holds this many files.
    case leftoverFiles(Int, path: String)
    /// What is left of the folder could not be deleted.
    case folderNotDeleted(String, reason: String)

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
        case .leftoverFiles(let count, let path):
            count == 1
                ? localized("In \(PathFormatting.abbreviate(path)) staat nog 1 bestand, maar git kent die map niet meer als worktree. Kestrel gooit het niet vanzelf weg: dat doet Verwijderen… na een tweede bevestiging.")
                : localized("In \(PathFormatting.abbreviate(path)) staan nog \(count) bestanden, maar git kent die map niet meer als worktree. Kestrel gooit ze niet vanzelf weg: dat doet Verwijderen… na een tweede bevestiging.")
        case .folderNotDeleted(let path, let reason):
            localized("\(PathFormatting.abbreviate(path)) kon niet helemaal worden verwijderd: \(reason)")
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
    /// Clean, and its pull request is merged or its commits are in the default branch: *Opruimen* loses nothing.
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
    /// False when git kept the branch: it is not merged, it is the default branch, or git could not delete it.
    public var branchDeleted: Bool
    /// What git said when it could not delete a branch that had to go, e.g. one that is checked out elsewhere.
    public var branchError: String?

    public init(branchDeleted: Bool, branchError: String? = nil) {
        self.branchDeleted = branchDeleted
        self.branchError = branchError
    }
}

/// What is at the path of a worktree.
public enum WorktreeFolder: Sendable, Equatable {
    /// Nothing: the folder is gone.
    case missing
    /// A worktree git knows.
    case worktree
    /// A folder git no longer has as a worktree, with this many files in it: what a removal left that failed halfway
    /// (a process still wrote into it, or a file would not go).
    case leftover(files: Int)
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
    /// the first time. It is never shown as a worktree, and has no port until *Project draaien* starts there.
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
            if let status, status.isClean {
                if worktree.status == .merged {
                    // GitHub merged its pull request. After a squash merge its commits never reach the base, and
                    // they stay ahead: the folder can go all the same, and the branch only as far as it is merged.
                    canCleanUp = true
                } else if status.ahead == 0, let base = worktree.baseCommit, let head = try? await git.headCommit(worktree.url) {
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

    /// What is at the path of `worktree`: its worktree, nothing, or a folder git no longer knows.
    public func folder(of worktree: Worktree, repo: Repo) async throws -> WorktreeFolder {
        guard FileManager.default.fileExists(atPath: worktree.path) else { return .missing }
        if try await git.isWorktree(worktree.url, of: repo.url) { return .worktree }
        return .leftover(files: Self.leftoverFiles(in: worktree.url))
    }

    /// Throws when removing `worktree` would throw work away that nobody confirmed: uncommitted changes, or files in
    /// a folder git no longer knows, where it cannot tell what they are.
    public func requireNothingToLose(_ worktree: Worktree, repo: Repo) async throws {
        switch try await folder(of: worktree, repo: repo) {
        case .missing:
            break
        case .worktree:
            let status = try await git.status(worktree.url, compareRef: nil)
            guard status.isClean else { throw WorktreeError.uncommittedChanges(status.changedFiles) }
        case .leftover(let files):
            guard files == 0 else { throw WorktreeError.leftoverFiles(files, path: worktree.path) }
        }
    }

    /// Removes the worktree folder (never with uncommitted changes) and deletes its branch when it is merged.
    /// `mergedHead`: the head commit of the pull request GitHub merged; with it a squash-merged branch can go too.
    /// `evenIfUnmerged`: *Verwijderen*, after the user confirmed; the branch goes as well, merged or not, except the
    /// repo's default branch.
    @discardableResult
    public func remove(
        _ worktree: Worktree, repo: Repo, mergedHead: String? = nil, evenIfUnmerged: Bool = false
    ) async throws -> RemovalResult {
        guard !isRepoFolder(worktree, of: repo) else { return RemovalResult(branchDeleted: false) }
        try await removeFolder(of: worktree, repo: repo, discardingChanges: false)
        return try await finishRemoval(worktree, repo: repo, mergedHead: mergedHead, evenIfUnmerged: evenIfUnmerged)
    }

    /// Removes the worktree folder with its uncommitted changes, after the user confirmed it: *Toch weggooien* in
    /// Opruimen, where the branch only goes when it is merged so no commit is lost, and the second confirmation of
    /// *Verwijderen…* of an agent (`evenIfUnmerged`), where the branch goes as well, except the repo's default branch.
    @discardableResult
    public func removeDiscardingChanges(
        _ worktree: Worktree, repo: Repo, mergedHead: String? = nil, evenIfUnmerged: Bool = false
    ) async throws -> RemovalResult {
        guard !isRepoFolder(worktree, of: repo) else { return RemovalResult(branchDeleted: false) }
        try await removeFolder(of: worktree, repo: repo, discardingChanges: true)
        return try await finishRemoval(worktree, repo: repo, mergedHead: mergedHead, evenIfUnmerged: evenIfUnmerged)
    }

    /// The repo's own folder is the project chat's place (status `checkout`), never a worktree to remove.
    private func isRepoFolder(_ worktree: Worktree, of repo: Repo) -> Bool {
        worktree.isCheckout || worktree.url.resolvingSymlinksInPath().path == repo.url.resolvingSymlinksInPath().path
    }

    /// Takes the folder away, whatever state an earlier attempt left it in. Without `discardingChanges` nothing goes
    /// that is not committed: not from a worktree, and not from a folder git no longer knows.
    private func removeFolder(of worktree: Worktree, repo: Repo, discardingChanges: Bool) async throws {
        switch try await folder(of: worktree, repo: repo) {
        case .missing:
            try await git.pruneWorktrees(repo.url)
        case .worktree:
            if !discardingChanges {
                let status = try await git.status(worktree.url, compareRef: nil)
                guard status.isClean else { throw WorktreeError.uncommittedChanges(status.changedFiles) }
            }
            do {
                try await gitRemove(worktree, repo: repo, force: discardingChanges)
            } catch {
                guard !discardingChanges, (try? await git.isWorktree(worktree.url, of: repo.url)) == true else { throw error }
                // Something was written since the check above.
                if let status = try? await git.status(worktree.url, compareRef: nil), !status.isClean {
                    throw WorktreeError.uncommittedChanges(status.changedFiles)
                }
                // Git refuses a worktree with submodules without --force, however clean it is. With nothing modified
                // or untracked, submodules included, forcing loses nothing.
                guard (try? await git.hasNothingUncommitted(worktree.url)) == true else { throw error }
                try await gitRemove(worktree, repo: repo, force: true)
            }
        case .leftover(let files):
            guard discardingChanges || files == 0 else { throw WorktreeError.leftoverFiles(files, path: worktree.path) }
            try await deleteLeftover(worktree.url)
        }
    }

    /// `git worktree remove`, and the rest of the folder when git could not finish. Git checks that the worktree is
    /// clean, lets go of it and only then deletes the folder; it stops at the first file that will not go (one a
    /// process is still writing, a read-only folder). What is left then is what git meant to delete.
    private func gitRemove(_ worktree: Worktree, repo: Repo, force: Bool) async throws {
        do {
            if force {
                try await git.forceRemoveWorktree(repo: repo.url, path: worktree.url)
            } else {
                try await git.removeWorktree(repo: repo.url, path: worktree.url)
            }
        } catch {
            guard FileManager.default.fileExists(atPath: worktree.path),
                  (try? await git.isWorktree(worktree.url, of: repo.url)) == false else { throw error }
            try await deleteLeftover(worktree.url)
        }
    }

    /// Deletes what is left of a worktree's folder once git has let go of it. A few tries: a process that is still
    /// stopping may write into it, and a folder that is read-only (a Go module cache) is made writable first.
    func deleteLeftover(_ folder: URL) async throws {
        let files = FileManager.default
        var failure: Error?
        for attempt in 0..<5 {
            guard files.fileExists(atPath: folder.path) else { return }
            if attempt > 0 {
                try? await Task.sleep(for: .milliseconds(250))
                Self.makeWritable(folder)
            }
            do {
                try files.removeItem(at: folder)
                return
            } catch {
                failure = error
            }
        }
        guard files.fileExists(atPath: folder.path) else { return }
        throw WorktreeError.folderNotDeleted(folder.path, reason: failure?.localizedDescription ?? "")
    }

    /// The files in a folder that is no worktree any more: everything but the `.git` file that pointed to the
    /// repo, and `.DS_Store`. A folder that cannot be read counts as one, so it is never taken for empty.
    static func leftoverFiles(in folder: URL) -> Int {
        var count = 0
        let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: [],
            errorHandler: { _, _ in
                count += 1
                return true
            })
        while let url = walker?.nextObject() as? URL {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { continue }
            let name = url.lastPathComponent
            if name == ".DS_Store" || (name == ".git" && walker?.level == 1) { continue }
            count += 1
        }
        return count
    }

    /// Gives the owner write access to every folder under `folder`, so its contents can be deleted. Follows no links.
    private static func makeWritable(_ folder: URL) {
        let files = FileManager.default
        guard let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return }
        if let mode = (try? files.attributesOfItem(atPath: folder.path))?[.posixPermissions] as? NSNumber,
           mode.intValue & 0o700 != 0o700 {
            try? files.setAttributes([.posixPermissions: mode.intValue | 0o700], ofItemAtPath: folder.path)
        }
        for child in (try? files.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? [] {
            makeWritable(child)
        }
    }

    /// Once the folder is gone: deletes the branch as asked and marks the worktree removed. That mark does not wait
    /// for the branch: with its folder gone the worktree is gone, also when git keeps the branch (it is checked out
    /// somewhere else, say). The result says so.
    private func finishRemoval(_ worktree: Worktree, repo: Repo, mergedHead: String?, evenIfUnmerged: Bool) async throws -> RemovalResult {
        var deleted = false
        var failure: String?
        if evenIfUnmerged, worktree.branch != repo.defaultBranch {
            do {
                try await git.deleteBranchEvenIfUnmerged(worktree.branch, in: repo.url)
                deleted = true
            } catch {
                failure = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            }
        } else {
            deleted = (try? await git.deleteMergedBranch(worktree.branch, in: repo.url)) ?? false
        }
        if !deleted, failure == nil, let mergedHead {
            deleted = (try? await git.deleteBranch(worktree.branch, ifAt: mergedHead, in: repo.url)) ?? false
        }
        var record = (worktree.id.flatMap { try? database.worktree(id: $0) }) ?? worktree
        record.status = .removed
        try database.update(record)
        return RemovalResult(branchDeleted: deleted, branchError: failure)
    }

    /// Whether `worktree` still brings along what the repo had when it was trusted.
    public func trustState(of worktree: Worktree, repo: Repo) -> TrustState {
        scanner.trustState(of: repo, at: worktree.url)
    }
}
