import Foundation

/// How a context stands against the two thresholds of Toezicht's context signal (Besluiten, *Toezicht*). A window of
/// 1M never gets near 90%, because Claude Code compacts it long before (NOTES, "Context en compacteren"), so the
/// size counts by itself too.
public enum ContextSize: Sendable, Equatable {
    case normal
    /// From `SupervisionSettings.contextTokens` on: every step of the agent reads all of it again.
    case large
    /// From `SupervisionSettings.contextPercent` of the limit Claude Code compacts against.
    case nearlyFull(percent: Int)

    /// `limit` is that limit (`ContextUsage.maxTokens`); without one only the size counts.
    public init(tokens: Int, limit: Int?) {
        if let limit, limit > 0 {
            let percent = Int((Double(tokens) / Double(limit) * 100).rounded())
            if percent >= SupervisionSettings.contextPercent {
                self = .nearlyFull(percent: percent)
                return
            }
        }
        self = tokens >= SupervisionSettings.contextTokens ? .large : .normal
    }
}
