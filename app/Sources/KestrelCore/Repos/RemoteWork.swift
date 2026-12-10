import Foundation

// *Ophalen van GitHub* (PLAN, patch v0.10.1): open pull requests and pushed branches that have no worktree on this
// Mac become worktrees Kestrel follows, so work started elsewhere goes on here with its PR linked.

/// An open pull request as `gh pr list` reports it (NOTES, *Ophalen van GitHub*).
public struct RemotePullRequest: Hashable, Sendable, Identifiable, Decodable {
    public struct Author: Hashable, Sendable, Decodable {
        public var login: String
        public var name: String?

        public init(login: String, name: String? = nil) {
            self.login = login
            self.name = name
        }
    }

    public var number: Int
    public var title: String
    public var headRefName: String
    /// The branch it merges into; nil when gh did not say.
    public var baseRefName: String?
    public var author: Author?
    public var isDraft: Bool
    public var url: String
    /// From a fork: its branch is not on origin.
    public var isCrossRepository: Bool
    /// The last commit of its branch on GitHub.
    public var headRefOid: String?
    public var updatedAt: Date?

    public var id: Int { number }

    /// The fields Kestrel asks `gh pr list --json` for.
    static let fields = "number,title,headRefName,baseRefName,author,isDraft,url,isCrossRepository,headRefOid,updatedAt"

    public init(
        number: Int, title: String, headRefName: String, baseRefName: String? = nil, author: Author? = nil,
        isDraft: Bool = false, url: String = "", isCrossRepository: Bool = false, headRefOid: String? = nil,
        updatedAt: Date? = nil
    ) {
        self.number = number
        self.title = title
        self.headRefName = headRefName
        self.baseRefName = baseRefName
        self.author = author
        self.isDraft = isDraft
        self.url = url
        self.isCrossRepository = isCrossRepository
        self.headRefOid = headRefOid
        self.updatedAt = updatedAt
    }

    enum CodingKeys: String, CodingKey {
        case number, title, headRefName, baseRefName, author, isDraft, url, isCrossRepository, headRefOid, updatedAt
    }

    /// Only `number` and `headRefName` are needed; the rest falls back, so a changed gh does not break the list.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        number = try c.decode(Int.self, forKey: .number)
        headRefName = try c.decode(String.self, forKey: .headRefName)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        baseRefName = try? c.decode(String.self, forKey: .baseRefName)
        author = try? c.decode(Author.self, forKey: .author)
        isDraft = (try? c.decode(Bool.self, forKey: .isDraft)) ?? false
        url = (try? c.decode(String.self, forKey: .url)) ?? ""
        isCrossRepository = (try? c.decode(Bool.self, forKey: .isCrossRepository)) ?? false
        headRefOid = try? c.decode(String.self, forKey: .headRefOid)
        if let text = try? c.decode(String.self, forKey: .updatedAt) {
            updatedAt = ISO8601DateFormatter().date(from: text)
        }
    }

    /// The array `gh pr list --json` prints; entries it cannot read are skipped.
    static func decodeList(_ data: Data) throws -> [RemotePullRequest] {
        try JSONDecoder().decode([Lossy<RemotePullRequest>].self, from: data).compactMap(\.value)
    }
}

/// Decodes an element of an array, or nil when it does not fit.
private struct Lossy<Value: Decodable>: Decodable {
    var value: Value?
    init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
}

/// A branch on origin.
public struct RemoteBranch: Hashable, Sendable, Identifiable {
    /// Without `origin/`, e.g. `feat/login`.
    public var name: String
    public var commit: String
    /// The date of its last commit.
    public var date: Date?
    /// The first line of its last commit.
    public var subject: String

    public var id: String { name }

    public init(name: String, commit: String, date: Date? = nil, subject: String = "") {
        self.name = name
        self.commit = commit
        self.date = date
        self.subject = subject
    }
}

