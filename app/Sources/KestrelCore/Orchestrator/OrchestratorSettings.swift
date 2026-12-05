import Foundation
import GRDB

/// The orchestrator options of one repo (SPEC, "Orchestrator"; PLAN, besluit I).
///
/// The table also has a `numberingRule` column from `v0.5.0`. It is unused since `v0.5.1` (spec, Besluiten,
/// "Orchestrator: geen nummerafspraak") and stays because migrations only add.
public struct OrchestratorSettings: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var repoId: Int64
    /// Merge the base branch into worktrees by itself when that goes without a conflict. Off by default.
    public var autoUpdate: Bool = false
    /// The model of the orchestrator (PLAN, besluit N).
    public var orchestratorModel: ModelChoice = .sonnet

    /// The name from `v0.5.0`, when the screen was called Conflictoverzicht. It stays, so going back to an older version
    /// keeps working (migrations only add).
    public static let databaseTableName = "seinhuisSettings"

    public init(repoId: Int64, autoUpdate: Bool = false, orchestratorModel: ModelChoice = .sonnet) {
        self.repoId = repoId
        self.autoUpdate = autoUpdate
        self.orchestratorModel = orchestratorModel
    }
}
