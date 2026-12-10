import Foundation
import GRDB

/// Everything needed to add up costs: all records, also of finished goals and removed worktrees.
public struct CostData: Sendable {
    public var costs: [TurnCostRecord] = []
    public var sessions: [Session] = []
    public var worktrees: [Worktree] = []
    public var goals: [OrchestratorGoal] = []
    public var tasks: [OrchestratorTask] = []
    public var projects: [Project] = []
    public var areas: [Area] = []
    public var repos: [Repo] = []
    /// The project of each repo id.
    public var projectOfRepo: [Int64: Int64] = [:]
    public var agentRuns: [AgentRunRecord] = []
    /// What Toezicht's own session cost, per message.
    public var supervisor: [SupervisorMessage] = []
    public var settings = AppSettings()

    public init() {}
}

extension AppDatabase {
    /// All costs since `date` with the records to place them (all of them without a date).
    public func costData(since date: Date? = nil) throws -> CostData {
        try writer.read { db in
            var data = CostData()
            var costs = TurnCostRecord.all()
            var supervisor = SupervisorMessage.all()
            if let date {
                costs = costs.filter(Column("at") >= date)
                supervisor = supervisor.filter(Column("at") >= date)
            }
            data.costs = try costs.order(Column("at")).fetchAll(db)
            data.supervisor = try supervisor.order(Column("at")).fetchAll(db)
            data.sessions = try Session.fetchAll(db)
            data.worktrees = try Worktree.fetchAll(db)
            data.goals = try OrchestratorGoal.fetchAll(db)
            data.tasks = try OrchestratorTask.fetchAll(db)
            data.projects = try Project.fetchAll(db)
            data.areas = try Area.fetchAll(db)
            data.repos = try Repo.fetchAll(db)
            data.projectOfRepo = Dictionary(try ProjectRepo.fetchAll(db).map { ($0.repoId, $0.projectId) }) { a, _ in a }
            data.agentRuns = try AgentRunRecord.fetchAll(db)
            data.settings = try AppSettings.fetchOne(db, key: 1) ?? AppSettings()
            return data
        }
    }
}

/// Where a budget stands (decision W).
public struct BudgetStatus: Sendable, Equatable {
    public enum Level: Int, Sendable, Comparable {
        case ok, warning, spent
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
    }

    public var spentUsd: Double
    public var budgetUsd: Double

    public init(spentUsd: Double, budgetUsd: Double) {
        self.spentUsd = spentUsd
        self.budgetUsd = budgetUsd
    }

    public var fraction: Double { budgetUsd > 0 ? spentUsd / budgetUsd : 0 }
    public var percent: Int { Int((fraction * 100).rounded(.down)) }

    public func level(warnPercent: Int = 80, pausePercent: Int = 100) -> Level {
        guard budgetUsd > 0 else { return .ok }
        if fraction * 100 >= Double(pausePercent) { return .spent }
        if fraction * 100 >= Double(warnPercent) { return .warning }
        return .ok
    }
}

/// Costs added up per session, subagent, feature, goal, area and project, per day and model (decision V), and the
/// budgets they count against (decision W). Subagents count for their main agent; a goal is its orchestrator plus
/// its features.
public struct CostReport: Sendable {
    public let data: CostData
    private var bySession: [Int64: Double] = [:]
    private var bySubagent: [String: Double] = [:]
    private var sessionsOfWorktree: [Int64: [Int64]] = [:]
    private var worktreeById: [Int64: Worktree] = [:]
    private var sessionById: [Int64: Session] = [:]
    private var goalOfOrchestrator: [Int64: Int64] = [:]
    private var taskOfWorktree: [Int64: OrchestratorTask] = [:]
    private var goalById: [Int64: OrchestratorGoal] = [:]
    private var areaById: [Int64: Area] = [:]

