import SwiftUI
import KestrelCore

/// The focus panel: it fits what you choose. An agent shows its conversation with diff and terminal; a project its
/// overview.
/// In *Voor jou* it shows the item that waits, big.
struct FocusView: View {
    var workspace: Workspace

    @Environment(AppModel.self) private var model

    var body: some View {
        Group {
            if model.scope == .inbox {
                WaitingFocusView(workspace: workspace)
            } else {
                focus
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private var focus: some View {
        switch model.selection {
        case .toezicht, nil:
            ToezichtView(workspace: workspace)
        case .usage:
            UsageView()
        case .project(let id):
            if let project = model.project(id: id) { ProjectOverviewView(project: project, workspace: workspace).id(id) } else { gone }
        case .repo(let id):
            if let repo = model.repo(id: id) { RepoOverviewView(repo: repo).id(id) } else { gone }
        case .worktree(let id):
            if let worktree = model.worktree(id: id) { WorktreeDetailView(worktree: worktree).id(id) } else { gone }
        case .session(let id):
            if let session = model.session(id: id) { SessionView(session: session).id(id) } else { gone }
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
