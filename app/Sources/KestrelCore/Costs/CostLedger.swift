import Foundation

/// What a session used of one model, added up since the session began (`result.modelUsage`), or a part of it.
public struct ModelTotals: Codable, Sendable, Hashable {
    public var costUsd: Double
    public var tokens: TokenUsage

    public init(costUsd: Double = 0, tokens: TokenUsage = TokenUsage()) {
        self.costUsd = costUsd
        self.tokens = tokens
    }

    init?(modelUsage json: JSONValue) {
        guard json.object != nil else { return nil }
        costUsd = json["costUSD"]?.double ?? 0
        tokens = TokenUsage(
            input: json["inputTokens"]?.int ?? 0, output: json["outputTokens"]?.int ?? 0,
            cacheRead: json["cacheReadInputTokens"]?.int ?? 0, cacheCreation: json["cacheCreationInputTokens"]?.int ?? 0)
    }

    /// What was added since `earlier`. A total below the earlier one means the count began again: all of it is new.
    func since(_ earlier: ModelTotals?) -> ModelTotals {
        guard let earlier, costUsd >= earlier.costUsd else { return self }
        return ModelTotals(costUsd: costUsd - earlier.costUsd, tokens: TokenUsage(
            input: max(0, tokens.input - earlier.tokens.input), output: max(0, tokens.output - earlier.tokens.output),
            cacheRead: max(0, tokens.cacheRead - earlier.tokens.cacheRead),
            cacheCreation: max(0, tokens.cacheCreation - earlier.tokens.cacheCreation)))
    }
}

/// One agent's share of a turn's cost for one model. `taskId` nil is the main agent.
public struct CostShare: Sendable, Equatable {
    public var taskId: String?
    public var model: String
    public var costUsd: Double
    public var tokens: TokenUsage

    public init(taskId: String?, model: String, costUsd: Double, tokens: TokenUsage) {
        self.taskId = taskId
        self.model = model
        self.costUsd = costUsd
        self.tokens = tokens
    }
}

/// Turns the CLI's running totals into the estimated cost of each turn, per model and per agent (Besluiten, *Kosten*).
///
/// `total_cost_usd` and `modelUsage` add up since the session began, also after `--resume` (NOTES, "Tokens en
/// limieten"), so a turn costs the difference with the previous totals of the same session; `baseline` keeps those
/// and is saved with the session. Within a turn, a model's cost goes to the agents that used it, by weighted tokens
/// (NOTES, "Toezicht en budget"); what no agent used goes to the main agent.
public struct CostLedger: Sendable, Equatable {
    /// The totals at the previous `result`, per model; nil before the first turn Kestrel saw of this session.
    public var baseline: [String: ModelTotals]?
    /// Before Kestrel kept the baseline (0.8.0 and older): what it had already counted for this session. The first
    /// `result` then only counts what goes beyond it.
    public var alreadyCounted: Double = 0
    struct Key: Hashable {
        var parentToolUseId: String?
        var model: String
    }
    private var used: [Key: TokenUsage] = [:]
    private var seenMessages: Set<String> = []

    public init(baseline: [String: ModelTotals]? = nil, alreadyCounted: Double = 0) {
        self.baseline = baseline
        self.alreadyCounted = alreadyCounted
    }

    /// Input 1, output 5, cache read 0.1, cache write 2: the ratios of the list prices.
    public static func weight(_ usage: TokenUsage) -> Double {
        Double(usage.input) + 5 * Double(usage.output) + 0.1 * Double(usage.cacheRead) + 2 * Double(usage.cacheCreation)
    }

    /// Counts the tokens of an assistant message once (the CLI sends one event per content block, each with the same
    /// usage), for the agent that wrote it.
    public mutating func record(_ event: StreamEvent) {
        guard case .assistant(_, let usage?, let parent, let model, let messageId) = event else { return }
        if let messageId {
            guard seenMessages.insert(messageId).inserted else { return }
        }
        let key = Key(parentToolUseId: parent, model: model ?? "")
        used[key] = (used[key] ?? TokenUsage()) + usage
    }

    /// The cost of the turn that just ended, split per agent and model. `taskId` maps a `parent_tool_use_id` to the
    /// subagent's task id (nil when unknown: then it counts for the main agent).
    public mutating func settle(_ result: ResultInfo, taskId: (String) -> String? = { _ in nil }) -> [CostShare] {
        defer {
            used = [:]
            seenMessages = []
        }
        var totals = result.modelUsage
        if totals.isEmpty, let total = result.totalCostUsd {
            // No breakdown: the whole amount, under the model the main agent used most.
            let model = used.filter { $0.key.parentToolUseId == nil }.max { Self.weight($0.value) < Self.weight($1.value) }?.key.model
            totals = [model ?? "": ModelTotals(costUsd: total, tokens: result.usage)]
        }
        var turn: [String: ModelTotals] = [:]
        if let baseline {
            for (model, now) in totals { turn[model] = now.since(baseline[model]) }
        } else {
            turn = totals
            let all = totals.values.reduce(0) { $0 + $1.costUsd }
            if alreadyCounted > 0, all > 0 {
                // Only what goes beyond what was counted before, spread over the models like the totals.
                let factor = max(0, all - alreadyCounted) / all
                for model in turn.keys { turn[model]!.costUsd *= factor }
            }
        }
        baseline = totals
        alreadyCounted = 0

        var shares: [CostShare] = []
        for (model, part) in turn.sorted(by: { $0.key < $1.key }) {
            let users = used.filter { Self.sameModel($0.key.model, model) }
            let weights = users.mapValues(Self.weight)
            let totalWeight = weights.values.reduce(0, +)
            var byAgent: [String?: (cost: Double, tokens: TokenUsage)] = [:]
            var assignedTokens = TokenUsage()
            if totalWeight > 0 {
                for (key, weight) in weights {
                    let agent = key.parentToolUseId.flatMap(taskId)
                    let tokens = users[key] ?? TokenUsage()
                    let current = byAgent[agent] ?? (0, TokenUsage())
                    byAgent[agent] = (current.cost + part.costUsd * weight / totalWeight, current.tokens + tokens)
                    assignedTokens = assignedTokens + tokens
                }
            } else {
                byAgent[nil] = (part.costUsd, TokenUsage())
            }
            // Tokens no agent wrote down (the CLI's own calls) belong to the main agent.
            let rest = ModelTotals(costUsd: part.costUsd, tokens: part.tokens).since(ModelTotals(costUsd: 0, tokens: assignedTokens)).tokens
            if rest.total > 0 {
                let current = byAgent[nil] ?? (0, TokenUsage())
                byAgent[nil] = (current.cost, current.tokens + rest)
            }
            for (agent, value) in byAgent.sorted(by: { ($0.key ?? "") < ($1.key ?? "") })
            where value.cost > 0 || value.tokens.total > 0 {
                shares.append(CostShare(taskId: agent, model: model, costUsd: value.cost, tokens: value.tokens))
            }
        }
        return shares
    }

    /// `claude-haiku-5-5` and `claude-haiku-5-5[1m]` are the same model.
    static func sameModel(_ a: String, _ b: String) -> Bool {
        func plain(_ s: String) -> String { s.split(separator: "[").first.map(String.init) ?? s }
        return plain(a) == plain(b)
    }
}
