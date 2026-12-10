import Foundation

/// What Toezicht's session gets to read: it has no tools, so Kestrel writes down the state of things.
public enum SupervisorDigest {
    /// The first message of a day's session.
    public static var instructions: String {
        localized("""
            Je bent Toezicht in Kestrel, een app die Claude Code-agents in git-worktrees laat werken, per project, \
            onderdeel, doel en feature. Je doet zelf geen werk en hebt geen tools: alles wat je weet, staat in de \
            berichten. Kestrel let zelf op vastlopers, budget, overlap, volle context en stilte, en pauzeert waar \
            nodig; jij legt uit, beantwoordt vragen van de gebruiker en schrijft het dagrapport. Bedragen zijn \
            geschatte API-kosten (de gebruiker heeft een abonnement); noem ze altijd geschat. Antwoord kort en \
            concreet, zonder opsmuk, in de taal van de vraag.
            """)
    }

    public static func text(today: CostReport, all: CostReport, sessions: [Session], signals: [SignalRecord], now: Date) -> String {
        var lines: [String] = []
        lines.append(localized("Vandaag geschat \(Money.format(today.total)), waarvan Toezicht \(Money.format(today.supervisorTotal))."))
        let goals = all.data.goals.filter(\.status.isActive)
        if goals.isEmpty { lines.append(localized("Geen lopende doelen.")) }
        for goal in goals {
            guard let goalId = goal.id else { continue }
            let budget = all.budgetStatus(goal: goal)
            lines.append(localized("Doel “\(goal.title)” (\(goal.status.displayName)): \(Money.format(budget.spentUsd)) van \(Money.format(budget.budgetUsd)) (\(budget.percent)%)."))
            for task in all.data.tasks.filter({ $0.goalId == goalId }).sorted(by: { $0.label < $1.label }) {
                let session = task.sessionId.flatMap { id in sessions.first { $0.id == id } }
                var line = "  " + localized("\(task.label) · \(task.title): \(state(task, session)), \(Money.format(all.task(task)))")
                if let budget = task.budgetUsd { line += localized(" van \(Money.format(budget))") }
                if let model = task.model { line += " · " + model.shortName }
                lines.append(line)
            }
        }
        let goalWorktrees = Set(all.data.tasks.compactMap(\.worktreeId))
        let own = sessions.filter { session in
            session.status != .done && !goalWorktrees.contains(session.worktreeId)
                && !all.data.goals.contains { $0.sessionId == session.id }
        }
        if !own.isEmpty {
            lines.append(localized("Eigen features:"))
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
                lines.append("  - \(agent.name) (\(agent.context)): \(Money.format(agent.costUsd)), \(agent.models.map(\.shortName).joined(separator: " → "))")
            }
        }
        lines.append(localized("Tijd: \(now.formatted(date: .abbreviated, time: .shortened))."))
        return lines.joined(separator: "\n")
    }

    static func state(_ task: OrchestratorTask, _ session: Session?) -> String {
        guard task.status == .started, let session else { return task.displayStatus(session: nil).lowercased() }
        return stateText(session)
    }

    static func stateText(_ session: Session) -> String {
        if let pause = session.pause { return localized("gepauzeerd (\(pause.text))") }
        return session.status.displayName.lowercased()
    }
}
