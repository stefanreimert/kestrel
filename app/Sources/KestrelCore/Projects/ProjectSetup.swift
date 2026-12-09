import Foundation

/// What *Nieuw project* collected in its three steps (PLAN, fase 7): name and colour, repos, areas, and per new repo
/// its options and trust.
public struct ProjectSetup: Sendable {
    /// A repo that is not linked yet: its options as step 3 left them, and whether the user trusts it.
    public struct NewRepo: Sendable {
        public var draft: Repo
        public var trusted: Bool

        public init(draft: Repo, trusted: Bool) {
            self.draft = draft
            self.trusted = trusted
        }
    }

    /// An area to make, with the folders it covers.
    public struct NewArea: Sendable {
        public var name: String
        public var folders: [AreaSuggestion.Folder]

        public init(name: String, folders: [AreaSuggestion.Folder]) {
            self.name = name
            self.folders = folders
        }
    }

    public var name: String
    public var color: ProjectColor
    /// Repos that are linked already; they move into the new project.
    public var linkedRepoIds: [Int64]
    public var newRepos: [NewRepo]
    public var areas: [NewArea]

    public init(name: String, color: ProjectColor, linkedRepoIds: [Int64] = [], newRepos: [NewRepo] = [],
                areas: [NewArea] = []) {
        self.name = name
        self.color = color
        self.linkedRepoIds = linkedRepoIds
        self.newRepos = newRepos
        self.areas = areas
    }
}

public enum ProjectSetupError: Error, LocalizedError, Equatable {
    case noName
    case noRepos

    public var errorDescription: String? {
        switch self {
        case .noName: localized("Geef het project een naam.")
        case .noRepos: localized("Kies minstens één repo voor het project.")
        }
    }
}

extension RepoService {
    /// A draft for a repo that will be linked together with `others` (*Nieuw project*): its worktree folder and port
    /// range do not clash with theirs either.
    public func draft(for inspection: RepoInspection, alongside others: [Repo]) throws -> Repo {
        var draft = try draft(for: inspection)
        let roots = Set(others.map { PathFormatting.expand($0.worktreeRoot) })
        if roots.contains(PathFormatting.expand(draft.worktreeRoot)) {
            let base = (draft.worktreeRoot as NSString).deletingLastPathComponent
            var counter = 2
            while roots.contains(PathFormatting.expand("\(base)/\(inspection.name)-\(counter)")) { counter += 1 }
            draft.worktreeRoot = "\(base)/\(inspection.name)-\(counter)"
        }
        let ports = PortAllocator.suggestRange(existing: try database.repos().map(\.portRange) + others.map(\.portRange))
        draft.portRangeStart = ports.lowerBound
        draft.portRangeEnd = ports.upperBound
        return draft
    }

    /// Makes the project of *Nieuw project*: moves the linked repos into it, links the new ones, and adds the areas
    /// with their folders (folders of repos outside the project are left out). A project that a repo left and that
    /// has nothing of the user's any more (no repos, no areas of its own, no notes) goes away.
    @discardableResult
    public func createProject(_ setup: ProjectSetup) throws -> Project {
        let name = setup.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ProjectSetupError.noName }
        guard !setup.linkedRepoIds.isEmpty || !setup.newRepos.isEmpty else { throw ProjectSetupError.noRepos }
        let linked = try database.repos()
        for new in setup.newRepos {
            if let other = linked.first(where: { $0.path == new.draft.path }) { throw RepoError.alreadyLinked(other.name) }
        }
        let leftProjects = Set(try setup.linkedRepoIds.compactMap { try database.project(repoId: $0)?.id })

        let project = try database.createProject(name: name, color: setup.color, repoIds: setup.linkedRepoIds, now: now())
        guard let projectId = project.id else { return project }
        var repoIds: [String: Int64] = [:]
        for repo in linked where setup.linkedRepoIds.contains(repo.id ?? -1) {
            repoIds[Self.key(repo.url)] = repo.id
        }
        for new in setup.newRepos {
            let repo = try link(new.draft, trusted: new.trusted, projectId: projectId)
            repoIds[Self.key(repo.url)] = repo.id
        }

        for area in setup.areas {
            let areaName = area.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !areaName.isEmpty else { continue }
            // Each new area goes at the end, so they keep the order of the setup.
            let saved = try database.insert(Area(projectId: projectId, name: areaName))
            guard let areaId = saved.id else { continue }
            var seen = Set<AreaPath>()
            let paths = area.folders.compactMap { folder in
                repoIds[Self.key(folder.repo)].map { AreaPath(areaId: areaId, repoId: $0, path: folder.path) }
            }.filter { seen.insert($0).inserted }
            try database.setPaths(paths, areaId: areaId)
        }

        for id in leftProjects where id != projectId {
            guard try database.repos(projectId: id).isEmpty else { continue }
            let areas = try database.areas(projectId: id)
            if areas.allSatisfy({ $0.isCross && $0.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                try database.deleteProject(id: id)
            }
        }
        return project
    }

    private static func key(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
}
