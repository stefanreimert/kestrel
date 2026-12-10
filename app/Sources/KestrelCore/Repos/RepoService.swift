import Foundation

public enum RepoError: Error, LocalizedError, Equatable {
    case notARepository(String)
    case alreadyLinked(String)
    case folderExists(String)

    public var errorDescription: String? {
        switch self {
        case .notARepository(let path): localized("\(PathFormatting.abbreviate(path)) is geen git-repo.")
        case .alreadyLinked(let name): localized("Deze repo is al gekoppeld als \(name).")
        case .folderExists(let path): localized("\(PathFormatting.abbreviate(path)) bestaat al.")
        }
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
    /// into `projectId`, or into a new project of its own with only *Meerdere onderdelen*.
    @discardableResult
    public func link(_ draft: Repo, trusted: Bool, projectId: Int64? = nil) throws -> Repo {
        if let other = try database.repos().first(where: { $0.path == draft.path }) {
            throw RepoError.alreadyLinked(other.name)
        }
        var repo = draft
        repo.id = nil
        repo.createdAt = now()
        if trusted {
            repo.trustedAt = now()
            repo.trustFingerprint = scanner.fingerprint(repo.url)
        } else {
            repo.trustedAt = nil
            repo.trustFingerprint = nil
        }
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

    /// Trusts the repo as it is in `folder` (the main checkout by default), or revokes trust.
    @discardableResult
    public func setTrusted(_ repo: Repo, _ trusted: Bool, folder: URL? = nil) throws -> Repo {
        var copy = repo
        if trusted {
            copy.trustedAt = now()
            copy.trustFingerprint = scanner.fingerprint(folder ?? repo.url)
        } else {
            copy.trustedAt = nil
            copy.trustFingerprint = nil
        }
        try database.update(copy)
        return copy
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
