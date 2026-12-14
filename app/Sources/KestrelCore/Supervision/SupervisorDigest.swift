import Foundation

/// What Toezicht's session gets to read: it has no tools, so Kestrel writes down the state of things.
public enum SupervisorDigest {
    /// The first message of a day's session.
    public static var instructions: String {
        localized("""
            Je bent Toezicht in Kestrel, een app die Claude Code-agents in git-worktrees laat werken, per project. \
            Je doet zelf geen werk en hebt geen tools: alles wat je weet, staat in de berichten. Kestrel let zelf \
            op vastlopers, overlap, volle context en stilte, en pauzeert waar nodig; jij legt uit, beantwoordt vragen van de gebruiker en schrijft het dagrapport. Bedragen zijn \
            geschatte API-kosten (de gebruiker heeft een abonnement); noem ze altijd geschat. Antwoord kort en \
            concreet, zonder opsmuk, in de taal van de vraag.
            """)
    }

    public static func text(today: CostReport, all: CostReport, sessions: [Session], signals: [SignalRecord], now: Date) -> String {
        var lines: [String] = []
        lines.append(localized("Vandaag geschat \(Money.format(today.total)), waarvan Toezicht \(Money.format(today.supervisorTotal))."))
        let own = sessions.filter { $0.status != .done && !$0.isProjectChat }
        if !own.isEmpty {
            lines.append(localized("Agents:"))
            for session in own {
                let cost = session.id.map(all.session) ?? 0
                lines.append("  " + localized("\(session.title): \(stateText(session)), \(Money.format(cost))"))
            }
        }
        if !signals.isEmpty {
            lines.append(localized("Open signalen:"))
            for signal in signals { lines.append("  - \(signal.title): \(signal.text)") }
        }
        let heaviest = today.heaviestAgents(limit: 3)
        if !heaviest.isEmpty {
            lines.append(localized("Zwaarste agents vandaag:"))
            for agent in heaviest {
                lines.append("  - \(agent.name) (\(agent.projectName)): \(Money.format(agent.own.cost)), \(agent.models.map(\.shortName).joined(separator: ", "))")
            }
        }
        lines.append(localized("Tijd: \(now.formatted(date: .abbreviated, time: .shortened))."))
        return lines.joined(separator: "\n")
    }

    static func stateText(_ session: Session) -> String {
        if let pause = session.pause { return localized("gepauzeerd (\(pause.text))") }
        return session.status.displayName.lowercased()
    }
}
