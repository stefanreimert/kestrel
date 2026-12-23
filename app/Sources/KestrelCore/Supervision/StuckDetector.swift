import Foundation

/// Sees an agent that is stuck (Besluiten, *Toezicht*): the same failing call with the same error again and again,
/// without a
/// change to the code in between. Counts per agent (the main agent and each subagent apart); a successful edit
/// clears that agent's counts. Kept per session, from the stream.
public struct StuckDetector: Sendable {
    public struct Stuck: Sendable, Equatable {
        /// The subagent's `parent_tool_use_id`; nil = the main agent.
        public var agent: String?
        public var toolName: String
        /// What it ran, short: `npm test`.
        public var call: String
        /// The end of the error, short.
        public var error: String
        public var repeats: Int
    }

    /// Tools that change files: after one of these succeeds, earlier errors no longer count.
    static let changingTools: Set<String> = ["Edit", "Write", "MultiEdit", "NotebookEdit"]

    public var threshold: Int
    private var calls: [String: (agent: String?, name: String, input: String)] = [:]
    private var counts: [String: [String: Int]] = [:]
    /// Reported once per agent and error, until a change.
    private var reported: Set<String> = []
    /// The last event had a successful edit: progress.
    public private(set) var progressed = false

    public init(threshold: Int = 4) {
        self.threshold = threshold
    }

    /// Returns `Stuck` the moment an agent makes the same error `threshold` times.
    public mutating func apply(_ event: StreamEvent) -> Stuck? {
        progressed = false
        switch event {
        case .assistant(let blocks, _, let parent, _, _):
            for case .toolUse(let id, let name, let input) in blocks {
                calls[id] = (parent, name, Self.describe(name: name, input: input))
            }
            return nil
        case .user(let blocks, let isReplay, _, _):
            guard !isReplay else { return nil }
            var found: Stuck?
            for case .toolResult(let id, let content, let isError, _) in blocks {
                guard let call = calls.removeValue(forKey: id) else { continue }
                let agent = call.agent ?? ""
                if !isError {
                    if Self.changingTools.contains(call.name) {
                        progressed = true
                        counts[agent] = [:]
                        reported = reported.filter { !$0.hasPrefix(agent + "\u{1}") }
                    }
                    continue
                }
                let error = Self.normalize(content)
                let key = call.name + "\u{0}" + call.input + "\u{0}" + error
                let count = (counts[agent]?[key] ?? 0) + 1
                counts[agent, default: [:]][key] = count
                if count >= threshold, reported.insert(agent + "\u{1}" + key).inserted {
                    found = Stuck(agent: call.agent, toolName: call.name, call: Self.short(call.input, 80),
                                  error: Self.short(Self.lastLines(content), 160), repeats: count)
                }
            }
            return found
        default:
            return nil
        }
    }

    /// The command of a Bash call, or the input of another tool.
    static func describe(name: String, input: JSONValue) -> String {
        if let command = input["command"]?.string { return command.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let path = input["file_path"]?.string { return path }
        return input.compactText
    }

    /// Without what changes between runs of the same failure: numbers (times, ports, line numbers in stack frames
    /// of a test runner), hex ids and spacing.
    static func normalize(_ text: String) -> String {
        var text = text
        for pattern in [#"0x[0-9a-fA-F]+"#, #"[0-9a-f]{12,}"#, #"\d+(\.\d+)?"#] {
            text = text.replacingOccurrences(of: pattern, with: "#", options: .regularExpression)
        }
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return String(text.suffix(2000))
    }

    static func lastLines(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .suffix(2).joined(separator: " · ")
    }

    static func short(_ text: String, _ limit: Int) -> String {
        let line = text.replacingOccurrences(of: "\n", with: " ")
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }
}
