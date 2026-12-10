import Foundation

/// Everything the main screen needs at one moment (PLAN, fase 7 task 5): projects and areas, the repos and
/// worktrees, the sessions, the orchestrator's goals and what waits for the user. The app makes it from the
/// database, the sessions and the orchestrator; `Workspace` turns it into the tree, the board and *Voor jou*.
public struct WorkspaceSnapshot: Sendable {
    public var projects: [Project] = []
    public var areas: [Area] = []
    /// Paths per area id.
    public var paths: [Int64: [AreaPath]] = [:]
    public var repos: [Repo] = []
    /// The project of each repo id.
    public var projectOfRepo: [Int64: Int64] = [:]
    /// Kestrel's worktrees, without the orchestrator's own and without removed ones.
    public var worktrees: [Worktree] = []
    public var sessions: [Session] = []
    /// The goals that run (not done or stopped).
    public var goals: [OrchestratorGoal] = []
    /// Subtasks per goal id.
    public var tasks: [Int64: [OrchestratorTask]] = [:]
    /// Done goals whose pull requests wait to be merged.
    public var goalsToMerge: [OrchestratorGoal] = []
    /// Open permission requests, questions and plans.
    public var requests: [PendingRequest] = []
    /// Messages of an orchestrator to a session the user started, waiting for approval.
    public var cards: [MessageCard] = []
    /// What a session does now, by session id, e.g. `Bash(npm test)`.
    public var activity: [Int64: String] = [:]
    /// Sessions at work: a turn runs, or subagents do after it.
    public var working: Set<Int64> = []

    public init() {}
}

/// Where a goal or feature stands, for the tree and the board.
public enum AgentState: String, Sendable, CaseIterable {
    /// In the plan of a goal, not started.
    case planned
    case queued
    case running
    /// An orchestrator between events: it wakes up when something happens.
    case sleeping
    case waiting
    case review
    /// The turn is over without changes to look at, or there is no session yet.
    case idle
    case prOpen
    case merged
    case done
    case failed
    case stopped

    public var displayName: String {
        switch self {
        case .planned: localized("Gepland")
        case .queued: localized("In wachtrij")
        case .running: localized("Bezig")
        case .sleeping: localized("Slaapt")
        case .waiting: localized("Wacht op jou")
        case .review: localized("Review")
        case .idle: localized("Gereed")
        case .prOpen: localized("PR open")
        case .merged: localized("Gemerged")
        case .done: localized("Klaar")
        case .failed: localized("Fout")
        case .stopped: localized("Gestopt")
        }
    }

    public var column: BoardColumn {
        switch self {
        case .planned: .planned
        case .queued, .running, .sleeping, .idle, .failed, .stopped: .busy
        case .waiting: .waiting
        case .review: .review
        case .prOpen, .merged, .done: .finished
        }
    }

    /// Nothing happens and nothing waits: hidden with *Alleen wat loopt*.
    public var isQuiet: Bool {
        switch self {
        case .merged, .done, .stopped, .idle, .planned: true
        default: false
        }
    }
}

/// A column of the board.
public enum BoardColumn: String, Sendable, CaseIterable, Identifiable {
    case planned, busy, waiting, review, finished

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .planned: localized("Gepland")
        case .busy: localized("Bezig")
        case .waiting: localized("Wacht op jou")
        case .review: localized("Review")
        case .finished: localized("PR en klaar")
        }
    }
}

/// A row of the tree: a goal with its orchestrator, a subtask of a goal, or an own feature.
public struct AgentNode: Identifiable, Sendable, Hashable {
    public enum Kind: Hashable, Sendable {
        case goal(Int64)
        case task(goalId: Int64, taskId: Int64)
        /// A worktree the user started (or one of a goal that ended).
        case feature(worktreeId: Int64)
    }

