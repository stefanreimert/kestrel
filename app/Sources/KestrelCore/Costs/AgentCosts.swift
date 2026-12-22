import Foundation

/// Gebruik › *Per agent* and *Zwaarste agents* (spec, *Toezicht en Gebruik*): a main agent counts with its delegated
/// agents and helper agents added up; *Zwaarste agents* shows every agent apart, by what it used itself.
extension CostReport {
    /// Dollars (estimated) and tokens together, so Gebruik can show either.
    public struct Amount: Sendable, Equatable {
        public var cost = 0.0
        public var tokens = 0

        public init(cost: Double = 0, tokens: Int = 0) {
            self.cost = cost
            self.tokens = tokens
        }

        public func value(_ measure: Measure) -> Double { measure == .cost ? cost : Double(tokens) }
        public var isEmpty: Bool { cost == 0 && tokens == 0 }

        static func + (a: Amount, b: Amount) -> Amount { Amount(cost: a.cost + b.cost, tokens: a.tokens + b.tokens) }
    }

    /// An agent (a worktree with its sessions) or a helper agent (Claude's own subagent in one of its sessions).
    public struct AgentCost: Sendable, Equatable, Identifiable {
        public enum Kind: Sendable, Hashable {
            case agent(worktreeId: Int64)
            case helper(sessionId: Int64, taskId: String)
        }

        public var kind: Kind
        public var name: String
        public var projectName: String
        /// The worktree's state, for an agent.
        public var status: WorktreeState?
        /// What it used itself, without its agents and helper agents.
        public var own: Amount
        /// With its delegated agents and helper agents, all the way down.
        public var total: Amount
        /// Models in the order they were first used, its agents and helper agents included: "Sonnet, Haiku".
        public var models: [ModelChoice]
        /// Its delegated agents, the most expensive first.
        public var agents: [AgentCost]
        /// Its own helper agents, the most expensive first.
        public var helpers: [AgentCost]

        public var id: String {
            switch kind {
            case .agent(let worktreeId): "agent:\(worktreeId)"
            case .helper(let sessionId, let taskId): "helper:\(sessionId)/\(taskId)"
            }
        }

        public var worktreeId: Int64? {
            if case .agent(let id) = kind { id } else { nil }
        }

        public var isHelper: Bool { worktreeId == nil }
        /// Merged or cleaned up: it goes under *Eerdere agents*.
        public var isFinished: Bool { status == .merged || status == .removed }
        public var children: [AgentCost] { agents + helpers }
        /// Delegated agents below it, all the way down.
        public var agentCount: Int { agents.reduce(agents.count) { $0 + $1.agentCount } }
        /// Helper agents below it, those of its delegated agents included.
        public var helperCount: Int { agents.reduce(helpers.count) { $0 + $1.helperCount } }
    }

    /// A project in *Per agent*: its main agents, and the finished ones apart.
    public struct ProjectCost: Sendable, Equatable, Identifiable {
        public var projectId: Int64
        public var name: String
        public var total: Amount
        /// Main agents still there, the most expensive first.
        public var agents: [AgentCost]
        /// Main agents that were merged or cleaned up.
        public var earlier: [AgentCost]

        public var id: Int64 { projectId }
        public var earlierTotal: Amount { earlier.reduce(Amount()) { $0 + $1.total } }
        public var earlierModels: [ModelChoice] { CostReport.merge(earlier.map(\.models)) }
    }

