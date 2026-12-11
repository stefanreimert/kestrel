import Foundation

/// *Wat er gebeurde* beside an agent without agents of its own (Wacht.html, Fout.html): when it started and by whom,
/// its helpers, what it asks, and how it stands now. Oldest first.
public struct AgentHistory: Sendable, Equatable {
    public struct Event: Sendable, Equatable, Identifiable {
        public enum Tone: Sendable, Equatable { case plain, waiting, failed, done }

        public var at: Date
        public var text: String
        public var tone: Tone
        public var id: String { "\(at.timeIntervalSince1970)-\(text)" }
    }

    public private(set) var events: [Event]

    /// `delegatedBy` is the main agent's name for a delegated agent; nil when the user started it.
    public init(session: Session, delegatedBy: String?, helpers: [SubagentNode], requests: [PendingRequest],
                limit: Int = 8) {
        var events = [Event(at: session.startedAt,
                            text: delegatedBy.map { localized("Opdracht van \($0)") } ?? localized("Gestart door jou"),
                            tone: .plain)]
        for helper in helpers where helper.kind == .agent && helper.parentId == nil {
            let name = helper.subject.isEmpty ? helper.name : helper.subject
            let model = helper.modelChoice.map { " (\($0.displayName))" } ?? ""
            let text = helper.isRunning ? localized("Hulpagent \(name)\(model) gestart")
                : localized("Hulpagent \(name)\(model) klaar")
            events.append(Event(at: helper.endedAt ?? helper.startedAt, text: text, tone: .plain))
        }
        for request in requests where request.isOpen && request.agentId == nil {
            let text: String
            switch request.kind {
            case .question:
                let count = request.request.questions.count
                text = count > 1 ? localized("Stelt \(count) vragen en wacht") : localized("Stelt een vraag en wacht")
            case .plan: text = localized("Legt een plan voor en wacht")
            case .tool: text = localized("Vraagt toestemming en wacht")
            }
            events.append(Event(at: request.createdAt, text: text, tone: .waiting))
        }
        switch session.status {
        case .failed:
            let line = session.lastError?.split(whereSeparator: \.isNewline).first.map(String.init)
            events.append(Event(at: session.lastActivityAt,
                                text: line.map { localized("Fout: \($0)") } ?? localized("Gestopt met een fout"),
                                tone: .failed))
        case .review:
            events.append(Event(at: session.lastActivityAt, text: localized("Klaar, wacht op jouw review"), tone: .done))
        case .done:
            events.append(Event(at: session.endedAt ?? session.lastActivityAt, text: localized("Gearchiveerd"), tone: .done))
        default:
            break
        }
        events.sort { $0.at < $1.at }
        // The start always stays; of the rest the latest.
        if events.count > limit { events = [events[0]] + events.suffix(limit - 1) }
        self.events = events
    }
}
