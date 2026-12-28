import Foundation

/// What the project chat's tool `agents` answers (Besluiten, *Projectchat ziet de agents*): the agents of a project
/// as the tree shows them, with what Kestrel knows of each and the state of its branch against its base.
@MainActor
enum ProjectAgents {
    /// The newest commits of a branch that come along.
    static let commitLimit = 10
    /// The most files of a list that come along.
    static let fileLimit = 40
    /// The latest helper agents of an agent that come along.
    static let helperLimit = 12

    static func report(projectId: Int64, workspace: Workspace, sessions: SessionManager?, git: GitService,
                       now: Date = Date()) async -> JSONValue {
        guard let branch = workspace.projects.first(where: { $0.project.id == projectId }) else {
            return ["now": .string(time(now)), "agents": []]
        }
        let worktrees = Dictionary(workspace.snapshot.worktrees.compactMap { w in w.id.map { ($0, w) } }) { a, _ in a }
        let repos = workspace.snapshot.repos.filter { repo in branch.repoIds.contains { $0 == repo.id } }
        var rows: [JSONValue] = []
        for node in branch.nodes {
            guard case .feature(let worktreeId) = node.kind, let worktree = worktrees[worktreeId] else { continue }
            var row: [String: JSONValue] = [
                "name": .string(node.title), "state": .string(node.state.displayName),
                "branch": .string(worktree.branch), "base": .string(worktree.baseBranch), "folder": .string(worktree.path),
            ]
            if repos.count > 1, let repo = repos.first(where: { $0.id == node.repoId }) { row["repo"] = .string(repo.name) }
            if let since = node.since { row["since"] = .string(time(since)) }
            if let doing = node.now { row["doing"] = .string(doing) }
            if let model = node.model { row["model"] = .string(model.shortName) }
            if let parentId = node.parentWorktreeId,
               let parent = branch.nodes.first(where: { $0.worktreeId == parentId }) {
                row["delegated_by"] = .string(parent.title)
            }
            let waiting = workspace.waiting.filter { $0.nodeId == node.id }
            if !waiting.isEmpty {
                row["waiting_for_user"] = .array(waiting.map { .string("\($0.kind.displayName): \(clip($0.detail, 300))") })
            }
            if !node.marks.isEmpty { row["signals"] = .array(node.marks.map { .string($0.text) }) }
            if let prNumber = node.prNumber {
                row["pull_request"] = .string(worktree.prUrl.map { "#\(prNumber) \($0)" } ?? "#\(prNumber)")
            }
            if let port = node.port { row["port"] = .number(Double(port)) }
            if let sessionId = node.sessionId, let sessions { add(sessionId, to: &row, sessions: sessions) }
            if worktree.status == .active || worktree.status == .prOpen,
               FileManager.default.fileExists(atPath: worktree.path) {
                await addGit(worktree, to: &row, git: git)
            }
            rows.append(.object(row))
        }
        return ["now": .string(time(now)), "agents": .array(rows)]
    }

    /// What the agent was asked, and how far it is.
    private static func add(_ sessionId: Int64, to row: inout [String: JSONValue], sessions: SessionManager) {
        addProgress(sessionId, to: &row, sessions: sessions)
        if let task = sessions.firstPrompt(of: sessionId) { row["task"] = .string(clip(task, 800)) }
        let helpers = helpers(sessions.agentTree(sessionId))
        if !helpers.isEmpty { row["helpers"] = .array(helpers) }
    }

    /// The helper agents an agent started (Besluiten, *Vaste hulpagents*): which one, on which model, its task in
    /// short and whether it is done. One that a helper started says so. The latest `helperLimit`, oldest first.
    static func helpers(_ tree: AgentTree) -> [JSONValue] {
        let agents = tree.nodes.filter { $0.kind == .agent }
        var rows: [JSONValue] = agents.suffix(helperLimit).map { helper in
            var row: [String: JSONValue] = ["agent": .string(helper.name), "status": .string(helper.ending)]
            if !helper.subject.isEmpty { row["task"] = .string(clip(helper.subject, 200)) }
            if let model = ModelChoice.versionedName(cliModel: helper.model) ?? helper.model { row["model"] = .string(model) }
            if let parent = helper.parentId.flatMap({ tree.node($0) }) { row["started_by"] = .string(parent.label) }
            return .object(row)
        }
        if agents.count > helperLimit { rows.insert(.string(localized("… en nog \(agents.count - helperLimit) eerdere")), at: 0) }
        return rows
    }

    /// Its task list, its last answer and its error; a main agent's `agents` has these too.
    static func addProgress(_ sessionId: Int64, to row: inout [String: JSONValue], sessions: SessionManager) {
        // Loads the conversation from the transcript if nobody looked at the agent yet.
        sessions.prepare(sessionId)
        if let conversation = sessions.runtime(sessionId)?.conversation {
            let items = conversation.tasks.items
            if !items.isEmpty {
                row["task_list"] = .array(items.map { ["status": .string($0.status.rawValue), "subject": .string($0.subject)] })
            }
            if let text = conversation.lastAssistantText { row["last_answer"] = .string(clip(text, 1200)) }
        }
        if let error = sessions.session(sessionId)?.lastError { row["error"] = .string(clip(error, 400)) }
    }

    /// Its uncommitted files, commits ahead of and behind its base, its newest commits and the files it changed.
    private static func addGit(_ worktree: Worktree, to row: inout [String: JSONValue], git: GitService) async {
        if let paths = try? await git.changedPaths(worktree.url), !paths.isEmpty {
            row["uncommitted"] = list(paths)
        }
        if let status = try? await git.status(worktree.url, compareRef: worktree.baseBranch) {
            row["commits_ahead"] = .number(Double(status.ahead))
            row["commits_behind"] = .number(Double(status.behind))
        }
        if let commits = try? await git.commitSubjects(since: worktree.baseBranch, in: worktree.url, limit: commitLimit),
           !commits.isEmpty {
            row["commits"] = .array(commits.map { .string($0) })
        }
        if let files = try? await git.filesChanged(since: worktree.baseBranch, in: worktree.url), !files.isEmpty {
            row["files_changed_since_base"] = list(files)
        }
    }

    /// At most `fileLimit` entries, and how many more there are.
    private static func list(_ items: [String]) -> JSONValue {
        let shown = items.prefix(fileLimit).map { JSONValue.string($0) }
        guard items.count > fileLimit else { return .array(shown) }
        return .array(shown + [.string(localized("… en nog \(items.count - fileLimit)"))])
    }

    static func time(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current))
    }

    static func clip(_ text: String, _ limit: Int) -> String {
        text.count <= limit ? text : String(text.prefix(limit)) + "…"
    }
}
