import Foundation
import Observation

/// Why Kestrel cannot bring a worktree up to date with the base branch itself (Besluiten, *Bijwerken met main* and
/// *Rebase*).
public enum UpdateRefusal: Error, LocalizedError, Sendable, Equatable {
    /// A turn is running in the worktree.
    case busy
    case uncommittedChanges
    /// Merging would conflict in these files: that is for Claude (*Laat Claude oplossen*).
    case conflictPredicted([String])
    case worktreeMissing
    /// A rebase would rewrite the commits these delegated agents split off from, before they were merged in.
    case agentsNotMerged([String])
    /// A delegated agent is merged into its main agent's branch, so it is never rebased.
    case delegatedAgent

    public var errorDescription: String? {
        switch self {
        case .busy: localized("Er loopt een beurt in deze worktree. Bijwerken kan als Claude klaar is.")
        case .uncommittedChanges: localized("De worktree heeft niet-gecommitte wijzigingen. Bijwerken kan pas als alles gecommit is.")
        case .conflictPredicted(let files):
            localized("Bijwerken zou botsen in \(files.joined(separator: ", ")). Laat Claude de conflicten oplossen.")
        case .worktreeMissing: localized("Deze worktree bestaat niet meer.")
        case .agentsNotMerged(let names):
            localized("Rebasen kan pas als \(names.joined(separator: ", ")) is samengevoegd: die agents gingen uit van de commits die een rebase herschrijft. Merge main, of voeg ze eerst samen.")
        case .delegatedAgent:
            localized("Een uitbestede agent wordt niet gerebaset: zijn hoofdagent voegt zijn commits samen. Merge main in plaats daarvan.")
        }
    }

    /// Only a rebase is refused; a merge can still go.
    public var onlyRebase: Bool {
        switch self {
        case .agentsNotMerged, .delegatedAgent: true
        default: false
        }
    }
}

/// What *Bijwerken met main* did.
public struct UpdateResult: Sendable, Equatable {
    public var outcome: MergeOutcome
    /// The ref that was merged in or rebased onto, such as `origin/main`.
    public var base: String
    /// Commits of the base branch that came in.
    public var commits: Int
    public var method: UpdateMethod

    public init(outcome: MergeOutcome, base: String, commits: Int, method: UpdateMethod = .merge) {
        self.outcome = outcome
        self.base = base
        self.commits = commits
        self.method = method
    }

    /// The line in *Wat er gebeurde*, or why nothing changed.
    public var notice: String {
        switch (outcome, method) {
        case (.merged, .merge) where commits == 1: localized("Kestrel heeft \(base) in deze branch gemerged (1 commit).")
        case (.merged, .merge): localized("Kestrel heeft \(base) in deze branch gemerged (\(commits) commits).")
        case (.merged, .rebase) where commits == 1: localized("Kestrel heeft deze branch op \(base) gerebaset (1 nieuwe commit).")
        case (.merged, .rebase): localized("Kestrel heeft deze branch op \(base) gerebaset (\(commits) nieuwe commits).")
        case (.upToDate, _): localized("Deze branch had \(base) al.")
        case (.conflicted(let files), .merge):
            localized("Bijwerken met \(base) botste toch in \(files.joined(separator: ", ")); de merge is afgebroken.")
        case (.conflicted(let files), .rebase):
            localized("Rebasen op \(base) botste onderweg in \(files.joined(separator: ", ")); de rebase is afgebroken.")
        }
    }
}

/// The signals of every repo (Besluiten, *Overzicht van worktrees*): scans with `SignalScanner`, fetches the base
/// branch every 5 minutes and
/// after a merge, and notifies once per new conflict. It brings a worktree up to date with the base branch only when
/// you choose it, by merge or rebase, now or after the running turn (Besluiten, *Bijwerken met main*).
@MainActor @Observable
public final class SignalMonitor {
    public struct Configuration: Sendable {
        /// How often the base branch is fetched (Besluiten, *Overzicht van worktrees*).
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
    /// Updates you chose while Claude was busy (*Na deze beurt*), per worktree id. Only in memory: after a restart you
    /// choose again.
    public private(set) var afterTurn: [Int64: UpdateMethod] = [:]
    /// Why the last fetch of a repo failed (offline, no access); the scan then uses what was fetched before.
    public private(set) var fetchErrors: [Int64: String] = [:]
    public private(set) var fetchedAt: [Int64: Date] = [:]

