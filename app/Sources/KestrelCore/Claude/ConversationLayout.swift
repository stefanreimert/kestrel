import Foundation

/// How the *Claude* tab shows a conversation, as in the terminal (spec, *Het hoofdscherm*): runs of
/// quiet steps (reading and searching) fold into one line, "2 bestanden gelezen, 1 keer gezocht".
public enum ConversationBlock: Identifiable, Sendable, Equatable {
    case item(ConversationItem)
    /// Finished steps that only looked around, in their order.
    case folded([ToolCall], id: Int)
    /// Steps in a row that changed Claude's task list, with the whole list as they left it ("Update Todos" in the
    /// CLI).
    case tasks([TaskList.Item], calls: [ToolCall], id: Int)

    public var id: String {
        switch self {
        case .item(let item): "item-\(item.id)"
        case .folded(_, let id): "folded-\(id)"
        case .tasks(_, _, let id): "tasks-\(id)"
        }
    }
}

public enum ConversationLayout {
    /// Tools that only read or search: their steps say little one by one.
    public static let quietTools: Set<String> = ["Read", "Grep", "Glob", "LS", "WebFetch", "WebSearch",
                                                 "NotebookRead", "ToolSearch", "TaskList", "TaskGet"]

    /// Steps that change Claude's task list: their result text says nothing, the list does.
    static let taskTools: Set<String> = ["TaskCreate", "TaskUpdate", "TodoWrite"]

    /// Runs of at least `minimum` finished, successful quiet steps become one folded block; steps in a row that
    /// changed the task list become one block with the list. The rest stays.
    public static func blocks(_ items: [ConversationItem], minimum: Int = 2) -> [ConversationBlock] {
        var blocks: [ConversationBlock] = []
        var quiet: [ConversationItem] = []
        var changes: [ToolCall] = []
        var changesId = 0
        var list = TaskList()
        func flushQuiet() {
            if quiet.count >= minimum {
                blocks.append(.folded(quiet.compactMap(\.toolCall), id: quiet[0].id))
            } else {
                blocks.append(contentsOf: quiet.map(ConversationBlock.item))
            }
            quiet = []
        }
        func flushChanges() {
            guard !changes.isEmpty else { return }
            // Steps for a list that started before this conversation, or that emptied it, still show, folded.
            blocks.append(list.isEmpty ? .folded(changes, id: changesId) : .tasks(list.items, calls: changes, id: changesId))
            changes = []
        }
        for item in items {
            if let call = item.toolCall, taskTools.contains(call.name), call.isFinished, !call.isError {
                flushQuiet()
                if changes.isEmpty { changesId = item.id }
                changes.append(call)
                list.apply(call)
            } else if let call = item.toolCall, isQuiet(call) {
                flushChanges()
                quiet.append(item)
            } else {
                flushQuiet()
                flushChanges()
                blocks.append(.item(item))
            }
        }
        flushQuiet()
        flushChanges()
        return blocks
    }

    /// A step that shows an image is not quiet: the image is what you want to see.
    static func isQuiet(_ call: ToolCall) -> Bool {
        quietTools.contains(call.name) && call.isFinished && !call.isError && call.imageCount == 0
    }

    /// What a folded run did, in words: "2 bestanden gelezen, 1 keer gezocht, takenlijst bijgewerkt".
    public static func summary(_ calls: [ToolCall]) -> String {
        var counts: [String: Int] = [:]
        var order: [String] = []
        for call in calls {
            let kind = switch call.name {
            case "Read", "NotebookRead": "read"
            case "Grep", "Glob": "search"
            case "LS": "list"
            case "WebFetch": "fetch"
            case "WebSearch": "web"
            case "ToolSearch": "tools"
            case "TaskList", "TaskGet": "taskList"
            case let name where taskTools.contains(name): "tasks"
            default: "other"
            }
            if counts[kind] == nil { order.append(kind) }
            counts[kind, default: 0] += 1
        }
        return order.map { kind in
            let n = counts[kind] ?? 0
            return switch kind {
            case "read": n == 1 ? localized("1 bestand gelezen") : localized("\(n) bestanden gelezen")
            case "search": n == 1 ? localized("1 keer gezocht") : localized("\(n) keer gezocht")
            case "list": n == 1 ? localized("1 map bekeken") : localized("\(n) mappen bekeken")
            case "fetch": n == 1 ? localized("1 pagina opgehaald") : localized("\(n) pagina’s opgehaald")
            case "web": n == 1 ? localized("1 keer op het web gezocht") : localized("\(n) keer op het web gezocht")
            case "tools": localized("tools opgezocht")
            case "taskList": localized("takenlijst bekeken")
            case "tasks": localized("takenlijst bijgewerkt")
            default: n == 1 ? localized("1 andere stap") : localized("\(n) andere stappen")
            }
        }.joined(separator: ", ")
    }

    /// "Read, Grep, Read", shortened after `limit` names: "Read, Grep, Read, Glob en nog 3".
    public static func names(_ calls: [ToolCall], limit: Int = 4) -> String {
        let names = calls.map(\.name)
        guard names.count > limit else { return names.joined(separator: ", ") }
        return localized("\(names.prefix(limit).joined(separator: ", ")) en nog \(names.count - limit)")
    }
}

/// What the *Claude* tab shows under a step, after "⎿", as the CLI does.
public struct StepOutput: Sendable, Equatable {
    /// One line on what it gave: "3 regels erbij, 1 eraf", "88 regels gelezen", "klaar, zonder uitvoer".
    public var summary: String?
    /// What it printed or wrote, or the error, up to `StepOutput.keptLines` lines; the tab shows the first few.
    public var lines: [String] = []
    /// Lines beyond `lines`, left out.
    public var omitted = 0
    /// The change of an edit, with the lines around it.
    public var hunks: [DiffHunk] = []
    public var isError = false