    public init(_ data: CostData) {
        self.data = data
        for cost in data.costs {
            bySession[cost.sessionId, default: 0] += cost.costUsd
            if let task = cost.taskId { bySubagent["\(cost.sessionId)/\(task)", default: 0] += cost.costUsd }
        }
        for session in data.sessions {
            guard let id = session.id else { continue }
            sessionById[id] = session
            sessionsOfWorktree[session.worktreeId, default: []].append(id)
        }
        for worktree in data.worktrees { if let id = worktree.id { worktreeById[id] = worktree } }
        for goal in data.goals {
            guard let id = goal.id else { continue }
            goalById[id] = goal
            if let session = goal.sessionId { goalOfOrchestrator[session] = id }
        }
        for task in data.tasks { if let worktree = task.worktreeId { taskOfWorktree[worktree] = task } }
        for area in data.areas { if let id = area.id { areaById[id] = area } }
    }

    // MARK: Sums

    public var total: Double { data.costs.reduce(0) { $0 + $1.costUsd } + supervisorTotal }
    public var supervisorTotal: Double { data.supervisor.reduce(0) { $0 + $1.costUsd } }

    /// A main agent with its subagents.
    public func session(_ id: Int64) -> Double { bySession[id] ?? 0 }

    /// One subagent alone.
    public func subagent(sessionId: Int64, taskId: String) -> Double { bySubagent["\(sessionId)/\(taskId)"] ?? 0 }

    /// A feature: every session in its worktree (a fresh start makes a new one).
    public func worktree(_ id: Int64) -> Double {
        (sessionsOfWorktree[id] ?? []).reduce(0) { $0 + session($1) }
    }

    public func task(_ task: OrchestratorTask) -> Double { task.worktreeId.map(worktree) ?? 0 }

    /// What the orchestrator itself cost.
    public func orchestrator(goal: OrchestratorGoal) -> Double { goal.sessionId.map(session) ?? 0 }

    /// The orchestrator and all its features.
    public func goal(_ id: Int64) -> Double {
        guard let goal = goalById[id] else { return 0 }
        return orchestrator(goal: goal) + data.tasks.filter { $0.goalId == id }.reduce(0) { $0 + task($1) }
    }

    /// The goal and the area a session works for (an own feature has no goal).
    public func place(ofSession id: Int64) -> (goalId: Int64?, areaId: Int64?, projectId: Int64?) {
        guard let session = sessionById[id] else { return (nil, nil, nil) }
        if let goalId = goalOfOrchestrator[id], let goal = goalById[goalId] {
            return (goalId, area(goal.areaId, repo: goal.repoId), data.projectOfRepo[goal.repoId])
        }
        guard let worktree = worktreeById[session.worktreeId] else { return (nil, nil, nil) }
        let goalId = taskOfWorktree[session.worktreeId]?.goalId
        let areaId = worktree.areaId ?? goalId.flatMap { goalById[$0]?.areaId }
        return (goalId, area(areaId, repo: worktree.repoId), data.projectOfRepo[worktree.repoId])
    }

    /// No area means *Meerdere onderdelen* of the repo's project.
    private func area(_ id: Int64?, repo: Int64) -> Int64? {
        if let id { return id }
        guard let project = data.projectOfRepo[repo] else { return nil }
        return data.areas.first { $0.projectId == project && $0.isCross }?.id
    }

    public func area(_ id: Int64, _ measure: Measure = .cost) -> Double {
        data.costs.reduce(0) { $0 + (place(ofSession: $1.sessionId).areaId == id ? measure.value($1) : 0) }
    }

    public func project(_ id: Int64, _ measure: Measure = .cost) -> Double {
        data.costs.reduce(0) { $0 + (place(ofSession: $1.sessionId).projectId == id ? measure.value($1) : 0) }
    }

    /// Dollars (estimated), or tokens: Gebruik shows either.
    public enum Measure: Sendable, Hashable {
        case cost
        case tokens

        func value(_ cost: TurnCostRecord) -> Double {
            self == .cost ? cost.costUsd : Double(cost.tokens.total)
        }
    }

    public func total(_ measure: Measure) -> Double {
        measure == .cost ? total : data.costs.reduce(0) { $0 + Double($1.tokens.total) }
    }