    /// A worktree that conflicts with the base branch and did not at the previous scan (not at the first scan after
    /// launch).
    @ObservationIgnored public var onNewConflict: (@MainActor (Repo, WorktreeSignals) -> Void)?
    /// What an update chosen with *Na deze beurt* did once the turn was over, or why it could not.
    @ObservationIgnored public var onUpdatedAfterTurn: (@MainActor (Worktree, Result<UpdateResult, Error>) -> Void)?

    @ObservationIgnored public let configuration: Configuration
    private let database: AppDatabase
    private let git: GitService
    private let scanner: SignalScanner
    @ObservationIgnored private weak var sessions: SessionManager?
    @ObservationIgnored private var known: [Int64: Set<Int64>] = [:]
    @ObservationIgnored private var rescan: Set<Int64> = []
    @ObservationIgnored private var scheduled: [Int64: Task<Void, Never>] = [:]
    @ObservationIgnored private var loop: Task<Void, Never>?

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
        if rescan.remove(repoId) != nil {
            await scan(repoId: repoId)
        }
    }

    /// One notification per conflict that is new since the last scan (Besluiten, *Conflicten alleen met main*). The
    /// first scan of a repo
    /// after launch only takes stock.
    private func report(_ result: RepoSignals, repo: Repo) {
        let conflicts = result.conflicts
        defer { known[result.repoId] = conflicts }
        guard let before = known[result.repoId] else { return }
        for worktree in result.worktrees where conflicts.contains(worktree.worktreeId) && !before.contains(worktree.worktreeId) {
            onNewConflict?(repo, worktree)
        }
    }

    // MARK: Updating

    /// How the repo of a worktree updates with main (a repo setting, standard merge); merge for a worktree that
    /// cannot be rebased.
    public func preferredMethod(worktreeId: Int64) -> UpdateMethod {
        guard let worktree = try? database.worktree(id: worktreeId),
              let repo = try? database.repo(id: worktree.repoId) else { return .merge }
        if repo.updateMethod == .rebase, rebaseBlocker(worktreeId: worktreeId) != nil { return .merge }
        return repo.updateMethod
    }

    /// Why Kestrel cannot update the worktree itself now with `method`, by the last scan; nil when it can (or the scan
    /// has not got there yet).
    public func blocker(worktreeId: Int64, method: UpdateMethod = .merge) -> UpdateRefusal? {
        if sessions?.isWorking(worktreeId: worktreeId) == true { return .busy }
        if method == .rebase, let refusal = rebaseBlocker(worktreeId: worktreeId) { return refusal }
        guard let repoId = try? database.worktree(id: worktreeId)?.repoId,
              let signals = signals[repoId]?.worktree(worktreeId) else { return nil }
        if signals.hasUncommittedChanges { return .uncommittedChanges }
        if !signals.baseConflicts.isEmpty { return .conflictPredicted(signals.baseConflicts) }
        return nil
    }

    /// Why the worktree's branch may not be rebased, whoever does it (Besluiten, *Rebase*): it is a delegated agent,
    /// or a main agent whose delegated agents split off from commits a rebase rewrites and are not merged in yet.
    public func rebaseBlocker(worktreeId: Int64) -> UpdateRefusal? {
        guard let worktree = try? database.worktree(id: worktreeId) else { return nil }
        if worktree.parentWorktreeId != nil { return .delegatedAgent }
        let open = ((try? database.worktrees(repoId: worktree.repoId)) ?? []).filter {
            $0.parentWorktreeId == worktreeId && $0.status != .removed && $0.mergedIntoParentAt == nil
        }
        guard !open.isEmpty else { return nil }
        return .agentsNotMerged(open.map { $0.name.isEmpty ? $0.branch : $0.name }.sorted())
    }

