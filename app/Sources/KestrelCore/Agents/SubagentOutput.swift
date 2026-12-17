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

    /// The end of a command's output file, from the first whole line in its last `bytes`; nil when it cannot be read.
    public static func tail(ofFile path: String, bytes: Int = 256 * 1024) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0
        guard (try? handle.seek(toOffset: start)) != nil, let data = try? handle.readToEnd() else { return start == 0 ? "" : nil }
        var text = String(decoding: data, as: UTF8.self)
        if start > 0, let newline = text.firstIndex(of: "\n") { text = String(text[text.index(after: newline)...]) }
        return text
    }

    /// The last lines of a command's output file, without the empty line after its last newline.
    public static func lines(commandOutput text: String, limit: Int = 400) -> [OutputLine] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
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