    /// What has no project: sessions of repos that are no longer linked.
    public func unplaced(_ measure: Measure = .cost) -> Double {
        data.costs.reduce(0) { $0 + (place(ofSession: $1.sessionId).projectId == nil ? measure.value($1) : 0) }
    }

    // MARK: Budgets

    public func budget(ofGoal goal: OrchestratorGoal) -> Double {
        goal.budgetUsd ?? goal.areaId.flatMap { areaById[$0]?.goalBudgetUsd } ?? data.settings.goalBudgetUsd
    }

    public func budgetStatus(goal: OrchestratorGoal) -> BudgetStatus {
        BudgetStatus(spentUsd: goal.id.map(self.goal) ?? 0, budgetUsd: budget(ofGoal: goal))
    }

    /// A goal's feature has its part of the goal's budget; an own feature its own budget.
    public func budget(ofWorktree worktree: Worktree) -> Double? {
        guard let id = worktree.id else { return nil }
        if let task = taskOfWorktree[id] { return task.budgetUsd }
        return worktree.budgetUsd ?? worktree.areaId.flatMap { areaById[$0]?.featureBudgetUsd } ?? data.settings.featureBudgetUsd
    }

    public func budgetStatus(worktree: Worktree) -> BudgetStatus? {
        guard let id = worktree.id, let budget = budget(ofWorktree: worktree) else { return nil }
        return BudgetStatus(spentUsd: self.worktree(id), budgetUsd: budget)
    }

    /// The tightest budget a session's work counts against: its feature, its goal, or the goal of its orchestrator.
    public func tightestBudget(ofSession id: Int64) -> (status: BudgetStatus, goalId: Int64?, worktreeId: Int64?)? {
        guard let session = sessionById[id] else { return nil }
        var options: [(BudgetStatus, Int64?, Int64?)] = []
        if let worktree = worktreeById[session.worktreeId], !worktree.isOrchestrator,
           let status = budgetStatus(worktree: worktree) {
            options.append((status, nil, worktree.id))
        }
        if let goalId = place(ofSession: id).goalId, let goal = goalById[goalId] {
            options.append((budgetStatus(goal: goal), goalId, nil))
        }
        return options.max { $0.0.fraction < $1.0.fraction }.map { ($0.0, $0.1, $0.2) }
    }

    // MARK: Gebruik

    /// Cost per day (start of day) and model.
    public func perDay(_ measure: Measure = .cost, calendar: Calendar = .current) -> [Date: [ModelChoice: Double]] {
        var result: [Date: [ModelChoice: Double]] = [:]
        for cost in data.costs {
            let day = calendar.startOfDay(for: cost.at)
            result[day, default: [:]][cost.modelChoice ?? .sonnet, default: 0] += measure.value(cost)
        }
        guard measure == .cost else { return result }
        for message in data.supervisor where message.costUsd > 0 {
            let day = calendar.startOfDay(for: message.at)
            result[day, default: [:]][data.settings.supervision.model, default: 0] += message.costUsd
        }
        return result
    }

    public func perModel(_ measure: Measure = .cost) -> [ModelChoice: Double] {
        var result: [ModelChoice: Double] = [:]
        for cost in data.costs { result[cost.modelChoice ?? .sonnet, default: 0] += measure.value(cost) }
        if measure == .cost, supervisorTotal > 0 { result[data.settings.supervision.model, default: 0] += supervisorTotal }
        return result
    }

    /// An agent in *Zwaarste agents*: a main agent (without its subagents) or a subagent.
    public struct Agent: Sendable, Equatable, Identifiable {
        public var sessionId: Int64
        public var taskId: String?
        public var name: String
        /// The goal or feature it worked in.
        public var context: String
        /// Models in the order they were first used: "Sonnet → Opus".
        public var models: [ModelChoice]
        public var costUsd: Double
        public var tokens: Int

        public var id: String { "\(sessionId)/\(taskId ?? "")" }
    }

