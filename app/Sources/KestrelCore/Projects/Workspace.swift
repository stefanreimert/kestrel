import Foundation

/// Everything the main screen needs at one moment (spec, *Het hoofdscherm*): projects, the repos and worktrees, the
/// sessions and what waits for the user. The app makes it from the database and the sessions; `Workspace` turns it
/// into the tree and *Voor jou*.
public struct WorkspaceSnapshot: Sendable {
    public var projects: [Project] = []
    public var repos: [Repo] = []
    /// The project of each repo id.
    public var projectOfRepo: [Int64: Int64] = [:]
    /// Kestrel's worktrees, without removed ones.
    public var worktrees: [Worktree] = []
    public var sessions: [Session] = []
    /// Open permission requests, questions and plans.
    public var requests: [PendingRequest] = []
    /// The project chats: no agents, so not in the tree. What they wait for is in *Voor jou*, at their project.
    public var chats: [Session] = []
    /// Messages for agents that wait in a project chat for *Versturen* (Besluiten, *Projectchat stuurt berichten*).
    public var messages: [AgentMessage] = []
    /// What a session does now, by session id, e.g. `Bash(npm test)`.
    public var activity: [Int64: String] = [:]
    /// Sessions at work: a turn runs, or subagents do after it.
    public var working: Set<Int64> = []
    /// New agents before their first message.
    public var drafts: [AgentDraft] = []
    /// Worktrees whose setup script runs now.
    public var settingUp: Set<Int64> = []
    /// When the turn that runs now began, by session id.
    public var turnStarted: [Int64: Date] = [:]
    /// How far a session is in Claude's task list, by session id.
    public var progress: [Int64: TaskProgress] = [:]
    /// What stands out at a worktree (a conflict, something Toezicht saw), by worktree id.
    public var marks: [Int64: [AgentMark]] = [:]
    /// Why a queued session has not started yet, by session id (`SessionManager.queueReason`).
    public var queueReasons: [Int64: QueueReason] = [:]

    public init() {}
}

/// Where an agent stands, for the tree.
public enum AgentState: String, Sendable, CaseIterable {
    /// A new agent that waits for its first message.
    case new
    case queued
    case running
    case waiting
    /// A main agent that is done and has changes for you to look at.
    case review
    /// A delegated agent that is done and has changes: its main agent merges them, not you (`Handover`).
    case handedIn
    /// A main agent whose own turn is over while its agents still work or are not merged into its branch yet.
    case awaitingAgents
    /// The turn is over without changes to look at, or there is no session yet.
    case idle
    case prOpen
    case merged
    case done
    case failed
    case stopped

    public var displayName: String {
        switch self {
        case .new: localized("Nieuw")
        case .queued: localized("In wachtrij")
        case .running: localized("Bezig")
        case .waiting: localized("Wacht op jou")
        case .review: localized("Review")
        case .handedIn: localized("Wacht op samenvoegen")
        case .awaitingAgents: localized("Werk bij agents")
        case .idle: localized("In rust")
        case .prOpen: localized("PR open")
        case .merged: localized("Gemerged")
        case .done: localized("Klaar")
        case .failed: localized("Fout")
        case .stopped: localized("Gestopt")
        }
    }

    /// Nothing happens and nothing waits: hidden with *Alleen wat loopt*.
    public var isQuiet: Bool {
        switch self {
        case .merged, .done, .stopped, .idle: true
        default: false
        }
    }
}

/// A row of the tree: an agent in its worktree. Until phase 7 (revised) the tree is plain: project › agent.
public struct AgentNode: Identifiable, Sendable, Hashable {
    public enum Kind: Hashable, Sendable {
        /// A worktree with its agent.
        case feature(worktreeId: Int64)
        /// A new agent before its first message.
        case draft(UUID)

        /// The id of the node of this kind.
        public var nodeId: String {
            switch self {
            case .feature(let worktreeId): "feature-\(worktreeId)"
            case .draft(let id): "draft-\(id.uuidString)"
            }
        }
    }

