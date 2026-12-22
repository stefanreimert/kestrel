import Foundation

/// Wakes a main agent when something happens to him or his agents (spec, *Hoofdagent en uitbestede agents*, step 3):
/// a turn of one of his agents ends or is cut short, an agent is paused or on *Fout*, red CI, his pull request was
/// merged. Not about main or conflicts: updating is your choice, so he hears nothing of it (Besluiten, *Conflicten
/// alleen met main*). Every event is stored first (`AgentEventRecord`), so nothing is lost when the app quits. Events
/// close together become one message: it goes `delay` after the last one, and not while the subscription limit is
/// reached. What an agent asks the user is for the user and is not passed on.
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
    /// The events that say an agent stands still, with the agent's worktree: only told while that is so. After a
    /// restart they are told anyway.
    private var standstills: [(event: Int64, agent: Int64)] = []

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

    /// A session's status changed or it was paused (`SessionManager.onStatusChanged`): only delegated agents are passed
    /// on. A turn ends from *Bezig*; from *Wacht op jou* to *In rust* is a paused agent that goes on.
    public func sessionChanged(_ session: Session, previous: SessionStatus) {
        guard let agent = try? database.worktree(id: session.worktreeId), let agentId = agent.id,
              let mainId = agent.parentWorktreeId else { return }
        if let pause = session.pause {
            // Only the pause itself: what the turn it cut short does after it is no news.
            guard session.status == .waiting else { return }
            standstill(of: agentId, localized("Agent \(agent.name) (\(agent.branch)) is gepauzeerd: \(pause.text). De gebruiker beslist hoe hij verdergaat."), for: mainId)
            return
        }
        guard session.status != previous else { return }
        if session.waitsForLogin, let login = session.loginRequest {
            // Only at the end of its turn, not for a permission request during it.
            guard session.id.flatMap({ sessions?.runtime($0) })?.isWorking != true else { return }
            standstill(of: agentId, localized("Agent \(agent.name) (\(agent.branch)) wacht tot de gebruiker inlogt bij \(login.displayName); zijn werk is nog niet af."), for: mainId)
            return
        }
        switch session.status {
        case .review, .idle:
            // Not after *Samenvatten* or a handover: that is no work.
            guard previous == .running, session.id.flatMap({ sessions?.runtime($0) })?.isUpkeep != true else { return }
            switch session.cutShort {
            case .user:
                standstill(of: agentId, localized("Agent \(agent.name) (\(agent.branch)): de gebruiker heeft zijn beurt onderbroken; zijn werk is nog niet af."), for: mainId)
            case .mainAgent:
                // He did it himself.
                break
            case nil:
                record(.turnDone, session.status == .review
                    ? localized("Agent \(agent.name) (\(agent.branch)): de beurt is klaar en zijn branch heeft wijzigingen.")
                    : localized("Agent \(agent.name) (\(agent.branch)): de beurt is klaar, zonder wijzigingen."), for: mainId)
            }
        case .failed:
            let error = session.lastError ?? localized("onbekende fout")
            record(.failed, localized("Agent \(agent.name) (\(agent.branch)) staat op Fout: \(error)"), for: mainId)
        default:
            break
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

    /// An agent stands still until the user acts.
    private func standstill(of agentId: Int64, _ text: String, for mainId: Int64) {
        guard let id = record(.turnDone, text, for: mainId) else { return }
        standstills.append((id, agentId))
    }

    /// Without what is no longer so: an agent that went on before its main agent heard that it stood still, because you
    /// interrupted it to steer it, say.
    private func stillTrue(_ events: [AgentEventRecord]) -> [AgentEventRecord] {
        events.filter { event in
            guard let agentId = standstills.first(where: { $0.event == event.id })?.agent else { return true }
            let open = sessions?.sessions(worktreeId: agentId).filter { $0.status != .done } ?? []
            return open.contains { $0.pause != nil || $0.cutShort != nil || $0.waitsForLogin }
        }
    }

    // MARK: Delivering

    /// Stores the event and puts the message for its main agent `delay` from now.
    @discardableResult
    func record(_ kind: AgentEventRecord.Kind, _ text: String, for mainWorktreeId: Int64) -> Int64? {
        guard let main = try? database.worktree(id: mainWorktreeId), main.status != .removed else { return nil }
        let stored = try? database.insert(AgentEventRecord(worktreeId: mainWorktreeId, kind: kind, text: text))
        schedule(mainWorktreeId, after: configuration.delay)
        return stored?.id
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
        let news = stillTrue(events)
        if let id = open?.id, !news.isEmpty {
            sessions.send(Self.message(news.map(\.text)), to: id)
        }
        let ids = events.compactMap(\.id)
        standstills.removeAll { ids.contains($0.event) }
        try? database.markAgentEventsDelivered(ids: ids)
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
        MessageSender.kestrelHeader() + "\n"
            + lines.map { "- " + $0 }.joined(separator: "\n") + "\n\n"
            + localized("Bekijk wat nodig is (de tool agents geeft de stand) en kies je volgende stap. Is er niets te doen, sluit je beurt dan af.")
    }
}