    public static let keptLines = 400

    init(summary: String? = nil, lines: [String] = [], hunks: [DiffHunk] = [], isError: Bool = false) {
        self.summary = summary
        self.lines = Array(lines.prefix(Self.keptLines))
        omitted = max(0, lines.count - Self.keptLines)
        self.hunks = hunks
        self.isError = isError
    }
}

extension ToolCall {
    /// The name the CLI shows for a step: `Update` for an edit, `Search` for Grep and Glob.
    public var displayName: String {
        switch name {
        case "Edit", "MultiEdit", "NotebookEdit": "Update"
        case "Grep", "Glob": "Search"
        case "WebFetch": "Fetch"
        case "WebSearch": "Web Search"
        case "Task": "Agent"
        default: name.hasPrefix("mcp__") ? name.components(separatedBy: "__").last ?? name : name
        }
    }

    /// What goes between the brackets after the name, with paths from the worktree on: `src/a.ts`,
    /// `pattern: "useHistory", path: "src"`.
    public func arguments(relativeTo folder: String) -> String {
        let prefix = folder.hasSuffix("/") ? folder : folder + "/"
        func relative(_ path: String) -> String { path.hasPrefix(prefix) ? String(path.dropFirst(prefix.count)) : path }
        switch name {
        case "Grep", "Glob":
            guard let pattern = input["pattern"]?.string else { return relative(summary) }
            var text = "pattern: \"\(pattern)\""
            if let path = input["path"]?.string, !path.isEmpty { text += ", path: \"\(relative(path))\"" }
            return text
        default:
            return relative(summary)
        }
    }

    /// The file it reads or changes; nil for other steps.
    public var filePath: String? {
        switch name {
        case "Read", "Edit", "MultiEdit", "Write", "NotebookEdit": input["file_path"]?.string ?? input["notebook_path"]?.string
        default: nil
        }
    }

    /// What it gave, for under the step; nil while it runs.
    public var output: StepOutput? {
        guard let result else { return nil }
        // A helper that reported with `SubagentHandback`: the result text only points to its report.
        let report = name == "Agent" || name == "Task" ? details?.handbackReport : nil
        let lines = Self.lines(of: report ?? result)
        if isError { return StepOutput(lines: lines.isEmpty ? [localized("fout")] : lines, isError: true) }
        let filled = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        switch name {
        case "Edit", "MultiEdit":
            let hunks = details?.hunks.nonEmpty ?? fallbackHunks
            return StepOutput(summary: Self.change(hunks), hunks: hunks)
        case "Write":
            if let hunks = details?.hunks.nonEmpty, details?.createdFile != true {
                return StepOutput(summary: Self.change(hunks), hunks: hunks)
            }
            let content = DiffHunk.lines(of: input["content"]?.string)
            let summary = content.count == 1 ? localized("1 regel geschreven") : localized("\(content.count) regels geschreven")
            return StepOutput(summary: summary, lines: content)
        case "Read" where imageCount > 0:
            return StepOutput(summary: PromptImage.count(imageCount))
        case "Read":
            return StepOutput(summary: filled.count == 1 ? localized("1 regel gelezen") : localized("\(filled.count) regels gelezen"))
        case "Grep", "Glob":
            guard !filled.isEmpty, !(filled.count == 1 && filled[0].lowercased().hasPrefix("no ")) else {
                return StepOutput(summary: localized("niets gevonden"))
            }
            return StepOutput(summary: filled.count == 1 ? localized("1 treffer") : localized("\(filled.count) treffers"))
        case "Bash":
            return filled.isEmpty ? StepOutput(summary: localized("klaar, zonder uitvoer")) : StepOutput(lines: lines)
        case "mcp__\(AgentHost.serverName)__\(ProjectChat.agentsTool)":
            return StepOutput(summary: Self.agents(result) ?? filled.first.map { String($0.prefix(160)) })
        default:
            let first = filled.first.map { String($0.trimmingCharacters(in: .whitespaces).prefix(160)) }
            return StepOutput(summary: first ?? PromptImage.count(imageCount))
        }
    }

    /// An edit without a patch from the CLI: what it took out and put in, without numbers.
    var fallbackHunks: [DiffHunk] {
        if name == "MultiEdit" {
            return (input["edits"]?.array ?? []).map { DiffHunk.replacing($0["old_string"]?.string, with: $0["new_string"]?.string) }
        }
        return [DiffHunk.replacing(input["old_string"]?.string, with: input["new_string"]?.string)]
    }

    /// The lines of a result, without the empty ones at the start and the end.
    static func lines(of text: String) -> [String] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { String($0) }
        while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeLast() }
        let blank = lines.prefix { $0.trimmingCharacters(in: .whitespaces).isEmpty }.count
        return Array(lines.dropFirst(blank))
    }

    /// "3 regels erbij, 1 eraf", "1 regel erbij", "2 regels eraf".
    static func change(_ hunks: [DiffHunk]) -> String {
        let all = hunks.flatMap(\.lines)
        let added = all.count { $0.kind == .added }, removed = all.count { $0.kind == .removed }
        let plus = added == 1 ? localized("1 regel erbij") : localized("\(added) regels erbij")
        switch (added, removed) {
        case (0, 0): return localized("niets veranderd")
        case (_, 0): return plus
        case (0, _): return removed == 1 ? localized("1 regel eraf") : localized("\(removed) regels eraf")
        default: return plus + ", " + localized("\(removed) eraf")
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
}

extension Array {
    /// Nil when empty, for `??`.
    var nonEmpty: Self? { isEmpty ? nil : self }
}
