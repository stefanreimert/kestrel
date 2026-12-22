import Foundation

/// *Wat er gebeurde* beside an agent: when it started and by whom, its helpers, what it
/// asks, and how it stands now. For a main agent also what went on with its agents: delegated, done, merged in and
/// cleaned up, and what Kestrel told it or wrote in its conversation. Oldest first.
public struct AgentHistory: Sendable, Equatable {
    public struct Event: Sendable, Equatable, Identifiable {
        public enum Tone: Sendable, Equatable { case plain, waiting, failed, done }

        public var at: Date
        public var text: String
        public var tone: Tone
        public var id: String { "\(at.timeIntervalSince1970)-\(text)" }
    }

    public private(set) var events: [Event]

    /// - Parameters:
    ///   - delegatedBy: the main agent's name for a delegated agent; nil when the user started it.
    ///   - agents: the agents it delegated to, removed ones included (`AppDatabase.delegatedAgents`).
    ///   - records: what happened at its worktree (`AppDatabase.agentEvents`): what Kestrel told it about its agents,
    ///     and Kestrel's own lines in its conversation.
    ///   - handover: whose move it is when it is done, for the last line.
    public init(session: Session, delegatedBy: String?, helpers: [SubagentNode], requests: [PendingRequest],
                agents: [Worktree] = [], records: [AgentEventRecord] = [], handover: Handover = .main,
                limit: Int = 8) {
        var events = [Event(at: session.startedAt,
                            text: delegatedBy.map { localized("Opdracht van \($0)") } ?? localized("Gestart door jou"),
                            tone: .plain)]
        for agent in agents {
            let name = agent.name.isEmpty ? agent.branch : agent.name
            events.append(Event(at: agent.createdAt, text: localized("Uitbesteed: \(name)"), tone: .plain))
            if let merged = agent.mergedIntoParentAt {
                events.append(Event(at: merged, text: localized("Samengevoegd en opgeruimd: \(name)"), tone: .done))
            }
        }
        // Conflicts between branches: told up to `v0.27.0`, no longer shown.
        for record in records where record.kind != .conflict {
            events.append(Event(at: record.createdAt, text: record.text, tone: record.kind == .failed ? .failed : .plain))
        }
        for helper in helpers where helper.kind == .agent && helper.parentId == nil {
            let name = helper.label
            let model = ModelChoice.versionedName(cliModel: helper.model).map { " (\($0))" } ?? ""
            let text = switch helper.status {
            case .running: localized("Hulpagent \(name)\(model) gestart")
            case .done: localized("Hulpagent \(name)\(model) klaar")
            case .failed: localized("Hulpagent \(name)\(model) mislukt")
            case .stopped: localized("Hulpagent \(name)\(model) gestopt")
            }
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
        let isHalfway = handover == .delegated && session.cutShort != nil
        switch session.status {
        case .review where isHalfway, .idle where isHalfway:
            events.append(Event(at: session.lastActivityAt, text: localized("Onderbroken, nog niet af"), tone: .plain))
        case .failed:
            let line = session.lastError?.split(whereSeparator: \.isNewline).first.map(String.init)
            events.append(Event(at: session.lastActivityAt,
                                text: line.map { localized("Fout: \($0)") } ?? localized("Gestopt met een fout"),
                                tone: .failed))
        case .review:
            let text = switch handover {
            case .main: localized("Klaar, wacht op jouw review")
            case .delegated: localized("Klaar, wacht op samenvoegen")
            case .awaitingAgents: localized("Klaar; het werk van zijn agents is nog niet samengevoegd")
            }
            events.append(Event(at: session.lastActivityAt, text: text, tone: .done))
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
