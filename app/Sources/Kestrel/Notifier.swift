import AppKit
import KestrelCore
import UserNotifications

/// macOS notifications with action buttons (SPEC, "Meldingen"; Menubalk.html): only for requests that wait for
/// the user, review, errors and the subscription limit. *Toestaan* is only offered for safe commands
/// (SafeCommandClassifier); everything else has *Openen*.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    enum Category {
        static let safeRequest = "request-safe"
        static let request = "request"
        static let question = "question"
        static let plain = "plain"
    }

    enum Action {
        static let allow = "allow"
        static let deny = "deny"
        static let open = "open"
    }

    weak var model: AppModel?
    private var center: UNUserNotificationCenter?

    /// Notifications need a real app bundle; a bare `swift run` binary has none.
    static var available: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func start() {
        guard Self.available else { return }
        let center = UNUserNotificationCenter.current()
        self.center = center
        center.delegate = self
        // No `.foreground` on Toestaan and Weigeren: answering does not bring the app to the front.
        let allow = UNNotificationAction(identifier: Action.allow, title: String(localized: "Toestaan"), options: [])
        let deny = UNNotificationAction(identifier: Action.deny, title: String(localized: "Weigeren"), options: [.destructive])
        let open = UNNotificationAction(identifier: Action.open, title: String(localized: "Openen"), options: [.foreground])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Category.safeRequest, actions: [allow, deny, open], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.request, actions: [open, deny], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.question, actions: [open], intentIdentifiers: []),
            UNNotificationCategory(identifier: Category.plain, actions: [open], intentIdentifiers: []),
        ])
        Task {
            _ = try? await center.requestAuthorization(options: [.alert, .sound, .badge])
        }
    }

    // MARK: Posting

    func post(_ attention: Attention) {
        defer { updateBadge() }
        guard let model, let center else { return }
        switch attention {
        case .requestClosed(let requestId):
            center.removeDeliveredNotifications(withIdentifiers: ["request-\(requestId)"])
            center.removePendingNotificationRequests(withIdentifiers: ["request-\(requestId)"])
            return
        default:
            break
        }
        guard allows(Self.kind(of: attention)) else { return }
        let content = UNMutableNotificationContent()
        content.sound = sound
        content.categoryIdentifier = Category.plain
        let identifier: String
        switch attention {
        case .request(let sessionId, let requestId):
            guard let record = model.sessions?.request(requestId), let session = model.session(id: sessionId) else { return }
            let request = record.request
            identifier = "request-\(requestId)"
            content.title = "\(session.title) \(request.wantsTo)"
            content.threadIdentifier = "session-\(sessionId)"
            content.userInfo = ["sessionId": sessionId, "requestId": requestId]
            switch record.kind {
            case .tool:
                let safety = model.sessions?.safety(of: record) ?? .unsafe(SafeCommandClassifier.unknown)
                content.body = model.displayPath(request.summary, sessionId: sessionId)
                if let reason = safety.reason { content.body += "\n" + String(localized: "\(reason): goedkeuren kan alleen in de app.") }
                // *Goedkeuren vanuit een melding* (Instellingen › Agents): only safe commands, and only when it is on.
                let fromNotification = safety.isSafe && model.settings.preferences.approveFromNotification
                content.categoryIdentifier = fromNotification ? Category.safeRequest : Category.request
            case .question:
                content.body = request.questions.map(\.question).joined(separator: "\n")
                content.categoryIdentifier = Category.question
            case .plan:
                content.body = Self.firstLine(of: request.plan ?? "")
                content.categoryIdentifier = Category.question
            case .model:
                let wanted = ModelChoice(cliModel: request.input["model"]?.string)?.shortName ?? "?"
                content.title = String(localized: "\(session.title): een hulpagent wil naar \(wanted)")
                content.body = record.details ?? ""
                content.categoryIdentifier = Category.question
            }
        case .review(let sessionId):
            guard let session = model.session(id: sessionId) else { return }
            identifier = "review-\(sessionId)"
            content.title = String(localized: "\(session.title) is klaar voor review")
            content.body = model.worktree(id: session.worktreeId).map { String(localized: "Wijzigingen in \($0.branch)") } ?? ""
            content.userInfo = ["sessionId": sessionId]
        case .failed(let sessionId, let message):
            guard let session = model.session(id: sessionId) else { return }
            identifier = "failed-\(sessionId)"
            content.title = String(localized: "\(session.title) is gestopt met een fout")
            content.body = message
            content.userInfo = ["sessionId": sessionId]
        case .limitReached(let until):
            identifier = "limit"
            content.title = String(localized: "Abonnementslimiet bereikt")
            content.body = until.map {
                String(localized: "Sessies wachten tot \($0.formatted(date: .omitted, time: .shortened)). Lopende beurten maken hun werk af.")
            } ?? String(localized: "Sessies wachten. Lopende beurten maken hun werk af.")
        case .paused(let sessionId):
            guard let session = model.session(id: sessionId) else { return }
            identifier = "paused-\(sessionId)"
            content.title = String(localized: "\(session.title) is gepauzeerd")
            content.body = session.pause?.text ?? ""
            content.threadIdentifier = "session-\(sessionId)"
            content.userInfo = ["sessionId": sessionId]
        case .requestClosed:
            return
        }
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    /// A newer Kestrel: once per version, not again after a restart.
    func post(update: AvailableUpdate) {
        guard let center, allows(.update) else { return }
        let key = "notifiedUpdateCommit"
        guard UserDefaults.standard.string(forKey: key) != update.commit else { return }
        UserDefaults.standard.set(update.commit, forKey: key)
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Kestrel \(update.version.description) is beschikbaar")
        content.body = update.changes.first?.items.first ?? update.label
        content.categoryIdentifier = Category.plain
        content.userInfo = ["kind": "update"]
        center.add(UNNotificationRequest(identifier: "update", content: content, trigger: nil))
    }

    /// The CI of a pull request turned red.
    func post(checksFailed checks: [CheckRun], worktree: Worktree) {
        guard let center, let model, allows(.failures), let id = worktree.id else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "CI rood · \(worktree.branch)")
        let failed = checks.filter { $0.bucket == .fail || $0.bucket == .cancel }.map(\.name)
        content.body = (worktree.prNumber.map { "#\($0): " } ?? "") + (failed.isEmpty ? String(localized: "Een controle is mislukt.") : String(localized: "\(failed.joined(separator: ", ")) mislukt."))
        content.sound = sound
        content.categoryIdentifier = Category.plain
        if let session = model.sessions?.sessions(worktreeId: id).last?.id { content.userInfo = ["sessionId": session] }
        center.add(UNNotificationRequest(identifier: "ci-\(id)", content: content, trigger: nil))
    }

    /// A pull request was merged, with what was cleaned up.
    func post(merged info: PullRequestInfo, worktree: Worktree, note: String?, sessionId: Int64?) {
        guard let center, allows(.merged) else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Pull request #\(info.number) gemerged")
        content.body = [worktree.branch, note].compactMap { $0 }.joined(separator: " · ")
        content.categoryIdentifier = Category.plain
        if let sessionId { content.userInfo = ["sessionId": sessionId] }
        center.add(UNNotificationRequest(identifier: "merged-\(info.number)-\(worktree.id ?? 0)", content: content, trigger: nil))
    }

    /// A new conflict the orchestrator screen shows: once per conflict (PLAN, besluit H).
    func post(conflict key: ConflictKey, repo: Repo, signals: RepoSignals) {
        guard let center, allows(.conflict), let repoId = repo.id else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(repo.name): nieuw conflict")
        let identifier: String
        switch key {
        case .base(let id):
            let branch = signals.worktree(id)?.branch ?? "?"
            let files = Self.fileList(signals.worktree(id)?.baseConflicts ?? [])
            content.body = String(localized: "\(branch) botst met \(signals.base) in \(files).")
            identifier = "conflict-base-\(id)"
        case .pair(let a, let b):
            let first = signals.worktree(a)?.branch ?? "?"
            let second = signals.worktree(b)?.branch ?? "?"
            let files = Self.fileList(signals.overlaps.first { $0.first == a && $0.second == b }?.conflicts ?? [])
            content.body = String(localized: "\(first) botst met \(second) in \(files).")
            identifier = "conflict-\(a)-\(b)"
        }
        content.sound = sound
        content.categoryIdentifier = Category.plain
        content.userInfo = ["kind": "orchestrator", "repoId": repoId]
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    /// The orchestrator waits for you (a plan, a message card) or finished its goal (PLAN, fase 6 task 7).
    func post(orchestrator attention: OrchestratorAttention) {
        guard let center, let model, allows(.goals) else { return }
        let content = UNMutableNotificationContent()
        content.sound = sound
        content.categoryIdentifier = Category.plain
        let identifier: String
        let repoId: Int64
        switch attention {
        case .planReady(let goalId, let id):
            repoId = id
            identifier = "goal-plan-\(goalId)"
            let count = model.orchestrator?.tasks(goalId: goalId).filter { $0.status == .planned }.count ?? 0
            content.title = String(localized: "\(model.repo(id: id)?.name ?? ""): het plan wacht op je akkoord")
            content.body = model.orchestrator?.goals[goalId].map {
                String(localized: "\($0.title) · \(count) deeltaken")
            } ?? ""
        case .messageCard(let cardId, let id):
            repoId = id
            identifier = "goal-card-\(cardId.uuidString)"
            let card = model.orchestrator?.cards.first { $0.id == cardId }
            content.title = String(localized: "De orchestrator wil \(card?.branch ?? "?") een bericht sturen")
            content.body = card.map { Self.firstLine(of: $0.text) } ?? ""
        case .goalDone(let goalId, let id, let summary):
            repoId = id
            identifier = "goal-done-\(goalId)"
            content.title = String(localized: "\(model.repo(id: id)?.name ?? ""): het doel is klaar")
            content.body = summary.isEmpty ? String(localized: "De orchestrator heeft het doel afgerond.") : Self.firstLine(of: summary)
        case .budgetRequested(let goalId, let id):
            repoId = id
            identifier = "goal-budget-\(goalId)"
            let goal = model.orchestrator?.goals[goalId]
            content.title = String(localized: "\(goal?.title ?? "") vraagt meer budget")
            content.body = goal?.budgetRequest.map {
                String(localized: "Naar \(Money.format($0.amountUsd)): \($0.reason)")
            } ?? ""
        }
        content.userInfo = ["kind": "orchestrator", "repoId": repoId]
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
    }

    /// A signal of Toezicht that needs you: a stuck agent, a budget (decision X).
    func post(signal: SignalRecord) {
        guard let center, allows(.toezicht), let id = signal.id else { return }
        let content = UNMutableNotificationContent()
        content.title = signal.title
        content.body = signal.text
        content.sound = sound
        content.categoryIdentifier = Category.plain
        content.threadIdentifier = "toezicht"
        content.userInfo = ["kind": "toezicht"]
        center.add(UNNotificationRequest(identifier: "signal-\(id)", content: content, trigger: nil))
    }

    /// Toezicht's daily report.
    func post(report: SupervisorMessage) {
        guard let center, allows(.report) else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Dagrapport van Toezicht")
        content.body = Self.firstLine(of: report.text)
        content.categoryIdentifier = Category.plain
        content.threadIdentifier = "toezicht"
        content.userInfo = ["kind": "toezicht"]
        center.add(UNNotificationRequest(identifier: "report-\(Int(report.at.timeIntervalSince1970))", content: content, trigger: nil))
    }

    /// 80% of the 5-hour limit (Gebruik › Bij het limiet): with the heaviest agents of today.
    func post(limitWarning percent: Int, heaviest: [String]) {
        guard let center, let model, allows(.limit) else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "5-uurslimiet op \(percent)%")
        let hold = model.settings.supervision.limitHoldPercent
        content.body = heaviest.isEmpty ? String(localized: "Bij \(hold)% start Kestrel geen nieuwe agents meer.")
            : String(localized: "Zwaarste agents: \(heaviest.joined(separator: ", ")). Bij \(hold)% start Kestrel geen nieuwe agents meer.")
        content.sound = sound
        content.categoryIdentifier = Category.plain
        content.userInfo = ["kind": "usage"]
        center.add(UNNotificationRequest(identifier: "limit-warning", content: content, trigger: nil))
    }

    /// Notifications are on, and this kind is not switched off (Instellingen › Meldingen).
    private func allows(_ kind: NotificationKind) -> Bool {
        guard let settings = model?.settings else { return false }
        return settings.notificationsEnabled && settings.preferences.notifies(kind)
    }

    /// *Geluid* (Instellingen › Meldingen).
    private var sound: UNNotificationSound? {
        model?.settings.preferences.notificationSound == false ? nil : .default
    }

    static func kind(of attention: Attention) -> NotificationKind {
        switch attention {
        case .request: .waiting
        case .review: .review
        case .failed: .failures
        case .limitReached: .limit
        case .paused: .toezicht
        case .requestClosed: .waiting
        }
    }

    /// "a.swift, b.swift en 3 meer".
    static func fileList(_ paths: [String]) -> String {
        let names = paths.map { ($0 as NSString).lastPathComponent }
        guard names.count > 3 else { return names.joined(separator: ", ") }
        return String(localized: "\(names.prefix(2).joined(separator: ", ")) en \(names.count - 2) meer")
    }

    /// The number of waiting requests on the Dock icon.
    func updateBadge() {
        let count = model?.sessions?.openRequests.count ?? 0
        NSApp?.dockTile.badgeLabel = count > 0 ? String(count) : nil
    }

    static func firstLine(of markdown: String) -> String {
        let line = markdown.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return line.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
    }

    // MARK: Responses

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
    ) async {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        let sessionId = (info["sessionId"] as? NSNumber)?.int64Value
        let requestId = (info["requestId"] as? NSNumber)?.int64Value
        let kind = info["kind"] as? String
        let repoId = (info["repoId"] as? NSNumber)?.int64Value
        await MainActor.run { self.handle(action: action, kind: kind, sessionId: sessionId, requestId: requestId, repoId: repoId) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let sessionId = (notification.request.content.userInfo["sessionId"] as? NSNumber)?.int64Value
        let quiet = await MainActor.run { self.isLookingAt(sessionId) }
        return quiet ? [.list] : [.banner, .list, .sound]
    }

    private func handle(action: String, kind: String?, sessionId: Int64?, requestId: Int64?, repoId: Int64? = nil) {
        guard let model else { return }
        if kind == "update" {
            if action != UNNotificationDismissActionIdentifier { model.showUpdates() }
            return
        }
        if kind == "toezicht" || kind == "usage" {
            if action != UNNotificationDismissActionIdentifier {
                model.show(kind == "usage" ? .usage : .toezicht)
                open(nil)
            }
            return
        }
        // "conflictOverview": a notification from before v0.6.0, when the screen had that name.
        if kind == "orchestrator" || kind == "conflictOverview" {
            if action != UNNotificationDismissActionIdentifier, let repoId {
                model.selection = .orchestrator(repoId)
                open(nil)
            }
            return
        }
        switch action {
        case Action.allow:
            // Check again: only safe requests get this button, but the request may have changed since.
            guard let requestId, let record = model.sessions?.request(requestId), model.settings.preferences.approveFromNotification,
                  model.sessions?.safety(of: record).isSafe == true else {
                open(sessionId)
                return
            }
            model.answer(record, .allow(), summary: String(localized: "Toegestaan vanuit een melding"))
        case Action.deny:
            guard let requestId, let record = model.sessions?.request(requestId) else { return }
            model.answer(record, .deny(message: String(localized: "De gebruiker heeft dit geweigerd.")), summary: String(localized: "Geweigerd vanuit een melding"))
        case UNNotificationDismissActionIdentifier:
            break
        default:
            open(sessionId)
        }
    }

    /// The user already sees this session: no banner.
    private func isLookingAt(_ sessionId: Int64?) -> Bool {
        guard let sessionId, NSApp.isActive, NSApp.keyWindow != nil else { return false }
        return model?.selectedSessionId == sessionId
    }

    private func open(_ sessionId: Int64?) {
        if let sessionId { model?.selection = .session(sessionId) }
        // Also when the window was closed and Kestrel stayed in the menu bar.
        model?.bringMainWindowForward()
    }
}
