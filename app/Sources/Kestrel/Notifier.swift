import AppKit
import KestrelCore
import UserNotifications

/// macOS notifications with action buttons (SPEC, "Meldingen"): only for requests that wait for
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
        case .loginClosed(let sessionId):
            center.removeDeliveredNotifications(withIdentifiers: ["login-\(sessionId)"])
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
            if let connection = record.connection {
                let name = Connection.displayName(connection)
                content.title = String(localized: "Projectchat \(projectName(session)) wil \(name) lezen")
                content.body = String(localized: "Je beslist in Kestrel, één keer voor dit project.")
                content.threadIdentifier = "session-\(sessionId)"
                content.userInfo = ["sessionId": sessionId, "requestId": requestId]
                content.categoryIdentifier = Category.question
                identifier = "request-\(requestId)"
                break
            }
            let request = record.request
            identifier = "request-\(requestId)"
            content.title = session.isProjectChat ? String(localized: "Projectchat \(projectName(session)) \(request.wantsTo)")
                : "\(session.title) \(request.wantsTo)"
            content.threadIdentifier = "session-\(sessionId)"
            content.userInfo = ["sessionId": sessionId, "requestId": requestId]
            switch record.kind {
            case .tool:
                let safety = model.sessions?.safety(of: record) ?? .unsafe(SafeCommandClassifier.unknown)
                content.body = model.displayPath(request.summary, sessionId: sessionId)
                if let reason = safety.reason { content.body += "\n" + String(localized: "\(reason): goedkeuren kan alleen in de app.") }
                // *Toestaan* on the notification only for safe commands (spec, Besluiten).
                content.categoryIdentifier = safety.isSafe ? Category.safeRequest : Category.request
            case .question:
                content.body = request.serverQuestion?.message ?? request.questions.map(\.question).joined(separator: "\n")
                content.categoryIdentifier = Category.question
            case .plan:
                content.body = Self.firstLine(of: request.plan ?? "")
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
        case .login(let sessionId):
            guard let session = model.session(id: sessionId), let login = session.loginRequest else { return }
            identifier = "login-\(sessionId)"
            if session.isProjectChat {
                content.title = String(localized: "Projectchat \(projectName(session)) wacht tot je inlogt")
                content.body = String(localized: "Hij heeft de koppeling \(login.displayName) nodig. Inloggen doe je in Kestrel.")
            } else {
                content.title = String(localized: "\(session.title) wacht tot je inlogt")
                content.body = String(localized: "De agent heeft de koppeling \(login.displayName) nodig. Inloggen doe je in Kestrel.")
            }
            content.threadIdentifier = "session-\(sessionId)"
            content.userInfo = ["sessionId": sessionId]
        case .requestClosed, .loginClosed:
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

    /// A worktree that now conflicts with the main branch: once per conflict (Besluiten, *Conflicten alleen met main*).
    func post(conflict worktree: WorktreeSignals, repo: Repo) {
        guard let center, allows(.conflict) else { return }
        let content = UNMutableNotificationContent()
        content.title = String(localized: "\(repo.name): nieuw conflict")
        content.body = String(localized: "\(worktree.branch) botst met \(repo.defaultBranch) in \(Self.fileList(worktree.baseConflicts)).")
        content.sound = sound
        content.categoryIdentifier = Category.plain
        content.userInfo = ["kind": "conflict"]
        center.add(UNNotificationRequest(identifier: "conflict-base-\(worktree.worktreeId)", content: content, trigger: nil))
    }

    /// A signal of Toezicht that needs you, such as a stuck agent (Besluiten, *Toezicht*).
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
        let hold = String(localized: "Bij \(model.settings.supervision.limitHoldPercent)% start Kestrel geen nieuwe agents meer.")
        let names = heaviest.isEmpty ? "" : String(localized: "Zwaarste agents: \(heaviest.joined(separator: ", ")).")
        content.body = [names, hold].filter { !$0.isEmpty }.joined(separator: " ")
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
        case .request, .login: .waiting
        case .review: .review
        case .failed: .failures
        case .limitReached: .limit
        case .paused: .toezicht
        case .requestClosed, .loginClosed: .waiting
        }
    }

    /// "a.swift, b.swift en 3 meer".
    static func fileList(_ paths: [String]) -> String {
        let names = paths.map { ($0 as NSString).lastPathComponent }
        guard names.count > 3 else { return names.joined(separator: ", ") }
        return String(localized: "\(names.prefix(2).joined(separator: ", ")) en \(names.count - 2) meer")
    }

    /// On the Dock icon: what an agent stands still for, the same number as *Voor jou*, the status line and the
    /// menu bar.
    func updateBadge() {
        let count = model?.workspace.blocking.count ?? 0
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
        await MainActor.run { self.handle(action: action, kind: kind, sessionId: sessionId, requestId: requestId) }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let sessionId = (notification.request.content.userInfo["sessionId"] as? NSNumber)?.int64Value
        let quiet = await MainActor.run { self.isLookingAt(sessionId) }
        return quiet ? [.list] : [.banner, .list, .sound]
    }

    private func handle(action: String, kind: String?, sessionId: Int64?, requestId: Int64?) {
        guard let model else { return }
        if kind == "update" {
            if action != UNNotificationDismissActionIdentifier { model.showUpdates() }
            return
        }
        // "orchestrator": a conflict notification from before the conflict screen went (v0.10).
        if kind == "toezicht" || kind == "usage" || kind == "conflict" || kind == "orchestrator" {
            if action != UNNotificationDismissActionIdentifier {
                if kind == "usage" { model.showUsage() } else { model.showToezicht() }
                open(nil)
            }
            return
        }
        switch action {
        case Action.allow:
            // Check again: only safe requests get this button, but the request may have changed since.
            guard let requestId, let record = model.sessions?.request(requestId),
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
        if let projectId = projectOfChat(sessionId) { return model?.selection == .project(projectId) }
        return model?.selectedSessionId == sessionId
    }

    /// The project whose chat this session is; nil for an agent.
    private func projectOfChat(_ sessionId: Int64) -> Int64? {
        model?.session(id: sessionId)?.projectId
    }

    private func projectName(_ session: Session) -> String {
        session.projectId.flatMap { model?.project(id: $0)?.name } ?? ""
    }

    private func open(_ sessionId: Int64?) {
        if let sessionId, let projectId = projectOfChat(sessionId) {
            model?.showProject(projectId)
        } else if let sessionId {
            model?.selection = .session(sessionId)
        }
        // Also when the window was closed and Kestrel stayed in the menu bar.
        model?.bringMainWindowForward()
    }
}