    public var kind: Kind
    public var title: String
    /// What it is: "doel", "deeltaak 2", "eigen feature".
    public var role: String
    public var model: ModelChoice?
    public var state: AgentState
    /// What the agent does now, while it works.
    public var now: String?
    public var projectId: Int64
    public var areaId: Int64
    public var repoId: Int64
    public var goalId: Int64?
    public var worktreeId: Int64?
    public var sessionId: Int64?
    public var branch: String?
    /// Subtasks of a goal.
    public var children: [AgentNode] = []
    public var createdAt: Date

    public var id: String {
        switch kind {
        case .goal(let id): "goal-\(id)"
        case .task(_, let taskId): "task-\(taskId)"
        case .feature(let worktreeId): "feature-\(worktreeId)"
        }
    }

    public var isGoal: Bool {
        if case .goal = kind { return true }
        return false
    }

    /// Itself and its subtasks.
    public var flattened: [AgentNode] { [self] + children.flatMap(\.flattened) }
}

/// An area with what runs in it.
public struct AreaBranch: Identifiable, Sendable {
    public var area: Area
    public var paths: [AreaPath]
    /// Goals first, oldest first; then own features, oldest first.
    public var nodes: [AgentNode]

    public var id: Int64 { area.id ?? -1 }
}

/// A project with its areas; *Meerdere onderdelen* comes last.
public struct ProjectBranch: Identifiable, Sendable {
    public var project: Project
    public var repoIds: [Int64]
    public var areas: [AreaBranch]

    public var id: Int64 { project.id ?? -1 }
    public var nodes: [AgentNode] { areas.flatMap(\.nodes) }
}

/// Something that waits for the user, for *Voor jou* (Kaarten in the design).
public struct WaitingItem: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable {
        /// A tool call that needs permission.
        case approval
        case question
        /// A plan of a session (`ExitPlanMode`).
        case plan
        /// The plan of a goal, before its orchestrator starts anything.
        case goalPlan
        /// A message of an orchestrator to a session the user started.
        case message
        /// An own feature whose agent is done and has changes to look at.
        case review
        case failed
        /// A subagent wants a heavier model while the budget runs low (*Ander model*).
        case model
        /// Toezicht or the user paused a session (decision Y).
        case paused
        /// The orchestrator asks for more budget.
        case budget
        /// A goal is done; its pull requests wait to be merged in the proposed order.
        case goalDone

        public var displayName: String {
            switch self {
            case .approval: localized("Toestemming")
            case .model: localized("Model")
            case .paused: localized("Gepauzeerd")
            case .budget: localized("Budget")
            case .goalDone: localized("Doel klaar")
            case .question: localized("Vraag")
            case .plan, .goalPlan: localized("Plan")
            case .message: localized("Bericht")
            case .review: localized("Review")
            case .failed: localized("Fout")
            }
        }
    }

    public enum Reference: Hashable, Sendable {
        case request(Int64)
        case goal(Int64)
        case card(UUID)
        case session(Int64)
    }

    public var kind: Kind
    public var reference: Reference
    /// The goal or feature it belongs to.
    public var title: String
    /// What it is about: the command, the question, the first line of a plan or message, the error.
    public var detail: String
    public var since: Date
    public var projectId: Int64
    public var areaId: Int64
    /// The node in the tree it belongs to.
    public var nodeId: String
    public var sessionId: Int64?
    public var goalId: Int64?
    public var worktreeId: Int64?

    public var id: String {
        switch reference {
        case .request(let id): "request-\(id)"
        case .goal(let id): "goal-\(kind.rawValue)-\(id)"
        case .card(let id): "card-\(id.uuidString)"
        case .session(let id): "session-\(kind.rawValue)-\(id)"
        }
    }
}

/// The main screen's model: the tree per project and area, the board, and what waits for the user.
public struct Workspace: Sendable {
    public let snapshot: WorkspaceSnapshot
    /// Projects by name.
    public let projects: [ProjectBranch]
    /// Oldest first.
    public let waiting: [WaitingItem]

    public init(_ snapshot: WorkspaceSnapshot) {
        self.snapshot = snapshot
        let builder = Builder(snapshot)
        projects = builder.projects()
        waiting = builder.waiting(in: projects)
    }

    // MARK: Finding

