import Foundation

/// The orchestrator's tools (PLAN, fase 6 task 4). Each answers at once; slow work (a worktree, a pull request) goes
/// on afterwards and reports back as an event. Every action lands with its reason in the subtask's log. There is
/// no tool to merge or to approve.
extension Orchestrator {
    typealias ToolResult = MCPToolServer.ToolResult

    func call(_ tool: String, _ arguments: JSONValue, sessionId: Int64) async -> ToolResult {
        guard let goal = goal(sessionId: sessionId), let goalId = goal.id else {
            return .error(localized("Dit gesprek hoort niet meer bij een lopend doel."))
        }
        let reason = arguments["reason"]?.string
        switch tool {
        case "propose_plan": return proposePlan(goal, arguments)
        case "status": return ToolResult(digest(goalId: goalId))
        case "start_task": return startTask(goal, label: Self.taskLabel(arguments["task"]), reason: reason)
        case "send_to_session": return sendToSession(goal, arguments, reason: reason)
        case "update_with_main": return await updateWithMain(goalId, label: Self.taskLabel(arguments["task"]), reason: reason)
        case "read_session": return readSession(goal, arguments)
        case "finish_task":
            return finishTask(goalId, label: Self.taskLabel(arguments["task"]),
                              pullRequest: arguments["pull_request"]?.bool ?? false, reason: reason)
        case "finish_goal": return finishGoal(goal, summary: arguments["summary"]?.string ?? "", arguments)
        case "request_budget": return requestBudget(goal, amount: arguments["amount_usd"]?.double, reason: reason)
        case "split_task": return splitTask(goal, label: Self.taskLabel(arguments["task"]), arguments["parts"], reason: reason)
        default: return .error(localized("Onbekende tool: \(tool)"))
        }
    }

    // MARK: propose_plan

