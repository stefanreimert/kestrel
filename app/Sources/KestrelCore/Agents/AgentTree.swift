import Foundation

/// One subagent or background command under a session's main agent (Besluiten, *Boom bewaren*).
public struct SubagentNode: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        /// A subagent (`local_agent`).
        case agent
        /// A command running in the background (`local_bash`).
        case command
    }

    public enum Status: String, Sendable, Codable {
        case running, done, stopped, failed
    }

    /// The CLI's `task_id`.
    public var id: String
    public var kind: Kind
    /// The `tool_use` that started it.
    public var toolUseId: String?
    /// The task of the agent that started it; nil when the main agent did.
    public var parentId: String?
    /// 1 when the main agent started it, 2 when a subagent of the main agent did, and so on.
    public var depth: Int
    /// The kind of agent (`general-purpose`, `Explore`, …), or `Bash` for a command.
    public var name: String
    /// What it works on: the call's `description`.
    public var subject: String
    /// The instructions it got.
    public var prompt: String?
    /// The model its messages came from, or else the model the call asked for.
    public var model: String?
    /// Its final report to the agent that started it.
    public var report: String?
    public var status: Status
    public var isBackground: Bool
    /// What it is doing now, e.g. "Running Create empty file".
    public var activity: String?
    /// Tokens of its own messages, each API message counted once.
    public var usage: TokenUsage
    public var toolUses: Int
    public var startedAt: Date
    public var endedAt: Date?
    /// The CLI's output file: for an agent a link to its transcript, for a command its output.
    public var outputFile: String?
    /// Kestrel asked the CLI to stop it and waits for the answer.
    public var stopRequested: Bool
    /// Its estimated share of the cost of the turns it ran in (Besluiten, *Kosten*; `CostLedger`).
    public var costUsd: Double = 0

    public init(id: String, kind: Kind, toolUseId: String? = nil, parentId: String? = nil, depth: Int, name: String,
                subject: String, prompt: String? = nil, model: String? = nil, report: String? = nil,
                status: Status = .running, isBackground: Bool = false, activity: String? = nil,
                usage: TokenUsage = TokenUsage(), toolUses: Int = 0, startedAt: Date, endedAt: Date? = nil,
                outputFile: String? = nil, stopRequested: Bool = false) {
        self.id = id
        self.kind = kind
        self.toolUseId = toolUseId
        self.parentId = parentId
        self.depth = depth
        self.name = name
        self.subject = subject
        self.prompt = prompt
        self.model = model
        self.report = report
        self.status = status
        self.isBackground = isBackground
        self.activity = activity
        self.usage = usage
        self.toolUses = toolUses
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.outputFile = outputFile
        self.stopRequested = stopRequested
    }

    public var isRunning: Bool { status == .running }

    /// "Explore", or *Achtergrond* for a command (as in the design).
    public var title: String {
        kind == .command ? localized("Achtergrond") : name
    }

    /// What it works on, as the tree calls it; its kind when the call gave no description.
    public var label: String { subject.isEmpty ? title : subject }

    /// "bezig", "klaar", "fout" or "gestopt".
    public var ending: String {
        switch status {
        case .running: localized("bezig")
        case .done: localized("klaar")
        case .failed: localized("fout")
        case .stopped: localized("gestopt")
        }
    }

    /// "hulpagent" or "achtergrondtaak".
    public var role: String {
        kind == .command ? localized("achtergrondtaak") : localized("hulpagent")
    }

    /// The model as one of Kestrel's choices: `claude-haiku-5-5` and `haiku` are both Haiku.
    public var modelChoice: ModelChoice? { ModelChoice(cliModel: model) }

    /// Its colour in the tree; `waiting` when one of its requests waits for the user.
    public func state(waiting: Bool) -> AgentState {
        switch status {
        case .running: waiting ? .waiting : .running
        case .done: .done
        case .stopped: .stopped
        case .failed: .failed
        }
    }

    /// A message about this subagent for its main agent: subagents read no messages, so it says who it is about
    /// (NOTES, "Agentboom": "een bericht gaat altijd naar de hoofdagent").
    public func messageAbout(_ text: String) -> String {
        let who = subject.isEmpty ? localized("Over de hulpagent \(name):")
            : localized("Over de hulpagent \(name) (\(subject)):")
        return who + "\n\n" + text
    }
}