    public var kind: Kind
    public var title: String
    public var model: ModelChoice?
    public var state: AgentState
    /// What the agent does now, while it works.
    public var now: String?
    public var projectId: Int64
    public var repoId: Int64
    public var worktreeId: Int64?
    public var sessionId: Int64?
    public var branch: String?
    public var createdAt: Date
    /// The main agent's worktree, for a delegated agent; it comes right under it in the tree.
    public var parentWorktreeId: Int64? = nil
    /// Whose move it is when its turn is over; a delegated agent makes no pull request of its own.
    public var handover: Handover = .main
    /// The open or merged pull request of its worktree.
    public var prNumber: Int? = nil
    public var port: Int? = nil
    /// Since when it stands as it does: the start of the turn that runs, else when it last did something.
    public var since: Date? = nil
    /// How far it is in its task list, while it has one.
    public var progress: TaskProgress? = nil
    /// Conflicts and what Toezicht saw, orange ones first.
    public var marks: [AgentMark] = []
    /// Why it is still in the queue, while it is.
    public var queueReason: QueueReason? = nil

    public var id: String { kind.nodeId }

    /// *Commit en PR…* in the header of an agent.
    public enum CommitButton: Sendable, Equatable {
        case hidden, plain
        /// The next step is yours: the work is done and has no pull request yet.
        case prominent
    }

    /// The one button for commit and pull request, the same on every tab (Besluiten, *Eén knop voor commit en PR*).
    /// Not while something runs or waits, not at a delegated agent, whose work goes to its main agent, and not while a
    /// main agent's own agents are still out: his menu has it then. `hasChanges`: the worktree differs from its base.
    public func commitButton(hasChanges: Bool) -> CommitButton {
        guard handover == .main else { return .hidden }
        return switch state {
        case .review: .prominent
        // New work goes into the open pull request.
        case .prOpen: .plain
        // You changed something yourself, or its turn failed halfway.
        case .idle, .failed, .stopped: hasChanges ? .plain : .hidden
        case .new, .queued, .running, .waiting, .handedIn, .awaitingAgents, .merged, .done: .hidden
        }
    }
}

/// A project with its agents.
public struct ProjectBranch: Identifiable, Sendable {
    public var project: Project
    public var repoIds: [Int64]
    /// New agents first (newest on top), then the agents oldest first.
    public var nodes: [AgentNode]

    public var id: Int64 { project.id ?? -1 }
}

/// Something that waits for the user, for *Voor jou* (Kaarten in the design).
public struct WaitingItem: Identifiable, Sendable, Hashable {
    public enum Kind: String, Sendable {
        /// A tool call that needs permission.
        case approval
        case question
        /// A plan of a session (`ExitPlanMode`).
        case plan
        /// An agent that is done and has changes to look at.
        case review
        case failed
        /// Toezicht or the user paused a session (Besluiten, *Pauzeren*).
        case paused
        /// An agent needs a login to a connection (Besluiten, *Koppelingen en inloggen*).
        case login
        /// A message for an agent, ready in the project chat; the agent gets it only when you send it.
        case message

        public var displayName: String {
            switch self {
            case .approval: localized("Toestemming")
            case .paused: localized("Gepauzeerd")
            case .login: localized("Inloggen")
            case .question: localized("Vraag")
            case .plan: localized("Plan")
            case .review: localized("Review")
            case .failed: localized("Fout")
            case .message: localized("Bericht")
            }
        }

        /// It waits until you act. A review does not block anything: the work is done.
        public var isBlocking: Bool { self != .review }
    }

    public enum Reference: Hashable, Sendable {
        case request(Int64)
        case session(Int64)
        /// A message in the project chat, by its tool call.
        case message(String)
    }

    public var kind: Kind
    public var reference: Reference
    /// The agent it belongs to; for the project chat what it is about: "aan Valuta" for a message, "voor Gmail" when it
    /// wants to read from that connection.
    public var title: String
    /// What it is about: the command, the question, the first line of a plan, the error.
    public var detail: String
    public var since: Date
    public var projectId: Int64
    /// The node in the tree it belongs to; `projectNodeId` for what is in the project chat.
    public var nodeId: String
    public var sessionId: Int64?
    public var worktreeId: Int64?

    public var id: String {
        switch reference {
        case .request(let id): "request-\(id)"
        case .session(let id): "session-\(kind.rawValue)-\(id)"
        case .message(let id): "message-\(id)"
        }
    }

    /// Its card is in the project chat.
    public var isInProjectChat: Bool { nodeId == Self.projectNodeId(projectId) }

