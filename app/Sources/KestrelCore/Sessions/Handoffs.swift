import Foundation
import Observation

/// *Fris verder met overdracht* (Besluiten, *Schone sessie*): the agent writes a handover for whoever goes on, you read
/// and change it, and a new session in the same worktree starts with it, with what Kestrel knows itself and your next
/// step. While Claude is busy the request waits for the end of the turn (*Na deze beurt*). In memory only.
@MainActor @Observable
public final class Handoffs {
    public enum State: Equatable, Sendable {
        /// Waits for the end of Claude's turn.
        case waiting
        /// The agent writes the handover.
        case writing(since: Date)
        /// The handover as the agent wrote it.
        case ready(String)
        case failed(String)

        public var isBusy: Bool {
            switch self {
            case .waiting, .writing: true
            case .ready, .failed: false
            }
        }
    }

    /// What Kestrel knows itself and puts under the handover; it costs no tokens.
    public struct Facts: Equatable, Sendable {
        public var branch: String
        public var base: String?
        /// The subjects of the newest commits above the base, newest first.
        public var commits: [String] = []
        /// How many commits there are above the base in all; nil when git could not tell.
        public var commitCount: Int?
        /// The uncommitted changes as git shows them short: `M src/a.ts`.
        public var changes: [String] = []
        /// "#12 (https://…)" while the pull request is open.
        public var pullRequest: String?
        /// Claude's tasks that are not done yet.
        public var openTasks: [String] = []
        /// The agents it delegated to that are not merged in yet: "tests (`feat/kassa-tests`): Bezig".
        public var agents: [String] = []

        public init(branch: String, base: String? = nil, commits: [String] = [], commitCount: Int? = nil,
                    changes: [String] = [], pullRequest: String? = nil, openTasks: [String] = [], agents: [String] = []) {
            self.branch = branch
            self.base = base
            self.commits = commits
            self.commitCount = commitCount
            self.changes = changes
            self.pullRequest = pullRequest
            self.openTasks = openTasks
            self.agents = agents
        }
    }

    /// By worktree id.
    public private(set) var states: [Int64: State] = [:]
    /// The session each handover is about. When another one took its place (*Leeg beginnen*), it is of no use any more.
    @ObservationIgnored private var askedOf: [Int64: Int64] = [:]

    @ObservationIgnored private weak var sessions: SessionManager?
    private let database: AppDatabase
    private let git: GitService
    private let timeout: Duration
    private let restDelay: Duration

    /// The most commits and changed files the facts name; the rest is a count.
    static let listLimit = 20

    public init(database: AppDatabase, git: GitService, sessions: SessionManager?, timeout: Duration = .seconds(600),
                restDelay: Duration = .seconds(2)) {
        self.database = database
        self.git = git
        self.sessions = sessions
        self.timeout = timeout
        self.restDelay = restDelay
    }

    public func state(worktreeId: Int64) -> State? {
        askedOf[worktreeId] == sessions?.writer(worktreeId: worktreeId)?.id ? states[worktreeId] : nil
    }

    /// *Fris verder met overdracht…*: asks the agent for a handover, at once when Claude is at rest, else at the end of
    /// the turn. Again after a failure; nothing while one is on its way or ready.
    public func request(worktreeId: Int64) {
        switch state(worktreeId: worktreeId) {
        case nil, .failed?: break
        case .waiting?, .writing?, .ready?: return
        }
        askedOf[worktreeId] = sessions?.writer(worktreeId: worktreeId)?.id
        guard let writer = sessions?.writer(worktreeId: worktreeId), writer.id != nil else {
            states[worktreeId] = .failed(localized("Deze agent heeft geen open sessie."))
            return
        }
        // A paused agent gets no message until you let it go on (Besluiten, *Berichten tijdens een beurt*).
        guard writer.pause == nil else {
            states[worktreeId] = .failed(localized("De agent is gepauzeerd. Hervat hem eerst, of kies Leeg beginnen."))
            return
        }
        states[worktreeId] = .waiting
        if atRest(worktreeId) { Task { await writeWaiting(worktreeId: worktreeId) } }
    }

