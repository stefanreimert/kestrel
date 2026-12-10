import Foundation

/// The compact overview the orchestrator reads instead of the whole repo (SPEC, "Orchestrator"): the goal, the subtasks,
/// and per worktree the branch, its task, changed files with +/−, how far behind, conflicts and the pull request.
/// No full diffs; those it reads itself when it needs them.
extension Orchestrator {
    /// The overview for the orchestrator of a goal: its goal and subtasks, the repo's other goals, and every worktree
    /// with whose it is.
    public func digest(goalId: Int64) -> String {
        guard let goal = activeGoal(goalId) ?? (try? database.goal(id: goalId)) else { return "" }
        let repoId = goal.repoId
        let signals = signalMonitor.signals[repoId]
        var lines: [String] = []
        lines.append(localized("Doel: \(goal.title) · \(goal.status.displayName)"))
        let report = (try? database.costData()).map(CostReport.init)
        if let report {
            let status = report.budgetStatus(goal: goal)
            lines.append(localized("Budget: \(Money.format(status.spentUsd)) van \(Money.format(status.budgetUsd)) gebruikt (\(status.percent)%, geschat); jij zelf \(Money.format(report.orchestrator(goal: goal)))."))
        }
        let list = tasks(goalId: goalId)
        if !list.isEmpty {
            lines.append("")
            lines.append(localized("Deeltaken:"))
            for task in list {
                let session = task.sessionId.flatMap { sessions.session($0) }
                var line = "\(task.label). \(task.title) · \(task.displayStatus(session: session))"
                line += " · " + localized("stap \(task.step)")
                if let model = task.model { line += " · " + model.shortName }
                if let report {
                    let spent = Money.format(report.task(task))
                    line += " · " + (task.budgetUsd.map { localized("\(spent) van \(Money.format($0))") } ?? spent)
                }
                if let id = task.worktreeId { line += " · " + branch(worktreeId: id) }
                lines.append(line)
            }
        }
        let others = goals(repoId: repoId).filter { $0.id != goalId }
        if !others.isEmpty {
            lines.append("")
            lines.append(localized("Andere doelen in deze repo (elk met een eigen orchestrator):"))
            for other in others {
                var line = "- ‘\(other.title)’ · \(other.status.displayName)"
                if let area = try? database.area(of: other), !area.isCross { line += " · " + localized("onderdeel \(area.name)") }
                lines.append(line)
            }
        }
        lines.append("")
        if let signals {
            lines.append(localized("Base: \(signals.base), bekeken om \(signals.scannedAt.formatted(date: .omitted, time: .shortened))"))
        }
        let worktrees = SignalScanner.watched((try? database.worktrees(repoId: repoId)) ?? [])
        guard !worktrees.isEmpty else {
            lines.append(localized("Er zijn geen andere worktrees."))
            return lines.joined(separator: "\n")
        }
        lines.append(localized("Worktrees:"))
        for worktree in worktrees {
            guard let id = worktree.id else { continue }
            let session = sessions.sessions(worktreeId: id).last { $0.status != .done }
            var head = "- \(worktree.branch) (\(owner(of: worktree, goalId: goalId)))"
            if let session { head += ": " + localized("sessie \(session.status.displayName)") + " · \(session.title)" }
            lines.append(head)
            lines += worktreeLines(worktree, signals: signals).map { "  " + $0 }
        }
        if let overlaps = signals?.overlaps, !overlaps.isEmpty {
            lines.append(localized("Overlap:"))
            for pair in overlaps {
                let names = "\(branch(worktreeId: pair.first)) + \(branch(worktreeId: pair.second))"
                let conflict = pair.conflicts.isEmpty ? "" : " · " + localized("botst in \(pair.conflicts.joined(separator: ", "))")
                lines.append("- \(names): \(pair.files.joined(separator: ", "))\(conflict)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Whose a worktree is, seen from the orchestrator of `goalId`: its own subtask, another goal's, or the user's.
    func owner(of worktree: Worktree, goalId: Int64) -> String {
        guard let id = worktree.id, let task = task(worktreeId: id) else { return localized("van de gebruiker") }
        if task.goalId == goalId { return localized("deeltaak \(task.label)") }
        let title = activeGoal(task.goalId)?.title ?? "#\(task.goalId)"
        return localized("deeltaak \(task.label) van het doel ‘\(title)’")
    }

    /// Files, behind, conflicts and pull request of one worktree.
    func worktreeLines(_ worktree: Worktree, signals: RepoSignals?) -> [String] {
        guard let id = worktree.id else { return [] }
        var lines: [String] = []
        if let state = signals?.worktree(id) {
            if let error = state.error {
                lines.append(localized("Niet te lezen: \(error)"))
            } else if state.files.isEmpty {
                lines.append(localized("Geen wijzigingen."))
            } else {
                let files = state.files.prefix(30).map { "\($0.path) (+\($0.additions) −\($0.deletions))" }.joined(separator: ", ")
                let more = state.files.count > 30 ? " " + localized("en \(state.files.count - 30) meer") : ""
                lines.append(localized("Bestanden: \(files)\(more)"))
                if state.hasUncommittedChanges { lines.append(localized("Er is niet-gecommit werk.")) }
            }
            var position: [String] = []
            if state.behind > 0 { position.append(localized("\(state.behind) achter op \(signals?.baseName ?? "main")")) }
            if !state.baseConflicts.isEmpty {
                position.append(localized("botst met \(signals?.baseName ?? "main") in \(state.baseConflicts.joined(separator: ", "))"))
            }
            if !position.isEmpty { lines.append(position.joined(separator: "; ")) }
        }
        if let number = worktree.prNumber {
            var text = localized("Pull request #\(number)")
            if let status = pullRequests?.statuses[id] {
                text += " · \(status.info.state.rawValue.lowercased()) · \(status.summary.text)"
            }
            lines.append(text)
        }
        return lines
    }
}
