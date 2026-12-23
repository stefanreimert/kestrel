import Foundation

/// One line in the Logs tab: a stream event, a message Kestrel sent, or stderr.
public struct LogEntry: Identifiable, Sendable, Equatable {
    public enum Kind: String, Sendable, CaseIterable {
        case user, claude, tool, permission, system, retry, result, control, error

        public var displayName: String {
            switch self {
            case .user: localized("jij")
            case .claude: "claude"
            case .tool: "tool"
            case .permission: localized("toestemming")
            case .system: "system"
            case .retry: "retry"
            case .result: localized("resultaat")
            case .control: "control"
            case .error: localized("fout")
            }
        }
    }

    public enum Filter: String, Sendable, CaseIterable, Identifiable {
        case all, messages, tools, permissions, subagents, errors

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .all: localized("Alles")
            case .messages: localized("Berichten")
            case .tools: localized("Tools")
            case .permissions: localized("Toestemmingen")
            case .subagents: localized("Hulpagents")
            case .errors: localized("Fouten")
            }
        }

        public func matches(_ entry: LogEntry) -> Bool {
            switch self {
            case .all: true
            case .messages: entry.kind == .user || entry.kind == .claude
            case .tools: entry.kind == .tool
            case .permissions: entry.kind == .permission
            case .subagents: entry.isSubagent
            case .errors: entry.kind == .error || entry.isError
            }
        }
    }

    public let id: Int
    public var time: Date
    public var kind: Kind
    public var summary: String
    /// The whole event (or what Kestrel wrote); nil for stderr.
    public var json: JSONValue?
    public var isError: Bool = false
    /// From or about a subagent or background task (filter *Hulpagents*).
    public var isSubagent: Bool = false
}

/// The log of one session for this run of the app, capped so a long session does not grow without end.
public struct SessionLog: Sendable, Equatable {
    public private(set) var entries: [LogEntry] = []
    private var nextId = 0
    public let limit: Int

    public init(limit: Int = 3000) {
        self.limit = limit
    }

    public mutating func add(_ kind: LogEntry.Kind, _ summary: String, json: JSONValue? = nil, isError: Bool = false,
                             isSubagent: Bool = false, at time: Date = Date()) {
        entries.append(LogEntry(id: nextId, time: time, kind: kind, summary: summary, json: json, isError: isError,
                                isSubagent: isSubagent))
        nextId += 1
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
    }

    /// Adds a line from stdout.
    public mutating func add(_ event: StreamEvent, json: JSONValue?, at time: Date = Date()) {
        let subagent = switch event {
        case .assistant(_, _, let parent, _, _), .user(_, _, let parent, _): parent != nil
        case .task, .backgroundTasks: true
        default: false
        }
        // The conversation has the images; as text in the logs they would only take memory.
        let json = Self.hasImages(event) ? json.map(PromptImage.withoutData) : json
        for (kind, summary, isError) in Self.describe(event) {
            add(kind, summary, json: json, isError: isError, isSubagent: subagent, at: time)
        }
    }

    private static func hasImages(_ event: StreamEvent) -> Bool {
        guard case .user(let blocks, _, _, _) = event else { return false }
        return blocks.contains { block in
            switch block {
            case .image: true
            case .toolResult(_, _, _, let images): !images.isEmpty
            default: false
            }
        }
    }

