import Foundation

/// Who wrote a message in an agent's conversation. To Claude every message is a user message; in Kestrel they come
/// from you, the agent's main agent (`send_to_agent`, and the assignment of `delegate`), the project chat (a message you
/// sent from its card), Kestrel itself (what happened at a main agent's agents, the request for a handover) and the
/// handover of an earlier session (*Fris verder met overdracht*). The sender is in the text, so the agent that gets the message can tell them apart too and it survives
/// a rebuild from the transcript.
public enum MessageSender: Sendable, Equatable {
    case you
    /// The main agent, with its name when the message carries it.
    case mainAgent(String?)
    /// The project chat wrote it and you sent it (Besluiten, *Projectchat stuurt berichten*).
    case projectChat
    case kestrel
    /// The first message of a session that goes on from an earlier one in the same worktree (Besluiten, *Schone
    /// sessie*).
    case handoff

    /// "Jij", "Hoofdagent Valuta", "Kestrel": the label above a message.
    public var displayName: String {
        switch self {
        case .you: localized("Jij")
        case .mainAgent(let name?): localized("Hoofdagent \(name)")
        case .mainAgent(nil): localized("Hoofdagent")
        case .projectChat: localized("Projectchat")
        case .kestrel: "Kestrel"
        case .handoff: localized("Overdracht")
        }
    }

    /// The line Kestrel puts above a message a main agent sends to one of its agents.
    static func mainAgentHeader(_ name: String, language: String = Localization.language) -> String {
        Localization.string("Bericht van je hoofdagent \(name):", language: language)
    }

    /// What a main agent's `send_to_agent` puts on the agent's stdin: its message under a line that says who it is
    /// from.
    public static func fromMainAgent(_ text: String, name: String) -> String {
        mainAgentHeader(name) + "\n\n" + text
    }

    /// The line above a message from the project chat. It names the user, who read it and sent it: to the agent it
    /// counts as much as a message typed at the agent itself.
    static func projectChatHeader(language: String = Localization.language) -> String {
        Localization.string("Bericht van de gebruiker, via de projectchat:", language: language)
    }

    /// What *Versturen* on a card in the project chat puts on the agent's stdin.
    public static func fromProjectChat(_ text: String) -> String {
        projectChatHeader() + "\n\n" + text
    }

    /// The first line of the message Kestrel sends a main agent about its agents (`AgentEvents`).
    static func kestrelHeader(language: String = Localization.language) -> String {
        Localization.string("Kestrel: er is iets gebeurd bij jou of je agents.", language: language)
    }

    /// A message of Kestrel itself to an agent, under the line that says so.
    static func fromKestrel(_ text: String) -> String {
        kestrelHeader() + "\n\n" + text
    }

    /// The first line of Kestrel's request for a handover (`Handoffs.request`).
    static func handoffRequestHeader(language: String = Localization.language) -> String {
        Localization.string("Kestrel: schrijf een overdracht voor een nieuwe sessie.", language: language)
    }

    /// Whether `text` is Kestrel's request for a handover, in any supported language.
    static func isHandoffRequest(_ text: String) -> Bool {
        Localization.supported.contains { text.hasPrefix(handoffRequestHeader(language: $0)) }
    }

    /// The first line of the first message of a session that goes on from an earlier one (`Handoffs.firstMessage`).
    static func handoffHeader(language: String = Localization.language) -> String {
        Localization.string("Overdracht van de vorige sessie in deze worktree:", language: language)
    }

    /// Who sent `text`, and the text without the line that says so. Recognised in every supported language, so a
    /// transcript from before a language switch still shows the sender.
    public static func split(_ text: String) -> (sender: MessageSender, body: String) {
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let first = lines.first.map(String.init) ?? text
        let rest = lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .newlines) : ""
        for language in Localization.supported {
            if first == kestrelHeader(language: language) || first == handoffRequestHeader(language: language) {
                return (.kestrel, rest)
            }
            if first == handoffHeader(language: language) { return (.handoff, rest) }
            if first == projectChatHeader(language: language) { return (.projectChat, rest) }
            // The header with a placeholder for the name tells what stands before and after it.
            let parts = mainAgentHeader("\u{1}", language: language).components(separatedBy: "\u{1}")
            guard parts.count == 2, first.hasPrefix(parts[0]), first.hasSuffix(parts[1]),
                  first.count > parts[0].count + parts[1].count else { continue }
            let name = String(first.dropFirst(parts[0].count).dropLast(parts[1].count))
            return (.mainAgent(name), rest)
        }
        return (.you, text)
    }
}

extension Conversation {
    /// The first message of the conversation: for an agent a main agent delegated to, that is its assignment.
    public var firstUserItemId: Int? {
        items.first { if case .user = $0.kind { true } else { false } }?.id
    }
}