    /// Worktrees that are behind and that Kestrel can update itself, each the way its repo says (*Alles bijwerken*).
    public func updatable(repoId: Int64) -> [Int64] {
        (signals[repoId]?.worktrees ?? []).filter {
            $0.error == nil && $0.behind > 0
                && blocker(worktreeId: $0.worktreeId, method: preferredMethod(worktreeId: $0.worktreeId)) == nil
        }.map(\.worktreeId)
    }

    /// *Merge main* or *Rebase op main*: `git merge <base>` or `git rebase <base>` in the worktree, only without a
    /// running turn, without uncommitted changes and when no conflict is predicted; a rebase also not when
    /// `rebaseBlocker` says no. Writes a line in *Wat er gebeurde* (not in the conversation) and scans again.
    @discardableResult
    public func update(worktreeId: Int64, method: UpdateMethod = .merge) async throws -> UpdateResult {
        guard !updating.contains(worktreeId) else { throw UpdateRefusal.busy }
        guard let worktree = try database.worktree(id: worktreeId), worktree.status != .removed,
              FileManager.default.fileExists(atPath: worktree.path),
              let repo = try database.repo(id: worktree.repoId) else { throw UpdateRefusal.worktreeMissing }
        if method == .rebase, let refusal = rebaseBlocker(worktreeId: worktreeId) { throw refusal }
        updating.insert(worktreeId)
        defer { updating.remove(worktreeId) }
        let result = try await bringUpToDate(worktree, repo: repo, method: method)
        if result.outcome == .merged {
            // Told already, so it never goes to the agent: only *Wat er gebeurde* shows it.
            _ = try? database.insert(AgentEventRecord(worktreeId: worktreeId, kind: .mainChanged, text: result.notice,
                                                      deliveredAt: Date()))
        }
        scheduleScan(repoId: worktree.repoId)
        return result
    }

    /// *Alles bijwerken*: every worktree of the repo that can be updated without help, each the way its repo says.
    /// Returns what happened per worktree id; refusals and errors are in there too.
    public func updateAll(repoId: Int64) async -> [Int64: Result<UpdateResult, Error>] {
        var results: [Int64: Result<UpdateResult, Error>] = [:]
        for id in updatable(repoId: repoId) {
            do {
                results[id] = .success(try await update(worktreeId: id, method: preferredMethod(worktreeId: id)))
            } catch {
                results[id] = .failure(error)
            }
        }
        return results
    }

    private func bringUpToDate(_ worktree: Worktree, repo: Repo, method: UpdateMethod) async throws -> UpdateResult {
        if sessions?.isWorking(worktreeId: worktree.id ?? -1) == true { throw UpdateRefusal.busy }
        if try await git.hasUncommittedChanges(worktree.url) { throw UpdateRefusal.uncommittedChanges }
        let base = await scanner.baseRef(for: repo)
        let prediction = try await git.mergeTree(base: base, branch: "HEAD", in: worktree.url)
        if case .conflicts(let files) = prediction { throw UpdateRefusal.conflictPredicted(files) }
        let commits = try await git.behind(branch: "HEAD", base: base, in: worktree.url)
        let outcome = switch method {
        case .merge: try await git.merge(base, in: worktree.url)
        case .rebase: try await git.rebase(onto: base, in: worktree.url)
        }
        return UpdateResult(outcome: outcome, base: base, commits: commits, method: method)
    }

    // MARK: After the turn

    /// *Na deze beurt*: Kestrel updates the worktree with `method` once Claude's turn is over. At once when no turn
    /// runs any more.
    public func updateAfterTurn(worktreeId: Int64, method: UpdateMethod) {
        afterTurn[worktreeId] = method
        if sessions?.isWorking(worktreeId: worktreeId) != true {
            Task { await runAfterTurn(worktreeId: worktreeId) }
        }
    }