    static func describe(_ event: StreamEvent) -> [(LogEntry.Kind, String, Bool)] {
        switch event {
        case .systemInit(let info):
            var parts = ["init", "model \(info.model ?? "?")", "\(info.tools.count) tools"]
            if let mode = info.permissionMode { parts.append(localized("modus \(mode)")) }
            if !info.mcpServers.isEmpty {
                parts.append("MCP: " + info.mcpServers.map { "\($0.name) (\($0.status))" }.joined(separator: ", "))
            }
            return [(.system, parts.joined(separator: " · "), false)]
        case .systemStatus(let mode, let status):
            return [(.system, ["status", status, mode.map { localized("modus \($0)") }].compactMap { $0 }.joined(separator: " · "), false)]
        case .apiRetry(let attempt, let max, let delay, let error):
            var parts = ["api_retry"]
            if let attempt { parts.append(max.map { localized("poging \(attempt) van \($0)") } ?? localized("poging \(attempt)")) }
            if let error { parts.append(error) }
            if let delay { parts.append(localized("wacht \(Self.seconds(delay))")) }
            return [(.retry, parts.joined(separator: " · "), false)]
        case .backgroundTasks(let tasks):
            let names = tasks.map { $0.subagentType ?? $0.description ?? $0.type }
            return [(.system, ([localized("achtergrond")] + (names.isEmpty ? [localized("geen taken meer")] : names)).joined(separator: " · "), false)]
        case .permissionDenied(let denial):
            let parts = ["permission_denied", denial.toolName, denial.reason, denial.message.map { Self.short($0) }]
            return [(.permission, ([localized("auto mode blokkeerde")] + parts.compactMap { $0 }).joined(separator: " · "), true)]
        case .system(let subtype):
            return [(.system, subtype.isEmpty ? "system" : subtype, false)]
        case .compacted(let compaction):
            let tokens = compaction.before.flatMap { before in compaction.after.map { "\(before) → \($0) tokens" } }
            return [(.system, ["compact_boundary", compaction.trigger, tokens].compactMap { $0 }.joined(separator: " · "), false)]
        case .task(let task):
            let parts = ["task_\(task.kind.rawValue)", task.subagentType, task.description ?? task.summary.map { Self.short($0) },
                         task.status].compactMap { $0 }
            return [(.system, parts.joined(separator: " · "), task.status == "failed")]
        case .assistant(let blocks, _, let parent, _, _):
            let prefix = parent == nil ? "" : "subagent · "
            return blocks.compactMap { block in
                switch block {
                case .text(let text): (.claude, prefix + Self.short(text), false)
                case .thinking: (.claude, prefix + localized("denkt na"), false)
                case .toolUse(_, let name, let input):
                    (.tool, prefix + "\(name) \(ToolCall(id: "", name: name, input: input).summary)", false)
                default: nil
                }
            }
        case .user(let blocks, let isReplay, _, _):
            return blocks.compactMap { block in
                switch block {
                case .toolResult(_, let content, let isError, let images):
                    (.tool, "→ " + [content.isEmpty && !images.isEmpty ? nil : content.isEmpty ? localized("(leeg)") : Self.short(content),
                                    PromptImage.count(images.count)].compactMap { $0 }.joined(separator: " · "), isError)
                case .text(let text): (.user, (isReplay ? "replay · " : "") + Self.short(text), false)
                case .image: (.user, (isReplay ? "replay · " : "") + localized("afbeelding"), false)
                default: nil
                }
            }
        case .rateLimit(let info):
            var parts = [localized("limiet"), info.status]
            if let five = info.fiveHourUtilization { parts.append(localized("5 uur \(Int((five * 100).rounded()))%")) }
            if let week = info.sevenDayUtilization { parts.append(localized("week \(Int((week * 100).rounded()))%")) }
            return [(.system, parts.joined(separator: " · "), info.isRejected)]
        case .result(let info):
            var parts = [info.subtype]
            if let turns = info.numTurns { parts.append(localized("\(turns) stappen")) }
            parts.append("\(info.usage.total) tokens")
            if let ms = info.durationMs { parts.append(Self.seconds(ms)) }
            if info.permissionDenials > 0 { parts.append(localized("\(info.permissionDenials) geweigerd")) }
            if info.isError, let text = info.resultText { parts.append(Self.short(text)) }
            return [(.result, parts.joined(separator: " · "), info.isError && !info.wasInterrupted)]
        case .controlResponse(let id, let success, let error):
            return [(.control, localized("antwoord \(id ?? "?")") + " · " + (success ? "ok" : (error ?? localized("fout"))), !success)]
        case .controlRequest(_, let subtype, let request):
            let kind: LogEntry.Kind = subtype == "can_use_tool" ? .permission : .control
            return [(kind, [subtype, request["tool_name"]?.string].compactMap { $0 }.joined(separator: " · "), false)]
        case .controlCancel(let id):
            return [(.permission, localized("vraag \(String(id.prefix(8))) vervallen"), false)]
        case .commandLifecycle(let uuid, let state):
            return [(.control, "command_lifecycle · \(state) · \(uuid.prefix(8))", false)]
        case .partial:
            return []
        case .unknown(let type):
            return [(.system, type.isEmpty ? localized("onbekend event zonder type") : localized("onbekend event \(type)"), false)]
        case .malformed:
            return [(.error, localized("regel zonder geldige JSON"), true)]
        }
    }

    /// A sent message in one line: its text and how many images it has.
    static func short(_ message: UserMessage) -> String {
        [message.text.isEmpty ? nil : short(message.text), PromptImage.count(message.images.count)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static func short(_ text: String, limit: Int = 160) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }

    static func seconds(_ ms: Int) -> String {
        ms < 10_000
            ? (Double(ms) / 1000).formatted(.number.precision(.fractionLength(1)).locale(Localization.locale)) + " s"
            : "\(ms / 1000) s"
    }
}
