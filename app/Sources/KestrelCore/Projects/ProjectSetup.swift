import Foundation

/// What *Nieuw project* collected (Besluiten, *Project en repo's*): name and colour, repos, and per new repo its
/// options and trust.
public struct ProjectSetup: Sendable {
    /// A repo that is not linked yet: its options as step 3 left them, and what the user approved.
    public struct NewRepo: Sendable {
        public var draft: Repo
        /// What the window showed of the repo when the user approved it; nil when they do not trust it.
        public var approved: TrustReport?

        public init(draft: Repo, approved: TrustReport?) {
            self.draft = draft
            self.approved = approved
        }
    }

    public var name: String
    public var color: ProjectColor
    /// Repos that are linked already; they move into the new project.
    public var linkedRepoIds: [Int64]
    public var newRepos: [NewRepo]

    public init(name: String, color: ProjectColor, linkedRepoIds: [Int64] = [], newRepos: [NewRepo] = []) {
        self.name = name
        self.color = color
        self.linkedRepoIds = linkedRepoIds
        self.newRepos = newRepos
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

    /// Makes the project of *Nieuw project*: moves the linked repos into it and links the new ones. A project that a
    /// repo left and that has no repos any more goes away. Throws `TrustChangedError`, and makes nothing, when a new
    /// repo is no longer as the user saw it.
    @discardableResult
    public func createProject(_ setup: ProjectSetup) throws -> Project {
        let name = setup.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw ProjectSetupError.noName }
        guard !setup.linkedRepoIds.isEmpty || !setup.newRepos.isEmpty else { throw ProjectSetupError.noRepos }
        let linked = try database.repos()
        for new in setup.newRepos {
            if let other = linked.first(where: { $0.path == new.draft.path }) { throw RepoError.alreadyLinked(other.name) }
        }
        // All of them before the project is made, so a change does not leave half a project behind.
        try requireUnchanged(setup.newRepos.compactMap { new in new.approved.map { (new.draft.name, new.draft.url, $0) } })
        let leftProjects = Set(try setup.linkedRepoIds.compactMap { try database.project(repoId: $0)?.id })

        let project = try database.createProject(name: name, color: setup.color, repoIds: setup.linkedRepoIds, now: now())
        guard let projectId = project.id else { return project }
        for new in setup.newRepos {
            try insert(new.draft, approving: new.approved, projectId: projectId)
        }

        for id in leftProjects where id != projectId {
            if try database.repos(projectId: id).isEmpty { try database.deleteProject(id: id) }
        }
        return project
    }
}
