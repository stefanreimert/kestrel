import Foundation

/// One line in the output of a background command, as the focus pane shows it.
public struct OutputLine: Identifiable, Sendable, Equatable {
    public var id: Int
    public var text: String

    public init(id: Int, text: String) {
        self.id = id
        self.text = text
    }
}

/// The output of a background command, from its output file. What a subagent did is a `SubagentConversation`.
public enum CommandOutput {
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
    public static func lines(_ text: String, limit: Int = 400) -> [OutputLine] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines
            .suffix(limit)
            .enumerated()
            .map { OutputLine(id: $0.offset, text: String($0.element)) }
    }
}