/// A pull request or branch in *Ophalen van GitHub*, with what fetching it would do.
public struct FetchableItem: Hashable, Sendable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case pullRequest(RemotePullRequest)
        case branch(RemoteBranch)
    }

    public enum State: Hashable, Sendable {
        /// Fetching makes a worktree.
        case available
        /// Kestrel has a worktree on this branch without this pull request: fetching links the PR to it.
        case link(worktreeId: Int64)
        /// Already a worktree in Kestrel, with this pull request.
        case inKestrel(worktreeId: Int64)
        /// Checked out in a folder that is not one of Kestrel's worktrees, e.g. the main checkout.
        case checkedOut(path: String)
        /// A pull request from a fork: its branch is not on origin.
        case fork
        /// The branch of the pull request is not on origin (anymore).
        case missing
    }

    public var kind: Kind
    public var state: State

    public init(kind: Kind, state: State) {
        self.kind = kind
        self.state = state
    }

    public var id: String {
        switch kind {
        case .pullRequest(let pr): "pr-\(pr.number)"
        case .branch(let branch): "branch-\(branch.name)"
        }
    }

    /// The branch the worktree gets.
    public var branch: String {
        switch kind {
        case .pullRequest(let pr): pr.headRefName
        case .branch(let branch): branch.name
        }
    }

    public var pullRequest: RemotePullRequest? {
        if case .pullRequest(let pr) = kind { pr } else { nil }
    }

    public var canFetch: Bool {
        switch state {
        case .available, .link: true
        default: false
        }
    }

    /// Why it cannot be fetched, or what fetching does when that is not a new worktree.
    public var note: String? {
        switch state {
        case .available: nil
        case .link: localized("Koppelt de PR aan de worktree die Kestrel al heeft")
        case .inKestrel: localized("Al in Kestrel")
        case .checkedOut(let path): localized("Uitgecheckt in \(PathFormatting.abbreviate(path))")
        case .fork: localized("Uit een fork; die branch staat niet op origin")
        case .missing: localized("De branch staat niet (meer) op origin")
        }
    }
}

/// What *Ophalen van GitHub* shows for a repo.
public struct RemoteWorkList: Sendable {
    public var pullRequests: [FetchableItem]
    /// Branches on origin without a worktree here, an open pull request, or a merge into the default branch.
    public var branches: [FetchableItem]
    /// The pull requests could not be listed (no gh, not logged in, not a GitHub repo); the branches still are.
    public var pullRequestError: String?
    /// `git fetch` failed; the lists are from the last fetched state.
    public var fetchWarning: String?

    public init(pullRequests: [FetchableItem] = [], branches: [FetchableItem] = [], pullRequestError: String? = nil, fetchWarning: String? = nil) {
        self.pullRequests = pullRequests
        self.branches = branches
        self.pullRequestError = pullRequestError
        self.fetchWarning = fetchWarning
    }
}

/// What fetching one item did.
public struct FetchOutcome: Sendable {
    public var item: FetchableItem
    /// The new or linked worktree; nil when it failed.
    public var worktree: Worktree?
    /// True when a worktree was made (it may still need its setup script); false when a PR was linked.
    public var created: Bool
    public var error: String?
    /// Something to know, e.g. that the local branch differs from origin.
    public var note: String?
}

/// Lists open pull requests and branches on origin, and makes worktrees of them (PLAN, patch v0.10.1).
public struct RemoteWorkService: Sendable {
    public let database: AppDatabase
    public let git: GitService
    /// Nil without gh: then only branches.
    public let gh: GhService?
    public let worktrees: WorktreeService

    public init(database: AppDatabase, git: GitService, gh: GhService?, worktrees: WorktreeService? = nil) {
        self.database = database
        self.git = git
        self.gh = gh
        self.worktrees = worktrees ?? WorktreeService(database: database, git: git)
    }