    /// Stands for the project itself, whose chat has the card; no agent has this id.
    public static func projectNodeId(_ projectId: Int64) -> String { "project-\(projectId)" }
}

/// The main screen's model: the tree per project and what waits for the user.
public struct Workspace: Sendable {
    public let snapshot: WorkspaceSnapshot
    /// Projects by name.
    public let projects: [ProjectBranch]
    /// Everything in *Voor jou*: first what an agent stands still for, then what is ready for review, each oldest
    /// first. *Voor jou*, J, ⌘3 and the menu bar all walk it in this order, so an old review never comes before a
    /// fresh question.
    public let waiting: [WaitingItem]
    /// *Wacht op jou*: questions, approvals, plans, logins, paused and failed agents. An agent stands still until you act.
    /// This is the one number of the status line, *Voor jou*, the menu bar and the Dock.
    public let blocking: [WaitingItem]
    /// *Klaar voor review*: main agents that are done, with nothing of their agents still out.
    public let reviews: [WaitingItem]

    public init(_ snapshot: WorkspaceSnapshot) {
        self.snapshot = snapshot
        let builder = Builder(snapshot)
        projects = builder.projects()
        waiting = builder.waiting(in: projects)
        blocking = waiting.filter(\.kind.isBlocking)
        reviews = waiting.filter { !$0.kind.isBlocking }
    }

    /// How many of `blocking` are agents that stopped with an error.
    public var failedCount: Int { blocking.filter { $0.kind == .failed }.count }

    // MARK: Finding

    public func project(_ id: Int64?) -> ProjectBranch? {
        projects.first { $0.project.id == id }
    }

    /// The repos of a project by name, as `AppDatabase.repos(projectId:)` lists them: the order of the headings in
    /// the tree.
    public func repos(of branch: ProjectBranch) -> [Repo] {
        snapshot.repos.filter { branch.repoIds.contains($0.id ?? -1) }.sorted {
            switch $0.name.caseInsensitiveCompare($1.name) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: ($0.id ?? 0) < ($1.id ?? 0)
            }
        }
    }

    /// The repo to name beside the project, e.g. "Omzetting › monorepo": only in a project with more repos
    /// (Besluiten, *Repo's in de boom*).
    public func repoToShow(_ repoId: Int64?, projectId: Int64?) -> Repo? {
        guard let branch = project(projectId), branch.repoIds.count > 1 else { return nil }
        return snapshot.repos.first { $0.id == repoId && repoId != nil }
    }

    /// Every node.
    public var allNodes: [AgentNode] { projects.flatMap(\.nodes) }

    public func node(id: String) -> AgentNode? {
        allNodes.first { $0.id == id }
    }

    /// The node a worktree belongs to.
    public func node(worktreeId: Int64) -> AgentNode? {
        allNodes.first { $0.worktreeId == worktreeId }
    }

    /// The node of a session's worktree.
    public func node(sessionId: Int64) -> AgentNode? {
        guard let session = snapshot.sessions.first(where: { $0.id == sessionId }) else { return nil }
        return node(worktreeId: session.worktreeId)
    }

    // MARK: Counting

    /// Agents at work: sessions with a running turn.
    public func busyCount(_ nodes: [AgentNode]) -> Int {
        nodes.filter { $0.state == .running }.count
    }

    public var busyCount: Int { busyCount(allNodes) }

    public func waiting(projectId: Int64) -> [WaitingItem] { waiting.filter { $0.projectId == projectId } }
}

// MARK: - Building

private struct Builder {
    let snapshot: WorkspaceSnapshot
    let sessionsByWorktree: [Int64: [Session]]
    let sessionById: [Int64: Session]
    let handovers: Handovers

    init(_ snapshot: WorkspaceSnapshot) {
        self.snapshot = snapshot
        handovers = Handovers(snapshot.worktrees)
        sessionsByWorktree = Dictionary(grouping: snapshot.sessions, by: \.worktreeId)
        sessionById = Dictionary(snapshot.sessions.compactMap { s in s.id.map { ($0, s) } }, uniquingKeysWith: { a, _ in a })
    }

    // MARK: Nodes

