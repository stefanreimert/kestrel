import Foundation
import Observation

/// Why the base branch cannot be merged into a worktree by Kestrel itself (SPEC, "Bijwerken met main").
public enum UpdateRefusal: Error, LocalizedError, Sendable, Equatable {
    /// A turn is running in the worktree.
    case busy
    case uncommittedChanges
    /// Merging would conflict in these files: that is for Claude (*Laat Claude oplossen*).
    case conflictPredicted([String])
    case worktreeMissing

    public var errorDescription: String? {
        switch self {
        case .busy: localized("Er loopt een beurt in deze worktree. Bijwerken kan als Claude klaar is.")
        case .uncommittedChanges: localized("De worktree heeft niet-gecommitte wijzigingen. Bijwerken kan pas als alles gecommit is.")
        case .conflictPredicted(let files):
            localized("Bijwerken zou botsen in \(files.joined(separator: ", ")). Laat Claude de conflicten oplossen.")
        case .worktreeMissing: localized("Deze worktree bestaat niet meer.")
        }
    }
}

/// What *Bijwerken met main* did.
public struct UpdateResult: Sendable, Equatable {
    public var outcome: MergeOutcome
    /// The ref that was merged in, such as `origin/main`.
    public var base: String
    /// Commits of the base branch that came in.
    public var commits: Int

    public init(outcome: MergeOutcome, base: String, commits: Int) {
        self.outcome = outcome
        self.base = base
        self.commits = commits
    }

    /// The line in the conversation.
    public var notice: String {
        switch outcome {
        case .merged where commits == 1: localized("Kestrel heeft \(base) in deze branch gemerged (1 commit).")
        case .merged: localized("Kestrel heeft \(base) in deze branch gemerged (\(commits) commits).")
        case .upToDate: localized("Deze branch had \(base) al.")
        case .conflicted(let files):
            localized("Bijwerken met \(base) botste toch in \(files.joined(separator: ", ")); de merge is afgebroken.")
        }
    }
}

/// The signals of every repo (PLAN, fase 5): scans with `SignalScanner`, fetches the base branch
/// every 5 minutes and after a merge, notifies once per new conflict, and merges the base branch into worktrees.
@MainActor @Observable
public final class SignalMonitor {
    public struct Configuration: Sendable {
        /// How often the base branch is fetched (PLAN, besluit J).
        public var fetchInterval: Duration = .seconds(5 * 60)
        /// Wait this long after a change before scanning, so a burst of changes is one scan.
        public var scanDelay: Duration = .seconds(2)

        public init() {}
    }

    /// The last scan per repo id.
    public private(set) var signals: [Int64: RepoSignals] = [:]
    public private(set) var scanning: Set<Int64> = []
    /// Worktrees being brought up to date.
    public private(set) var updating: Set<Int64> = []
    /// Why the last fetch of a repo failed (offline, no access); the scan then uses what was fetched before.
    public private(set) var fetchErrors: [Int64: String] = [:]
    public private(set) var fetchedAt: [Int64: Date] = [:]

    /// A conflict that was not there at the previous scan (not at the first scan after launch).
    @ObservationIgnored public var onNewConflict: (@MainActor (Repo, ConflictKey, RepoSignals) -> Void)?
    /// The base branch moved on since the previous scan (not at the first scan after launch): from, to.
    @ObservationIgnored public var onBaseMoved: (@MainActor (Repo, _ from: String, _ to: String, RepoSignals) -> Void)?
    /// Kestrel merged the base branch into a worktree by itself (automatic updating).
    @ObservationIgnored public var onAutoUpdated: (@MainActor (Worktree, UpdateResult) -> Void)?

    @ObservationIgnored public let configuration: Configuration
    private let database: AppDatabase
    private let git: GitService
    private let scanner: SignalScanner
    @ObservationIgnored private weak var sessions: SessionManager?
    @ObservationIgnored private var known: [Int64: Set<ConflictKey>] = [:]
    @ObservationIgnored private var knownBase: [Int64: String] = [:]
    @ObservationIgnored private var rescan: Set<Int64> = []
    @ObservationIgnored private var scheduled: [Int64: Task<Void, Never>] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?
    /// Base commit at the last automatic attempt per worktree, so a conflict is not tried again until the base moves.
    @ObservationIgnored private var autoAttempts: [Int64: String] = [:]

    public init(database: AppDatabase, git: GitService, sessions: SessionManager?, configuration: Configuration = Configuration()) {
        self.database = database
        self.git = git
        self.scanner = SignalScanner(git: git)
        self.sessions = sessions
        self.configuration = configuration
    }