    /// *Annuleren*: the handover is forgotten. An answer that still comes only stays in the old conversation.
    public func cancel(worktreeId: Int64) {
        states[worktreeId] = nil
    }

    /// A turn in the worktree ended (`SessionManager.onTurnEnded`): a waiting request goes once the session is at rest.
    public func turnEnded(worktreeId: Int64) {
        guard state(worktreeId: worktreeId) == .waiting else { return }
        Task { [weak self, restDelay] in
            try? await Task.sleep(for: restDelay)
            await self?.writeWaiting(worktreeId: worktreeId)
        }
    }

    /// *Starten*: a new session in the same worktree with the handover, what Kestrel knows and the next step as its
    /// first message. The old session is archived (`SessionManager.startAfresh`); the changes stay.
    @discardableResult
    public func start(worktreeId: Int64, handover: String, next: String) async throws -> Session? {
        guard let sessions, let id = sessions.writer(worktreeId: worktreeId)?.id else { return nil }
        let facts = await facts(worktreeId: worktreeId, sessionId: id)
        let fresh = try sessions.startAfresh(id, prompt: Self.firstMessage(handover: handover, facts: facts, next: next))
        states[worktreeId] = nil
        return fresh
    }

    // MARK: Writing

    /// No turn runs and no message waits (as for *Nalopen*).
    private func atRest(_ worktreeId: Int64) -> Bool {
        guard let sessions, let session = sessions.writer(worktreeId: worktreeId), let id = session.id else { return false }
        guard let runtime = sessions.runtime(id) else { return !session.status.isActive }
        return !runtime.isWorking && runtime.outbox.isEmpty && runtime.queued.isEmpty
    }

