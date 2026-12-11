import Foundation

/// Wakes a main agent when something happens to him or his agents (spec, *Hoofdagent en uitbestede agents*, step 3):
/// a turn of one of his agents ends, an agent is on *Fout*, main moved on and touches their work, a conflict, red
/// CI, his pull request was merged. Every event is stored first (`AgentEventRecord`), so nothing is lost when the
/// app quits. Events close together become one message: it goes `delay` after the last one, and not while the
/// subscription limit is reached. *Wacht op jou* is for the user and is not passed on.
@MainActor
public final class AgentEvents {
    public struct Configuration: Sendable {
        /// Quiet time after the last event before the message goes.
        public var delay: Duration = .seconds(10)

        public init() {}
    }

    public let database: AppDatabase
    public let git: GitService
    public weak var sessions: SessionManager?
    public let configuration: Configuration
    private var deliveries: [Int64: Task<Void, Never>] = [:]

    public init(database: AppDatabase, git: GitService, sessions: SessionManager,
                configuration: Configuration = Configuration()) {
        self.database = database
        self.git = git
        self.sessions = sessions
        self.configuration = configuration
    }

    /// Schedules what was still waiting when the app quit. Call after the sessions are restored.
    public func start() {
        let waiting = Set(((try? database.undeliveredAgentEvents()) ?? []).map(\.worktreeId))
        for worktreeId in waiting { schedule(worktreeId, after: configuration.delay) }
    }

    // MARK: What happened

    /// A session's status changed (`SessionManager.onStatusChanged`): only delegated agents are passed on.
    public func sessionChanged(_ session: Session, previous: SessionStatus) {
        guard let agent = try? database.worktree(id: session.worktreeId), let mainId = agent.parentWorktreeId,
              session.status != previous else { return }
        let wasWorking = previous == .running || previous == .waiting
        switch session.status {
        case .review where wasWorking:
            record(.turnDone, localized("Agent \(agent.name) (\(agent.branch)): de beurt is klaar en zijn branch heeft wijzigingen."), for: mainId)
        case .idle where wasWorking:
            record(.turnDone, localized("Agent \(agent.name) (\(agent.branch)): de beurt is klaar, zonder wijzigingen."), for: mainId)
        case .failed:
            let error = session.lastError ?? localized("onbekende fout")
            record(.failed, localized("Agent \(agent.name) (\(agent.branch)) staat op Fout: \(error)"), for: mainId)
        default:
            break
        }
    }

    /// A new conflict (`SignalMonitor.onNewConflict`): told to the main agent of each worktree in it, once.
    public func conflict(_ key: ConflictKey, signals: RepoSignals) {
        switch key {
        case .base(let worktreeId):
            guard let worktree = try? database.worktree(id: worktreeId), let main = mainAgent(of: worktree) else { return }
            let files = signals.worktree(worktreeId)?.baseConflicts.joined(separator: ", ") ?? ""
            record(.conflict, localized("\(describe(worktree, for: main).capitalizedFirst) botst met \(signals.baseName) in \(files)."), for: main.id!)
        case .pair(let first, let second):
            guard let a = try? database.worktree(id: first), let b = try? database.worktree(id: second) else { return }
            let files = signals.overlaps.first { $0.first == first && $0.second == second }?.conflicts.joined(separator: ", ") ?? ""
            var told: Set<Int64> = []
            for (worktree, other) in [(a, b), (b, a)] {
                guard let main = mainAgent(of: worktree), told.insert(main.id!).inserted else { continue }
                record(.conflict, localized("\(describe(worktree, for: main).capitalizedFirst) botst met \(describe(other, for: main)) in \(files)."), for: main.id!)
            }
        }
    }

    /// The base branch moved on (`SignalMonitor.onBaseMoved`): a main agent hears it when the new commits change
    /// files that he or one of his agents changes. He decides himself when to update.
    public func baseMoved(repo: Repo, from: String, to: String, signals: RepoSignals) async {
        guard let changed = try? await git.changedFiles(base: from, commit: to, in: repo.url) else { return }
        let touched = Set(changed.map(\.path))
        guard !touched.isEmpty else { return }
        let commits = (try? await git.commitCount(from: from, to: to, in: repo.url)) ?? nil
        let worktrees = ((try? database.worktrees(repoId: repo.id ?? -1)) ?? []).filter { $0.status != .removed }
        for main in worktrees where main.parentWorktreeId == nil {
            guard let mainId = main.id else { continue }
            let team = [main] + worktrees.filter { $0.parentWorktreeId == mainId }
            let parts: [String] = team.compactMap { worktree in
                guard let id = worktree.id, let paths = signals.worktree(id)?.paths else { return nil }
                let shared = paths.intersection(touched).sorted()
                guard !shared.isEmpty else { return nil }
                return "\(describe(worktree, for: main)): \(Self.list(shared))"
            }
            guard !parts.isEmpty else { continue }
            let what = commits == 1
                ? localized("\(signals.baseName) heeft 1 nieuwe commit")
                : localized("\(signals.baseName) heeft \(commits ?? 0) nieuwe commits")
            record(.mainChanged, localized("\(what) die bestanden raken waar aan gewerkt wordt. \(parts.joined(separator: "; ")). Werk bij wanneer het jou uitkomt."), for: mainId)
        }
    }