    /// Per project, every main agent with what its delegated agents and helper agents used added up.
    public func perAgent() -> [ProjectCost] {
        var own: [Int64: Amount] = [:]
        var ownModels: [Int64: [ModelChoice]] = [:]
        var helpers: [Int64: [String: (sessionId: Int64, taskId: String, amount: Amount, models: [ModelChoice])]] = [:]
        let sessionWorktree = Dictionary(data.sessions.compactMap { s in s.id.map { ($0, s.worktreeId) } },
                                         uniquingKeysWith: { a, _ in a })
        for cost in data.costs {
            guard let worktreeId = sessionWorktree[cost.sessionId] else { continue }
            let amount = Amount(cost: cost.costUsd, tokens: cost.tokens.total)
            let model = cost.modelChoice
            if let task = cost.taskId {
                let key = "\(cost.sessionId)/\(task)"
                var helper = helpers[worktreeId]?[key] ?? (cost.sessionId, task, Amount(), [])
                helper.amount = helper.amount + amount
                if let model, !helper.models.contains(model) { helper.models.append(model) }
                helpers[worktreeId, default: [:]][key] = helper
            } else {
                own[worktreeId] = (own[worktreeId] ?? Amount()) + amount
                if let model, !(ownModels[worktreeId] ?? []).contains(model) { ownModels[worktreeId, default: []].append(model) }
            }
        }
        let names = Dictionary(data.agentRuns.map { ("\($0.sessionId)/\($0.taskId)", $0.node.label) }) { a, _ in a }
        let worktrees = Dictionary(data.worktrees.compactMap { w in w.id.map { ($0, w) } }, uniquingKeysWith: { a, _ in a })
        let children = Dictionary(grouping: data.worktrees.filter { $0.parentWorktreeId.map { worktrees[$0] != nil } == true },
                                  by: { $0.parentWorktreeId! })
        let projectNames = Dictionary(data.projects.compactMap { p in p.id.map { ($0, p.name) } }) { a, _ in a }
        let sessionsByWorktree = Dictionary(grouping: data.sessions, by: \.worktreeId)

        func title(_ worktree: Worktree) -> String {
            // The project chat's costs count for the project, under one line of their own.
            if worktree.isCheckout { return localized("Projectchat") }
            guard worktree.name.isEmpty else { return worktree.name }
            let sessions = (sessionsByWorktree[worktree.id ?? -1] ?? []).sorted { $0.startedAt < $1.startedAt }
            return sessions.first?.title ?? worktree.branch
        }

        var seen: Set<Int64> = []
        func node(_ worktree: Worktree, project: String) -> AgentCost? {
            guard let id = worktree.id, seen.insert(id).inserted else { return nil }
            let agents = (children[id] ?? []).compactMap { node($0, project: project) }.sorted(by: Self.costlierFirst)
            let helperNodes = (helpers[id] ?? [:]).values.map { helper in
                AgentCost(kind: .helper(sessionId: helper.sessionId, taskId: helper.taskId),
                          name: names["\(helper.sessionId)/\(helper.taskId)"] ?? helper.taskId, projectName: project,
                          status: nil, own: helper.amount, total: helper.amount, models: helper.models, agents: [], helpers: [])
            }.sorted(by: Self.costlierFirst)
            let mine = own[id] ?? Amount()
            let total = (agents + helperNodes).reduce(mine) { $0 + $1.total }
            guard !total.isEmpty else { return nil }
            return AgentCost(kind: .agent(worktreeId: id), name: title(worktree), projectName: project, status: worktree.status,
                             own: mine, total: total,
                             models: Self.merge([ownModels[id] ?? []] + helperNodes.map(\.models) + agents.map(\.models)),
                             agents: agents, helpers: helperNodes)
        }

        // Main agents: no parent, or one that is not known (any more).
        let roots = data.worktrees.filter { worktree in worktree.parentWorktreeId.map { worktrees[$0] == nil } ?? true }
        var byProject: [Int64: [AgentCost]] = [:]
        for worktree in roots.sorted(by: { $0.createdAt < $1.createdAt }) {
            guard let projectId = data.projectOfRepo[worktree.repoId],
                  let agent = node(worktree, project: projectNames[projectId] ?? "") else { continue }
            byProject[projectId, default: []].append(agent)
        }
        return byProject.map { projectId, agents in
            ProjectCost(projectId: projectId, name: projectNames[projectId] ?? "",
                        total: agents.reduce(Amount()) { $0 + $1.total },
                        agents: agents.filter { !$0.isFinished }.sorted(by: Self.costlierFirst),
                        earlier: agents.filter(\.isFinished).sorted(by: Self.costlierFirst))
        }.sorted { $0.total.cost != $1.total.cost ? $0.total.cost > $1.total.cost : $0.name < $1.name }
    }

    /// *Zwaarste agents*: every agent apart, by what it used itself.
    public func heaviestAgents(limit: Int = 5) -> [AgentCost] {
        func flatten(_ agent: AgentCost) -> [AgentCost] { [agent] + agent.agents.flatMap(flatten) }
        let all = perAgent().flatMap { ($0.agents + $0.earlier).flatMap(flatten) }.filter { !$0.own.isEmpty }
        return Array(all.sorted { $0.own.cost != $1.own.cost ? $0.own.cost > $1.own.cost : $0.name < $1.name }.prefix(limit))
    }

    /// The helper agent that read the most on Haiku, for the note under *Zwaarste agents*.
    public func thriftyHelper() -> AgentCost? {
        func helpers(_ agent: AgentCost) -> [AgentCost] { agent.helpers + agent.agents.flatMap(helpers) }
        return perAgent().flatMap { ($0.agents + $0.earlier).flatMap(helpers) }
            .filter { $0.models == [.haiku] && $0.total.tokens > 0 }
            .max { $0.total.tokens < $1.total.tokens }
    }

    static func costlierFirst(_ a: AgentCost, _ b: AgentCost) -> Bool {
        a.total.cost != b.total.cost ? a.total.cost > b.total.cost : a.name < b.name
    }

    static func merge(_ lists: [[ModelChoice]]) -> [ModelChoice] {
        var result: [ModelChoice] = []
        for model in lists.joined() where !result.contains(model) { result.append(model) }
        return result
    }
}