    func writeWaiting(worktreeId: Int64) async {
        guard state(worktreeId: worktreeId) == .waiting, atRest(worktreeId), let sessions,
              let id = sessions.writer(worktreeId: worktreeId)?.id else { return }
        let started = Date()
        states[worktreeId] = .writing(since: started)
        let answer = await sessions.ask(Self.request(), sessionId: id, timeout: timeout)
        // Cancelled in the meantime.
        guard states[worktreeId] == .writing(since: started) else { return }
        guard let text = answer?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            states[worktreeId] = .failed(answer == nil
                ? localized("Claude was nog bezig of het duurde te lang.")
                : localized("Claude gaf een lege overdracht."))
            return
        }
        states[worktreeId] = .ready(text)
    }

    func facts(worktreeId: Int64, sessionId: Int64) async -> Facts? {
        guard let worktree = try? database.worktree(id: worktreeId) else { return nil }
        let base = worktree.baseBranch.isEmpty ? nil : worktree.baseBranch
        // From git, not from what Kestrel stored when it made the worktree: the agent may have switched branches.
        let branch = (try? await git.currentBranch(worktree.url)) ?? nil
        var facts = Facts(branch: branch ?? worktree.branch, base: base)
        if let base {
            facts.commits = (try? await git.commitSubjects(since: base, in: worktree.url, limit: Self.listLimit)) ?? []
            facts.commitCount = (try? await git.commitCount(from: base, to: "HEAD", in: worktree.url)) ?? nil
        }
        facts.changes = (try? await git.changedPaths(worktree.url)) ?? []
        if let number = worktree.prNumber, worktree.status == .prOpen {
            facts.pullRequest = "#\(number)" + (worktree.prUrl.map { " (\($0))" } ?? "")
        }
        facts.openTasks = sessions?.runtime(sessionId)?.conversation.tasks.items
            .filter { $0.status != .completed }.map(\.subject) ?? []
        facts.agents = agentsStillOut(of: worktree)
        return facts
    }

    /// The new session cannot know of them: only the old conversation delegated the work.
    private func agentsStillOut(of worktree: Worktree) -> [String] {
        let worktrees = (try? database.worktrees(repoId: worktree.repoId)) ?? []
        return worktrees.filter { $0.parentWorktreeId == worktree.id && $0.status != .removed }
            .sorted { $0.createdAt < $1.createdAt }
            .map { agent in
                let session = agent.id.flatMap { sessions?.writer(worktreeId: $0) }
                let state = session.map { session in
                    session.cutShort != nil && !session.status.isActive ? AgentState.stopped.displayName
                        : session.status == .review ? AgentState.handedIn.displayName : session.status.displayName
                } ?? SessionStatus.done.displayName
                return "\(agent.name.isEmpty ? agent.branch : agent.name) (`\(agent.branch)`): \(state)"
            }
    }

    // MARK: Messages

    /// What Kestrel asks the agent: a handover for someone who sees nothing of this conversation. It follows the app's
    /// language, like every message Kestrel sends Claude.
    public static func request() -> String {
        MessageSender.handoffRequestHeader() + "\n\n" + localized("""
            Deze sessie stopt. Een nieuwe sessie in dezelfde worktree gaat verder met alleen jouw overdracht: dit \
            gesprek ziet ze niet. Schrijf de overdracht nu, in Markdown, met deze kopjes:

            ## Doel
            ## Wat af is
            ## Wat nog moet
            ## Keuzes en waarom
            ## Wat niet werkte
            ## Belangrijke bestanden
            ## Testen

            Wees concreet: noem bestanden, functies, commando's en foutmeldingen. Laat een kopje weg als er niets \
            onder hoort. Antwoord alleen met de overdracht, zonder inleiding, en doe verder niets: geen tools en geen \
            wijzigingen.
            """)
    }

    /// The first message of the new session, under *Overdracht*: the handover, what Kestrel knows and the next step.
    public static func firstMessage(handover: String, facts: Facts?, next: String) -> String {
        var parts = [MessageSender.handoffHeader(), handover.trimmingCharacters(in: .whitespacesAndNewlines)]
        if let facts { parts.append(describe(facts)) }
        let next = next.trimmingCharacters(in: .whitespacesAndNewlines)
        parts.append("## " + localized("Volgende stap") + "\n"
                     + (next.isEmpty ? localized("Ga verder met wat onder Wat nog moet staat.") : next))
        parts.append(localized("De wijzigingen van de vorige sessie staan al in de worktree. Bekijk ze met git status en git diff voordat je verdergaat."))
        return parts.joined(separator: "\n\n")
    }

    /// "## Wat Kestrel weet" with the branch, commits, changes, pull request and open tasks.
    static func describe(_ facts: Facts) -> String {
        var lines = ["## " + localized("Wat Kestrel weet")]
        lines.append("- " + (facts.base.map { localized("Branch `\(facts.branch)`, afgesplitst van `\($0)`.") }
                             ?? localized("Branch `\(facts.branch)`.")))
        let commitCount = facts.commitCount ?? facts.commits.count
        if commitCount == 0 {
            lines.append("- " + localized("Nog geen commits boven de basis."))
        } else {
            lines.append("- " + localized("Commits boven de basis (\(commitCount)), de nieuwste eerst:"))
            lines += bullets(facts.commits, total: commitCount)
        }
        if facts.changes.isEmpty {
            lines.append("- " + localized("Geen niet-gecommitte wijzigingen."))
        } else {
            lines.append("- " + localized("Niet-gecommitte wijzigingen:"))
            lines += bullets(Array(facts.changes.prefix(listLimit)).map { "`\($0)`" }, total: facts.changes.count)
        }
        if let pullRequest = facts.pullRequest {
            lines.append("- " + localized("Pull request \(pullRequest) staat open."))
        }
        if !facts.openTasks.isEmpty {
            lines.append("- " + localized("Open taken van de vorige sessie:"))
            lines += bullets(facts.openTasks, total: facts.openTasks.count)
        }
        if !facts.agents.isEmpty {
            lines.append("- " + localized("Uitbestede agents die nog niet zijn samengevoegd (volg ze met de tool agents):"))
            lines += bullets(facts.agents, total: facts.agents.count)
        }
        return lines.joined(separator: "\n")
    }

    private static func bullets(_ items: [String], total: Int) -> [String] {
        var lines = items.map { "  - \($0)" }
        if total > items.count { lines.append("  - " + localized("en nog \(total - items.count)")) }
        return lines
    }
}
