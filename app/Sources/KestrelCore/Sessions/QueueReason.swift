import Foundation

/// Why Toezicht holds a queued session back near the subscription limit (Gebruik › Bij het limiet), with the
/// percentage the hold starts at.
public enum LaunchHold: Equatable, Sendable {
    /// No new agents: the 5-hour limit is nearly used up.
    case fiveHour(percent: Int)
    /// Nothing starts: the weekly limit is nearly used up.
    case week(percent: Int)
}

/// Why a session is still in the queue.
public enum QueueReason: Equatable, Sendable {
    /// The subscription limit is reached; the queue goes on at `until`.
    case limitReached(until: Date)
    case hold(LaunchHold)
    /// Every slot is taken (Instellingen, *Tegelijk*).
    case slots
}
