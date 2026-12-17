import Foundation

/// One line in the output of a subagent or background command, as the focus pane shows it.
public struct OutputLine: Identifiable, Sendable, Equatable {
    public enum Kind: Sendable {
        /// What the agent writes.
        case text
        /// A tool call: `Read src/app.ts`.
        case tool
        /// What a tool gave back.
        case result
        case error
    }

    public var id: Int
    public var kind: Kind
    public var text: String

    public init(id: Int, kind: Kind, text: String) {
        self.id = id
        self.kind = kind
        self.text = text
    }
}

/// The output of a subagent, from its transcript, or of a background command, from its output file.
public enum SubagentOutput {
    /// The tool a helper hands its report to its caller with, as its last step (NOTES, "`SubagentHandback`").
    static let handbackTool = "SubagentHandback"

    /// Tool calls, results and text of a subagent. Its own instructions (the first user message) are left out:
    /// the focus pane shows them as *Opdracht van …*. A report handed back with `SubagentHandback` is text, without
    /// the call's receipt.
    public static func lines(_ entries: [TranscriptEntry], limit: Int = 400) -> [OutputLine] {
        var lines: [OutputLine] = []
        var handbacks = Set<String>()
        func add(_ kind: OutputLine.Kind, _ text: String) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            lines.append(OutputLine(id: lines.count, kind: kind, text: trimmed))
        }
        for entry in entries where !entry.isMeta && !entry.isSynthetic {
            for block in entry.blocks {
                switch (entry.role, block) {
                case (.assistant, .text(let text)):
                    add(.text, text)
                case (.assistant, .toolUse(let id, handbackTool, let input)) where input["message"]?.string != nil:
                    handbacks.insert(id)
                    add(.text, input["message"]?.string ?? "")
                case (.assistant, .toolUse(_, let name, let input)):
                    add(.tool, AgentTree.activity(name, input))
                case (.user, .toolResult(let id, _, false)) where handbacks.contains(id):
                    break
                case (.user, .toolResult(_, let content, let isError)):
                    add(isError ? .error : .result, firstLines(content.isEmpty ? localized("(leeg)") : content))
                default:
                    break
                }
            }
        }
        return Array(lines.suffix(limit))
    }

    /// The last lines of a command's output file.
    public static func lines(commandOutput text: String, limit: Int = 400) -> [OutputLine] {
        text.split(separator: "\n", omittingEmptySubsequences: false)
            .suffix(limit)
            .enumerated()
            .map { OutputLine(id: $0.offset, kind: .result, text: String($0.element)) }
    }

    /// A tool result in a few lines, as a terminal would show the start of it.
    static func firstLines(_ text: String, count: Int = 4) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: true)
        let shown = lines.prefix(count).joined(separator: "\n")
        return lines.count > count ? shown + "\n" + localized("… nog \(lines.count - count) regels") : shown
    }
}