    public func project(_ id: Int64?) -> ProjectBranch? {
        projects.first { $0.project.id == id }
    }

    public func area(_ id: Int64?) -> AreaBranch? {
        for project in projects {
            if let match = project.areas.first(where: { $0.area.id == id }) { return match }
        }
        return nil
    }

    /// Every node, goals followed by their subtasks.
    public var allNodes: [AgentNode] { projects.flatMap(\.nodes).flatMap(\.flattened) }

    public func node(id: String) -> AgentNode? {
        allNodes.first { $0.id == id }
    }

    /// The node a worktree belongs to: a subtask or a feature.
    public func node(worktreeId: Int64) -> AgentNode? {
        allNodes.first { $0.worktreeId == worktreeId && !$0.isGoal }
    }

    /// The node a session belongs to: the goal of an orchestrator session, or the node of its worktree.
    public func node(sessionId: Int64) -> AgentNode? {
        if let goal = allNodes.first(where: { $0.isGoal && $0.sessionId == sessionId }) { return goal }
        guard let session = snapshot.sessions.first(where: { $0.id == sessionId }) else { return nil }
        return node(worktreeId: session.worktreeId)
    }

    /// The repos a goal or feature in an area can work in (PLAN, besluit T): those of its paths, else every repo of
    /// the project. With more than one the user picks.
    public func repoIds(areaId: Int64) -> [Int64] {
        guard let branch = area(areaId) else { return [] }
        var seen = Set<Int64>()
        let own = branch.paths.map(\.repoId).filter { seen.insert($0).inserted }
        return own.isEmpty ? (project(branch.area.projectId)?.repoIds ?? []) : own
    }

    /// "Project › Onderdeel".
    public func place(projectId: Int64, areaId: Int64) -> String {
        let project = project(projectId)?.project.name ?? ""
        let area = area(areaId)?.area.displayName ?? ""
        return [project, area].filter { !$0.isEmpty }.joined(separator: " › ")
    }

    // MARK: Counting

    /// Agents at work: sessions with a running turn, orchestrators included.
    public func busyCount(_ nodes: [AgentNode]) -> Int {
        nodes.flatMap(\.flattened).filter { $0.state == .running }.count
    }

    public var busyCount: Int { busyCount(projects.flatMap(\.nodes)) }

    public func waiting(projectId: Int64) -> [WaitingItem] { waiting.filter { $0.projectId == projectId } }
    public func waiting(areaId: Int64) -> [WaitingItem] { waiting.filter { $0.areaId == areaId } }

    // MARK: Board

    /// The features (subtasks and own features) per column, oldest first. Goals are not on the board: their
    /// features are.
    public func board(_ nodes: [AgentNode]) -> [BoardColumn: [AgentNode]] {
        let features = nodes.flatMap(\.flattened).filter { !$0.isGoal }
        return Dictionary(grouping: features, by: \.state.column)
    }
}

// MARK: - Building

private struct Builder {
    let snapshot: WorkspaceSnapshot
    let sessionsByWorktree: [Int64: [Session]]
    let sessionById: [Int64: Session]
    let repoById: [Int64: Repo]
    let areaById: [Int64: Area]
    /// The *Meerdere onderdelen* area per project id.
    let crossArea: [Int64: Int64]

    init(_ snapshot: WorkspaceSnapshot) {
        self.snapshot = snapshot
        sessionsByWorktree = Dictionary(grouping: snapshot.sessions, by: \.worktreeId)
        sessionById = Dictionary(snapshot.sessions.compactMap { s in s.id.map { ($0, s) } }, uniquingKeysWith: { a, _ in a })
        repoById = Dictionary(snapshot.repos.compactMap { r in r.id.map { ($0, r) } }, uniquingKeysWith: { a, _ in a })
        areaById = Dictionary(snapshot.areas.compactMap { a in a.id.map { ($0, a) } }, uniquingKeysWith: { a, _ in a })
        var cross: [Int64: Int64] = [:]
        for area in snapshot.areas where area.isCross {
            if let id = area.id { cross[area.projectId] = id }
        }
        crossArea = cross
    }

