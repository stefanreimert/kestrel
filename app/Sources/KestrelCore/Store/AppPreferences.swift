import Foundation

/// What a macOS notification is about, so each kind can be switched off in Instellingen › Meldingen.
public enum NotificationKind: String, Codable, CaseIterable, Sendable, Identifiable {
    /// An approval, a question, a plan or *Ander model*.
    case waiting
    case review
    /// A session that stopped with an error, or a CI that turned red.
    case failures
    case merged
    /// The 5-hour limit at its warning level, or reached.
    case limit
    case conflict
    /// A goal's plan or message waits, it asks for more budget, or it is done.
    case goals
    /// A warning of Toezicht or an agent it paused.
    case toezicht
    case report
    /// A newer Kestrel.
    case update

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .waiting: localized("Wacht op jou")
        case .review: localized("Klaar voor review")
        case .failures: localized("Fouten en rode CI")
        case .merged: localized("Pull request gemerged")
        case .limit: localized("Abonnementslimiet")
        case .conflict: localized("Nieuw conflict tussen worktrees")
        case .goals: localized("Doelen: plan, bericht, budget, klaar")
        case .toezicht: localized("Toezicht: waarschuwingen en pauzes")
        case .report: localized("Dagrapport van Toezicht")
        case .update: localized("Nieuwe versie van Kestrel")
        }
    }
}

/// *Overstappen naar een zwaarder model* (Instellingen › Agents; decision Z).
public enum ModelEscalation: String, Codable, CaseIterable, Sendable, Identifiable {
    /// The main agent decides, unless the budget is above the warning level: then a card (fase 9).
    case agentDecides
    /// Always a card.
    case alwaysAsk

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .agentDecides: localized("Hoofdagent beslist")
        case .alwaysAsk: localized("Altijd aan jou vragen")
        }
    }
}

/// *Boom of bord bij openen*.
public enum StartLayout: String, Codable, CaseIterable, Sendable, Identifiable {
    case tree, board

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .tree: localized("Boom")
        case .board: localized("Bord")
        }
    }
}

/// *Bij afsluiten met lopende agents*.
public enum QuitChoice: String, Codable, CaseIterable, Sendable, Identifiable {
    /// A dialog when agents are at work.
    case ask
    /// Stop them with SIGINT and go on at the next start, without asking.
    case stopAndResume

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ask: localized("Vragen")
        case .stopAndResume: localized("Stoppen en later verder")
        }
    }
}

/// The settings of fase 10 (Instellingen › Algemeen, Agents, Meldingen; the first start). Stored as JSON in
/// `settings.preferences`, so later fields need no migration and an older version simply ignores them.
public struct AppPreferences: Codable, Hashable, Sendable {
    /// Standard model of an orchestrator; an area or repo can set its own.
    public var orchestratorModel: ModelChoice = .sonnet
    /// Standard model of the main agent of a feature; the orchestrator may choose another per feature.
    public var featureModel: ModelChoice = .sonnet
    public var escalation: ModelEscalation = .agentDecides
    /// *Veilige commando's vanzelf toestaan*: a Bash command SafeCommandClassifier calls safe needs no card.
    public var autoAllowSafe = true
    /// *Goedkeuren vanuit een melding*: *Toestaan* on the notification of a safe command.
    public var approveFromNotification = true
    public var startLayout: StartLayout = .tree
    /// The app keeps running in the menu bar when its window closes.
    public var stayInMenuBar = true
    public var quitWithAgents: QuitChoice = .ask
    /// Kinds of notification that are switched off.
    public var mutedNotifications: [NotificationKind] = []
    public var notificationSound = true
    /// The Claude Code version the welcome screen last saw working; nil = it was never shown. A different version
    /// shows it again (EersteStart.dc.html: "bij de eerste start en na een update van Claude Code").
    public var welcomedClaudeVersion: String?

    public init() {}

    public init(from decoder: Decoder) throws {
        // Fields added later keep their default; an unknown value too.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppPreferences()
        orchestratorModel = (try? c.decode(ModelChoice.self, forKey: .orchestratorModel)) ?? d.orchestratorModel
        featureModel = (try? c.decode(ModelChoice.self, forKey: .featureModel)) ?? d.featureModel
        escalation = (try? c.decode(ModelEscalation.self, forKey: .escalation)) ?? d.escalation
        autoAllowSafe = (try? c.decode(Bool.self, forKey: .autoAllowSafe)) ?? d.autoAllowSafe
        approveFromNotification = (try? c.decode(Bool.self, forKey: .approveFromNotification)) ?? d.approveFromNotification
        startLayout = (try? c.decode(StartLayout.self, forKey: .startLayout)) ?? d.startLayout
        stayInMenuBar = (try? c.decode(Bool.self, forKey: .stayInMenuBar)) ?? d.stayInMenuBar
        quitWithAgents = (try? c.decode(QuitChoice.self, forKey: .quitWithAgents)) ?? d.quitWithAgents
        let muted = (try? c.decode([String].self, forKey: .mutedNotifications)) ?? []
        mutedNotifications = muted.compactMap(NotificationKind.init(rawValue:))
        notificationSound = (try? c.decode(Bool.self, forKey: .notificationSound)) ?? d.notificationSound
        welcomedClaudeVersion = try? c.decodeIfPresent(String.self, forKey: .welcomedClaudeVersion)
    }

    public func notifies(_ kind: NotificationKind) -> Bool { !mutedNotifications.contains(kind) }

    public mutating func set(_ kind: NotificationKind, on: Bool) {
        mutedNotifications.removeAll { $0 == kind }
        if !on { mutedNotifications.append(kind) }
        mutedNotifications.sort { $0.rawValue < $1.rawValue }
    }

    /// Whether the welcome screen should show for `version` of Claude Code (nil: not found, so it should).
    public func needsWelcome(claudeVersion version: String?) -> Bool {
        guard let version else { return true }
        return welcomedClaudeVersion != version
    }
}
