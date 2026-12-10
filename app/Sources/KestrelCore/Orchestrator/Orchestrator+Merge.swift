import Foundation

/// *Klaar om te mergen* (PLAN, fase 9 task 7): the orchestrator proposes an order when its goal is done; the user
/// lets Kestrel merge in that order, or merges on GitHub. Kestrel cleans up after each merge as the worktree asks.
extension Orchestrator {
    /// The order from `finish_goal`: the subtasks it names first, then any other subtask with a pull request.
    func mergePlan(_ goalId: Int64, _ arguments: JSONValue) -> MergePlan? {
        let list = tasks(goalId: goalId)
        var steps: [MergePlan.Step] = []
        for item in arguments["merge_order"]?.array ?? [] {
            guard let task = findTask(goalId, Self.taskLabel(item["task"])), let id = task.id,
                  !steps.contains(where: { $0.taskId == id }) else { continue }
            let note = item["note"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
            steps.append(MergePlan.Step(taskId: id, note: note?.isEmpty == true ? nil : note))
        }
        let rest = list.filter { task in
            task.worktreeId.flatMap { try? database.worktree(id: $0) }?.prNumber != nil
                && !steps.contains { $0.taskId == task.id }
        }
        steps += rest.sorted { ($0.step, $0.number, $0.part ?? "") < ($1.step, $1.number, $1.part ?? "") }
            .compactMap { $0.id.map { MergePlan.Step(taskId: $0) } }
        guard !steps.isEmpty else { return nil }
        let note = arguments["merge_note"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        return MergePlan(note: note?.isEmpty == true ? nil : note, steps: steps)
    }

    /// Merges the goal's pull requests in its order, one after the other: a squash or a merge commit, or (`github`)
    /// leaves it to the user. With `cleanUp` each worktree is removed after its merge (never with uncommitted work).
    /// A failing merge stops the rest; the plan then says why.
    public func merge(goalId: Int64, method: MergeMethod, cleanUp: Bool) async {
        guard var goal = try? database.goal(id: goalId), var plan = goal.mergePlan, plan.waitsForUser,
              let repo = try? database.repo(id: goal.repoId) else { return }
        let all = (try? database.tasks(goalId: goalId)) ?? []
        if cleanUp {
            for step in plan.steps where step.mergedAt == nil {
                guard let worktreeId = all.first(where: { $0.id == step.taskId })?.worktreeId,
                      var worktree = try? database.worktree(id: worktreeId) else { continue }
                worktree.cleanupAfterMerge = true
                try? database.update(worktree)
            }
        }
        plan.method = method
        plan.problem = nil
        guard method != .github else {
            plan.state = .byUser
            goal.mergePlan = plan
            try? database.update(goal)
            goalsToMerge = (try? database.goalsToMerge()) ?? goalsToMerge
            onChange?()
            return
        }
        guard let service = pullRequests?.service else { return }
        plan.state = .merging
        goal.mergePlan = plan
        try? database.update(goal)
        goalsToMerge = (try? database.goalsToMerge()) ?? goalsToMerge
        onChange?()
        for index in plan.steps.indices where plan.steps[index].mergedAt == nil {
            let task = all.first { $0.id == plan.steps[index].taskId }
            guard let task, let worktreeId = task.worktreeId, let worktree = try? database.worktree(id: worktreeId),
                  let number = worktree.prNumber else {
                plan.state = .stopped
                plan.problem = localized("Deeltaak \(task?.label ?? "?") heeft geen pull request.")
                break
            }
            do {
                try await service.merge(number, method: method, in: repo.url)
                plan.steps[index].mergedAt = Date()
                goal.mergePlan = plan
                try? database.update(goal)
                goalsToMerge = (try? database.goalsToMerge()) ?? goalsToMerge
                onChange?()
                // The monitor sees the merge and cleans up as the worktree asks.
                await pullRequests?.refresh(worktreeId)
            } catch {
                plan.state = .stopped
                plan.problem = localized("Pull request #\(number) (\(task.label)) is niet gemerged: \(error.localizedDescription)")
                break
            }
        }
        if plan.state == .merging { plan.state = .merged }
        goal.mergePlan = plan
        try? database.update(goal)
        goalsToMerge = (try? database.goalsToMerge()) ?? goalsToMerge
        onChange?()
    }
}