    /// The area something in a repo belongs to: its own when it is one of the repo's project, else *Meerdere
    /// onderdelen* of that project (an empty `areaId`, or an area that was deleted).
    func place(repoId: Int64, areaId: Int64?) -> (project: Int64, area: Int64)? {
        guard let project = snapshot.projectOfRepo[repoId] else { return nil }
        if let areaId, let area = areaById[areaId], area.projectId == project { return (project, areaId) }
        guard let cross = crossArea[project] else { return nil }
        return (project, cross)
    }

    // MARK: Nodes

    func projects() -> [ProjectBranch] {
        var nodesByArea: [Int64: [AgentNode]] = [:]
        var owned = Set<Int64>()
        for goal in snapshot.goals.sorted(by: { $0.createdAt < $1.createdAt }) {
            guard let node = goalNode(goal) else { continue }
            owned.formUnion(node.children.compactMap(\.worktreeId))
            nodesByArea[node.areaId, default: []].append(node)
        }
        for worktree in snapshot.worktrees.sorted(by: { $0.createdAt < $1.createdAt })
        where !worktree.isOrchestrator && worktree.status != .removed {
            guard let id = worktree.id, !owned.contains(id), let node = featureNode(worktree) else { continue }
            nodesByArea[node.areaId, default: []].append(node)
        }
        let reposByProject = Dictionary(grouping: snapshot.projectOfRepo, by: \.value).mapValues { $0.map(\.key).sorted() }
        return snapshot.projects
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .compactMap { project in
                guard let projectId = project.id else { return nil }
                let areas = snapshot.areas
                    .filter { $0.projectId == projectId }
                    .sorted { lhs, rhs in
                        if lhs.isCross != rhs.isCross { return !lhs.isCross }
                        if lhs.sortOrder != rhs.sortOrder { return lhs.sortOrder < rhs.sortOrder }
                        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                    }
                    .map { area in
                        AreaBranch(area: area, paths: snapshot.paths[area.id ?? -1] ?? [], nodes: nodesByArea[area.id ?? -1] ?? [])
                    }
                return ProjectBranch(project: project, repoIds: reposByProject[projectId] ?? [], areas: areas)
            }
    }

    func goalNode(_ goal: OrchestratorGoal) -> AgentNode? {
        guard let goalId = goal.id, let place = place(repoId: goal.repoId, areaId: goal.areaId) else { return nil }
        let session = goal.sessionId.flatMap { sessionById[$0] }
        let working = goal.sessionId.map { snapshot.working.contains($0) } ?? false
        let hasCards = snapshot.cards.contains { $0.goalId == goalId }
        let state: AgentState
        switch goal.status {
        case .awaitingApproval: state = .waiting
        case .planning: state = session?.status == .failed ? .failed : (session?.status == .queued ? .queued : .running)
        case .running:
            if session?.status == .failed { state = .failed }
            else if hasCards || session?.status == .waiting { state = .waiting }
            else if working || session?.status == .running { state = .running }
            else { state = .sleeping }
        case .done: state = .done
        case .stopped: state = .stopped
        }
        let children = (snapshot.tasks[goalId] ?? [])
            .sorted { ($0.step, $0.number) < ($1.step, $1.number) }
            .compactMap { taskNode($0, goal: goal, place: place) }
        return AgentNode(kind: .goal(goalId), title: goal.title, role: localized("doel"), model: session?.model,
                         state: state, now: working ? goal.sessionId.flatMap { snapshot.activity[$0] } : nil,
                         projectId: place.project, areaId: place.area, repoId: goal.repoId, goalId: goalId,
                         worktreeId: nil, sessionId: goal.sessionId, branch: nil, children: children,
                         createdAt: goal.createdAt)
    }

