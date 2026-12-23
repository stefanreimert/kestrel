import Foundation

public enum RepoError: Error, LocalizedError, Equatable {
    case notARepository(String)
    case alreadyLinked(String)
    case folderExists(String)
    /// The repo still has agents with a worktree, so it cannot leave Kestrel yet.
    case hasAgents(Int)
    /// The project's repos still have agents with a worktree, so the project cannot go yet.
    case projectHasAgents(Int)

    public var errorDescription: String? {
        switch self {
        case .notARepository(let path): localized("\(PathFormatting.abbreviate(path)) is geen git-repo.")
        case .alreadyLinked(let name): localized("Deze repo is al gekoppeld als \(name).")
        case .folderExists(let path): localized("\(PathFormatting.abbreviate(path)) bestaat al.")
        case .hasAgents(1): localized("Kan pas als de agent van deze repo is opgeruimd of verwijderd.")
        case .hasAgents(let count): localized("Kan pas als de \(count) agents van deze repo zijn opgeruimd of verwijderd.")
        case .projectHasAgents(1): localized("Kan pas als de agent van dit project is opgeruimd of verwijderd.")
        case .projectHasAgents(let count): localized("Kan pas als de \(count) agents van dit project zijn opgeruimd of verwijderd.")
        }
    }
}

/// What removing a repo from Kestrel means (spec, Besluiten, *Repo uit Kestrel verwijderen*). The folder and its
/// branches stay; Kestrel forgets the repo with its worktree records and sessions.
public struct RepoRemovalCheck: Equatable, Sendable {
    /// Worktrees that are still there (not cleaned up). While there are any, the repo stays.
    public var openWorktrees: Int
    /// Agents of the repo whose worktree is already gone: their conversations and costs go with the repo.
    public var pastAgents: Int
    /// The project that goes too, because this is its last repo.
    public var projectThatGoes: String?

    public var canRemove: Bool { openWorktrees == 0 }

    /// Why it cannot be done yet; nil when it can.
    public var blocker: String? {
        canRemove ? nil : RepoError.hasAgents(openWorktrees).errorDescription
    }

    /// The message of the confirmation.
    public func confirmation(for repo: Repo) -> String {
        var parts = [localized("Kestrel vergeet de repo. De map \(PathFormatting.abbreviate(repo.path)) en zijn branches blijven staan. Met Repo toevoegen… zet je hem later terug.")]
        if let past = Self.pastAgentsLine(pastAgents) { parts.append(past) }
        if let projectThatGoes {
            parts.append(localized("Het project \(projectThatGoes) verdwijnt ook, want het heeft dan geen repo meer."))
        }
        return parts.joined(separator: " ")
    }

    /// "De gesprekken en kosten van 3 eerdere agents verdwijnen ook uit Gebruik."; nil for none.
    static func pastAgentsLine(_ count: Int) -> String? {
        switch count {
        case ...0: nil
        case 1: localized("Het gesprek en de kosten van 1 eerdere agent verdwijnen ook uit Gebruik.")
        default: localized("De gesprekken en kosten van \(count) eerdere agents verdwijnen ook uit Gebruik.")
        }
    }
}

/// What removing a project from Kestrel means: its repos go too, as with *Uit Kestrel verwijderen…* for each of
/// them (spec, Besluiten, *Project verwijderen*). Folders and branches stay.
public struct ProjectRemovalCheck: Equatable, Sendable {
    public var repoNames: [String]
    /// Worktrees of its repos that are still there. While there are any, the project stays.
    public var openWorktrees: Int
    /// Agents whose worktree is already gone: their conversations and costs go with the repos.
    public var pastAgents: Int

    public var canRemove: Bool { openWorktrees == 0 }

    /// Why it cannot be done yet; nil when it can.
    public var blocker: String? {
        canRemove ? nil : RepoError.projectHasAgents(openWorktrees).errorDescription
    }

