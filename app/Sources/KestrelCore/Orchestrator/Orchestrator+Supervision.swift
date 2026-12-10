import Foundation

/// What Toezicht tells the orchestrator (PLAN, fase 9).
extension Orchestrator {
    /// *Fris beginnen* on a subtask: the task goes on in the new session.
    public func sessionReplaced(_ old: Int64, by new: Int64) {
        for (goalId, list) in tasks {
            guard var task = list.first(where: { $0.sessionId == old }) else { continue }
            task.sessionId = new
            task.record(localized("Fris begonnen in een nieuwe sessie (de vorige liep vast)"))
            saveTask(task)
            queueEvent(localized("Deeltaak \(task.label) is fris begonnen: de vorige sessie liep vast. De nieuwe sessie gaat verder met dezelfde opdracht en de wijzigingen in de worktree."), goalId: goalId)
            onChange?()
        }
    }

    /// The user gave the goal another budget.
    public func budgetChanged(goalId: Int64, to amount: Double) {
        guard var goal = activeGoal(goalId) else { return }
        let asked = goal.budgetRequest != nil
        goal.budgetUsd = amount
        goal.budgetRequest = nil
        save(goal)
        if asked {
            send(OrchestratorText.budgetGranted(amount), to: goal)
        } else {
            queueEvent(localized("De gebruiker heeft het budget van dit doel op \(Money.format(amount)) gezet (geschat)."), goalId: goalId)
        }
        onChange?()
    }

    /// A task changed outside the orchestrator, such as its budget.
    public func reloadTask(_ task: OrchestratorTask) {
        guard var list = tasks[task.goalId], let index = list.firstIndex(where: { $0.id == task.id }) else { return }
        list[index] = task
        tasks[task.goalId] = list
        onChange?()
    }
}
