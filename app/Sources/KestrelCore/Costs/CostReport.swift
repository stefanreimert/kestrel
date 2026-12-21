import Foundation
import GRDB

/// Everything needed to add up costs: all records, also of removed worktrees.
public struct CostData: Sendable {
    public var costs: [TurnCostRecord] = []
    public var sessions: [Session] = []
    public var worktrees: [Worktree] = []
    public var projects: [Project] = []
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
            data.projects = try Project.fetchAll(db)
            data.repos = try Repo.fetchAll(db)
            data.projectOfRepo = Dictionary(try ProjectRepo.fetchAll(db).map { ($0.repoId, $0.projectId) }) { a, _ in a }
            data.agentRuns = try AgentRunRecord.fetchAll(db)
            data.settings = try AppSettings.fetchOne(db, key: 1) ?? AppSettings()
            return data
        }
    }
}

/// Costs added up per session, subagent, worktree and project, per day and model (Besluiten, *Kosten*). Subagents count
/// for
/// their main agent.
public struct CostReport: Sendable {
    public let data: CostData
    private var bySession: [Int64: Double] = [:]
    private var bySubagent: [String: Double] = [:]
    private var modelsOfSession: [Int64: [ModelChoice: String]] = [:]
    private var sessionsOfWorktree: [Int64: [Int64]] = [:]
    private var worktreeById: [Int64: Worktree] = [:]
    private var sessionById: [Int64: Session] = [:]

    public init(_ data: CostData) {
        self.data = data
        for cost in data.costs {
            bySession[cost.sessionId, default: 0] += cost.costUsd
            if cost.taskId == nil, let choice = cost.modelChoice {
                modelsOfSession[cost.sessionId, default: [:]][choice] = cost.model
            }
            if let task = cost.taskId { bySubagent["\(cost.sessionId)/\(task)", default: 0] += cost.costUsd }
        }
        for session in data.sessions {
            guard let id = session.id else { continue }
            sessionById[id] = session
            sessionsOfWorktree[session.worktreeId, default: []].append(id)
        }
        for worktree in data.worktrees { if let id = worktree.id { worktreeById[id] = worktree } }
    }

    // MARK: Sums

    public var total: Double { data.costs.reduce(0) { $0 + $1.costUsd } + supervisorTotal }
    public var supervisorTotal: Double { data.supervisor.reduce(0) { $0 + $1.costUsd } }

    /// A main agent with its subagents.
    public func session(_ id: Int64) -> Double { bySession[id] ?? 0 }

    /// The CLI's name of the version a main agent last used of a model, also after a restart of Kestrel.
    public func lastModel(ofSession id: Int64, _ choice: ModelChoice) -> String? { modelsOfSession[id]?[choice] }

    /// One subagent alone.
    public func subagent(sessionId: Int64, taskId: String) -> Double { bySubagent["\(sessionId)/\(taskId)"] ?? 0 }

    /// A feature: every session in its worktree (a fresh start makes a new one).
    public func worktree(_ id: Int64) -> Double {
        (sessionsOfWorktree[id] ?? []).reduce(0) { $0 + session($1) }
    }

    /// What the agents a main agent delegated to cost together, also the ones that are merged in and removed.
    public func delegated(of worktreeId: Int64) -> Double {
        data.worktrees.filter { $0.parentWorktreeId == worktreeId }.compactMap(\.id).reduce(0) { $0 + worktree($1) }
    }

    /// The project a session works in, through its worktree's repo.
    public func project(ofSession id: Int64) -> Int64? {
        guard let session = sessionById[id], let worktree = worktreeById[session.worktreeId] else { return nil }
        return data.projectOfRepo[worktree.repoId]
    }

    public func project(_ id: Int64, _ measure: Measure = .cost) -> Double {
        data.costs.reduce(0) { $0 + (project(ofSession: $1.sessionId) == id ? measure.value($1) : 0) }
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
        data.costs.reduce(0) { $0 + (project(ofSession: $1.sessionId) == nil ? measure.value($1) : 0) }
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

    /// One line per turn, agent and model, for a spreadsheet.
    public func csv() -> String {
        let projectNames = Dictionary(data.projects.compactMap { p in p.id.map { ($0, p.name) } }) { a, _ in a }
        var lines = ["date,project,session,agent,model,cost_usd_estimated,input_tokens,output_tokens,cache_read_tokens,cache_creation_tokens"]
        let formatter = ISO8601DateFormatter()
        func field(_ value: String) -> String {
            value.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
        }
        let runs = Dictionary(data.agentRuns.map { ("\($0.sessionId)/\($0.taskId)", $0.node.label) }) { a, _ in a }
        for cost in data.costs {
            let project = project(ofSession: cost.sessionId)
            let agent = cost.taskId.map { runs["\(cost.sessionId)/\($0)"] ?? $0 } ?? "main"
            lines.append([
                formatter.string(from: cost.at), field(project.flatMap { projectNames[$0] } ?? ""),
                field(sessionById[cost.sessionId]?.title ?? ""), field(agent), field(cost.model),
                String(format: "%.6f", cost.costUsd), String(cost.inputTokens), String(cost.outputTokens),
                String(cost.cacheReadTokens), String(cost.cacheCreationTokens),
            ].joined(separator: ","))
        }
        for message in data.supervisor where message.costUsd > 0 {
            lines.append([formatter.string(from: message.at), "", localized("Toezicht"), "supervisor",
                          data.settings.supervision.model.rawValue, String(format: "%.6f", message.costUsd), "", "", "", ""]
                .joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Estimated dollars, always marked as an estimate in the UI (Besluiten, *Kosten*): "$0,40", "$23", "$1.240".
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