    /// The message of the confirmation.
    public var confirmation: String {
        var parts: [String]
        switch repoNames.count {
        case 0: parts = [localized("Er zitten geen repo's in dit project.")]
        case 1: parts = [localized("Kestrel vergeet ook de repo \(repoNames[0]). De map en zijn branches blijven staan.")]
        default:
            let names = repoNames.joined(separator: ", ")
            parts = [localized("Kestrel vergeet ook de repo's \(names). De mappen en hun branches blijven staan.")]
        }
        if let past = RepoRemovalCheck.pastAgentsLine(pastAgents) { parts.append(past) }
        return parts.joined(separator: " ")
    }
}

/// What Kestrel found in a folder the user wants to link.
public struct RepoInspection: Sendable {
    public var root: URL
    public var remote: String?
    public var defaultBranch: String
    public var status: GitStatus
    public var trust: TrustReport

    public var name: String { root.lastPathComponent }
}

/// Linking repos and changing their trust.
public struct RepoService: Sendable {
    public let database: AppDatabase
    public let git: GitService
    public var scanner = TrustScanner()
    public var now: @Sendable () -> Date = { Date() }

    public init(database: AppDatabase, git: GitService) {
        self.database = database
        self.git = git
    }

    /// Checks that `folder` is (inside) a git repo and reads what linking needs.
    public func inspect(_ folder: URL) async throws -> RepoInspection {
        let root: URL
        do {
            root = try await git.repoRoot(of: folder)
        } catch {
            throw RepoError.notARepository(folder.path)
        }
        let remote = try await git.remoteURL(root)
        let branch = try await git.defaultBranch(root)
        let status = try await git.status(root, compareRef: nil)
        return RepoInspection(root: root, remote: remote, defaultBranch: branch, status: status, trust: scanner.scan(root))
    }

    /// An unsaved repo with Kestrel's defaults, for the user to adjust before linking.
    public func draft(for inspection: RepoInspection) throws -> Repo {
        let settings = try database.settings()
        let existing = try database.repos()
        let base = settings.worktreeBaseDir.hasSuffix("/") ? String(settings.worktreeBaseDir.dropLast()) : settings.worktreeBaseDir
        var folder = inspection.name
        var counter = 2
        let usedRoots = Set(existing.map { PathFormatting.expand($0.worktreeRoot) })
        while usedRoots.contains(PathFormatting.expand("\(base)/\(folder)")) {
            folder = "\(inspection.name)-\(counter)"
            counter += 1
        }
        let ports = PortAllocator.suggestRange(existing: existing.map(\.portRange))
        return Repo(
            name: inspection.name, path: inspection.root.path, remote: inspection.remote,
            defaultBranch: inspection.defaultBranch, worktreeRoot: "\(base)/\(folder)",
            portRangeStart: ports.lowerBound, portRangeEnd: ports.upperBound,
            defaultModel: settings.preferences.featureModel, createdAt: now())
    }

    /// Saves the repo. When `trusted`, records the trust moment and the fingerprint of its main checkout. The repo goes
    /// into `projectId`, or into a new project of its own.
    @discardableResult
    public func link(_ draft: Repo, trusted: Bool, projectId: Int64? = nil) throws -> Repo {
        if let other = try database.repos().first(where: { $0.path == draft.path }) {
            throw RepoError.alreadyLinked(other.name)
        }
        var repo = draft
        repo.id = nil
        repo.createdAt = now()
        repo.withdrawTrust()
        if trusted { repo.approve(scanner.fingerprint(repo.url), at: now()) }
        let saved = try database.insert(repo)
        guard let repoId = saved.id else { return saved }
        if let projectId {
            try database.addRepo(repoId, toProject: projectId)
        } else {
            let count = try database.projects().count
            try database.createProject(name: saved.name, color: .next(after: count), repoIds: [repoId], now: now())
        }
        return saved
    }