    func taskNode(_ task: OrchestratorTask, goal: OrchestratorGoal, place: (project: Int64, area: Int64)) -> AgentNode? {
        guard let taskId = task.id, let goalId = goal.id else { return nil }
        let worktree = task.worktreeId.flatMap { id in snapshot.worktrees.first { $0.id == id } }
        let session = task.sessionId.flatMap { sessionById[$0] } ?? worktree.flatMap(mainSession)
        let state: AgentState
        switch task.status {
        case .planned: state = .planned
        case .started: state = featureState(worktree: worktree, session: session)
        case .done:
            switch worktree?.status {
            case .prOpen: state = .prOpen
            case .merged: state = .merged
            default: state = .done
            }
        case .stopped: state = .stopped
        }
        return AgentNode(kind: .task(goalId: goalId, taskId: taskId), title: task.title,
                         role: localized("deeltaak \(task.number)"), model: session?.model, state: state,
                         now: now(session), projectId: place.project, areaId: place.area, repoId: goal.repoId,
                         goalId: goalId, worktreeId: task.worktreeId, sessionId: session?.id, branch: worktree?.branch,
                         createdAt: task.createdAt)
    }

    func featureNode(_ worktree: Worktree) -> AgentNode? {
        guard let id = worktree.id, let place = place(repoId: worktree.repoId, areaId: worktree.areaId) else { return nil }
        let session = mainSession(worktree)
        return AgentNode(kind: .feature(worktreeId: id), title: session?.title ?? worktree.branch,
                         role: localized("eigen feature"), model: session?.model,
                         state: featureState(worktree: worktree, session: session), now: now(session),
                         projectId: place.project, areaId: place.area, repoId: worktree.repoId, goalId: nil,
                         worktreeId: id, sessionId: session?.id, branch: worktree.branch, createdAt: worktree.createdAt)
    }

    /// The session that writes in the worktree; else the latest one that is open; else the latest.
    func mainSession(_ worktree: Worktree) -> Session? {
        let sessions = (sessionsByWorktree[worktree.id ?? -1] ?? []).sorted { $0.startedAt < $1.startedAt }
        return sessions.first { $0.status != .done && !$0.planOnly }
            ?? sessions.last { $0.status != .done }
            ?? sessions.last
    }

    func featureState(worktree: Worktree?, session: Session?) -> AgentState {
        switch session?.status {
        case .waiting: return .waiting
        case .running: return .running
        case .queued: return .queued
        case .failed: return .failed
        default: break
        }
        switch worktree?.status {
        case .merged: return .merged
        case .prOpen: return .prOpen
        default: break
        }
        switch session?.status {
        case .review: return .review
        case .done: return .done
        default: return .idle
        }
    }

    func now(_ session: Session?) -> String? {
        guard let id = session?.id, snapshot.working.contains(id) || session?.status == .running else { return nil }
        return snapshot.activity[id]
    }

    // MARK: Waiting

