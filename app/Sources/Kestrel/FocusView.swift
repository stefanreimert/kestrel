import SwiftUI
import KestrelCore

/// The focus panel (PLAN fase 7): it fits what you choose. A goal shows its plan, subtasks and log;
/// an agent its conversation with diff and terminal; an area its notes and what runs there; a project its overview.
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
        case .project(let id):
            if let project = model.project(id: id) { ProjectOverviewView(project: project, workspace: workspace).id(id) } else { gone }
        case .area(let id):
            if let area = model.area(id: id) { AreaFocusView(area: area, workspace: workspace).id(id) } else { gone }
        case .goal(let id):
            GoalFocusView(goalId: id, workspace: workspace).id(id)
        case .task(let id):
            PlannedTaskView(taskId: id, workspace: workspace).id(id)
        case .repo(let id):
            if let repo = model.repo(id: id) { RepoOverviewView(repo: repo).id(id) } else { gone }
        case .orchestrator(let id):
            if let repo = model.repo(id: id) { OrchestratorView(repo: repo).id(id) } else { gone }
        case .worktree(let id):
            if let worktree = model.worktree(id: id) { WorktreeDetailView(worktree: worktree).id(id) } else { gone }
        case .session(let id):
            if let session = model.session(id: id) { SessionView(session: session).id(id) } else { gone }
        case .subagent(let sessionId, let taskId):
            SubagentFocusView(sessionId: sessionId, taskId: taskId, workspace: workspace).id("\(sessionId)-\(taskId)")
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

// MARK: - Toezicht

/// Toezicht's overview: for now what runs per project and where worktrees collide (fase 5); signals about budget
/// and agents that are stuck follow in fase 9.
struct ToezichtView: View {
    var workspace: Workspace

    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Toezicht").font(.title2.weight(.semibold))
                    Text("Toezicht doet zelf geen werk en verdeelt niets. Het kijkt over alle projecten mee: hier zie je wat er loopt, wat op je wacht en waar worktrees met elkaar botsen.")
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if workspace.projects.isEmpty {
                    ContentUnavailableView {
                        Label("Nog geen projecten", systemImage: "square.stack.3d.up")
                    } description: {
                        Text("Een project is één klant of product, met één of meer repo’s en vaste onderdelen.")
                    } actions: {
                        Button("Nieuw project…") { model.showNewProject = true }
                    }
                }
                ForEach(workspace.projects) { project in
                    projectCard(project)
                }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func projectCard(_ branch: ProjectBranch) -> some View {
        let nodes = branch.nodes
        let goals = nodes.filter(\.isGoal).count
        let busy = workspace.busyCount(nodes)
        let waiting = workspace.waiting(projectId: branch.id).count
        return Card {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3).fill(branch.project.color.tint).frame(width: 10, height: 10)
                    Button(branch.project.name) { model.show(.project(branch.id)) }
                        .buttonStyle(.link)
                        .font(.headline)
                    Spacer()
                    if waiting > 0 {
                        Button(waiting == 1 ? String(localized: "1 wacht op jou") : String(localized: "\(waiting) wachten op jou")) {
                            model.openInbox(workspace.waiting(projectId: branch.id).first?.id)
                        }
                        .controlSize(.small)
                    }
                }
                Text([goals == 1 ? String(localized: "1 doel") : String(localized: "\(goals) doelen"),
                      busy == 1 ? String(localized: "1 agent bezig") : String(localized: "\(busy) agents bezig")]
                    .joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(branch.repoIds, id: \.self) { repoId in
                    if let repo = model.repo(id: repoId) { repoSignals(repo) }
                }
            }
            .padding(12)
        }
    }

    /// "kasboek: 2 conflicten · Bekijken", from the signals of fase 5.
    @ViewBuilder private func repoSignals(_ repo: Repo) -> some View {
        let count = model.signalMonitor?.signals[repo.id ?? -1]?.attentionCount ?? 0
        HStack(spacing: 6) {
            Image(systemName: count > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle")
                .foregroundStyle(count > 0 ? Color.signalOrange : Color.secondary)
            Text(repo.name)
            Text(count == 0 ? String(localized: "geen botsingen") : count == 1 ? String(localized: "1 punt vraagt aandacht")
                 : String(localized: "\(count) punten vragen aandacht"))
                .foregroundStyle(.secondary)
            Spacer()
            Button("Botsingen en mergevolgorde") { model.selection = .orchestrator(repo.id ?? -1) }
                .controlSize(.small)
        }
        .font(.callout)
    }
}