    /// Trusts the repo as it is in `folder` (the main checkout by default), next to the versions approved before, or
    /// revokes trust in all of them (Besluiten, *Vertrouwen opnieuw vragen*).
    @discardableResult
    public func setTrusted(_ repo: Repo, _ trusted: Bool, folder: URL? = nil) throws -> Repo {
        // As stored: `repo` may be older than the last approval or withdrawal.
        var copy = try repo.id.flatMap { try database.repo(id: $0) } ?? repo
        if trusted {
            copy.approve(scanner.fingerprint(folder ?? repo.url), at: now())
        } else {
            copy.withdrawTrust()
        }
        try database.update(copy)
        return copy
    }

    /// Whether the repo can leave Kestrel, and what goes with it.
    public func removalCheck(_ repo: Repo) throws -> RepoRemovalCheck {
        guard let id = repo.id else { return RepoRemovalCheck(openWorktrees: 0, pastAgents: 0) }
        let open = try database.worktrees(repoId: id).count
        let all = try database.worktreeCount(repoId: id)
        var goes: String?
        if let project = try database.project(repoId: id), let projectId = project.id,
           try database.repos(projectId: projectId).count == 1 {
            goes = project.name
        }
        return RepoRemovalCheck(openWorktrees: open, pastAgents: all - open, projectThatGoes: goes)
    }

    /// Removes the repo from Kestrel, with its worktree records and sessions, and its project when that is left
    /// without repos. Refuses while the repo has agents with a worktree. Leaves the folder alone.
    public func remove(_ repo: Repo) throws {
        guard let id = repo.id else { return }
        let check = try removalCheck(repo)
        guard check.canRemove else { throw RepoError.hasAgents(check.openWorktrees) }
        try database.deleteRepo(id: id)
    }

    /// Whether the project can leave Kestrel, with its repos.
    public func removalCheck(project: Project) throws -> ProjectRemovalCheck {
        guard let id = project.id else { return ProjectRemovalCheck(repoNames: [], openWorktrees: 0, pastAgents: 0) }
        var check = ProjectRemovalCheck(repoNames: [], openWorktrees: 0, pastAgents: 0)
        for repo in try database.repos(projectId: id) {
            let repoCheck = try removalCheck(repo)
            check.repoNames.append(repo.name)
            check.openWorktrees += repoCheck.openWorktrees
            check.pastAgents += repoCheck.pastAgents
        }
        return check
    }

    /// Removes the project and its repos from Kestrel, with their worktree records and sessions. Refuses while a
    /// repo has agents with a worktree. Leaves the folders alone.
    public func remove(project: Project) throws {
        guard let id = project.id else { return }
        let check = try removalCheck(project: project)
        guard check.canRemove else { throw RepoError.projectHasAgents(check.openWorktrees) }
        try database.deleteProjectAndRepos(id: id)
    }

    /// Where a clone of `nameWithOwner` would go inside `parent`.
    public static func cloneDestination(for nameWithOwner: String, in parent: URL) -> URL {
        var name = nameWithOwner
        if let last = name.split(whereSeparator: { $0 == "/" || $0 == ":" }).last { name = String(last) }
        if name.hasSuffix(".git") { name = String(name.dropLast(4)) }
        return parent.appendingPathComponent(name, isDirectory: true)
    }
}

public enum RemoteFormatting {
    /// `git@github.com:me/app.git` and `https://github.com/me/app.git` → `github.com/me/app`.
    public static func display(_ remote: String) -> String {
        var text = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://", "ssh://", "git://"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count))
        }
        if let at = text.firstIndex(of: "@"), !text[..<at].contains("/") {
            text = String(text[text.index(after: at)...])
        }
        if let colon = text.firstIndex(of: ":"), !text[..<colon].contains("/") {
            text.replaceSubrange(colon...colon, with: "/")
        }
        if text.hasSuffix(".git") { text = String(text.dropLast(4)) }
        return text
    }
}