/// The subagents and background commands of one session, built from its stream (NOTES, "Agentboom" and
/// "Agentboom op 2.1.311"). Tolerant: a missing `task_started` or an unknown task still gives a node, and events it
/// does not know change nothing.
public struct AgentTree: Sendable, Equatable {
    /// In the order they started.
    public private(set) var nodes: [SubagentNode] = []
    private var positions: [String: Int] = [:]
    /// The `Agent` and background `Bash` calls seen in the stream, by `tool_use` id.
    private var calls: [String: Call] = [:]
    /// API messages already counted, per task.
    private var counted: [String: Set<String>] = [:]

    struct Call: Sendable, Equatable {
        var parentId: String?
        var kind: SubagentNode.Kind
        var name: String?
        var subject: String?
        var prompt: String?
        var model: String?
        var isBackground: Bool
    }

    public init() {}

    /// The tree as it was saved (`AgentRunRecord`), e.g. after a restart.
    public init(restoring nodes: [SubagentNode]) {
        for node in nodes where positions[node.id] == nil {
            positions[node.id] = self.nodes.count
            self.nodes.append(node)
        }
    }

    public var isEmpty: Bool { nodes.isEmpty }

    public func node(_ id: String) -> SubagentNode? {
        positions[id].map { nodes[$0] }
    }

    public func node(toolUseId: String) -> SubagentNode? {
        nodes.first { $0.toolUseId == toolUseId }
    }

    /// The direct children of an agent; nil = the main agent.
    public func children(of parentId: String?) -> [SubagentNode] {
        nodes.filter { $0.parentId == parentId }
    }

    public var running: [SubagentNode] { nodes.filter(\.isRunning) }

    /// A row of the tree under the main agent: the node and how deep it sits (0 = started by the main agent).
    public struct Row: Identifiable, Sendable, Equatable {
        public var node: SubagentNode
        public var level: Int
        public var id: String { node.id }
    }

    /// The rows to show, each followed by its children. With `onlyRunning` only branches where something runs.
    /// Of what the main agent started, the finished ones beyond the latest `keepFinished` are left out; `hidden`
    /// says how many.
    public func rows(onlyRunning: Bool = false, keepFinished: Int = 5) -> (rows: [Row], hidden: Int) {
        func runs(_ node: SubagentNode) -> Bool { subtree(of: node.id).contains(where: \.isRunning) }
        var top = children(of: nil)
        if onlyRunning { top = top.filter(runs) }
        let finished = top.filter { !runs($0) }
        let dropped = Set(finished.dropLast(keepFinished).map(\.id))
        top.removeAll { dropped.contains($0.id) }
        func walk(_ node: SubagentNode, _ level: Int) -> [Row] {
            var below = children(of: node.id)
            if onlyRunning { below = below.filter(runs) }
            return [Row(node: node, level: level)] + below.flatMap { walk($0, level + 1) }
        }
        return (top.flatMap { walk($0, 0) }, dropped.count)
    }

    /// The node and everything under it.
    public func subtree(of id: String) -> [SubagentNode] {
        guard let root = node(id) else { return [] }
        return [root] + children(of: id).flatMap { subtree(of: $0.id) }
    }

    // MARK: Events