    func projects() -> [ProjectBranch] {
        var nodesByProject: [Int64: [AgentNode]] = [:]
        for draft in snapshot.drafts.sorted(by: { $0.createdAt > $1.createdAt }) {
            nodesByProject[draft.projectId, default: []].append(draftNode(draft))
        }
        var agents: [AgentNode] = []
        for worktree in snapshot.worktrees.sorted(by: { $0.createdAt < $1.createdAt }) where worktree.status != .removed {
            if let node = featureNode(worktree) { agents.append(node) }
        }
        // A delegated agent right under its main agent; without one in view it stands on its own.
        let present = Set(agents.compactMap(\.worktreeId))
        let children = Dictionary(grouping: agents.filter { $0.parentWorktreeId.map(present.contains) == true },
                                  by: { $0.parentWorktreeId! })
        for node in agents where node.parentWorktreeId.map(present.contains) != true {
            nodesByProject[node.projectId, default: []].append(node)
            nodesByProject[node.projectId, default: []].append(contentsOf: children[node.worktreeId ?? -1] ?? [])
        }
        let reposByProject = Dictionary(grouping: snapshot.projectOfRepo, by: \.value).mapValues { $0.map(\.key).sorted() }
        return snapshot.projects
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            .compactMap { project in
                guard let projectId = project.id else { return nil }
                return ProjectBranch(project: project, repoIds: reposByProject[projectId] ?? [],
                                     nodes: nodesByProject[projectId] ?? [])
            }
    }

    func draftNode(_ draft: AgentDraft) -> AgentNode {
        AgentNode(kind: .draft(draft.id), title: draft.title, model: draft.model, state: .new,
                  now: draft.isStarting ? localized("maakt de worktree…") : localized("wacht op je eerste bericht"),
                  projectId: draft.projectId, repoId: draft.repoId, worktreeId: nil, sessionId: nil, branch: nil,
                  createdAt: draft.createdAt)
    }

    func featureNode(_ worktree: Worktree) -> AgentNode? {
        guard let id = worktree.id, let project = snapshot.projectOfRepo[worktree.repoId] else { return nil }
        let session = mainSession(worktree)
        let title = worktree.name.isEmpty ? session?.title ?? worktree.branch : worktree.name
        let now = snapshot.settingUp.contains(id) ? localized("setup-script loopt") : now(session)
        let state = self.state(worktree: worktree, session: session)
        let queueReason = state == .queued ? session?.id.flatMap { snapshot.queueReasons[$0] } : nil
        // Held back at the limit: an orange mark in front, so it does not look like any other wait for a slot.
        let marks = (queueReason?.mark).map { [$0] } ?? []
        return AgentNode(kind: .feature(worktreeId: id), title: title, model: session?.model,
                         state: state, now: now,
                         projectId: project, repoId: worktree.repoId, worktreeId: id, sessionId: session?.id,
                         branch: worktree.branch, createdAt: worktree.createdAt,
                         parentWorktreeId: worktree.parentWorktreeId, handover: handovers.of(worktree),
                         prNumber: worktree.prNumber, port: worktree.port,
                         since: since(worktree: worktree, session: session),
                         progress: session?.id.flatMap { snapshot.progress[$0] },
                         marks: marks + (snapshot.marks[id] ?? []), queueReason: queueReason)
    }

    /// The state for the tree: a session that is done means something else for a delegated agent and for a main
    /// agent whose agents are still out (`Handover`).
    func state(worktree: Worktree, session: Session?) -> AgentState {
        let state = featureState(worktree: worktree, session: session)
        switch handovers.of(worktree) {
        case .delegated:
            // Its last turn was cut short: there is work, but it is not done.
            if session?.cutShort != nil, state == .review || state == .idle { return .stopped }
            return state == .review ? .handedIn : state
        case .awaitingAgents: return state == .review || (state == .idle && session != nil) ? .awaitingAgents : state
        case .main: return state
        }
    }

    func since(worktree: Worktree, session: Session?) -> Date {
        guard let session, let id = session.id else { return worktree.createdAt }
        if snapshot.working.contains(id) || session.status == .running, let started = snapshot.turnStarted[id] {
            return started
        }
        return session.lastActivityAt
    }