    public func heaviestAgents(limit: Int = 5) -> [Agent] {
        struct Sum {
            var cost = 0.0
            var tokens = 0
            var models: [ModelChoice] = []
        }
        var sums: [String: Sum] = [:]
        var keys: [String: (Int64, String?)] = [:]
        for cost in data.costs {
            let key = "\(cost.sessionId)/\(cost.taskId ?? "")"
            keys[key] = (cost.sessionId, cost.taskId)
            var sum = sums[key] ?? Sum()
            sum.cost += cost.costUsd
            sum.tokens += cost.tokens.total
            if let model = cost.modelChoice, !sum.models.contains(model) { sum.models.append(model) }
            sums[key] = sum
        }
        let runs = Dictionary(data.agentRuns.map { ("\($0.sessionId)/\($0.taskId)", $0) }) { a, _ in a }
        return sums.sorted { $0.value.cost > $1.value.cost }.prefix(limit).compactMap { entry -> Agent? in
            let (key, sum) = (entry.key, entry.value)
            guard let (sessionId, taskId) = keys[key], let session = sessionById[sessionId] else { return nil }
            let context = title(ofSession: sessionId)
            let name = taskId == nil ? session.title : (runs[key]?.name ?? session.title)
            return Agent(sessionId: sessionId, taskId: taskId, name: name,
                         context: taskId == nil ? (place(ofSession: sessionId).areaId.flatMap { areaById[$0]?.displayName } ?? "") : context,
                         models: sum.models, costUsd: sum.cost, tokens: sum.tokens)
        }
    }

    /// The goal or feature a session belongs to.
    public func title(ofSession id: Int64) -> String {
        guard let session = sessionById[id] else { return "" }
        if let goal = goalOfOrchestrator[id].flatMap({ goalById[$0] }) { return goal.title }
        if let task = taskOfWorktree[session.worktreeId], let goal = goalById[task.goalId] {
            return goal.title
        }
        return session.title
    }

    /// One line per turn, agent and model, for a spreadsheet.
    public func csv() -> String {
        let projectNames = Dictionary(data.projects.compactMap { p in p.id.map { ($0, p.name) } }) { a, _ in a }
        var lines = ["date,project,area,goal_or_feature,session,agent,model,cost_usd_estimated,input_tokens,output_tokens,cache_read_tokens,cache_creation_tokens"]
        let formatter = ISO8601DateFormatter()
        func field(_ value: String) -> String {
            value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
        }
        let runs = Dictionary(data.agentRuns.map { ("\($0.sessionId)/\($0.taskId)", $0.name) }) { a, _ in a }
        for cost in data.costs {
            let place = place(ofSession: cost.sessionId)
            let agent = cost.taskId.map { runs["\(cost.sessionId)/\($0)"] ?? $0 } ?? "main"
            lines.append([
                formatter.string(from: cost.at), field(place.projectId.flatMap { projectNames[$0] } ?? ""),
                field(place.areaId.flatMap { areaById[$0]?.displayName } ?? ""), field(title(ofSession: cost.sessionId)),
                field(sessionById[cost.sessionId]?.title ?? ""), field(agent), field(cost.model),
                String(format: "%.6f", cost.costUsd), String(cost.inputTokens), String(cost.outputTokens),
                String(cost.cacheReadTokens), String(cost.cacheCreationTokens),
            ].joined(separator: ","))
        }
        for message in data.supervisor where message.costUsd > 0 {
            lines.append([formatter.string(from: message.at), "", "", localized("Toezicht"), "", "supervisor",
                          data.settings.supervision.model.rawValue, String(format: "%.6f", message.costUsd), "", "", "", ""]
                .joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Estimated dollars, always marked as an estimate in the UI (decision V): "$0,40", "$23", "$1.240".
public enum Money {
    public static func format(_ usd: Double, locale: Locale = Localization.locale) -> String {
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        // "$12", "$5,70", "$0,04", "$1.240": whole amounts and large ones without cents.
        let whole = usd.rounded() == usd || abs(usd) >= 100
        formatter.minimumFractionDigits = whole ? 0 : 2
        formatter.maximumFractionDigits = whole ? 0 : 2
        return "$" + (formatter.string(from: NSNumber(value: usd)) ?? String(format: "%.2f", usd))
    }
}
