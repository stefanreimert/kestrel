import Foundation

/// A subtask as the orchestrator gives it in `propose_plan` or `split_task`.
struct PlannedPart: Sendable {
    var title: String
    var prompt: String
    var step: Int
    var model: ModelChoice?
    var budgetUsd: Double?

    init?(_ item: JSONValue) {
        guard let title = item["title"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
              let prompt = item["prompt"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty
        else { return nil }
        self.title = title
        self.prompt = prompt
        step = max(1, item["step"]?.int ?? 1)
        model = item["model"]?.string.flatMap { ModelChoice(rawValue: $0.lowercased()) }
        budgetUsd = item["budget_usd"]?.double.map { max(0, $0) }
    }
}

extension PlanQuestion {
    /// From the `question` of `propose_plan`; nil without a question and two options.
    init?(_ value: JSONValue?) {
        guard let text = value?["question"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty
        else { return nil }
        let options = (value?["options"]?.array ?? []).compactMap { $0.string?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard options.count >= 2 else { return nil }
        let recommended = value?["recommended"]?.int.flatMap { options.indices.contains($0) ? $0 : nil }
        self.init(question: text, options: options, recommended: recommended)
    }
}

/// Budget and splitting (PLAN, fase 9 task 2 and 3).
extension Orchestrator {
    // MARK: request_budget

    func requestBudget(_ goal: OrchestratorGoal, amount: Double?, reason: String?) -> ToolResult {
        guard let goalId = goal.id else { return .error(localized("Dit doel bestaat niet meer.")) }
        let current = goal.budgetUsd ?? ((try? database.settings()) ?? AppSettings()).goalBudgetUsd
        guard let amount, amount > current else {
            return .error(localized("Vraag een totaal budget dat hoger is dan het huidige (\(Money.format(current)))."))
        }
        var updated = goal
        updated.budgetRequest = BudgetRequest(amountUsd: amount, reason: reason ?? "")
        save(updated)
        onAttention?(.budgetRequested(goalId: goalId, repoId: goal.repoId))
        onChange?()
        return ToolResult(localized("Je vraag om \(Money.format(amount)) staat als kaart bij de gebruiker. Sluit je beurt af; Kestrel stuurt je het besluit."))
    }

    /// *Afronden binnen …* on the *Budget* card.
    public func declineBudget(goalId: Int64) {
        guard var goal = activeGoal(goalId), goal.budgetRequest != nil else { return }
        goal.budgetRequest = nil
        save(goal)
        let budget = goal.budgetUsd ?? ((try? database.settings()) ?? AppSettings()).goalBudgetUsd
        send(OrchestratorText.budgetDeclined(budget), to: goal)
        onChange?()
    }

    // MARK: The question in the plan card

    /// The user picked an answer to the question in the plan card; the orchestrator revises the plan.
    public func answerPlanQuestion(goalId: Int64, answer: String) {
        let answer = answer.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty, var goal = activeGoal(goalId), goal.status == .awaitingApproval,
              let question = goal.planQuestion else { return }
        goal.planQuestion = nil
        goal.status = .planning
        save(goal)
        send(OrchestratorText.planAnswer(question: question.question, answer: answer), to: goal)
    }

    // MARK: split_task

    func splitTask(_ goal: OrchestratorGoal, label: String?, _ value: JSONValue?, reason: String?) -> ToolResult {
        guard let goalId = goal.id, var task = findTask(goalId, label) else { return noSuchTask(label) }
        guard task.part == nil else {
            return .error(localized("Deeltaak \(task.label) is al een deel; splits haar niet verder."))
        }
        guard task.status == .planned || task.status == .started else {
            return .error(localized("Deeltaak \(task.label) is al afgerond."))
        }
        let parts = (value?.array ?? []).compactMap(PlannedPart.init)
        guard parts.count >= 2, parts.count <= 26 else {
            return .error(localized("Geef minstens twee delen, elk met een titel en een opdracht."))
        }
        let sum = parts.compactMap(\.budgetUsd).reduce(0, +)
        if let budget = task.budgetUsd, sum > budget + 0.005 {
            return .error(localized("De delen samen (\(Money.format(sum))) kosten meer dan deeltaak \(task.label) (\(Money.format(budget))). Verdeel haar budget, of vraag meer met request_budget."))
        }
        let letters = parts.indices.map { String(UnicodeScalar(UInt8(97 + $0))) }
        var list = tasks(goalId: goalId)
        do {
            var first: OrchestratorTask
            if task.status == .planned {
                try database.delete(task)
                list.removeAll { $0.id == task.id }
                first = OrchestratorTask(goalId: goalId, number: task.number, title: parts[0].title, prompt: parts[0].prompt,
                                         step: task.step)
                first.model = parts[0].model ?? task.model
                first.budgetUsd = parts[0].budgetUsd
                first.part = letters[0]
                first.record(localized("Uit deeltaak \(task.number) gesplitst"), reason: reason)
                list.append(try database.insert(first))
            } else {
                // The running session goes on with the first part; its model stays.
                task.part = letters[0]
                task.title = parts[0].title
                task.prompt = parts[0].prompt
                task.budgetUsd = parts[0].budgetUsd ?? task.budgetUsd
                task.record(localized("Gesplitst: verder als deel \(task.label)"), reason: reason)
                saveTask(task)
                list = tasks(goalId: goalId)
                if let sessionId = task.sessionId {
                    sessions.send(UserMessage(text: localized("Je opdracht is kleiner gemaakt. Doe alleen nog dit:") + "\n\n"
                                              + "\(task.title)\n\n\(task.prompt)\n\n"
                                              + localized("De rest doet een andere sessie. Laat wat daarbij hoort liggen.")),
                                  to: sessionId)
                }
            }
            for (index, part) in parts.enumerated().dropFirst() {
                var next = OrchestratorTask(goalId: goalId, number: task.number, title: part.title, prompt: part.prompt,
                                            step: task.step)
                next.model = part.model ?? task.model
                next.budgetUsd = part.budgetUsd
                next.part = letters[index]
                next.record(localized("Uit deeltaak \(task.number) gesplitst"), reason: reason)
                list.append(try database.insert(next))
            }
        } catch {
            return .error(error.localizedDescription)
        }
        tasks[goalId] = list.sorted { ($0.number, $0.part ?? "") < ($1.number, $1.part ?? "") }
        onChange?()
        let labels = letters.map { "\(task.number)\($0)" }.joined(separator: ", ")
        return ToolResult(localized("Deeltaak \(task.number) is nu \(labels). Start de geplande delen met start_task als ze aan de beurt zijn."))
    }
}
