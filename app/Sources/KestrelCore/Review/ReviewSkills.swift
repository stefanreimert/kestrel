import Foundation
import Observation

/// *Nalopen* (Besluiten, *Nalopen*): skills over the branch of a main agent, only when you choose them. Each goes as a
/// message to the agent's session; while Claude is busy it waits for the end of the turn (*Na deze beurt*). One run at
/// a time per worktree. `/code-review` only proposes: its findings come from its `ReportFindings` call (NOTES,
/// "`/code-review` in CLI 2.1.332"), and you choose to have them fixed. In memory only.
@MainActor @Observable
public final class ReviewSkills {
    /// The skills a repo shows when it chose none. `/simplify` is left out for now; it stays under *Meer skills…*.
    public nonisolated static let defaults = ["code-review"]

    /// How thorough `/code-review` is. Always passed: without it the skill takes the level you typed last.
    public enum Depth: String, CaseIterable, Sendable, Identifiable {
        case low, medium, high

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .low: localized("Snel")
            case .medium: localized("Normaal")
            case .high: localized("Grondig")
            }
        }
    }

    public struct Finding: Equatable, Sendable, Identifiable {
        public enum Severity: String, Sendable {
            case important, nit, preExisting = "pre_existing", other

            public var title: String {
                switch self {
                case .important: localized("belangrijk")
                case .nit: localized("klein")
                case .preExisting: localized("bestond al")
                case .other: localized("bevinding")
                }
            }
        }

        public var id: Int
        public var file: String
        public var line: Int?
        public var summary: String
        public var shortSummary: String?
        public var severity: Severity
        public var failureScenario: String?

        /// `Sources/Cart.swift:12`.
        public var location: String { line.map { "\(file):\($0)" } ?? file }
    }

    public struct Outcome: Equatable, Sendable {
        /// The first line of the answer; for `/code-review` how many findings.
        public var summary: String
        /// The whole answer (the `result` text).
        public var text: String
        /// From `ReportFindings`; nil when the skill did not report that way.
        public var findings: [Finding]?
        public var finishedAt: Date
        /// The work in the worktree right after the run: the tree of a snapshot. Another tree makes it stale.
        var tree: String?
        /// The branch changed since the run; nothing runs again by itself.
        public var isStale = false
        public var dismissed = false
        /// *Laat Claude oplossen* went to the agent.
        public var sentToClaude = false
    }

    public enum State: Equatable, Sendable {
        /// Waits for the end of Claude's turn (*Na deze beurt*).
        case waiting
        case running(since: Date)
        case done(Outcome)
        case failed(String)

        public var isBusy: Bool {
            switch self {
            case .waiting, .running: true
            case .done, .failed: false
            }
        }
    }

    public struct Run: Equatable, Sendable {
        public var skill: String
        public var depth: Depth?
        public var state: State

        public var outcome: Outcome? {
            if case .done(let outcome) = state { return outcome }
            return nil
        }
    }

    /// By worktree id, then skill name.
    public private(set) var runs: [Int64: [String: Run]] = [:]

    @ObservationIgnored private weak var sessions: SessionManager?
    private let database: AppDatabase
    private let git: GitService
    private let timeout: Duration
    private let restDelay: Duration

    public init(database: AppDatabase, git: GitService, sessions: SessionManager?, timeout: Duration = .seconds(3600),
                restDelay: Duration = .seconds(2)) {
        self.database = database
        self.git = git
        self.sessions = sessions
        self.timeout = timeout
        self.restDelay = restDelay
    }

    public func run(_ skill: String, worktreeId: Int64) -> Run? { runs[worktreeId]?[skill] }

    /// A skill of this worktree that waits or runs: then no other starts.
    public func busySkill(worktreeId: Int64) -> String? {
        runs[worktreeId]?.values.first { $0.state.isBusy }?.skill
    }

    /// *Draaien* or *Na deze beurt*: at once when Claude is at rest, else at the end of the turn.
    public func start(_ skill: String, depth: Depth? = nil, worktreeId: Int64) {
        guard busySkill(worktreeId: worktreeId) == nil else { return }
        let depth = skill == "code-review" ? depth ?? .medium : nil
        guard sessions?.writer(worktreeId: worktreeId)?.id != nil else {
            runs[worktreeId, default: [:]][skill] = Run(skill: skill, depth: depth,
                                                        state: .failed(localized("Deze agent heeft geen open sessie.")))
            return
        }
        runs[worktreeId, default: [:]][skill] = Run(skill: skill, depth: depth, state: .waiting)
        if atRest(worktreeId) { Task { await runWaiting(worktreeId: worktreeId) } }
    }

    /// *Niet na deze beurt*.
    public func cancel(_ skill: String, worktreeId: Int64) {
        guard runs[worktreeId]?[skill]?.state == .waiting else { return }
        runs[worktreeId]?[skill] = nil
    }

    /// A turn in the worktree ended (`SessionManager.onTurnEnded`): a waiting skill starts once the session is at rest,
    /// and outcomes whose branch changed become stale.
    public func turnEnded(worktreeId: Int64) {
        guard runs[worktreeId] != nil else { return }
        Task { [weak self, restDelay] in
            try? await Task.sleep(for: restDelay)
            await self?.runWaiting(worktreeId: worktreeId)
            await self?.refreshStaleness(worktreeId: worktreeId)
        }
    }

    /// *Laat Claude oplossen*: one message to the agent; it waits for the end of a running turn.
    public func fix(_ skill: String, worktreeId: Int64) {
        guard var run = runs[worktreeId]?[skill], var outcome = run.outcome,
              let id = sessions?.writer(worktreeId: worktreeId)?.id else { return }
        sessions?.send(Self.fixMessage(skill: skill, base: base(worktreeId: worktreeId)), to: id)
        outcome.sentToClaude = true
        run.state = .done(outcome)
        runs[worktreeId]?[skill] = run
    }

    /// *Negeren*: the findings fold away.
    public func dismiss(_ skill: String, worktreeId: Int64) {
        guard var run = runs[worktreeId]?[skill], var outcome = run.outcome else { return }
        outcome.dismissed = true
        run.state = .done(outcome)
        runs[worktreeId]?[skill] = run
    }

    /// The worktree is gone or archived.
    public func forget(worktreeId: Int64) {
        runs[worktreeId] = nil
    }

    // MARK: Running

    /// No turn runs and no message waits. Right after a `result` the session still says *Bezig* until its status
    /// settles (after a `git status`); the process is free already, so that does not count.
    private func atRest(_ worktreeId: Int64) -> Bool {
        guard let sessions, let session = sessions.writer(worktreeId: worktreeId), let id = session.id else { return false }
        guard let runtime = sessions.runtime(id) else { return !session.status.isActive }
        return !runtime.isWorking && runtime.outbox.isEmpty && runtime.queued.isEmpty
    }

    func runWaiting(worktreeId: Int64) async {
        guard var run = runs[worktreeId]?.values.first(where: { $0.state == .waiting }), atRest(worktreeId),
              let sessions, let id = sessions.writer(worktreeId: worktreeId)?.id else { return }
        let skill = run.skill
        run.state = .running(since: Date())
        runs[worktreeId]?[skill] = run
        let message = Self.message(skill: skill, depth: run.depth, base: base(worktreeId: worktreeId))
        let answer = await sessions.ask(message, sessionId: id, timeout: timeout)
        // Gone in the meantime (worktree removed).
        guard runs[worktreeId]?[skill]?.state.isBusy == true else { return }
        guard let answer else {
            run.state = .failed(sessions.runtime(id)?.isWorking == true
                ? localized("Claude was nog bezig of het duurde te lang.")
                : localized("Claude gaf geen antwoord."))
            runs[worktreeId]?[skill] = run
            return
        }
        let findings = Self.findings(in: sessions.runtime(id)?.conversation.items ?? [])
        let tree = await fingerprint(worktreeId: worktreeId)
        run.state = .done(Outcome(summary: Self.summary(of: answer, findings: findings), text: answer,
                                  findings: findings, finishedAt: Date(), tree: tree))
        runs[worktreeId]?[skill] = run
    }

    /// Marks outcomes stale whose worktree has other work now than right after their run.
    public func refreshStaleness(worktreeId: Int64) async {
        guard let skills = runs[worktreeId], skills.values.contains(where: { $0.outcome.map { !$0.isStale } ?? false })
        else { return }
        let tree = await fingerprint(worktreeId: worktreeId)
        for (skill, run) in skills {
            guard var outcome = run.outcome, !outcome.isStale, let before = outcome.tree, let tree, before != tree,
                  var current = runs[worktreeId]?[skill], current.outcome == run.outcome else { continue }
            outcome.isStale = true
            current.state = .done(outcome)
            runs[worktreeId]?[skill] = current
        }
    }

    /// The tree of the worktree as it is now, uncommitted work included.
    private func fingerprint(worktreeId: Int64) async -> String? {
        guard let worktree = try? database.worktree(id: worktreeId),
              let snapshot = try? await git.snapshot(worktree.url) else { return nil }
        return try? await git.checked(["rev-parse", snapshot + "^{tree}"], in: worktree.url)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func base(worktreeId: Int64) -> String? {
        guard let worktree = try? database.worktree(id: worktreeId),
              let repo = try? database.repo(id: worktree.repoId) else { return nil }
        return Self.base(of: worktree, defaultBranch: repo.defaultBranch)
    }

    // MARK: Messages

    /// The message for a skill. The base goes along only when it is not the repo's default (the skills compare with
    /// `origin/HEAD` by themselves), and only to `/simplify`: the argument of `/code-review` is what to review.
    public static func message(skill: String, depth: Depth? = nil, base: String? = nil) -> String {
        switch skill {
        case "simplify":
            return base.map { localized("/simplify Vergelijk met \($0): git diff \($0)...HEAD.") } ?? "/simplify"
        case "code-review":
            return "/code-review \((depth ?? .medium).rawValue)"
        default:
            return "/" + skill
        }
    }

    /// *Laat Claude oplossen*.
    public static func fixMessage(skill: String, base: String? = nil) -> String {
        let compare = base.map { localized(" Mijn branch begint bij \($0), dus wat al in \($0) zat, hoort er niet bij.") } ?? ""
        return localized("Los de bevindingen van /\(skill) op die kloppen en draai de tests.\(compare)")
    }

    /// The base to name: nil when the worktree starts from the repo's default branch.
    public static func base(of worktree: Worktree, defaultBranch: String) -> String? {
        let ref = worktree.baseBranch.hasPrefix("origin/") ? String(worktree.baseBranch.dropFirst("origin/".count)) : worktree.baseBranch
        return ref.isEmpty || ref == defaultBranch ? nil : ref
    }

    /// *Meer skills…*: the skills the CLI named, and review commands that it names only as slash command, without
    /// the ones already shown.
    public static func more(skills: [String], slashCommands: [String], excluding shown: [String]) -> [String] {
        let commands = slashCommands.filter { ["security-review"].contains($0) }
        let hidden = Set(shown)
        return Array(Set(skills + commands).subtracting(hidden)).sorted()
    }

    // MARK: Reading the answer

    /// The findings of the last `ReportFindings` call in the latest turn: after the last message you sent.
    static func findings(in items: [ConversationItem]) -> [Finding]? {
        for item in items.reversed() {
            switch item.kind {
            case .user: return nil
            case .tool(let call) where call.name == "ReportFindings": return findings(from: call.input)
            default: continue
            }
        }
        return nil
    }

    static func findings(from input: JSONValue) -> [Finding] {
        (input["findings"]?.array ?? []).enumerated().compactMap { index, finding in
            guard let summary = finding["summary"]?.string ?? finding["short_summary"]?.string else { return nil }
            return Finding(id: index, file: finding["file"]?.string ?? "", line: finding["line"]?.int, summary: summary,
                           shortSummary: finding["short_summary"]?.string,
                           severity: Finding.Severity(rawValue: finding["severity"]?.string ?? "") ?? .other,
                           failureScenario: finding["failure_scenario"]?.string)
        }
    }

    /// For a row: how many findings, or the first line of the answer.
    static func summary(of answer: String, findings: [Finding]?) -> String {
        if let findings {
            switch findings.count {
            case 0: return localized("Geen bevindingen")
            case 1: return localized("1 bevinding")
            default: return localized("\(findings.count) bevindingen")
            }
        }
        return answer.split(whereSeparator: \.isNewline).lazy
            .map { $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "#*_>"))) }
            .first { !$0.isEmpty } ?? localized("Klaar")
    }
}

extension Repo {
    /// The skills *Nalopen* shows for this repo: the ones chosen in its settings, else `/code-review`.
    public var reviewSkillNames: [String] {
        let chosen = Self.skillNames(reviewSkills)
        return chosen.isEmpty ? ReviewSkills.defaults : chosen
    }

    /// `"/simplify, code-review"` → `["simplify", "code-review"]`.
    public static func skillNames(_ text: String) -> [String] {
        var seen: Set<String> = []
        return text.split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "/")) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }
}
