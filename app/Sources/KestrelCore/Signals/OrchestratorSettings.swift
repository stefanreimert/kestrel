import Foundation
import GRDB

/// The options of one repo for the checks of phase 5 (PLAN, besluit I). The table also has the unused columns
/// `numberingRule` and `orchestratorModel`; with the new schema `autoUpdate` moves to the repo (spec, *Datamodel*).
public struct OrchestratorSettings: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var repoId: Int64
    /// Merge the base branch into worktrees by itself when that goes without a conflict. Off by default.
    public var autoUpdate: Bool = false

    /// The name from `v0.5.0`, when the screen was called Conflictoverzicht. It stays, so going back to an older version
    /// keeps working (migrations only add).
    public static let databaseTableName = "seinhuisSettings"

    public init(repoId: Int64, autoUpdate: Bool = false) {
        self.repoId = repoId
        self.autoUpdate = autoUpdate
    }
}
