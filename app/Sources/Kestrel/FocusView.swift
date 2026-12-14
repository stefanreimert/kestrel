import SwiftUI
import KestrelCore

/// The right side of the main window: it fits what you choose. An agent shows what Claude does, its changes and
/// terminal; a project its overview; the toolbar opens Toezicht and Gebruik.
struct FocusView: View {
    var workspace: Workspace

    @Environment(AppModel.self) private var model

    var body: some View {
        focus
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var focus: some View {
        switch model.selection {
        case .toezicht, nil:
            ToezichtView(workspace: workspace)
        case .usage:
            UsageView()
        case .project(let id):
            if let project = model.project(id: id) { ProjectChatView(project: project).id(id) } else { gone }
        case .projectOverview(let id):
            if let project = model.project(id: id) { ProjectOverviewView(project: project, workspace: workspace).id(id) } else { gone }
        case .repo(let id):
            if let repo = model.repo(id: id) { RepoOverviewView(repo: repo).id(id) } else { gone }
        case .worktree(let id):
            if let worktree = model.worktree(id: id) { WorktreeDetailView(worktree: worktree).id(id) } else { gone }
        case .session(let id):
            // A notification or search can point at the project chat: it shows as the chat, not as an agent.
            if let session = model.session(id: id) {
                if let projectId = session.projectId, let project = model.project(id: projectId) {
                    ProjectChatView(project: project).id(projectId)
                } else {
                    SessionView(session: session).id(id)
                }
            } else { gone }
        case .subagent(let sessionId, let taskId):
            SubagentFocusView(sessionId: sessionId, taskId: taskId, workspace: workspace).id("\(sessionId)-\(taskId)")
        case .draft(let id):
            if let draft = model.draft(id: id) { NewAgentView(draft: draft).id(id) } else { gone }
        }
    }

    private var gone: some View {
        ContentUnavailableView("Niet meer te vinden", systemImage: "questionmark.folder",
                               description: Text("Kies links iets anders."))
    }
}

/// "Bus › Users" above a focus.
struct Crumb: View {
    var parts: [String]

    var body: some View {
        Text(parts.filter { !$0.isEmpty }.joined(separator: " › "))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}
