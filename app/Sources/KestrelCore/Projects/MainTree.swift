import Foundation

/// The filter above the tree (spec, *Het hoofdscherm*): everything, what is busy (at work or in the queue), or what
/// waits for you.
public enum TreeFilter: String, Sendable, CaseIterable {
    case all, busy, waiting

    public var displayName: String {
        switch self {
        case .all: localized("Alles")
        case .busy: localized("Bezig")
        case .waiting: localized("Wacht op jou")
        }
    }
}

/// How the user looks at the tree: the filter, the search field and what they folded.
public struct TreeOptions: Sendable, Equatable {
    public var filter: TreeFilter
    /// The search field above the tree: agents by name or branch, or a whole project by its name.
    public var query: String
    /// Rows the user folded, by row id. With a filter or a search everything is open.
    public var collapsed: Set<String>

    public init(filter: TreeFilter = .all, query: String = "", collapsed: Set<String> = []) {
        self.filter = filter
        self.query = query
        self.collapsed = collapsed
    }

    /// A filter or a search hides rows: then every row is open, so nothing that matches stays folded away.
    public var isFiltering: Bool {
        filter != .all || !query.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// How many agents are busy, wait for you, failed, are ready for review or are done: under one row (every layer)
/// or in a project.
public struct TreeCounts: Sendable, Equatable {
    public var busy = 0
    /// Standing still until you answer, approve or let it go on; not the failed ones and not the reviews.
    public var waiting = 0
    public var failed = 0
    /// Main agents that are done and ready for your review.
    public var reviews = 0
    /// Done, merged, or handed in to their main agent.
    public var done = 0

    public init(busy: Int = 0, waiting: Int = 0, failed: Int = 0, reviews: Int = 0, done: Int = 0) {
        self.busy = busy
        self.waiting = waiting
        self.failed = failed
        self.reviews = reviews
        self.done = done
    }

    public var isEmpty: Bool { busy + waiting + failed + reviews + done == 0 }

    static func + (a: TreeCounts, b: TreeCounts) -> TreeCounts {
        TreeCounts(busy: a.busy + b.busy, waiting: a.waiting + b.waiting, failed: a.failed + b.failed,
                   reviews: a.reviews + b.reviews, done: a.done + b.done)
    }
}

/// What a row shows on the right: how long it has been going, or a word ("klaar", "fout", "PR #42").
public enum TreeTrailing: Sendable, Equatable {
    case since(Date)
    case text(String)
}

/// One row of the tree: a main agent, a delegated agent or a helper (Claude's own subagent), at its depth.
public struct TreeRow: Identifiable, Sendable, Equatable {
    public enum Item: Sendable, Equatable {
        case agent(AgentNode)
        case helper(SubagentNode, sessionId: Int64)
        /// "en nog 3 eerdere hulpagents": finished helpers beyond the latest few.
        case more(count: Int, sessionId: Int64)
    }

    public var item: Item
    public var depth: Int
    public var state: AgentState
    /// Something is under it, shown or not.
    public var hasChildren: Bool
    public var isOpen: Bool
    /// Every agent under it, at every layer; not filtered.
    public var below: TreeCounts
    /// The second line: what it does now, asks, or how it ended.
    public var line: String
    public var trailing: TreeTrailing?
    /// One of its questions or requests waits for the user: the row gets *Beantwoorden*.
    public var canAnswer: Bool
    public var id: String

    /// The agent node this row is, or the one a helper works for.
    public var node: AgentNode? {
        if case .agent(let node) = item { return node }
        return nil
    }

    public var title: String {
        switch item {
        case .agent(let node): node.title
        case .helper(let helper, _): helper.label
        case .more(let count, _): count == 1 ? localized("en nog 1 eerdere hulpagent")
            : localized("en nog \(count) eerdere hulpagents")
        }
    }

    public var model: ModelChoice? {
        switch item {
        case .agent(let node): node.model
        case .helper(let helper, _): helper.modelChoice
        case .more: nil
        }
    }

    /// Which helper agent a helper's row is, e.g. `explorer` or `general-purpose`; nil for an agent and for a command.
    public var helperKind: String? {
        guard case .helper(let helper, _) = item, helper.kind == .agent, !helper.name.isEmpty else { return nil }
        return helper.name
    }

    /// A helper that ended, with nothing under it that still works or waits: one light line with ↳, so it does not
    /// look like a delegated agent (Besluiten, *Afgeronde hulpagents in de boom*). One that failed keeps its dot and
    /// its reason.
    public var isFinishedHelper: Bool {
        guard case .helper = item, !canAnswer, below.busy + below.waiting == 0 else { return false }
        return state == .done || state == .stopped
    }

    /// An agent with nothing more to do and nothing under it that works or waits: its work can be merged.
    public var isSettled: Bool {
        switch state {
        case .handedIn, .idle, .done, .merged: below.busy + below.waiting == 0
        default: false
        }
    }

    /// Some delegated agents among these rows are not done yet. Then *Nalopen* comes under *Zijn agents* (Besluiten,
    /// *Nalopen*). Helpers do not count: they come and go within a turn, and the boxes would keep changing places.
    public static func hasAgentsOut(_ rows: [TreeRow]) -> Bool {
        rows.contains { $0.node != nil && !$0.isSettled }
    }
}

/// The agents of one repo under its heading, in a project with more repos; in a project with one repo the only
/// group, without a heading (Besluiten, *Repo's in de boom*).
public struct RepoGroup: Identifiable, Sendable {
    /// Nil when the project has one repo: then there is no heading.
    public var repo: Repo?
    public var rows: [TreeRow]

    public var id: String { repo?.id.map { "repo-\($0)" } ?? "repo" }
}

/// A project in the tree: its rows as they show now, per repo, and what goes on in it.
public struct ProjectTree: Identifiable, Sendable {
    public var branch: ProjectBranch
    /// One per repo in a project with more repos, also for a repo without agents unless a filter or search hides
    /// rows; one without a heading in a project with one repo.
    public var groups: [RepoGroup]
    /// Every agent of the project, with the helpers; not filtered.
    public var counts: TreeCounts

    public var id: Int64 { branch.id }
    public var project: Project { branch.project }
    /// Every row in view, top to bottom.
    public var rows: [TreeRow] { groups.flatMap(\.rows) }
    /// The project shows a heading per repo.
    public var showsRepos: Bool { groups.contains { $0.repo != nil } }
}

/// The left column of the main screen (spec, *Het hoofdscherm*): per project the tree of main
/// agent › delegated agent › helper, every layer foldable (Besluiten, *Hoofdscherm: de boom*), with the filters and the
/// search field. Counts are over everything, whatever is shown.
public struct MainTree: Sendable {
    public let projects: [ProjectTree]
    /// Every project together: the status line at the top.
    public let counts: TreeCounts

    /// Finished helpers the main agent started, beyond the latest this many, become one *en nog …* row.
    public static let keepFinishedHelpers = 5

    /// `helpers` are the subagent trees by session id.
    public init(workspace: Workspace, helpers: [Int64: AgentTree], options: TreeOptions = TreeOptions()) {
        let builder = TreeBuilder(workspace: workspace, helpers: helpers, options: options)
        projects = workspace.projects.compactMap(builder.project)
        counts = projects.reduce(TreeCounts()) { $0 + $1.counts }
    }

    /// Every row in view, top to bottom: for ↑↓.
    public var rows: [TreeRow] { projects.flatMap(\.rows) }

    public func row(id: String) -> TreeRow? { rows.first { $0.id == id } }

    /// The row above a row, at a lower depth: ← from a child goes to it.
    public func parent(of id: String) -> TreeRow? {
        for project in projects {
            guard let index = project.rows.firstIndex(where: { $0.id == id }) else { continue }
            let depth = project.rows[index].depth
            return project.rows[..<index].last { $0.depth < depth }
        }
        return nil
    }

    /// The id of a helper's row.
    public static func helperRowId(sessionId: Int64, taskId: String) -> String { "helper-\(sessionId)-\(taskId)" }
}

// MARK: - Building

private struct TreeBuilder {
    let workspace: Workspace
    let helpers: [Int64: AgentTree]
    let options: TreeOptions
    let query: String
    /// The first thing each node waits on, oldest first.
    let waitingByNode: [String: WaitingItem]
    /// Open requests of helpers, by session and task.
    let helperRequests: [Int64: [String: PendingRequest]]

    init(workspace: Workspace, helpers: [Int64: AgentTree], options: TreeOptions) {
        self.workspace = workspace
        self.helpers = helpers
        self.options = options
        query = SearchIndex.normalize(options.query)
        var waiting: [String: WaitingItem] = [:]
        for item in workspace.waiting where waiting[item.nodeId] == nil { waiting[item.nodeId] = item }
        waitingByNode = waiting
        var requests: [Int64: [String: PendingRequest]] = [:]
        for request in workspace.snapshot.requests where request.isOpen {
            guard let agentId = request.agentId else { continue }
            if requests[request.sessionId]?[agentId] == nil { requests[request.sessionId, default: [:]][agentId] = request }
        }
        helperRequests = requests
    }

    /// The tree of one project, before filtering: every agent with what is under it.
    final class Branch {
        var row: TreeRow
        var children: [Branch] = []
        /// It passes the filter itself.
        var passesFilter = false
        /// Its name or branch has the search in it (true without a search).
        var passesQuery = false
        init(row: TreeRow) { self.row = row }
    }

    func project(_ branch: ProjectBranch) -> ProjectTree? {
        let projectMatches = !query.isEmpty && SearchIndex.normalize(branch.project.name).contains(query)
        let roots = agentBranches(branch.nodes)
        var counts = roots.reduce(TreeCounts()) { $0 + own($1.row) + $1.row.below }
        // What waits in the project chat has no row of its own: the project's row, which opens the chat, counts it.
        counts.waiting += workspace.waiting.filter { $0.isInProjectChat && $0.projectId == branch.id }.count
        let repos = workspace.repos(of: branch)
        var groups = repos.count > 1 ? repos.map { RepoGroup(repo: $0, rows: []) } : [RepoGroup(repo: nil, rows: [])]
        for root in roots {
            // A delegated agent shares its main agent's repo, so a root takes everything under it along.
            let index = groups.firstIndex { $0.repo?.id == root.row.node?.repoId } ?? 0
            flatten(root, projectMatches: projectMatches, into: &groups[index].rows)
        }
        // A search that matches nothing in a project leaves the project out.
        if !query.isEmpty, !projectMatches, groups.allSatisfy(\.rows.isEmpty) { return nil }
        // A filter or search hides the repos without a row; otherwise their heading stays, with its plus.
        if options.isFiltering, repos.count > 1 { groups.removeAll { $0.rows.isEmpty } }
        return ProjectTree(branch: branch, groups: groups, counts: counts)
    }

    // MARK: Agents

    func agentBranches(_ nodes: [AgentNode]) -> [Branch] {
        let present = Set(nodes.compactMap(\.worktreeId))
        let children = Dictionary(grouping: nodes.filter { $0.parentWorktreeId.map(present.contains) == true },
                                  by: { $0.parentWorktreeId! })
        func branch(_ node: AgentNode, depth: Int) -> Branch {
            let delegated = (children[node.worktreeId ?? -1] ?? []).map { branch($0, depth: depth + 1) }
            let helperBranches = node.sessionId.map { helperRows(sessionId: $0, depth: depth + 1) } ?? []
            let below = (delegated + helperBranches).reduce(TreeCounts()) { $0 + own($1.row) + $1.row.below }
            let state = node.state
            let waiting = waitingByNode[node.id]
            let row = TreeRow(item: .agent(node), depth: depth, state: state,
                              hasChildren: !delegated.isEmpty || !helperBranches.isEmpty, isOpen: true, below: below,
                              line: line(node, waiting: waiting, agentsBusy: delegated.contains { isBusy($0) },
                                         agentsSettled: delegated.allSatisfy(\.row.isSettled)),
                              trailing: trailing(node, waiting: waiting),
                              canAnswer: waiting.map { $0.kind == .question || $0.kind == .approval || $0.kind == .plan } ?? false,
                              id: node.id)
            let result = Branch(row: row)
            result.children = delegated + helperBranches
            mark(result)
            return result
        }
        return nodes.filter { $0.parentWorktreeId.map(present.contains) != true }.map { branch($0, depth: 0) }
    }

    /// A delegated agent, or something under it, still works.
    func isBusy(_ branch: Branch) -> Bool {
        branch.row.state == .running || branch.row.state == .queued || branch.row.below.busy > 0
    }

    /// "vraagt: ook in de detailweergave?", "wacht op zijn agents", "klaar, wacht op jouw review".
    func line(_ node: AgentNode, waiting: WaitingItem?, agentsBusy: Bool, agentsSettled: Bool) -> String {
        if let waiting, node.state != .failed {
            switch waiting.kind {
            case .question: return localized("vraagt: \(waiting.detail)")
            case .approval: return localized("vraagt toestemming: \(waiting.detail)")
            case .plan: return localized("legt een plan voor: \(waiting.detail)")
            case .paused: return localized("gepauzeerd: \(waiting.detail)")
            case .login: return localized("wacht tot je inlogt bij \(waiting.detail)")
            // A message waits at the project, not at an agent.
            case .review, .message: break
            case .failed: return waiting.detail
            }
        }
        switch node.state {
        case .new: return node.now ?? localized("wacht op je eerste bericht")
        case .queued: return node.queueReason?.treeLine ?? localized("in de wachtrij")
        case .running: return node.now ?? (agentsBusy ? localized("wacht op zijn agents") : localized("aan het werk"))
        case .waiting: return localized("wacht op jou")
        case .failed: return waiting?.detail ?? localized("De sessie stopte met een fout.")
        case .review, .handedIn, .awaitingAgents, .idle, .prOpen, .merged, .done, .stopped: break
        }
        if agentsBusy { return localized("wacht op zijn agents") }
        switch node.state {
        case .review: return localized("klaar, wacht op jouw review")
        case .handedIn: return localized("klaar, wacht op samenvoegen")
        case .awaitingAgents:
            return agentsSettled ? localized("agents klaar, nog niet samengevoegd") : localized("wacht op zijn agents")
        case .prOpen: return localized("PR open, wacht op jouw review")
        case .merged: return localized("gemerged")
        case .done: return localized("klaar")
        case .stopped: return localized("onderbroken, nog niet af")
        default: return node.sessionId == nil ? localized("nog geen gesprek") : localized("wacht op je bericht")
        }
    }

    func trailing(_ node: AgentNode, waiting: WaitingItem?) -> TreeTrailing? {
        switch node.state {
        case .failed: return .text(localized("fout"))
        case .merged, .done: return .text(localized("klaar"))
        case .prOpen, .review:
            if let number = node.prNumber { return .text(localized("PR #\(number)")) }
        default: break
        }
        if let waiting { return .since(waiting.since) }
        return node.state == .new ? nil : .since(node.since ?? node.createdAt)
    }

    // MARK: Helpers

    /// The helpers of a session, each with its own helpers under it. Of the finished ones the main agent started,
    /// only the latest few, unless a filter or search could need them. A background command shows only while it
    /// runs: once it ends there is nothing left to look at in the tree, and it is no helper to count (Besluiten,
    /// *Achtergrondcommando's in de boom*). Its run stays saved, and the call stays in the agent's conversation.
    func helperRows(sessionId: Int64, depth: Int) -> [Branch] {
        guard let tree = helpers[sessionId], !tree.isEmpty else { return [] }
        let requests = helperRequests[sessionId] ?? [:]
        func shown(_ nodes: [SubagentNode]) -> [SubagentNode] {
            nodes.filter { $0.kind != .command || $0.isRunning }
        }
        func branch(_ helper: SubagentNode, depth: Int) -> Branch {
            let children = shown(tree.children(of: helper.id)).map { branch($0, depth: depth + 1) }
            let request = requests[helper.id]
            let state = helper.state(waiting: request != nil)
            let below = children.reduce(TreeCounts()) { $0 + own($1.row) + $1.row.below }
            let row = TreeRow(item: .helper(helper, sessionId: sessionId), depth: depth, state: state,
                              hasChildren: !children.isEmpty, isOpen: true, below: below,
                              line: helperLine(helper, request: request),
                              trailing: helper.isRunning ? .since(request?.createdAt ?? helper.startedAt) : .text(helper.ending),
                              canAnswer: request != nil,
                              id: MainTree.helperRowId(sessionId: sessionId, taskId: helper.id))
            let result = Branch(row: row)
            result.children = children
            mark(result)
            return result
        }
        var top = shown(tree.children(of: nil)).map { branch($0, depth: depth) }
        guard !options.isFiltering else { return top }
        let finished = top.filter { !$0.row.state.isOpenWork && $0.row.below.busy + $0.row.below.waiting == 0 }
        let dropped = Set(finished.dropLast(MainTree.keepFinishedHelpers).map(\.row.id))
        guard !dropped.isEmpty else { return top }
        top.removeAll { dropped.contains($0.row.id) }
        let more = Branch(row: TreeRow(item: .more(count: dropped.count, sessionId: sessionId), depth: depth,
                                       state: .done, hasChildren: false, isOpen: true, below: TreeCounts(), line: "",
                                       trailing: nil, canAnswer: false, id: "more-\(sessionId)"))
        more.passesFilter = true
        more.passesQuery = true
        return [more] + top
    }

    func helperLine(_ helper: SubagentNode, request: PendingRequest?) -> String {
        if let request {
            let detail = request.request.question ?? request.request.summary
            return localized("vraagt: \(detail)")
        }
        if helper.stopRequested { return localized("stopt…") }
        switch helper.status {
        case .running: return helper.activity ?? helper.role
        case .done: return helper.kind == .command ? localized("klaar") : localized("verslag teruggegeven")
        // The word itself is on the right already (`SubagentNode.ending`).
        case .failed: return helper.report?.split(whereSeparator: \.isNewline).first.map(String.init) ?? localized("fout")
        case .stopped: return localized("niet afgemaakt")
        }
    }

    // MARK: Counting and filtering

    /// What one row adds to the counts: helpers that fail are their agent's business, not yours.
    func own(_ row: TreeRow) -> TreeCounts {
        var counts = TreeCounts()
        switch row.item {
        case .more: return counts
        case .agent:
            if row.state == .failed { counts.failed = 1 }
            else if row.state == .waiting || waitingByNode[row.id]?.kind.isBlocking == true { counts.waiting = 1 }
            else if row.state == .review { counts.reviews = 1 }
        case .helper:
            if row.state == .waiting { counts.waiting = 1 }
        }
        switch row.state {
        case .running: counts.busy = 1
        case .done, .merged, .handedIn: counts.done = 1
        default: break
        }
        return counts
    }

    func mark(_ branch: Branch) {
        branch.passesFilter = passesFilter(branch.row)
        branch.passesQuery = passesQuery(branch.row)
    }

    func passesFilter(_ row: TreeRow) -> Bool {
        switch options.filter {
        case .all: return true
        // An agent in the queue is on its way: under *Bezig*, also when the limit holds it back.
        case .busy: return row.state == .running || row.state == .queued
        case .waiting:
            let own = own(row)
            return own.waiting + own.failed + own.reviews > 0
        }
    }

    func passesQuery(_ row: TreeRow) -> Bool {
        guard !query.isEmpty else { return true }
        switch row.item {
        case .agent(let node):
            return SearchIndex.normalize(node.title).contains(query)
                || (node.branch.map { SearchIndex.normalize($0).contains(query) } ?? false)
        case .helper(let helper, _):
            return SearchIndex.normalize(helper.subject + " " + helper.name).contains(query)
        case .more:
            return false
        }
    }

    /// Adds the branch to the rows when it or something under it shows. In a project that matches the search,
    /// the search filters nothing.
    func flatten(_ branch: Branch, projectMatches: Bool, into rows: inout [TreeRow]) {
        guard shows(branch, projectMatches: projectMatches) else { return }
        var row = branch.row
        row.isOpen = options.isFiltering || !options.collapsed.contains(row.id)
        rows.append(row)
        guard row.isOpen else { return }
        for child in branch.children { flatten(child, projectMatches: projectMatches, into: &rows) }
    }

    func shows(_ branch: Branch, projectMatches: Bool) -> Bool {
        if branch.passesFilter, projectMatches || branch.passesQuery { return true }
        return branch.children.contains { shows($0, projectMatches: projectMatches) }
    }
}

extension AgentState {
    /// Something still happens or waits for the user.
    var isOpenWork: Bool {
        switch self {
        case .running, .waiting, .queued, .new, .awaitingAgents: true
        default: false
        }
    }
}