    /// *Niet na deze beurt*.
    public func cancelUpdateAfterTurn(worktreeId: Int64) {
        afterTurn[worktreeId] = nil
    }

    /// A turn in the worktree ended (`SessionManager.onTurnEnded`): the update chosen with *Na deze beurt* runs once
    /// the session is at rest. When the next turn has started by then, it waits for the end of that one.
    public func turnEnded(worktreeId: Int64) {
        guard afterTurn[worktreeId] != nil else { return }
        Task { [weak self] in
            try? await Task.sleep(for: self?.configuration.scanDelay ?? .seconds(2))
            await self?.runAfterTurn(worktreeId: worktreeId)
        }
    }

    func runAfterTurn(worktreeId: Int64) async {
        guard let method = afterTurn[worktreeId], sessions?.isWorking(worktreeId: worktreeId) != true,
              !updating.contains(worktreeId) else { return }
        afterTurn[worktreeId] = nil
        guard let worktree = try? database.worktree(id: worktreeId) else { return }
        do {
            onUpdatedAfterTurn?(worktree, .success(try await update(worktreeId: worktreeId, method: method)))
        } catch {
            onUpdatedAfterTurn?(worktree, .failure(error))
        }
    }

    // MARK: Claude

    /// The message for *Laat Claude bijwerken* or *Laat Claude oplossen*: merge or rebase the base branch, resolve the
    /// conflicts, run the tests.
    public static func resolveMessage(base: String, conflicts: [String], uncommitted: Bool,
                                      method: UpdateMethod = .merge) -> String {
        var parts: [String] = [method == .merge ? localized("Werk deze branch bij met \(base).")
            : localized("Werk deze branch bij met \(base) door te rebasen.")]
        if uncommitted { parts.append(localized("Commit eerst je huidige werk.")) }
        let command = method == .merge ? "git merge \(base)" : "git rebase \(base)"
        if conflicts.isEmpty {
            parts.append(localized("Voer `\(command)` uit."))
        } else {
            parts.append(localized("Voer `\(command)` uit en los de conflicten op in: \(conflicts.joined(separator: ", "))."))
        }
        switch method {
        case .merge: parts.append(localized("Draai daarna de tests en commit de merge als alles werkt."))
        case .rebase: parts.append(localized("Draai daarna de tests. Push de branch niet zelf: Kestrel pusht hem bij Commit en PR."))
        }
        return parts.joined(separator: " ")
    }

    /// *Laat Claude bijwerken* or *Laat Claude oplossen*: the message goes to the worktree's writing session, or a new
    /// session starts with it. Approvals apply as always. `method` nil: the way of the repo, merge when the branch
    /// may not be rebased. Returns the session.
    @discardableResult
    public func askClaudeToUpdate(worktreeId: Int64, method: UpdateMethod? = nil) throws -> Session? {
        guard let worktree = try database.worktree(id: worktreeId),
              let repo = try database.repo(id: worktree.repoId) else { throw UpdateRefusal.worktreeMissing }
        let method = method ?? preferredMethod(worktreeId: worktreeId)
        if method == .rebase, let refusal = rebaseBlocker(worktreeId: worktreeId) { throw refusal }
        guard let sessions else { return nil }
        let signals = signals[repo.id ?? -1]?.worktree(worktreeId)
        let base = self.signals[repo.id ?? -1]?.base ?? "origin/\(repo.defaultBranch)"
        let text = Self.resolveMessage(base: base, conflicts: signals?.baseConflicts ?? [],
                                       uncommitted: signals?.hasUncommittedChanges ?? false, method: method)
        if let writer = sessions.writer(worktreeId: worktreeId), let id = writer.id {
            sessions.send(text, to: id)
            return sessions.session(id)
        }
        // The model of a new agent (Instellingen › Agents); a repo has no model of its own (Besluiten, *Geen model per repo*).
        let model = ((try? database.settings()) ?? AppSettings()).preferences.featureModel
        return try sessions.startSession(worktreeId: worktreeId, prompt: text, model: model)
    }
}