    // MARK: Running

    /// Fetches and scans every repo now and then every `fetchInterval`.
    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshAll()
                guard let interval = self?.configuration.fetchInterval else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
        scheduled.values.forEach { $0.cancel() }
        scheduled = [:]
    }

    public func refreshAll() async {
        for repo in (try? database.repos()) ?? [] {
            guard let id = repo.id else { continue }
            await refresh(repoId: id)
        }
    }

    /// `git fetch origin <default>`, then a scan. A fetch touches no worktree.
    public func refresh(repoId: Int64) async {
        guard let repo = try? database.repo(id: repoId) else { return }
        if repo.remote != nil {
            do {
                try await git.fetch(repo.url, branch: repo.defaultBranch)
                fetchErrors[repoId] = nil
                fetchedAt[repoId] = Date()
            } catch {
                fetchErrors[repoId] = SignalScanner.message(error)
            }
        }
        await scan(repoId: repoId)
    }

    /// After a pull request was merged: fetch, then look at every worktree again.
    public func afterMerge(repoId: Int64) async {
        await refresh(repoId: repoId)
    }

    /// A scan shortly from now; more requests before then make no extra scans.
    public func scheduleScan(repoId: Int64) {
        guard scheduled[repoId] == nil else { return }
        scheduled[repoId] = Task { [weak self] in
            try? await Task.sleep(for: self?.configuration.scanDelay ?? .seconds(2))
            guard !Task.isCancelled, let self else { return }
            self.scheduled[repoId] = nil
            await self.scan(repoId: repoId)
        }
    }

    public func scheduleScan(worktreeId: Int64) {
        guard let repoId = try? database.worktree(id: worktreeId)?.repoId else { return }
        scheduleScan(repoId: repoId)
    }

    /// Scans the repo. At most one scan per repo at a time: a request during a scan makes one more afterwards.
    public func scan(repoId: Int64) async {
        guard !scanning.contains(repoId) else {
            rescan.insert(repoId)
            return
        }
        guard let repo = try? database.repo(id: repoId) else {
            signals[repoId] = nil
            return
        }
        scanning.insert(repoId)
        let worktrees = (try? database.worktrees(repoId: repoId)) ?? []
        let result = await scanner.scan(repo: repo, worktrees: worktrees)
        signals[repoId] = result
        scanning.remove(repoId)
        report(result, repo: repo)
        if repo.autoUpdate {
            await autoUpdate(result)
        }
        if rescan.remove(repoId) != nil {
            await scan(repoId: repoId)
        }
    }

    /// One notification per conflict that is new since the last scan (PLAN, besluit H). The first scan of a repo
    /// after launch only takes stock.
    private func report(_ result: RepoSignals, repo: Repo) {
        if let commit = result.baseCommit {
            if let before = knownBase[result.repoId], before != commit {
                onBaseMoved?(repo, before, commit, result)
            }
            knownBase[result.repoId] = commit
        }
        let keys = result.conflictKeys
        defer { known[result.repoId] = keys }
        guard let before = known[result.repoId] else { return }
        for key in keys.subtracting(before).sorted(by: { "\($0)" < "\($1)" }) {
            onNewConflict?(repo, key, result)
        }
    }

    // MARK: Updating

    /// Why Kestrel cannot update the worktree itself now, by the last scan; nil when it can (or the scan has
    /// not got there yet).
    public func blocker(worktreeId: Int64) -> UpdateRefusal? {
        if sessions?.isWorking(worktreeId: worktreeId) == true { return .busy }
        guard let repoId = try? database.worktree(id: worktreeId)?.repoId,
              let signals = signals[repoId]?.worktree(worktreeId) else { return nil }
        if signals.hasUncommittedChanges { return .uncommittedChanges }
        if !signals.baseConflicts.isEmpty { return .conflictPredicted(signals.baseConflicts) }
        return nil
    }

    /// Worktrees that are behind and that Kestrel can update itself (*Alles bijwerken*).
    public func updatable(repoId: Int64) -> [Int64] {
        (signals[repoId]?.worktrees ?? []).filter {
            $0.error == nil && $0.behind > 0 && blocker(worktreeId: $0.worktreeId) == nil
        }.map(\.worktreeId)
    }

    /// *Bijwerken met main*: `git merge <base>` in the worktree, only without a running turn, without uncommitted
    /// changes and when no conflict is predicted. Puts a line in the conversation and scans again.
    @discardableResult
    public func update(worktreeId: Int64) async throws -> UpdateResult {
        guard !updating.contains(worktreeId) else { throw UpdateRefusal.busy }
        guard let worktree = try database.worktree(id: worktreeId), worktree.status != .removed,
              FileManager.default.fileExists(atPath: worktree.path),
              let repo = try database.repo(id: worktree.repoId) else { throw UpdateRefusal.worktreeMissing }
        updating.insert(worktreeId)
        defer { updating.remove(worktreeId) }
        let result = try await merge(worktree, repo: repo)
        sessions?.addNotice(result.notice, worktreeId: worktreeId)
        scheduleScan(repoId: worktree.repoId)
        return result
    }

    /// *Alles bijwerken*: every worktree of the repo that can be updated without help. Returns what happened per
    /// worktree id; refusals and errors are in there too.
    public func updateAll(repoId: Int64) async -> [Int64: Result<UpdateResult, Error>] {
        var results: [Int64: Result<UpdateResult, Error>] = [:]
        for id in updatable(repoId: repoId) {
            do {
                results[id] = .success(try await update(worktreeId: id))
            } catch {
                results[id] = .failure(error)
            }
        }
        return results
    }

    private func merge(_ worktree: Worktree, repo: Repo) async throws -> UpdateResult {
        if sessions?.isWorking(worktreeId: worktree.id ?? -1) == true { throw UpdateRefusal.busy }
        if try await git.hasUncommittedChanges(worktree.url) { throw UpdateRefusal.uncommittedChanges }
        let base = await scanner.baseRef(for: repo)
        let prediction = try await git.mergeTree(base: base, branch: "HEAD", in: worktree.url)
        if case .conflicts(let files) = prediction { throw UpdateRefusal.conflictPredicted(files) }
        let commits = try await git.behind(branch: "HEAD", base: base, in: worktree.url)
        let outcome = try await git.merge(base, in: worktree.url)
        return UpdateResult(outcome: outcome, base: base, commits: commits)
    }

    /// Automatic updating (PLAN, besluit I): every worktree that is behind and can be updated without help.
    private func autoUpdate(_ result: RepoSignals) async {
        guard let repo = try? database.repo(id: result.repoId),
              let baseCommit = try? await git.commit(result.base, in: repo.url) else { return }
        for id in updatable(repoId: result.repoId) where autoAttempts[id] != baseCommit {
            autoAttempts[id] = baseCommit
            guard let worktree = try? database.worktree(id: id) else { continue }
            if let update = try? await update(worktreeId: id) {
                onAutoUpdated?(worktree, update)
            }
        }
    }

    // MARK: Claude

    /// The message for *Laat Claude oplossen*: merge the base branch, resolve the conflicts, run the tests.
    public static func resolveMessage(base: String, conflicts: [String], uncommitted: Bool) -> String {
        var parts: [String] = [localized("Werk deze branch bij met \(base).")]
        if uncommitted { parts.append(localized("Commit eerst je huidige werk.")) }
        if conflicts.isEmpty {
            parts.append(localized("Voer `git merge \(base)` uit."))
        } else {
            parts.append(localized("Voer `git merge \(base)` uit en los de conflicten op in: \(conflicts.joined(separator: ", "))."))
        }
        parts.append(localized("Draai daarna de tests en commit de merge als alles werkt."))
        return parts.joined(separator: " ")
    }

    /// *Laat Claude oplossen*: the message goes to the worktree's writing session, or a new session starts with it.
    /// Approvals apply as always. Returns the session.
    @discardableResult
    public func askClaudeToUpdate(worktreeId: Int64) throws -> Session? {
        guard let sessions, let worktree = try database.worktree(id: worktreeId),
              let repo = try database.repo(id: worktree.repoId) else { throw UpdateRefusal.worktreeMissing }
        let signals = signals[repo.id ?? -1]?.worktree(worktreeId)
        let base = self.signals[repo.id ?? -1]?.base ?? "origin/\(repo.defaultBranch)"
        let text = Self.resolveMessage(base: base, conflicts: signals?.baseConflicts ?? [],
                                       uncommitted: signals?.hasUncommittedChanges ?? false)
        if let writer = sessions.writer(worktreeId: worktreeId), let id = writer.id {
            sessions.send(text, to: id)
            return sessions.session(id)
        }
        // The model of a new agent (Instellingen › Agents); a repo has no model of its own (Besluiten, *Geen model per repo*).
        let model = ((try? database.settings()) ?? AppSettings()).preferences.featureModel
        return try sessions.startSession(worktreeId: worktreeId, prompt: text, model: model)
    }
}
