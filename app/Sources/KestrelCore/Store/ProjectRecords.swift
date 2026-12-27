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

/// One client or product, with one or more repos (spec, Besluiten, *Project en repo's*).
public struct Project: Codable, Hashable, Sendable, Identifiable, FetchableRecord, MutablePersistableRecord {
    public var id: Int64?
    public var name: String
    public var color: ProjectColor
    public var createdAt: Date
    /// Its agents start with the helper agents and hand bounded work to them (Besluiten, *Vaste hulpagents*).
    public var usesHelpers: Bool

    public static let databaseTableName = "project"

    public init(id: Int64? = nil, name: String, color: ProjectColor = .blue, createdAt: Date = Date(),
                usesHelpers: Bool = true) {
        self.id = id
        self.name = name
        self.color = color
        self.createdAt = createdAt
        self.usesHelpers = usesHelpers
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