    func proposePlan(_ goal: OrchestratorGoal, _ arguments: JSONValue) -> ToolResult {
        guard let goalId = goal.id else { return .error(localized("Dit doel bestaat niet meer.")) }
        let proposed = (arguments["tasks"]?.array ?? []).compactMap(PlannedPart.init)
        guard !proposed.isEmpty else {
            return .error(localized("Een plan heeft minstens één deeltaak met een titel en een opdracht."))
        }
        // Started and finished subtasks stay; the ones not started yet make way for the new plan.
        var list = tasks(goalId: goalId)
        let kept = list.filter { $0.status != .planned }
        let total = kept.compactMap(\.budgetUsd).reduce(0, +) + proposed.compactMap(\.budgetUsd).reduce(0, +)
        let budget = goal.budgetUsd ?? ((try? database.settings()) ?? AppSettings()).goalBudgetUsd
        guard total <= budget + 0.005 else {
            return .error(localized("De deeltaken samen (\(Money.format(total))) kosten meer dan het budget van het doel (\(Money.format(budget))). Pas het plan aan, of vraag meer met request_budget."))
        }
        for task in list where task.status == .planned { try? database.delete(task) }
        list = kept
        var number = (list.map(\.number).max() ?? 0)
        var added: [Int] = []
        do {
            for part in proposed {
                number += 1
                var task = OrchestratorTask(goalId: goalId, number: number, title: part.title, prompt: part.prompt, step: part.step)
                task.model = part.model
                task.budgetUsd = part.budgetUsd
                task.record(localized("In het plan"))
                list.append(try database.insert(task))
                added.append(number)
            }
        } catch {
            return .error(error.localizedDescription)
        }
        tasks[goalId] = list
        var updated = goal
        updated.planSummary = arguments["summary"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.modelReason = arguments["model_reason"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.planQuestion = PlanQuestion(arguments["question"])
        updated.status = .awaitingApproval
        save(updated)
        onAttention?(.planReady(goalId: goalId, repoId: goal.repoId))
        let range = added.count == 1 ? "\(added[0])" : "\(added.first!)–\(added.last!)"
        return ToolResult(localized("Het plan staat als plankaart bij de gebruiker (deeltaken \(range)). Sluit je beurt nu af; Kestrel stuurt je het besluit."))
    }

    // MARK: start_task

    func startTask(_ goal: OrchestratorGoal, label: String?, reason: String?) -> ToolResult {
        guard goal.status == .running else {
            return .error(localized("Het plan is nog niet goedgekeurd. Wacht op het besluit van de gebruiker."))
        }
        guard let goalId = goal.id, var task = findTask(goalId, label) else { return noSuchTask(label) }
        guard task.status == .planned else {
            return .error(localized("Deeltaak \(task.label) is al gestart of afgerond."))
        }
        guard let repo = try? database.repo(id: goal.repoId) else { return .error(localized("Deze repo bestaat niet meer.")) }
        task.status = .started
        task.record(localized("Starten"), reason: reason)
        saveTask(task)
        Task { await self.launchTask(task, repo: repo) }
        return ToolResult(localized("Deeltaak \(task.label) wordt gestart: Kestrel maakt een worktree (met het setup-script) en start daar een sessie, of zet die in de wachtrij. Je krijgt bericht als de eerste beurt klaar is of als het misgaat."))
    }

    /// Worktree, setup script and session for a subtask.
    private func launchTask(_ task: OrchestratorTask, repo: Repo) async {
        guard let taskId = task.id else { return }
        busyTasks.insert(taskId)
        defer { busyTasks.remove(taskId) }
        var task = task
        do {
            let branch = try await worktrees.freeBranch(for: task.title, in: repo)
            var worktree: Worktree
            if let prepareWorktree {
                worktree = try await prepareWorktree(repo, branch)
            } else {
                worktree = try await worktrees.create(repo: repo, branch: branch).worktree
                if worktree.setupState == .pending { worktree = try await worktrees.runSetup(worktree, repo: repo) }
            }
            // In the goal's area, so the subtask's session gets the area's notes (PLAN, fase 7 task 3).
            if let areaId = activeGoal(task.goalId)?.areaId ?? (try? database.goal(id: task.goalId))?.areaId {
                worktree.areaId = areaId
                try database.update(worktree)
            }
            task = current(task)
            task.worktreeId = worktree.id
            task.record(localized("Worktree \(branch) aangemaakt"))
            saveTask(task)
            guard task.status == .started else { return }
            guard worktree.setupState != .failed else {
                task.record(localized("Setup-script mislukt; geen sessie gestart"))
                saveTask(task)
                queueEvent(localized("Deeltaak \(task.label) (\(branch)): het setup-script is mislukt, dus er is geen sessie gestart. Rond de deeltaak af of vraag de gebruiker om hulp."), goalId: task.goalId)
                return
            }
            let settings = try database.settings()
            let session = try sessions.startSession(worktreeId: worktree.id ?? -1, prompt: "\(task.title)\n\n\(task.prompt)",
                                                    model: task.model ?? settings.preferences.featureModel,
                                                    mode: settings.defaultPermissionMode)
            task = current(task)
            task.sessionId = session.id
            task.record(session.status == .queued ? localized("Sessie in de wachtrij") : localized("Sessie gestart"))
            saveTask(task)
            onChange?()
        } catch {
            task = current(task)
            task.record(localized("Starten mislukt: \(error.localizedDescription)"))
            if task.worktreeId == nil { task.status = .planned }
            saveTask(task)
            queueEvent(localized("Deeltaak \(task.label): starten is mislukt: \(error.localizedDescription)"), goalId: task.goalId)
            onChange?()
        }
    }

    // MARK: send_to_session

    func sendToSession(_ goal: OrchestratorGoal, _ arguments: JSONValue, reason: String?) -> ToolResult {
        guard let goalId = goal.id else { return .error(localized("Dit doel bestaat niet meer.")) }
        let message = arguments["message"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !message.isEmpty else { return .error(localized("Het bericht is leeg.")) }
        if let label = Self.taskLabel(arguments["task"]) {
            guard var task = findTask(goalId, label) else { return noSuchTask(label) }
            guard task.status == .started, let sessionId = task.sessionId else {
                return .error(localized("Deeltaak \(task.label) heeft (nog) geen sessie."))
            }
            sessions.send(message, to: sessionId)
            task.record(localized("Bericht gestuurd: \(SessionLog.short(message))"), reason: reason)
            saveTask(task)
            let busy = sessions.runtime(sessionId)?.isWorking ?? false
            return ToolResult(busy
                ? localized("Het bericht gaat naar deeltaak \(task.label) zodra de lopende beurt klaar is.")
                : localized("Het bericht is naar deeltaak \(task.label) gestuurd."))
        }
        guard let branch = arguments["branch"]?.string?.trimmingCharacters(in: .whitespaces), !branch.isEmpty else {
            return .error(localized("Geef task of branch op."))
        }
        guard let worktree = ((try? database.worktrees(repoId: goal.repoId)) ?? []).first(where: { $0.branch == branch }),
              let worktreeId = worktree.id else {
            return .error(localized("Er is geen worktree met branch \(branch)."))
        }
        if let task = task(worktreeId: worktreeId) {
            if task.goalId == goalId {
                return .error(localized("\(branch) is deeltaak \(task.label); gebruik task: \(task.label)."))
            }
            // Another goal's subtask: its own orchestrator steers it (PLAN, besluit U).
            let other = activeGoal(task.goalId)?.title ?? "#\(task.goalId)"
            return .error(localized("\(branch) is deeltaak \(task.label) van een ander doel (‘\(other)’); die orchestrator stuurt hem. Kies een volgorde voor je eigen deeltaken die er niet mee botst."))
        }
        let card = MessageCard(goalId: goalId, repoId: goal.repoId, worktreeId: worktreeId, branch: branch,
                               text: message, reason: reason)
        cards.append(card)
        onAttention?(.messageCard(id: card.id, repoId: goal.repoId))
        return ToolResult(localized("\(branch) is een sessie van de gebruiker: je bericht staat als kaart bij de gebruiker en gaat pas na akkoord. Je krijgt bericht over het besluit."))
    }

    // MARK: update_with_main

    func updateWithMain(_ goalId: Int64, label: String?, reason: String?) async -> ToolResult {
        guard var task = findTask(goalId, label) else { return noSuchTask(label) }
        guard task.status == .started, let worktreeId = task.worktreeId else {
            return .error(localized("Deeltaak \(task.label) heeft (nog) geen worktree."))
        }
        do {
            let result = try await signalMonitor.update(worktreeId: worktreeId)
            task.record(result.notice, reason: reason)
            saveTask(task)
            if case .conflicted = result.outcome { return .error(result.notice) }
            return ToolResult(result.notice)
        } catch UpdateRefusal.busy {
            return .error(UpdateRefusal.busy.localizedDescription)
        } catch let refusal as UpdateRefusal where refusal != .worktreeMissing {
            // A predicted conflict or uncommitted work: the session does it (*Laat Claude bijwerken*).
            do {
                try signalMonitor.askClaudeToUpdate(worktreeId: worktreeId)
                task.record(localized("Sessie gevraagd bij te werken met main"), reason: reason)
                saveTask(task)
                return ToolResult(localized("Kestrel kon niet zelf bijwerken (\(refusal.localizedDescription)) en heeft de sessie van deeltaak \(task.label) gevraagd het te doen."))
            } catch {
                return .error(error.localizedDescription)
            }
        } catch {
            return .error(error.localizedDescription)
        }
    }

    // MARK: read_session

    func readSession(_ goal: OrchestratorGoal, _ arguments: JSONValue) -> ToolResult {
        guard let goalId = goal.id else { return .error(localized("Dit doel bestaat niet meer.")) }
        var worktreeId: Int64?
        var header: String
        if let label = Self.taskLabel(arguments["task"]) {
            guard let task = findTask(goalId, label) else { return noSuchTask(label) }
            guard let id = task.worktreeId else {
                return ToolResult(localized("Deeltaak \(task.label): \(task.title) · \(task.displayStatus(session: nil)); nog geen worktree."))
            }
            worktreeId = id
            header = localized("Deeltaak \(task.label): \(task.title)")
        } else if let branch = arguments["branch"]?.string,
                  let worktree = ((try? database.worktrees(repoId: goal.repoId)) ?? []).first(where: { $0.branch == branch }) {
            worktreeId = worktree.id
            header = localized("Worktree \(branch) (\(owner(of: worktree, goalId: goalId)))")
        } else {
            return .error(localized("Geef task of branch op."))
        }
        guard let worktreeId, let worktree = try? database.worktree(id: worktreeId) else {
            return .error(localized("Deze worktree bestaat niet meer."))
        }
        var lines = [header, localized("Worktree: \(worktree.branch) (\(worktree.path))")]
        lines += worktreeLines(worktree, signals: signalMonitor.signals[goal.repoId])
        let session = sessions.sessions(worktreeId: worktreeId).last { $0.status != .done } ?? sessions.sessions(worktreeId: worktreeId).last
        guard let session, let sessionId = session.id else {
            lines.append(localized("Geen sessie."))
            return ToolResult(lines.joined(separator: "\n"))
        }
        lines.append(localized("Sessie: \(session.title) · \(session.status.displayName)"))
        if session.status == .waiting { lines.append(localized("De sessie wacht op een antwoord van de gebruiker.")) }
        sessions.prepare(sessionId)
        if let text = sessions.runtime(sessionId)?.conversation.lastAssistantText {
            let limit = 4000
            let clipped = text.count > limit ? String(text.prefix(limit)) + "…" : text
            lines.append("")
            lines.append(localized("Laatste antwoord van de sessie:"))
            lines.append(clipped)
        }
        return ToolResult(lines.joined(separator: "\n"))
    }

    // MARK: finish_task

    func finishTask(_ goalId: Int64, label: String?, pullRequest: Bool, reason: String?) -> ToolResult {
        guard var task = findTask(goalId, label) else { return noSuchTask(label) }
        guard task.status.isOpen else { return .error(localized("Deeltaak \(task.label) is al afgerond.")) }
        guard pullRequest else {
            task.status = task.status == .planned ? .stopped : .done
            task.record(localized("Afgerond zonder pull request"), reason: reason)
            saveTask(task)
            return ToolResult(localized("Deeltaak \(task.label) is afgerond."))
        }
        guard let worktreeId = task.worktreeId, let worktree = try? database.worktree(id: worktreeId),
              let sessionId = task.sessionId else {
            return .error(localized("Deeltaak \(task.label) heeft geen worktree met een sessie."))
        }
        if let number = worktree.prNumber {
            task.status = .done
            task.record(localized("Afgerond; pull request #\(number) bestond al"), reason: reason)
            saveTask(task)
            return ToolResult(localized("Deeltaak \(task.label) heeft al pull request #\(number); afgerond."))
        }
        guard pullRequests != nil else {
            return .error(localized("GitHub CLI (gh) ontbreekt, dus Kestrel kan geen pull request maken."))
        }
        guard !sessions.isWorking(worktreeId: worktreeId), sessions.runtime(sessionId)?.outbox.isEmpty ?? true else {
            return .error(localized("Er loopt nog een beurt in deeltaak \(task.label). Rond hem af als die klaar is."))
        }
        guard let taskId = task.id, !busyTasks.contains(taskId) else {
            return .error(localized("Kestrel maakt de pull request van deeltaak \(task.label) al."))
        }
        task.record(localized("Pull request maken"), reason: reason)
        saveTask(task)
        Task { await self.createPullRequest(task, worktree: worktree, sessionId: sessionId) }
        return ToolResult(localized("Kestrel vraagt de sessie van deeltaak \(task.label) om commit- en PR-tekst en maakt dan commit, push en pull request. Je krijgt bericht als die er is."))
    }

    /// The steps of fase 4 for a subtask (PLAN, besluit P): Claude proposes the texts in the session itself, then
    /// commit, push and `gh pr create`. Cleaning up after the merge as for any pull request.
    private func createPullRequest(_ task: OrchestratorTask, worktree: Worktree, sessionId: Int64) async {
        guard let taskId = task.id, let pullRequests else { return }
        busyTasks.insert(taskId)
        defer { busyTasks.remove(taskId) }
        let repo = try? database.repo(id: worktree.repoId)
        let ref = worktree.baseBranch.hasPrefix("origin/") ? String(worktree.baseBranch.dropFirst("origin/".count)) : worktree.baseBranch
        let base = ref.isEmpty ? (repo?.defaultBranch ?? "main") : ref
        var task = task
        let answer = await sessions.ask(PullRequestProposal.prompt(base: base), sessionId: sessionId, timeout: .seconds(240))
        guard let answer, let texts = PullRequestProposal.parse(answer) else {
            task = current(task)
            task.record(localized("Geen commit- en PR-tekst van de sessie"))
            saveTask(task)
            queueEvent(localized("Deeltaak \(task.label) (\(worktree.branch)): de sessie gaf geen bruikbare commit- en PR-tekst, dus er is geen pull request. Probeer finish_task later opnieuw."), goalId: task.goalId)
            return
        }
        let draft = PullRequestDraft(commitMessage: texts.commit, title: texts.title, body: texts.body, base: base)
        do {
            let info = try await pullRequests.create(draft, for: worktree, cleanupAfterMerge: true, archiveAfterMerge: true) { _, _ in }
            task = current(task)
            task.status = .done
            task.record(localized("Pull request #\(info.number) gemaakt"))
            saveTask(task)
            queueEvent(localized("Deeltaak \(task.label) (\(worktree.branch)): pull request #\(info.number) is gemaakt: \(info.url)"), goalId: task.goalId)
            onChange?()
        } catch {
            task = current(task)
            task.record(localized("Pull request mislukt: \(error.localizedDescription)"))
            saveTask(task)
            queueEvent(localized("Deeltaak \(task.label) (\(worktree.branch)): de pull request is mislukt: \(error.localizedDescription)"), goalId: task.goalId)
        }
    }

    // MARK: finish_goal

    func finishGoal(_ goal: OrchestratorGoal, summary: String, _ arguments: JSONValue = [:]) -> ToolResult {
        guard let goalId = goal.id else { return .error(localized("Dit doel bestaat niet meer.")) }
        let open = tasks(goalId: goalId).filter { $0.status == .started }
        guard open.isEmpty else {
            let numbers = open.map(\.label).joined(separator: ", ")
            return .error(localized("Deeltaken \(numbers) lopen nog. Rond ze eerst af met finish_task."))
        }
        var done = goal
        done.status = .done
        done.endedAt = Date()
        done.summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        done.mergePlan = mergePlan(goalId, arguments)
        end(done, note: localized("Doel klaar"))
        onAttention?(.goalDone(goalId: goalId, repoId: goal.repoId, summary: done.summary ?? ""))
        return ToolResult(localized("Het doel is klaar. De gebruiker krijgt je samenvatting. Sluit je beurt af."))
    }

    // MARK: Helpers

    /// "2" or "2a": the `task` argument as a number or a text.
    static func taskLabel(_ value: JSONValue?) -> String? {
        if let number = value?.int { return String(number) }
        let text = value?.string?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        return text.isEmpty ? nil : text
    }

    func findTask(_ goalId: Int64, _ label: String?) -> OrchestratorTask? {
        guard let label else { return nil }
        return tasks(goalId: goalId).first { $0.label == label }
    }

    func noSuchTask(_ label: String?) -> ToolResult {
        .error(label.map { localized("Er is geen deeltaak \($0).") } ?? localized("Geef het nummer van de deeltaak op (task)."))
    }

    /// The latest copy of a task, after other changes while a slow step ran.
    func current(_ task: OrchestratorTask) -> OrchestratorTask {
        tasks[task.goalId]?.first { $0.id == task.id } ?? task
    }
}