    func mainSession(_ worktree: Worktree) -> Session? {
        let sessions = (sessionsByWorktree[worktree.id ?? -1] ?? []).sorted { $0.startedAt < $1.startedAt }
        return sessions.first { $0.status != .done }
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
        let nodes = projects.flatMap(\.nodes)
        let byWorktree = Dictionary(nodes.compactMap { n in n.worktreeId.map { ($0, n) } }, uniquingKeysWith: { a, _ in a })
        func node(session id: Int64) -> AgentNode? {
            sessionById[id].flatMap { byWorktree[$0.worktreeId] }
        }
        var items: [WaitingItem] = []
        for record in snapshot.requests where record.isOpen {
            guard let id = record.id, let owner = node(session: record.sessionId) else { continue }
            let (kind, detail) = WaitingItem.ask(record)
            items.append(item(kind, .request(id), owner, detail: detail, since: record.createdAt, sessionId: record.sessionId))
        }
        for session in snapshot.sessions where session.status != .done {
            guard let id = session.id, let pause = session.pause, let owner = node(session: id) else { continue }
            items.append(item(.paused, .session(id), owner, detail: pause.text, since: pause.at, sessionId: id))
        }
        for session in snapshot.sessions where session.waitsForLogin && session.pause == nil {
            guard let id = session.id, let login = session.loginRequest, let owner = node(session: id) else { continue }
            items.append(item(.login, .session(id), owner, detail: login.displayName, since: login.at, sessionId: id))
        }
        for owner in nodes where owner.state == .failed || owner.state == .review {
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
        let projectIds = Set(projects.map(\.id))
        for chat in snapshot.chats where chat.status != .done {
            guard let id = chat.id, let projectId = chat.projectId, projectIds.contains(projectId) else { continue }
            func inChat(_ kind: WaitingItem.Kind, _ reference: WaitingItem.Reference, _ title: String, _ detail: String, _ since: Date) {
                items.append(WaitingItem(kind: kind, reference: reference, title: title, detail: detail, since: since,
                                         projectId: projectId, nodeId: WaitingItem.projectNodeId(projectId), sessionId: id, worktreeId: nil))
            }
            // One question to read per connection, however many calls wait for it.
            var asked: Set<String> = []
            for record in snapshot.requests where record.isOpen && record.sessionId == id {
                guard let requestId = record.id else { continue }
                if let connection = record.connection {
                    guard asked.insert(connection).inserted else { continue }
                    let name = Connection.displayName(connection)
                    inChat(.approval, .request(requestId), localized("voor \(name)"), localized("De projectchat wil \(name) lezen"), record.createdAt)
                } else {
                    let request = record.request
                    inChat(WaitingItem.ask(record).kind, .request(requestId), localized("voor \(request.place)"),
                           localized("De projectchat \(request.wantsTo)"), record.createdAt)
                }
            }
            if chat.waitsForLogin, let login = chat.loginRequest {
                inChat(.login, .session(id), localized("bij \(login.displayName)"),
                       localized("De projectchat wacht tot je inlogt bij \(login.displayName)"), login.at)
            }
        }
        for message in snapshot.messages where message.state == .open {
            // Only where *Versturen* can still reach someone: an agent in view.
            guard let owner = message.worktreeId.flatMap({ byWorktree[$0] }), projectIds.contains(owner.projectId) else { continue }
            items.append(WaitingItem(kind: .message, reference: .message(message.toolUseId),
                                     title: localized("aan \(owner.title)"),
                                     detail: message.text, since: message.createdAt, projectId: owner.projectId,
                                     nodeId: WaitingItem.projectNodeId(owner.projectId), sessionId: nil, worktreeId: nil))
        }
        return items.sorted { ($0.kind.isBlocking ? 0 : 1, $0.since, $0.id) < ($1.kind.isBlocking ? 0 : 1, $1.since, $1.id) }
    }

    func item(_ kind: WaitingItem.Kind, _ reference: WaitingItem.Reference, _ owner: AgentNode, detail: String,
              since: Date, sessionId: Int64?) -> WaitingItem {
        WaitingItem(kind: kind, reference: reference, title: owner.title, detail: detail, since: since,
                    projectId: owner.projectId, nodeId: owner.id, sessionId: sessionId, worktreeId: owner.worktreeId)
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

extension WaitingItem {
    /// What a request asks of the user, in one line.
    static func ask(_ record: PendingRequest) -> (kind: Kind, detail: String) {
        let request = record.request
        return switch record.kind {
        case .tool: (.approval, request.summary)
        case .question: (.question, request.questions.first?.question ?? request.wantsTo)
        case .plan: (.plan, Builder.firstLine(request.plan) ?? request.wantsTo)
        }
    }
}
