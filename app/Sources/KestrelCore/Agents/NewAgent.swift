import Foundation

/// A new main agent before its first message (spec, *Hoofdagent en uitbestede agents*, step 1): an empty chat in
/// a project. It lives only in the app; the worktree, branch, port and session come with the first message.
public struct AgentDraft: Identifiable, Sendable, Hashable {
    public let id: UUID
    public var projectId: Int64
    /// The repo the worktree will be in; a project with more repos lets the user choose.
    public var repoId: Int64
    /// For the user only, and the source of the branch name. May stay empty.
    public var name: String
    /// What the branch starts from, e.g. `origin/feat/x`; nil for the repo's default start point (`origin/main`).
    public var base: String?
    public var model: ModelChoice
    /// Nil = the default of Claude Code.
    public var effort: EffortLevel?
    public var createdAt: Date
    /// Kestrel is making the worktree for the first message.
    public var isStarting = false

    public init(id: UUID = UUID(), projectId: Int64, repoId: Int64, name: String = "", base: String? = nil,
                model: ModelChoice, effort: EffortLevel? = nil, createdAt: Date = Date()) {
        self.id = id
        self.projectId = projectId
        self.repoId = repoId
        self.name = name
        self.base = base
        self.model = model
        self.effort = effort
        self.createdAt = createdAt
    }

    public var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// The name in the tree.
    public var title: String { trimmedName.isEmpty ? localized("Nieuwe agent") : trimmedName }

    /// What the branch name comes from: the name, or else the first message.
    public func branchSource(message: String) -> String {
        trimmedName.isEmpty ? message : trimmedName
    }

    /// "main" for `origin/main`: how a base reads in *vanaf main*.
    public static func baseName(_ ref: String) -> String {
        ref.hasPrefix("origin/") ? String(ref.dropFirst("origin/".count)) : ref
    }

    /// The repo a new agent starts in (Besluiten, *Repo's in de boom*): the one asked for (the plus behind a repo),
    /// else the one of what is selected, else the first of the project. Nil when the project has no repo. `repos`
    /// are the project's repo ids in the order of the tree; a repo of another project never counts.
    public static func repo(asked: Int64?, selected: Int64?, in repos: [Int64]) -> Int64? {
        if let asked, repos.contains(asked) { return asked }
        if let selected, repos.contains(selected) { return selected }
        return repos.first
    }

    /// An empty new agent of this project and repo to open again instead of making another: no name yet and not
    /// starting. The newest one wins.
    public static func reusable(in drafts: [AgentDraft], projectId: Int64, repoId: Int64) -> AgentDraft? {
        drafts.last { $0.projectId == projectId && $0.repoId == repoId && $0.trimmedName.isEmpty && !$0.isStarting }
    }
}

/// Starts a new main agent from its first message: a worktree on a free `kestrel/<naam>` branch from the chosen base,
/// with a port, and a session in auto mode that waits until the setup script has run (`SessionManager.release`).
@MainActor
public struct AgentLauncher {
    public let worktrees: WorktreeService
    public let sessions: SessionManager

    public init(worktrees: WorktreeService, sessions: SessionManager) {
        self.worktrees = worktrees
        self.sessions = sessions
    }

    public struct Prepared: Sendable {
        public var worktree: Worktree
        /// Queued and held until `release`.
        public var session: Session
        /// Set when `git fetch` failed and the worktree started from the last fetched state.
        public var fetchWarning: String?
    }

    /// Makes the worktree and the session with the message as its first message. The setup script is next, then
    /// `sessions.release(session.id)`.
    public func prepare(_ draft: AgentDraft, message: UserMessage, repo: Repo) async throws -> Prepared {
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let branch = try await worktrees.freeBranch(for: draft.branchSource(message: text), message: text, in: repo)
        let created = try await worktrees.create(repo: repo, branch: branch, startPoint: draft.base)
        var worktree = created.worktree
        if !draft.trimmedName.isEmpty {
            worktree.name = draft.trimmedName
            try worktrees.database.update(worktree)
        }
        let session = try sessions.startSession(
            worktreeId: worktree.id!, prompt: text, images: message.images, model: draft.model, effort: draft.effort, held: true)
        return Prepared(worktree: worktree, session: session, fetchWarning: created.fetchWarning)
    }
}
