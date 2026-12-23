import Foundation

/// What a subagent did, from its transcript, as a conversation like its main agent's, and the report it ended with
/// (Besluiten, *Hulpagent van dichtbij*). Its instructions stay out: the focus pane shows them above it, as
/// *Opdracht van …*.
public struct SubagentConversation: Sendable, Equatable {
    public private(set) var conversation = Conversation()
    /// The report of a subagent that ended; it is not in `conversation` too. Nil while it runs.
    public private(set) var report: String?
    /// Claude Code still has its transcript. The conversation can be empty with one: it answered without a step.
    public private(set) var hasTranscript = false

    /// The tool a helper hands its report to its caller with, as its last step (NOTES, "`SubagentHandback`").
    static let handbackTool = "SubagentHandback"

    public init() {}

    public init(_ entries: [TranscriptEntry], of node: SubagentNode) {
        var entries = entries
        hasTranscript = !entries.isEmpty
        if let first = entries.firstIndex(where: { !$0.isMeta }), entries[first].role == .user {
            entries.remove(at: first)
        }
        var results: [String: Bool] = [:]
        for case .toolResult(let id, _, let isError, _) in entries.flatMap(\.blocks) { results[id] = isError }

        var handedBack: String?
        for index in entries.indices where entries[index].role == .assistant && !entries[index].isSynthetic {
            entries[index].blocks = entries[index].blocks.flatMap { block -> [ContentBlock] in
                handedBack = nil
                guard case .toolUse(let id, Self.handbackTool, let input) = block, let message = input["message"]?.string
                else { return [block] }
                // The report reads as text, without the call's receipt; a call that failed still shows its error.
                if results[id] == true { return [.text(message), block] }
                handedBack = message
                return [.text(message)]
            }
        }
        if !node.isRunning {
            // After a handback the tree may only know the CLI's pointer to it (runs from before v0.23.1).
            report = Self.filled(handedBack ?? node.report)
            // The CLI gives the description of a stopped subagent where its report would be.
            if node.status != .done, report == Self.filled(node.subject) { report = nil }
            if let report { Self.removeLast(report, from: &entries) }
        }
        if node.status == .stopped || node.status == .failed {
            // Nothing answers these steps any more.
            for case .toolUse(let id, _, _) in entries.flatMap(\.blocks) where results[id] == nil {
                entries.append(TranscriptEntry(role: .user, blocks: [.toolResult(toolUseId: id, content: localized("gestopt"), isError: true)],
                                               isSynthetic: false, isMeta: false))
            }
        }
        conversation = Conversation.from(transcript: entries)
    }

    /// Reads the transcript at `url`; empty when there is none.
    public static func read(_ url: URL, of node: SubagentNode) -> SubagentConversation {
        SubagentConversation(TranscriptReader.read(url, sidechain: true), of: node)
    }

    /// Takes the report out when it is the last thing the subagent wrote.
    private static func removeLast(_ report: String, from entries: inout [TranscriptEntry]) {
        guard let index = entries.lastIndex(where: { $0.role == .assistant && !$0.isSynthetic && !$0.blocks.isEmpty }),
              case .text(let text)? = entries[index].blocks.last, filled(text) == report else { return }
        entries[index].blocks.removeLast()
    }

    private static func filled(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
}