    /// Fetches origin (unless `fetch` is false), then lists the open pull requests and the branches without a
    /// worktree. Throws only when git cannot read the repo.
    public func list(repo: Repo, fetch: Bool = true) async throws -> RemoteWorkList {
        var result = RemoteWorkList()
        if fetch, repo.remote != nil {
            do {
                try await git.fetch(repo.url)
            } catch {
                result.fetchWarning = localized("Ophalen van origin is mislukt; dit is de laatst opgehaalde stand. (\(String(describing: error)))")
            }
        }
        let records = try repo.id.map { try database.worktrees(repoId: $0) } ?? []
        let checkedOut = try await git.listWorktrees(repo.url)
        let remote = try await git.remoteBranches(repo.url)
        let remoteNames = Set(remote.map(\.name))

        var open: [RemotePullRequest] = []
        var mergedHeads: [String: Set<String>] = [:]
        if let gh {
            do {
                open = try await gh.listPullRequests(in: repo.url, state: "open")
            } catch {
                result.pullRequestError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            }
            if result.pullRequestError == nil, let merged = try? await gh.listPullRequests(in: repo.url, state: "merged") {
                for pr in merged { if let oid = pr.headRefOid { mergedHeads[pr.headRefName, default: []].insert(oid) } }
            }
        } else {
            result.pullRequestError = localized("gh is niet gevonden, dus Kestrel ziet geen pull requests. Installeer het met `brew install gh`.")
        }

        func checkedOutPath(_ branch: String) -> String? {
            checkedOut.first { $0.branch == branch }?.path
        }

        result.pullRequests = open.map { pr in
            let state: FetchableItem.State
            if pr.isCrossRepository {
                state = .fork
            } else if let record = records.first(where: { $0.branch == pr.headRefName }), let id = record.id {
                state = record.prNumber == pr.number && record.status == .prOpen ? .inKestrel(worktreeId: id) : .link(worktreeId: id)
            } else if let path = checkedOutPath(pr.headRefName) {
                state = .checkedOut(path: path)
            } else if !remoteNames.contains(pr.headRefName) {
                state = .missing
            } else {
                state = .available
            }
            return FetchableItem(kind: .pullRequest(pr), state: state)
        }

        // Branches: not yet in the default branch, no open PR of their own (those are listed above), no worktree
        // here, and not the head of a pull request that was squash-merged.
        let compareRef = "origin/\(repo.defaultBranch)"
        let unmerged = try await git.refExists(compareRef, in: repo.url)
            ? try await git.remoteBranches(repo.url, notMergedInto: compareRef)
            : remote
        let openHeads = Set(open.filter { !$0.isCrossRepository }.map(\.headRefName))
        let kestrelBranches = Set(records.map(\.branch))
        result.branches = unmerged
            .filter { branch in
                branch.name != repo.defaultBranch && !openHeads.contains(branch.name) && !kestrelBranches.contains(branch.name)
                    && checkedOutPath(branch.name) == nil && !(mergedHeads[branch.name]?.contains(branch.commit) ?? false)
            }
            .map { FetchableItem(kind: .branch($0), state: .available) }
        return result
    }

    /// Makes a worktree in `areaId` for each item that can be fetched, or links a pull request to the worktree
    /// Kestrel already has. A pull request's number goes on the worktree (status *PR open*), so CI, merging and
    /// cleaning up after the merge work as for Kestrel's own. Expects `list` to have fetched just before. The setup
    /// script still has to run (`WorktreeService.runSetup`).
    public func fetch(_ items: [FetchableItem], repo: Repo, areaId: Int64?) async -> [FetchOutcome] {
        var outcomes: [FetchOutcome] = []
        for item in items where item.canFetch {
            do {
                outcomes.append(try await fetch(item, repo: repo, areaId: areaId))
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
                outcomes.append(FetchOutcome(item: item, worktree: nil, created: false, error: message, note: nil))
            }
        }
        return outcomes
    }

    private func fetch(_ item: FetchableItem, repo: Repo, areaId: Int64?) async throws -> FetchOutcome {
        let pr = item.pullRequest
        let base = try await baseRef(for: pr, repo: repo)
        if case .link(let worktreeId) = item.state, let pr {
            guard var record = try database.worktree(id: worktreeId) else {
                throw GhError(message: localized("De worktree van \(item.branch) bestaat niet meer in Kestrel."))
            }
            record.prNumber = pr.number
            record.prUrl = pr.url.isEmpty ? record.prUrl : pr.url
            record.status = .prOpen
            if let base { record.baseBranch = base }
            try database.update(record)
            return FetchOutcome(item: item, worktree: record, created: false, error: nil, note: nil)
        }

        let note = try await prepareLocalBranch(item.branch, repo: repo)
        let created = try await worktrees.create(repo: repo, branch: item.branch, fetch: false, areaId: areaId)
        var record = created.worktree
        if let pr {
            record.prNumber = pr.number
            record.prUrl = pr.url.isEmpty ? nil : pr.url
            record.status = .prOpen
        }
        if let base { record.baseBranch = base }
        if record != created.worktree { try database.update(record) }
        return FetchOutcome(item: item, worktree: record, created: true, error: nil, note: note)
    }

