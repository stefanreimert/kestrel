import Foundation

/// Events in the subtasks wake the orchestrator (PLAN, fase 6 task 5): a turn ends or fails, a new conflict, red CI,
/// a merged pull request. Events close together become one message; while the subscription limit is reached they wait.
/// *Wacht op jou* is for the user and is not passed on.
extension Orchestrator {
    /// A session's status changed (`SessionManager.onStatusChanged`).
    public func sessionChanged(_ session: Session, previous: SessionStatus) {
        guard let sessionId = session.id else { return }
        // The orchestrator itself: archive him once his last turn after the goal ended is over.
        if isOrchestrator(sessionId: sessionId) {
            if goal(sessionId: sessionId) == nil, session.status == .idle || session.status == .review {
                sessions.archive(sessionId)
            }
            return
        }
        guard let task = task(sessionId: sessionId), task.status == .started else { return }
        let wasWorking = previous == .running || previous == .waiting
        switch session.status {
        case .review where wasWorking:
            queueEvent(localized("Deeltaak \(task.number) (\(branch(of: task))): de beurt is klaar en de worktree heeft wijzigingen."), goalId: task.goalId)
        case .idle where wasWorking:
            queueEvent(localized("Deeltaak \(task.number) (\(branch(of: task))): de beurt is klaar, zonder wijzigingen in de worktree."), goalId: task.goalId)
        case .failed:
            let error = session.lastError ?? localized("onbekende fout")
            queueEvent(localized("Deeltaak \(task.number) (\(branch(of: task))): de sessie staat op Fout: \(error)"), goalId: task.goalId)
        default:
            break
        }
    }

    /// A new conflict the orchestrator found (`SignalMonitor.onNewConflict`).
    public func conflict(_ key: ConflictKey, signals: RepoSignals) {
        switch key {
        case .base(let worktreeId):
            guard let task = task(worktreeId: worktreeId), task.status == .started else { return }
            let files = signals.worktree(worktreeId)?.baseConflicts.joined(separator: ", ") ?? ""
            queueEvent(localized("Deeltaak \(task.number) (\(branch(of: task))): nieuw conflict met \(signals.baseName) in \(files)."), goalId: task.goalId)
        case .pair(let first, let second):
            let files = signals.overlaps.first { $0.first == first && $0.second == second }?.conflicts.joined(separator: ", ") ?? ""
            for (id, other) in [(first, second), (second, first)] {
                guard let task = task(worktreeId: id), task.status == .started else { continue }
                // Whose the other worktree is when it is not this goal's: another goal's subtask matters for the
                // order (PLAN, besluit U).
                var otherName = branch(worktreeId: other)
                if self.task(worktreeId: other)?.goalId != task.goalId, let worktree = try? database.worktree(id: other) {
                    otherName += " (\(owner(of: worktree, goalId: task.goalId)))"
                }
                queueEvent(localized("Deeltaak \(task.number) (\(branch(of: task))): nieuw conflict met \(otherName) in \(files)."), goalId: task.goalId)
                // One line per pair is enough when both are subtasks of this goal.
                if self.task(worktreeId: other)?.goalId == task.goalId { break }
            }
        }
    }

    /// The CI of a subtask's pull request turned red.
    public func checksFailed(_ worktree: Worktree, checks: [CheckRun]) {
        guard let id = worktree.id, let task = task(worktreeId: id) else { return }
        let failed = checks.filter { $0.bucket == .fail || $0.bucket == .cancel }.map(\.name).joined(separator: ", ")
        queueEvent(localized("Deeltaak \(task.number) (\(worktree.branch)): de CI van pull request #\(worktree.prNumber ?? 0) is rood (\(failed))."), goalId: task.goalId)
    }

    /// A subtask's pull request was merged.
    public func merged(_ worktree: Worktree, info: PullRequestInfo) {
        guard let id = worktree.id else { return }
        // A finished subtask is no longer in `task(worktreeId:)` when it is done; look through all tasks.
        for (goalId, list) in tasks where activeGoal(goalId) != nil {
            guard let task = list.first(where: { $0.worktreeId == id }) else { continue }
            var copy = task
            copy.record(localized("Pull request #\(info.number) gemerged"))
            saveTask(copy)
            queueEvent(localized("Deeltaak \(task.number) (\(worktree.branch)): pull request #\(info.number) is gemerged."), goalId: goalId)
        }
    }

    // MARK: Delivering

    /// Adds a line for the orchestrator of `goalId`; after `eventDelay` without new lines they go as one message.
    func queueEvent(_ line: String, goalId: Int64) {
        guard activeGoal(goalId) != nil else { return }
        pendingEvents[goalId, default: []].append(line)
        scheduleDelivery(goalId, after: configuration.eventDelay)
    }

    private func scheduleDelivery(_ goalId: Int64, after delay: Duration) {
        deliveries[goalId]?.cancel()
        deliveries[goalId] = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.deliver(goalId)
        }
    }

    func deliver(_ goalId: Int64) {
        deliveries[goalId] = nil
        guard let goal = activeGoal(goalId), let lines = pendingEvents[goalId], !lines.isEmpty else { return }
        // Not while the limit is reached: that would only queue the orchestrator behind it.
        if let until = sessions.pausedUntil, until > Date() {
            scheduleDelivery(goalId, after: .seconds(max(1, until.timeIntervalSinceNow) + 1))
            return
        }
        pendingEvents[goalId] = nil
        send(OrchestratorText.events(lines), to: goal)
    }

    /// Delivers what is queued right away (tests).
    public func flushEvents() {
        for goalId in Array(pendingEvents.keys) { deliver(goalId) }
    }

    // MARK: Lookups

    func task(sessionId: Int64) -> OrchestratorTask? {
        for (goalId, list) in tasks where activeGoal(goalId) != nil {
            if let task = list.first(where: { $0.sessionId == sessionId }) { return task }
        }
        return nil
    }

    func branch(of task: OrchestratorTask) -> String {
        task.worktreeId.map { branch(worktreeId: $0) } ?? localized("nog geen worktree")
    }

    func branch(worktreeId: Int64) -> String {
        (try? database.worktree(id: worktreeId))?.branch ?? "#\(worktreeId)"
    }
}
