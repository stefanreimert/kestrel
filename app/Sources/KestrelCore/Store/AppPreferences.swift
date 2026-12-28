import Foundation

/// What a macOS notification is about, so each kind can be switched off in Instellingen › Meldingen.
public enum NotificationKind: String, Codable, CaseIterable, Sendable, Identifiable {
    /// An approval, a question or a plan.
    case waiting
    case review
    /// A session that stopped with an error, or a CI that turned red.
    case failures
    case merged
    /// The 5-hour limit at its warning level, or reached.
    case limit
    case conflict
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
        case .conflict: localized("Nieuw conflict met main")
        case .toezicht: localized("Toezicht: waarschuwingen en pauzes")
        case .report: localized("Dagrapport van Toezicht")
        case .update: localized("Nieuwe versie van Kestrel")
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

/// *Gesprek samenvatten*: how large the context of an agent or the project chat gets before Claude Code summarizes it.
/// Every step reads the whole context again, and on a 1M model Claude Code by itself waits until about 370k
/// (Besluiten, *Eerder samenvatten*).
public enum CompactPoint: String, Codable, CaseIterable, Sendable, Identifiable {
    case early
    /// Kestrel sets nothing; Claude Code's own settings apply.
    case claudeCode

    public var id: String { rawValue }

    /// For `CLAUDE_CODE_AUTO_COMPACT_WINDOW`. Claude Code summarizes 33k below it, so the name says that size
    /// (NOTES, "Eerder samenvatten").
    public var window: Int? {
        switch self {
        case .early: 200_000
        case .claudeCode: nil
        }
    }

    public var displayName: String {
        switch self {
        case .early: localized("Rond 170k tokens")
        case .claudeCode: localized("Zoals Claude Code")
        }
    }
}

/// The settings of fase 10 (Instellingen › Algemeen, Agents, Meldingen; the first start). Stored as JSON in
/// `settings.preferences`, so later fields need no migration and an older version simply ignores them.
public struct AppPreferences: Codable, Hashable, Sendable {
    /// Standard model of a new agent: Opus, like Claude Code itself (Besluiten, *Modellen per rol*). An installation
    /// that saved its preferences before `v0.13.5` keeps the Sonnet it stored.
    public var featureModel: ModelChoice = .opus
    /// Standard model of a delegated agent, when `delegate` names none: Sonnet, for well-scoped parts.
    public var delegateModel: ModelChoice = .sonnet
    /// Early, also for an installation from before this setting.
    public var compactPoint: CompactPoint = .early
    /// The app keeps running in the menu bar when its window closes.
    public var stayInMenuBar = true
    public var quitWithAgents: QuitChoice = .ask
    /// Kinds of notification that are switched off.
    public var mutedNotifications: [NotificationKind] = []
    public var notificationSound = true
    /// The Claude Code version the welcome screen last saw working; nil = it was never shown. A different version
    /// shows it again ("bij de eerste start en na een update van Claude Code").
    public var welcomedClaudeVersion: String?
    /// When the last crash was that Kestrel told you about (Besluiten, *Crashrapporten*), so it does so once.
    public var seenCrash: Date?

    public init() {}

    public init(from decoder: Decoder) throws {
        // Fields added later keep their default; an unknown value too.
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppPreferences()
        featureModel = (try? c.decode(ModelChoice.self, forKey: .featureModel)) ?? d.featureModel
        delegateModel = (try? c.decode(ModelChoice.self, forKey: .delegateModel)) ?? d.delegateModel
        compactPoint = (try? c.decode(CompactPoint.self, forKey: .compactPoint)) ?? d.compactPoint
        stayInMenuBar = (try? c.decode(Bool.self, forKey: .stayInMenuBar)) ?? d.stayInMenuBar
        quitWithAgents = (try? c.decode(QuitChoice.self, forKey: .quitWithAgents)) ?? d.quitWithAgents
        let muted = (try? c.decode([String].self, forKey: .mutedNotifications)) ?? []
        mutedNotifications = muted.compactMap(NotificationKind.init(rawValue:))
        notificationSound = (try? c.decode(Bool.self, forKey: .notificationSound)) ?? d.notificationSound
        welcomedClaudeVersion = try? c.decodeIfPresent(String.self, forKey: .welcomedClaudeVersion)
        seenCrash = try? c.decodeIfPresent(Date.self, forKey: .seenCrash)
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