    public mutating func apply(_ event: StreamEvent, at now: Date = Date()) {
        switch event {
        case .assistant(let blocks, let usage, let parent, let model, let messageId):
            let owner = parent.flatMap { owner(ofToolUse: $0, at: now) }
            for case .toolUse(let id, let name, let input) in blocks {
                record(call: id, name: name, input: input, from: owner)
                if let owner { update(owner) { $0.activity = Self.activity(name, input) } }
            }
            guard let owner else { return }
            update(owner) { node in
                if let model, model != "<synthetic>" { node.model = model }
            }
            if let usage {
                let key = messageId ?? UUID().uuidString
                if counted[owner, default: []].insert(key).inserted {
                    update(owner) { $0.usage = $0.usage + usage }
                }
            }
        case .user(let blocks, _, _, _):
            // A command in the background says at once where it writes; read that while it runs.
            for case .toolResult(let toolUseId, let content, _, _) in blocks {
                guard let node = node(toolUseId: toolUseId), node.kind == .command,
                      let file = Self.outputFile(inToolResult: content) else { continue }
                update(node.id) { $0.outputFile = file }
            }
        case .task(let task):
            apply(task, at: now)
        case .result(let info) where info.wasInterrupted:
            // An interrupt stops the main agent's turn and the subagents working in it; background work goes on.
            stopRunning(at: now, includeBackground: false)
        default:
            break
        }
    }

    public mutating func apply(_ task: TaskEvent, at now: Date = Date()) {
        if task.kind == .started {
            start(task, at: now)
            return
        }
        if positions[task.taskId] == nil { start(task, at: now) }
        update(task.taskId) { node in
            if let description = task.description, task.kind == .progress { node.activity = description }
            // *Nu sturen* or Ctrl+B moved it from the foreground to the background.
            if let background = task.isBackgrounded { node.isBackground = background }
            if let toolUses = task.toolUses { node.toolUses = max(node.toolUses, toolUses) }
            if let summary = task.summary { node.report = summary }
            // A stopped command comes with an empty `output_file`; the file it wrote stays.
            if let file = task.outputFile, !file.isEmpty { node.outputFile = file }
            if let status = task.status.flatMap(Self.status) {
                node.status = status
                if status != .running {
                    node.endedAt = node.endedAt ?? task.endTime ?? now
                    node.stopRequested = false
                    node.activity = nil
                }
            }
        }
    }

    /// Whether the node is saved yet: a stand-in for an agent whose `task_started` has not come is not.
    public static func isSaved(_ node: SubagentNode) -> Bool {
        !node.id.hasPrefix("tool-")
    }

    /// Kestrel sent `stop_task`; the node stops when the CLI says so.
    /// Adds a subagent's share of a turn's cost.
    public mutating func addCost(_ amount: Double, to taskId: String) {
        guard amount > 0, let index = nodes.firstIndex(where: { $0.id == taskId }) else { return }
        nodes[index].costUsd += amount
    }

    public mutating func markStopRequested(_ id: String) {
        update(id) { $0.stopRequested = true }
    }

    /// The process ended or the turn was interrupted: what was still running stopped with it.
    public mutating func stopRunning(at now: Date = Date(), includeBackground: Bool = true) {
        for index in nodes.indices where nodes[index].isRunning && (includeBackground || !nodes[index].isBackground) {
            nodes[index].status = .stopped
            nodes[index].endedAt = now
            nodes[index].activity = nil
            nodes[index].stopRequested = false
        }
    }

    // MARK: Building

