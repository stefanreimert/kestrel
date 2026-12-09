import Foundation
import GRDB

/// The colour of a project in the sidebar (design *Nieuw project*: blue, green, orange, purple, grey).
public enum ProjectColor: String, Codable, CaseIterable, Sendable, Identifiable {
    case blue, green, orange, purple, gray

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .blue: localized("Blauw")
        case .green: localized("Groen")
        case .orange: localized("Oranje")
        case .purple: localized("Paars")
        case .gray: localized("Grijs")
        }
    }

    /// The colour after `count` projects, so new projects take turns.
    public static func next(after count: Int) -> ProjectColor {
        allCases[((count % allCases.count) + allCases.count) % allCases.count]
    }
}

/// One client or product, with one or more repos (SPEC, "Projecten en onderdelen").
public struct Project: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var name: String
    public var color: ProjectColor
    public var createdAt: Date

    public static let databaseTableName = "project"

    public init(id: Int64? = nil, name: String, color: ProjectColor = .blue, createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.color = color
        self.createdAt = createdAt
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }
}

/// A repo of a project. A repo belongs to one project.
public struct ProjectRepo: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var projectId: Int64
    public var repoId: Int64

    public static let databaseTableName = "projectRepo"

    public init(projectId: Int64, repoId: Int64) {
        self.projectId = projectId
        self.repoId = repoId
    }
}

/// A fixed part of a project, such as Users or Ritten, with paths and notes for agents. Every project has one
/// *Meerdere onderdelen* (`isCross`) for work that touches more than one.
public struct Area: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var projectId: Int64
    /// The name the user gave; *Meerdere onderdelen* shows `displayName` in the app's language instead.
    public var name: String
    public var isCross: Bool
    /// Notes for every orchestrator and own feature that works here.
    public var notes: String
    /// Budget for a new goal; nil = the default from Settings (phase 9).
    public var goalBudgetUsd: Double?
    /// Budget for a new own feature; nil = the default from Settings (phase 9).
    public var featureBudgetUsd: Double?
    /// Model of a new orchestrator here; nil = the repo's orchestrator model.
    public var orchestratorModel: ModelChoice?
    public var sortOrder: Int

    public static let databaseTableName = "area"
    /// The stored name of *Meerdere onderdelen*; the app shows it in its own language.
    public static let crossName = "Meerdere onderdelen"

    public init(id: Int64? = nil, projectId: Int64, name: String, isCross: Bool = false, notes: String = "",
                goalBudgetUsd: Double? = nil, featureBudgetUsd: Double? = nil, orchestratorModel: ModelChoice? = nil,
                sortOrder: Int = 0) {
        self.id = id
        self.projectId = projectId
        self.name = name
        self.isCross = isCross
        self.notes = notes
        self.goalBudgetUsd = goalBudgetUsd
        self.featureBudgetUsd = featureBudgetUsd
        self.orchestratorModel = orchestratorModel
        self.sortOrder = sortOrder
    }

    public mutating func didInsert(_ inserted: InsertionSuccess) {
        id = inserted.rowID
    }

    public var displayName: String { isCross ? localized("Meerdere onderdelen") : name }
}

/// A path of an area, in one of the project's repos, relative to the repo's root (e.g. `src/users`).
public struct AreaPath: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord {
    public var areaId: Int64
    public var repoId: Int64
    public var path: String

    public static let databaseTableName = "areaPath"

    public init(areaId: Int64, repoId: Int64, path: String) {
        self.areaId = areaId
        self.repoId = repoId
        self.path = path
    }
}
