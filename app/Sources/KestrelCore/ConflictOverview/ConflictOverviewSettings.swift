import Foundation
import GRDB

/// The conflict overview options of one repo (SPEC, "Conflictoverzicht"; PLAN, besluit I).
///
/// The table also has a `numberingRule` column from `v0.5.0`. It is unused since `v0.5.1` (spec, Besluiten,
/// "Conflictoverzicht: geen nummerafspraak") and stays because migrations only add.
public struct ConflictOverviewSettings: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var repoId: Int64
    /// Merge the base branch into worktrees by itself when that goes without a conflict. Off by default.
    public var autoUpdate: Bool = false
    /// The model of the orchestrator (PLAN, besluit N).
    public var orchestratorModel: ModelChoice = .sonnet

    public static let databaseTableName = "seinhuisSettings"

    public init(repoId: Int64, autoUpdate: Bool = false, orchestratorModel: ModelChoice = .sonnet) {
        self.repoId = repoId
        self.autoUpdate = autoUpdate
        self.orchestratorModel = orchestratorModel
    }
}