    /// `origin/<base>` of a pull request into another branch than the default one (a PR on a PR), so status, diff
    /// and *Bijwerken met main* use the branch it merges into. Nil keeps the default.
    private func baseRef(for pr: RemotePullRequest?, repo: Repo) async throws -> String? {
        guard let base = pr?.baseRefName, !base.isEmpty, base != repo.defaultBranch else { return nil }
        let ref = "origin/\(base)"
        return try await git.refExists(ref, in: repo.url) ? ref : nil
    }

    /// A local branch of the same name that is behind origin is moved up to it, so the worktree starts where the
    /// work is. One with commits of its own is left alone (nothing is lost); the note says so.
    private func prepareLocalBranch(_ branch: String, repo: Repo) async throws -> String? {
        guard try await git.branchExists(branch, in: repo.url) else { return nil }
        let remoteRef = "origin/\(branch)"
        guard let remote = try await git.commit(remoteRef, in: repo.url),
              let local = try await git.commit("refs/heads/\(branch)", in: repo.url), remote != local else { return nil }
        if try await git.isAncestor(local, of: remote, in: repo.url) {
            try await git.fastForwardBranch(branch, from: local, to: remote, in: repo.url)
            return nil
        }
        if try await git.isAncestor(remote, of: local, in: repo.url) {
            return localized("De lokale branch \(branch) heeft commits die nog niet op origin staan; de worktree begint daar.")
        }
        return localized("De lokale branch \(branch) wijkt af van origin; de worktree begint bij de lokale. Haal origin binnen met git pull in de terminal.")
    }
}

extension GitService {
    /// The branches on origin (without `origin/` and `HEAD`), newest commit first; with `notMergedInto` only those
    /// whose last commit is not in that ref yet.
    public func remoteBranches(_ repo: URL, notMergedInto ref: String? = nil) async throws -> [RemoteBranch] {
        var args = ["for-each-ref", "--sort=-committerdate",
                    "--format=%(refname)%00%(objectname)%00%(committerdate:iso-strict)%00%(subject)"]
        if let ref { args.append("--no-merged=\(ref)") }
        args.append("refs/remotes/origin/")
        let out = try await checked(args, in: repo)
        return Self.parseRemoteBranches(out)
    }

    static func parseRemoteBranches(_ text: String) -> [RemoteBranch] {
        let prefix = "refs/remotes/origin/"
        let dates = ISO8601DateFormatter()
        return text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 2, fields[0].hasPrefix(prefix) else { return nil }
            let name = String(fields[0].dropFirst(prefix.count))
            guard !name.isEmpty, name != "HEAD" else { return nil }
            return RemoteBranch(
                name: name, commit: fields[1], date: fields.count > 2 ? dates.date(from: fields[2]) : nil,
                subject: fields.count > 3 ? fields[3] : "")
        }
    }

    /// Moves a local branch that is not checked out from `old` to `new`; git refuses when it moved in between.
    public func fastForwardBranch(_ branch: String, from old: String, to new: String, in repo: URL) async throws {
        try await checked(["update-ref", "refs/heads/\(branch)", new, old], in: repo)
    }
}

extension GhService {
    /// Pull requests of the repository the checkout at `repo` belongs to, newest first: `open` or `merged`.
    public func listPullRequests(in repo: URL, state: String = "open", limit: Int = 100) async throws -> [RemotePullRequest] {
        let fields = state == "open" ? RemotePullRequest.fields : "number,headRefName,headRefOid"
        let result = try await run(
            ["pr", "list", "--state", state, "--limit", String(limit), "--json", fields], in: repo, timeout: .seconds(60))
        guard result.succeeded else {
            throw GhError(message: PullRequestService.firstLine(result.stderr) ?? localized("gh pr list is mislukt."))
        }
        return try RemotePullRequest.decodeList(Data(result.stdout.utf8))
    }
}