    func waiting(in projects: [ProjectBranch]) -> [WaitingItem] {
        let nodes = projects.flatMap(\.nodes).flatMap(\.flattened)
        let goalBySession = Dictionary(nodes.filter(\.isGoal).compactMap { n in n.sessionId.map { ($0, n) } },
                                       uniquingKeysWith: { a, _ in a })
        let byWorktree = Dictionary(nodes.filter { !$0.isGoal }.compactMap { n in n.worktreeId.map { ($0, n) } },
                                    uniquingKeysWith: { a, _ in a })
        func node(session id: Int64) -> AgentNode? {
            if let goal = goalBySession[id] { return goal }
            return sessionById[id].flatMap { byWorktree[$0.worktreeId] }
        }
        var items: [WaitingItem] = []
        for record in snapshot.requests where record.isOpen {
            guard let id = record.id, let owner = node(session: record.sessionId) else { continue }
            let request = record.request
            let kind: WaitingItem.Kind = switch record.kind {
            case .tool: .approval
            case .question: .question
            case .plan: .plan
            case .model: .model
            }
            let detail: String = switch record.kind {
            case .tool: request.summary
            case .question: request.questions.first?.question ?? request.wantsTo
            case .plan: Self.firstLine(request.plan) ?? request.wantsTo
            case .model: localized("Hulpagent wil \(ModelChoice(cliModel: request.input["model"]?.string)?.shortName ?? "?") · \(record.details ?? "")")
            }
            items.append(item(kind, .request(id), owner, detail: detail, since: record.createdAt, sessionId: record.sessionId))
        }
        for goal in snapshot.goals where goal.status == .awaitingApproval {
            guard let id = goal.id, let owner = nodes.first(where: { $0.kind == .goal(id) }) else { continue }
            let since = goal.sessionId.flatMap { sessionById[$0]?.lastActivityAt } ?? goal.createdAt
            items.append(item(.goalPlan, .goal(id), owner, detail: Self.firstLine(goal.planSummary) ?? goal.title,
                              since: since, sessionId: goal.sessionId))
        }
        for goal in snapshot.goals where goal.status.isActive {
            guard let id = goal.id, let request = goal.budgetRequest,
                  let owner = nodes.first(where: { $0.kind == .goal(id) }) else { continue }
            items.append(item(.budget, .goal(id), owner, detail: localized("Naar \(Money.format(request.amountUsd)): \(request.reason)"),
                              since: request.at, sessionId: goal.sessionId))
        }
        for goal in snapshot.goalsToMerge {
            guard let id = goal.id, let plan = goal.mergePlan, let place = place(repoId: goal.repoId, areaId: goal.areaId) else { continue }
            let detail = plan.state == .stopped ? (plan.problem ?? "")
                : plan.state == .merging ? localized("Wordt gemerged…")
                : localized("De orchestrator stelt een mergevolgorde voor (\(plan.steps.count) pull requests).")
            items.append(WaitingItem(kind: .goalDone, reference: .goal(id), title: goal.title, detail: detail,
                                     since: goal.endedAt ?? goal.createdAt, projectId: place.project, areaId: place.area,
                                     nodeId: "goal-\(id)", sessionId: nil, goalId: id, worktreeId: nil))
        }
        for session in snapshot.sessions where session.status != .done {
            guard let id = session.id, let pause = session.pause, let owner = node(session: id) else { continue }
            items.append(item(.paused, .session(id), owner, detail: pause.text, since: pause.at, sessionId: id))
        }
        for card in snapshot.cards {
            guard let owner = nodes.first(where: { $0.kind == .goal(card.goalId) }) else { continue }
            var waiting = item(.message, .card(card.id), owner, detail: Self.firstLine(card.text) ?? card.branch,
                               since: card.createdAt, sessionId: nil)
            waiting.worktreeId = card.worktreeId
            items.append(waiting)
        }
        for owner in nodes where owner.state == .failed || (owner.state == .review && !Self.isTask(owner)) {
            guard let sessionId = owner.sessionId, let session = sessionById[sessionId] else { continue }
            if owner.state == .failed {
                let detail = Self.firstLine(session.lastError) ?? localized("De sessie stopte met een fout.")
                items.append(item(.failed, .session(sessionId), owner, detail: detail, since: session.lastActivityAt,
                                  sessionId: sessionId))
            } else {
                items.append(item(.review, .session(sessionId), owner, detail: owner.branch ?? "",
                                  since: session.lastActivityAt, sessionId: sessionId))
            }
        }
        return items.sorted { ($0.since, $0.id) < ($1.since, $1.id) }
    }

    func item(_ kind: WaitingItem.Kind, _ reference: WaitingItem.Reference, _ owner: AgentNode, detail: String,
              since: Date, sessionId: Int64?) -> WaitingItem {
        WaitingItem(kind: kind, reference: reference, title: owner.title, detail: detail, since: since,
                    projectId: owner.projectId, areaId: owner.areaId, nodeId: owner.id, sessionId: sessionId,
                    goalId: owner.goalId, worktreeId: owner.worktreeId)
    }

    /// A subtask: its orchestrator reviews its work, not the user.
    static func isTask(_ node: AgentNode) -> Bool {
        if case .task = node.kind { return true }
        return false
    }

    static func firstLine(_ text: String?) -> String? {
        guard let text else { return nil }
        let line = text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        // Markdown headings and bullets say nothing on one line.
        return line.map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#*- ")) }
    }
}