// MARK: - Area

/// An area: its paths and notes for agents, what runs now, finished goals, and starting something new.
struct AreaFocusView: View {
    var area: Area
    var workspace: Workspace

    @Environment(AppModel.self) private var model

    private var areaId: Int64 { area.id ?? -1 }
    private var branch: AreaBranch? { workspace.area(areaId) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Crumb(parts: [model.project(id: area.projectId)?.name ?? ""])
                    HStack(alignment: .firstTextBaseline) {
                        Text(area.displayName).font(.title2.weight(.semibold))
                        Text("Onderdeel").foregroundStyle(.secondary)
                        Spacer()
                        Button("Bewerken…") { model.editingArea = AreaEditRequest(area: area) }
                    }
                    Text(intro).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                notes
                running
                history
                HStack(spacing: 10) {
                    Button {
                        model.newWork = NewWorkRequest(areaId: areaId, kind: .goal)
                    } label: {
                        Label("Nieuw doel in \(area.displayName)", systemImage: "plus")
                    }
                    .buttonStyle(.borderedProminent)
                    Button {
                        model.newWork = NewWorkRequest(areaId: areaId, kind: .feature)
                    } label: {
                        Label("Eigen feature in \(area.displayName)", systemImage: "plus")
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var intro: String {
        if area.isCross {
            return String(localized: "Doelen die meer dan één onderdeel raken komen hier, en krijgen de notities van elk onderdeel mee.")
        }
        let paths = (branch?.paths ?? []).map { path in
            let repos = workspace.project(area.projectId)?.repoIds.count ?? 0
            return repos > 1 ? "\(model.repo(id: path.repoId)?.name ?? ""): \(path.path)" : path.path
        }
        return paths.isEmpty ? String(localized: "Nog geen paden. Toezicht gebruikt de paden om botsingen tussen doelen te zien.")
            : paths.joined(separator: " · ")
    }

    private var notes: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Notities").font(.headline)
            Card {
                VStack(alignment: .leading, spacing: 6) {
                    if area.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Nog geen notities.").foregroundStyle(.secondary)
                    } else {
                        MarkdownText(text: area.notes)
                            .textSelection(.enabled)
                    }
                }
                .padding(12)
            }
            Text("Elke orchestrator en agent die hier werkt, krijgt deze notities mee.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var running: some View {
        let nodes = branch?.nodes ?? []
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Nu").font(.headline)
                Text(workspace.busyCount(nodes) == 1 ? String(localized: "1 agent bezig")
                     : String(localized: "\(workspace.busyCount(nodes)) agents bezig"))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if nodes.isEmpty {
                Text("Geen lopend werk.").foregroundStyle(.secondary)
            } else {
                Card {
                    ForEach(Array(nodes.enumerated()), id: \.element.id) { index, node in
                        if index > 0 { Divider() }
                        Button {
                            model.selection = model.selection(for: node)
                        } label: {
                            HStack(spacing: 8) {
                                StateDot(state: node.state)
                                Text(node.title).lineLimit(1)
                                Text(node.role).foregroundStyle(.secondary)
                                Spacer()
                                Text(node.state.displayName).font(.caption).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    @ViewBuilder private var history: some View {
        let goals = finishedGoals
        if !goals.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Logboek").font(.headline)
                ForEach(goals.prefix(8)) { goal in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: goal.status == .done ? "checkmark" : "stop.circle")
                            .foregroundStyle(goal.status == .done ? Color.signalGreen : Color.secondary)
                        Text(goal.title).lineLimit(1)
                        Text(verbatim: "\(goal.status.displayName.lowercased()) \((goal.endedAt ?? goal.createdAt).formatted(date: .abbreviated, time: .omitted))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .help(goal.summary ?? "")
                }
            }
        }
    }

    /// Goals of this area that are done or stopped, newest first.
    private var finishedGoals: [OrchestratorGoal] {
        guard let orchestrator = model.orchestrator else { return [] }
        let repos = workspace.project(area.projectId)?.repoIds ?? []
        return repos.flatMap { orchestrator.history(repoId: $0) }
            .filter { model.areaId(of: $0) == areaId }
            .sorted { ($0.endedAt ?? $0.createdAt) > ($1.endedAt ?? $1.createdAt) }
    }
}

// MARK: - Goal

/// A goal: where it runs, then its plan, subtasks, message cards and log (the view of fase 6).
struct GoalFocusView: View {
    var goalId: Int64
    var workspace: Workspace

    @Environment(AppModel.self) private var model

    var body: some View {
        if let goal = model.orchestrator?.goals[goalId], let repo = model.repo(id: goal.repoId) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Crumb(parts: crumb(goal))
                        Text(goal.title).font(.title2.weight(.semibold)).lineLimit(2)
                    }
                    ActiveGoalView(repo: repo, goal: goal, goalId: goalId)
                }
                .padding(24)
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let goal = (try? model.database?.goal(id: goalId)) ?? nil {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Crumb(parts: crumb(goal))
                    HStack(spacing: 8) {
                        Text(goal.title).font(.title2.weight(.semibold))
                        SignalChip(text: Text(goal.status.displayName), tint: goal.status.tint)
                    }
                    Text(goal.text).textSelection(.enabled)
                    if let summary = goal.summary, !summary.isEmpty {
                        Card { MarkdownText(text: summary).textSelection(.enabled).padding(12) }
                    }
                    if let sessionId = goal.sessionId {
                        Button("Gesprek van de orchestrator") { model.selection = .session(sessionId) }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView("Dit doel bestaat niet meer", systemImage: "questionmark.folder")
        }
    }

    private func crumb(_ goal: OrchestratorGoal) -> [String] {
        let area = model.areaId(of: goal).flatMap { model.area(id: $0) }
        return [model.project(id: area?.projectId)?.name ?? "", area?.displayName ?? ""]
    }
}

// MARK: - Planned subtask

/// A subtask in the plan that has not started: what the orchestrator will ask, and that it starts it itself.
struct PlannedTaskView: View {
    var taskId: Int64
    var workspace: Workspace

    @Environment(AppModel.self) private var model

    var body: some View {
        if let task = model.orchestrator?.tasks.values.flatMap({ $0 }).first(where: { $0.id == taskId }) {
            let goal = model.orchestrator?.goals[task.goalId]
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Crumb(parts: [goal.flatMap { model.areaId(of: $0) }.flatMap { model.area(id: $0)?.displayName } ?? "",
                                      goal?.title ?? ""])
                        HStack(spacing: 8) {
                            Text(verbatim: "\(task.number) · \(task.title)").font(.title2.weight(.semibold))
                            SignalChip(text: Text("Gepland"), tint: .gray)
                        }
                        Text("stap \(task.step)").foregroundStyle(.secondary)
                    }
                    Text("Opdracht van de orchestrator").font(.headline)
                    Card {
                        Text(task.prompt)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(12)
                    }
                    Text("De orchestrator plant dit in en start het zelf, in een eigen worktree.")
                        .font(.callout).foregroundStyle(.secondary)
                    if let goalId = goal?.id {
                        Button("Naar het doel") { model.selection = .goal(goalId) }
                    }
                }
                .padding(24)
                .frame(maxWidth: 760, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            ContentUnavailableView("Deze deeltaak bestaat niet meer", systemImage: "questionmark.folder")
        }
    }
}
