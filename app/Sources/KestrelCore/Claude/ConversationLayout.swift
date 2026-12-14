import Foundation

/// How the *Claude* tab shows a conversation, as in the terminal (spec, *Het hoofdscherm*; Bezig.html): runs of
/// quiet steps (reading and searching) fold into one line, "⋯ 3 stappen ingeklapt: Read, Grep, Read".
public enum ConversationBlock: Identifiable, Sendable, Equatable {
    case item(ConversationItem)
    /// Finished steps that only looked around, in their order.
    case folded([ToolCall], id: Int)

    public var id: String {
        switch self {
        case .item(let item): "item-\(item.id)"
        case .folded(_, let id): "folded-\(id)"
        }
    }
}

public enum ConversationLayout {
    /// Tools that only read or search: their steps say little one by one.
    public static let quietTools: Set<String> = ["Read", "Grep", "Glob", "LS", "WebFetch", "WebSearch",
                                                 "NotebookRead", "ToolSearch",
                                                 // Claude's task list: it shows beside the conversation.
                                                 "TaskCreate", "TaskUpdate", "TaskList", "TaskGet", "TodoWrite"]

    /// Runs of at least `minimum` finished, successful quiet steps become one folded block; the rest stays.
    public static func blocks(_ items: [ConversationItem], minimum: Int = 2) -> [ConversationBlock] {
        var blocks: [ConversationBlock] = []
        var run: [ConversationItem] = []
        func flush() {
            if run.count >= minimum {
                let calls = run.compactMap { item -> ToolCall? in
                    if case .tool(let call) = item.kind { return call }
                    return nil
                }
                blocks.append(.folded(calls, id: run[0].id))
            } else {
                blocks.append(contentsOf: run.map(ConversationBlock.item))
            }
            run = []
        }
        for item in items {
            if case .tool(let call) = item.kind, isQuiet(call) {
                run.append(item)
            } else {
                flush()
                blocks.append(.item(item))
            }
        }
        flush()
        return blocks
    }

    static func isQuiet(_ call: ToolCall) -> Bool {
        quietTools.contains(call.name) && call.isFinished && !call.isError
    }

    /// "Read, Grep, Read", shortened after `limit` names: "Read, Grep, Read, Glob en nog 3".
    public static func names(_ calls: [ToolCall], limit: Int = 4) -> String {
        let names = calls.map(\.name)
        guard names.count > limit else { return names.joined(separator: ", ") }
        return localized("\(names.prefix(limit).joined(separator: ", ")) en nog \(names.count - limit)")
    }
}

extension ToolCall {
    /// The line under a step in the *Claude* tab, after "⎿": "+6 −1 regels" for an edit, "88 regels" read, the last
    /// line a command printed, or the first line of an error. Nil while it runs or when there is nothing to say.
    public var outcome: String? {
        guard let result else { return nil }
        let lines = result.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        if isError { return lines.first.map { String($0.prefix(160)) } }
        switch name {
        case "Edit":
            return Self.changed(added: input["new_string"]?.string, removed: input["old_string"]?.string)
        case "MultiEdit":
            let edits = input["edits"]?.array ?? []
            let added = edits.map { Self.lineCount($0["new_string"]?.string) }.reduce(0, +)
            let removed = edits.map { Self.lineCount($0["old_string"]?.string) }.reduce(0, +)
            return localized("+\(added) −\(removed) regels")
        case "Write":
            let count = Self.lineCount(input["content"]?.string)
            return count == 1 ? localized("1 regel") : localized("\(count) regels")
        case "Read":
            let count = lines.count
            return count == 1 ? localized("1 regel gelezen") : localized("\(count) regels gelezen")
        case "Grep", "Glob":
            guard !lines.isEmpty, !(lines.count == 1 && lines[0].lowercased().hasPrefix("no ")) else {
                return localized("niets gevonden")
            }
            return lines.count == 1 ? localized("1 treffer") : localized("\(lines.count) treffers")
        case "Bash":
            return lines.last.map { String($0.prefix(160)) } ?? localized("klaar, zonder uitvoer")
        case "mcp__\(AgentHost.serverName)__\(ProjectChat.agentsTool)":
            return Self.agents(result) ?? lines.first.map { String($0.prefix(160)) }
        default:
            return lines.first.map { String($0.prefix(160)) }
        }
    }

    /// "2 agents: login (Bezig), tests (In wachtrij)", for the project chat's `agents`.
    static func agents(_ result: String) -> String? {
        guard let rows = JSONValue.parse(result)?["agents"]?.array else { return nil }
        let names = rows.compactMap { row -> String? in
            guard let name = row["name"]?.string else { return nil }
            return row["state"]?.string.map { "\(name) (\($0))" } ?? name
        }
        let count = rows.count == 1 ? localized("1 agent") : localized("\(rows.count) agents")
        let line = names.isEmpty ? count : "\(count): \(names.joined(separator: ", "))"
        return line.count <= 160 ? line : String(line.prefix(159)) + "…"
    }

    static func lineCount(_ text: String?) -> Int {
        guard let text, !text.isEmpty else { return 0 }
        return text.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    static func changed(added: String?, removed: String?) -> String {
        let added = lineCount(added), removed = lineCount(removed)
        return localized("+\(added) −\(removed) regels")
    }
}