    /// The CI of a main agent's pull request turned red (`PullRequestMonitor.onChecksFailed`).
    public func checksFailed(_ worktree: Worktree, checks: [CheckRun]) {
        guard worktree.parentWorktreeId == nil, let id = worktree.id else { return }
        let failed = checks.filter { $0.bucket == .fail || $0.bucket == .cancel }.map(\.name).joined(separator: ", ")
        record(.ci, localized("De CI van je pull request #\(worktree.prNumber ?? 0) is rood (\(failed))."), for: id)
    }

    /// A main agent's pull request was merged (`PullRequestMonitor.onMerged`).
    public func merged(_ worktree: Worktree, info: PullRequestInfo) {
        guard worktree.parentWorktreeId == nil, let id = worktree.id else { return }
        record(.pullRequest, localized("Je pull request #\(info.number) is gemerged."), for: id)
    }

    // MARK: Delivering

    /// Stores the event and puts the message for its main agent `delay` from now.
    func record(_ kind: AgentEventRecord.Kind, _ text: String, for mainWorktreeId: Int64) {
        guard let main = try? database.worktree(id: mainWorktreeId), main.status != .removed else { return }
        _ = try? database.insert(AgentEventRecord(worktreeId: mainWorktreeId, kind: kind, text: text))
        schedule(mainWorktreeId, after: configuration.delay)
    }

    private func schedule(_ worktreeId: Int64, after delay: Duration) {
        deliveries[worktreeId]?.cancel()
        deliveries[worktreeId] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.deliver(worktreeId)
        }
    }

    /// Sends what is waiting for the main agent of `worktreeId` as one message. Without an open session (he was
    /// archived, his worktree removed) the events are dropped: there is no one to tell.
    func deliver(_ worktreeId: Int64) {
        deliveries[worktreeId] = nil
        guard let sessions, let events = try? database.undeliveredAgentEvents(worktreeId: worktreeId),
              !events.isEmpty else { return }
        // Not while the limit is reached: he would only wait behind it.
        if let until = sessions.pausedUntil, until > Date() {
            schedule(worktreeId, after: .seconds(max(1, until.timeIntervalSinceNow) + 1))
            return
        }
        let open = sessions.sessions(worktreeId: worktreeId).filter { $0.status != .done }
            .max { $0.startedAt < $1.startedAt }
        if let id = open?.id {
            sessions.send(Self.message(events.map(\.text)), to: id)
        }
        try? database.markAgentEventsDelivered(ids: events.compactMap(\.id))
    }

    /// Delivers everything that waits right away (tests).
    public func flush() {
        let waiting = Set(((try? database.undeliveredAgentEvents()) ?? []).map(\.worktreeId))
        for worktreeId in waiting {
            deliveries[worktreeId]?.cancel()
            deliver(worktreeId)
        }
    }

    static func message(_ lines: [String]) -> String {
        localized("Kestrel: er is iets gebeurd bij jou of je agents.") + "\n"
            + lines.map { "- " + $0 }.joined(separator: "\n") + "\n\n"
            + localized("Bekijk wat nodig is (de tool agents geeft de stand) en kies je volgende stap. Is er niets te doen, sluit je beurt dan af.")
    }

    // MARK: Helpers

    /// The main agent a worktree belongs to: its parent, or itself. Nil when that one is gone.
    private func mainAgent(of worktree: Worktree) -> Worktree? {
        guard let parentId = worktree.parentWorktreeId else { return worktree.status == .removed ? nil : worktree }
        guard let parent = try? database.worktree(id: parentId), parent.status != .removed else { return nil }
        return parent
    }

    /// How `main` knows a worktree: his own branch, one of his agents, or another branch.
    private func describe(_ worktree: Worktree, for main: Worktree) -> String {
        if worktree.id == main.id { return localized("jouw branch (\(worktree.branch))") }
        if worktree.parentWorktreeId == main.id { return localized("agent \(worktree.name) (\(worktree.branch))") }
        return worktree.branch
    }

    /// At most 5 files, then how many more.
    static func list(_ files: [String]) -> String {
        guard files.count > 5 else { return files.joined(separator: ", ") }
        return files.prefix(5).joined(separator: ", ") + localized(" en nog \(files.count - 5)")
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