    private mutating func start(_ task: TaskEvent, at now: Date) {
        let call = task.toolUseId.flatMap { calls[$0] }
        let parentId = task.parentTaskId ?? call?.parentId
        let kind: SubagentNode.Kind = task.taskType == "local_bash" ? .command : (call?.kind ?? .agent)
        let depth = task.depth ?? ((parentId.flatMap { node($0)?.depth } ?? 0) + 1)
        // Messages of the agent may have come before its `task_started`.
        let earlier = task.toolUseId.flatMap { provisionalId(for: $0) }.flatMap { positions[$0] }
        var node = earlier.map { nodes[$0] } ?? SubagentNode(id: task.taskId, kind: kind, depth: depth, name: "", subject: "",
                                                             startedAt: now)
        node.id = task.taskId
        node.kind = kind
        node.toolUseId = task.toolUseId ?? node.toolUseId
        node.parentId = parentId
        node.depth = depth
        node.name = task.subagentType ?? call?.name ?? (kind == .command ? "Bash" : node.name)
        node.subject = task.description ?? call?.subject ?? node.subject
        node.prompt = task.prompt ?? call?.prompt ?? node.prompt
        node.model = node.model ?? call?.model
        node.isBackground = task.isBackgrounded ?? call?.isBackground ?? node.isBackground
        if let index = earlier {
            let oldId = nodes[index].id
            nodes[index] = node
            positions[oldId] = nil
            positions[task.taskId] = index
            counted[task.taskId] = counted.removeValue(forKey: oldId)
        } else if let index = positions[task.taskId] {
            nodes[index] = node
        } else {
            positions[task.taskId] = nodes.count
            nodes.append(node)
        }
    }

    private mutating func record(call id: String, name: String, input: JSONValue, from owner: String?) {
        switch name {
        case "Agent", "Task":
            calls[id] = Call(parentId: owner, kind: .agent, name: input["subagent_type"]?.string,
                             subject: input["description"]?.string, prompt: input["prompt"]?.string,
                             model: input["model"]?.string, isBackground: input["run_in_background"]?.bool ?? false)
        case "Bash" where input["run_in_background"]?.bool == true:
            calls[id] = Call(parentId: owner, kind: .command, name: "Bash",
                             subject: input["description"]?.string ?? input["command"]?.string, prompt: input["command"]?.string,
                             model: nil, isBackground: true)
        default:
            break
        }
    }

    /// The task whose messages carry this `parent_tool_use_id`. Without a `task_started` yet, a provisional node
    /// stands in until it comes.
    private mutating func owner(ofToolUse toolUseId: String, at now: Date) -> String? {
        if let node = node(toolUseId: toolUseId) { return node.id }
        let id = provisionalId(for: toolUseId) ?? "tool-\(toolUseId)"
        if positions[id] == nil {
            let call = calls[toolUseId]
            let depth = (call?.parentId.flatMap { node($0)?.depth } ?? 0) + 1
            positions[id] = nodes.count
            nodes.append(SubagentNode(id: id, kind: call?.kind ?? .agent, toolUseId: toolUseId, parentId: call?.parentId,
                                      depth: depth, name: call?.name ?? "agent", subject: call?.subject ?? "",
                                      prompt: call?.prompt, model: call?.model, isBackground: call?.isBackground ?? false,
                                      startedAt: now))
        }
        return id
    }

    private func provisionalId(for toolUseId: String) -> String? {
        let id = "tool-\(toolUseId)"
        return positions[id] == nil ? nil : id
    }

    private mutating func update(_ id: String, _ change: (inout SubagentNode) -> Void) {
        guard let index = positions[id] else { return }
        change(&nodes[index])
    }

    static func status(_ value: String) -> SubagentNode.Status? {
        switch value {
        case "running", "pending": .running
        case "completed": .done
        case "killed", "stopped", "cancelled": .stopped
        case "failed", "error": .failed
        default: nil
        }
    }

    /// The file in "Command running in background with ID: … Output is being written to: <file>. You will be
    /// notified …" (NOTES, "Achtergrondcommando's").
    static func outputFile(inToolResult text: String) -> String? {
        guard let marker = text.range(of: "Output is being written to: ") else { return nil }
        let rest = text[marker.upperBound...]
        guard let end = rest.range(of: ".output") else { return nil }
        let file = String(rest[..<end.upperBound])
        return file.hasPrefix("/") && !file.contains("\n") ? file : nil
    }

    public static func activity(_ tool: String, _ input: JSONValue) -> String {
        let summary = ToolCall(id: "", name: tool, input: input).summary
        return summary.isEmpty ? tool : "\(tool) \(summary)"
    }
}
