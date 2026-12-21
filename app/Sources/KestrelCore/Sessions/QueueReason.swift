import Foundation

/// Why Toezicht holds a queued session back near the subscription limit (Gebruik › Bij het limiet), with the
/// percentage the hold starts at.
public enum LaunchHold: Hashable, Sendable {
    /// No new agents: the 5-hour limit is nearly used up.
    case fiveHour(percent: Int)
    /// Nothing starts: the weekly limit is nearly used up.
    case week(percent: Int)
}

/// Why a session is still in the queue.
public enum QueueReason: Hashable, Sendable {
    /// The subscription limit is reached; the queue goes on at `until`.
    case limitReached(until: Date)
    case hold(LaunchHold)
    /// Every slot is taken (Instellingen, *Tegelijk*).
    case slots

    /// *Nu starten* can let it go: not at the subscription limit itself, where Claude Code would refuse the turn.
    public var canStartNow: Bool {
        if case .limitReached = self { return false }
        return true
    }

    /// It waits for the subscription limit, not for a slot: the tree marks it (Besluiten, *Wachtrij: reden en
    /// Nu starten*).
    public var isLimit: Bool { self != .slots }

    /// The second line of its row in the tree: "in de wachtrij: alle plekken bezet".
    public var treeLine: String {
        switch self {
        case .slots: localized("in de wachtrij: alle plekken bezet")
        case .hold(.fiveHour(let percent)): localized("in de wachtrij: 5-uurslimiet op \(percent)% of hoger")
        case .hold(.week(let percent)): localized("in de wachtrij: weeklimiet op \(percent)% of hoger")
        case .limitReached: localized("in de wachtrij: abonnementslimiet bereikt")
        }
    }

    /// The mark beside its name in the tree, for a limit: what holds it and what you can do.
    public var mark: AgentMark? {
        let text: String
        switch self {
        case .slots: return nil
        case .hold(.fiveHour(let percent)):
            text = localized("Toezicht start geen nieuwe agents: het 5-uurslimiet staat op \(percent)% of hoger. Met Nu starten begint hij toch.")
        case .hold(.week(let percent)):
            text = localized("Toezicht start niets: het weeklimiet staat op \(percent)% of hoger. Met Nu starten begint hij toch.")
        case .limitReached:
            text = localized("Je abonnementslimiet is bereikt. Hij start vanzelf na de reset.")
        }
        return AgentMark(kind: .limit, tone: .warn, text: text)
    }
}
