import Foundation

/// The notes of an area for the agents that work in it (PLAN, fase 7 task 3): every orchestrator and every session in
/// a worktree of the area gets them with `--append-system-prompt`. In *Meerdere onderdelen* the work can touch any
/// area, so it gets the notes of every area, each with its paths, and is told to follow those of each area whose
/// files it changes.
///
/// The CLI keeps the system prompt of a conversation's first request (NOTES, "Systeemprompt aanvullen"): notes
/// changed later reach new sessions, and running ones only after they compact.
public enum AreaNotes {
    /// The text for `area`; nil when nothing in it has notes.
    public static func text(for area: Area, project: Project, areas: [Area], paths: [Int64: [AreaPath]],
                            repos: [Repo]) -> String? {
        if !area.isCross {
            let notes = area.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !notes.isEmpty else { return nil }
            var head = localized("Je werkt in het onderdeel ‘\(area.name)’ van het project ‘\(project.name)’.")
            let list = pathList(paths[area.id ?? -1] ?? [], repos: repos)
            if !list.isEmpty { head += " " + localized("Paden van dit onderdeel: \(list).") }
            return head + "\n" + localized("Notities voor agents in dit onderdeel:") + "\n\n" + notes
        }
        var parts: [String] = []
        let general = area.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if !general.isEmpty {
            parts.append(localized("Voor werk dat meer onderdelen raakt:") + "\n" + general)
        }
        for other in areas where !other.isCross && other.projectId == area.projectId {
            let notes = other.notes.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !notes.isEmpty else { continue }
            let list = pathList(paths[other.id ?? -1] ?? [], repos: repos)
            let title = list.isEmpty
                ? localized("Onderdeel ‘\(other.name)’:")
                : localized("Onderdeel ‘\(other.name)’ (\(list)):")
            parts.append(title + "\n" + notes)
        }
        guard !parts.isEmpty else { return nil }
        let head = localized("Je werkt in ‘Meerdere onderdelen’ van het project ‘\(project.name)’: dit werk kan meer onderdelen raken. Volg de notities van elk onderdeel waarvan je bestanden verandert.")
        return ([head] + parts).joined(separator: "\n\n")
    }

    /// The area in one line, for the orchestrator's first message: `Users (src/users, api/users)`.
    public static func summary(of area: Area, paths: [AreaPath], repos: [Repo]) -> String {
        let list = pathList(paths, repos: repos)
        return list.isEmpty ? area.displayName : "\(area.displayName) (\(list))"
    }

    /// `src/users, api/users` in a project with one repo; `app: src/users; api: users` with more.
    static func pathList(_ paths: [AreaPath], repos: [Repo]) -> String {
        guard !paths.isEmpty else { return "" }
        if repos.count <= 1 { return paths.map(\.path).joined(separator: ", ") }
        return repos.compactMap { repo -> String? in
            let own = paths.filter { $0.repoId == repo.id }.map(\.path)
            return own.isEmpty ? nil : "\(repo.name): " + own.joined(separator: ", ")
        }.joined(separator: "; ")
    }
}

extension AppDatabase {
    /// The notes a session in this worktree gets; nil for the orchestrator's checkout or when there are none.
    public func agentNotes(for worktree: Worktree) throws -> String? {
        guard !worktree.isOrchestrator, let area = try area(of: worktree) else { return nil }
        return try agentNotes(area: area)
    }

    /// The notes the orchestrator of this goal gets.
    public func agentNotes(for goal: OrchestratorGoal) throws -> String? {
        guard let area = try area(of: goal) else { return nil }
        return try agentNotes(area: area)
    }

    public func agentNotes(area: Area) throws -> String? {
        guard let project = try project(id: area.projectId), let projectId = project.id else { return nil }
        return AreaNotes.text(for: area, project: project, areas: try areas(projectId: projectId),
                              paths: try paths(projectId: projectId), repos: try repos(projectId: projectId))
    }

    /// The goal's area in one line, e.g. `Users (src/users, api/users)`.
    public func areaSummary(for goal: OrchestratorGoal) throws -> String? {
        guard let area = try area(of: goal), let areaId = area.id else { return nil }
        return AreaNotes.summary(of: area, paths: try paths(areaId: areaId), repos: try repos(projectId: area.projectId))
    }
}
