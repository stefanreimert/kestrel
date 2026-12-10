import SwiftUI
import KestrelCore

/// *Project-overzicht*: the repos with their trust, all worktrees, the areas, what can be
/// cleaned up and the finished goals.
struct ProjectOverviewView: View {
    var project: Project
    var workspace: Workspace

    @Environment(AppModel.self) private var model
    @State private var showCleanup = false
    @State private var showSettings = false

    private var projectId: Int64 { project.id ?? -1 }
    private var branch: ProjectBranch? { workspace.project(projectId) }
    private var repos: [Repo] { model.repos(projectId: projectId) }
    /// Worktrees of the project's repos (not the main checkouts or the orchestrator's), newest first.
    private var rows: [WorktreeRow] {
        repos.flatMap { model.rows[$0.id ?? -1] ?? [] }
            .filter(ProjectCleanupSheet.isListed(model))
            .sorted { ($0.worktree?.createdAt ?? .distantPast) > ($1.worktree?.createdAt ?? .distantPast) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                repoSection
                worktreeSection
                areaSection
                cleanupCard
                finishedSection
            }
            .padding(24)
            .frame(maxWidth: 920, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .sheet(isPresented: $showCleanup) { ProjectCleanupSheet(project: project, workspace: workspace) }
        .sheet(isPresented: $showSettings) { ProjectSettingsSheet(project: project) }
        .task { await model.refreshStatus() }
    }

    // MARK: Header

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Crumb(parts: [String(localized: "Projecten")])
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 3).fill(project.color.tint).frame(width: 12, height: 12)
                    Text(project.name).font(.title.weight(.semibold))
                }
                Text(summary).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Project-instellingen…") { showSettings = true }
        }
    }

    private var summary: String {
        let repoCount = repos.count
        let areaCount = branch?.areas.filter { !$0.area.isCross }.count ?? 0
        let goalCount = branch?.nodes.filter(\.isGoal).count ?? 0
        return [
            String(localized: "Project"),
            repoCount == 1 ? String(localized: "1 repo") : String(localized: "\(repoCount) repo’s"),
            areaCount == 1 ? String(localized: "1 onderdeel") : String(localized: "\(areaCount) onderdelen"),
            goalCount == 1 ? String(localized: "1 doel") : String(localized: "\(goalCount) doelen"),
        ].joined(separator: " · ")
    }

    // MARK: Repos

    private var repoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(repos.count == 1 ? "Repo" : "Repo’s").font(.headline)
                Spacer()
                Button("Repo toevoegen…", systemImage: "plus") {
                    model.linkRepoProject = projectId
                    model.showLinkRepo = true
                }
                .controlSize(.small)
            }
            if repos.isEmpty {
                Text("Dit project heeft geen repo meer. Voeg er een toe, of verwijder het project bij Project-instellingen.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(repos) { repo in repoCard(repo) }
        }
    }

    private func repoCard(_ repo: Repo) -> some View {
        let report = model.trustReports[repo.id ?? -1]
        return Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(repo.name).fontWeight(.semibold).lineLimit(1)
                    SignalChip(text: Text(repo.isTrusted ? "Vertrouwd" : "Niet vertrouwd"),
                               tint: repo.isTrusted ? .green : .signalOrange).fixedSize()
                    Spacer(minLength: 6)
                    Button("Botsingen") { model.selection = .orchestrator(repo.id ?? -1) }.controlSize(.small)
                    Button("Instellingen") { model.selection = .repo(repo.id ?? -1) }.controlSize(.small)
                }
                Text(verbatim: "\(Format.path(repo.path)) · \(repo.defaultBranch)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let report, !report.isEmpty {
                    Text("Brengt mee: \(report.summary)").font(.caption).foregroundStyle(.secondary)
                }
                if !repo.isTrusted, report?.runsCode == true {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.signalOrange)
                        Text("\(repo.name) is nog niet vertrouwd. Agents werken gewoon, maar zonder de hooks en MCP-servers van deze repo.")
                            .font(.callout).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 6)
                        Button("Bekijken") { model.selection = .repo(repo.id ?? -1) }
                        Button("Vertrouwen") { model.setTrusted(repo, true) }
                    }
                    .padding(8)
                    .background(Color.signalOrange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                }
            }
            .padding(12)
        }
    }

    // MARK: Worktrees

    private var worktreeSection: some View {
        let busy = rows.filter { row in
            row.worktree?.id.flatMap { workspace.node(worktreeId: $0) }.map { $0.state == .running || $0.state == .waiting } ?? false
        }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Worktrees").font(.headline)
                Text("\(rows.count) · \(busy) met een agent bezig").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Ophalen van GitHub…", systemImage: "arrow.down.circle") { model.openFetchFromGitHub(projectId: projectId) }
                    .controlSize(.small)
                    .help("Open pull requests en branches van origin, bijvoorbeeld van een andere Mac, als worktree in Kestrel zetten")
                    .disabled(repos.isEmpty)
            }
            if rows.isEmpty {
                Text("Nog geen worktrees.").font(.callout).foregroundStyle(.secondary)
            } else {
                Card {
                    VStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                            if index > 0 { Divider() }
                            worktreeRow(row)
                        }
                    }
                }
            }
        }
    }

    /// Line 1: branch and state; line 2: area, goal or feature, port, PR and changes.
    private func worktreeRow(_ row: WorktreeRow) -> some View {
        let worktree = row.worktree
        let node = worktree?.id.flatMap { workspace.node(worktreeId: $0) }
        var details: [String] = []
        if let node {
            if let area = workspace.area(node.areaId)?.area.displayName { details.append(area) }
            if let goalId = node.goalId, !node.isGoal, let goal = workspace.node(id: "goal-\(goalId)") {
                details.append("\(goal.title) › \(node.title)")
            } else {
                details.append(node.title)
            }
        }
        if let port = worktree?.port { details.append(":" + String(port)) }
        if let pr = worktree?.prNumber { details.append("#" + String(pr)) }
        let dirty = row.status?.isClean == false
        return Button {
            if let node { model.reveal(node) } else if let id = worktree?.id { model.selection = .worktree(id) }
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(verbatim: row.branch ?? "").font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if let node {
                        StateDot(state: node.state)
                        Text(node.state.displayName).font(.callout)
                    } else if worktree?.status == .merged {
                        Text("Gemerged").font(.callout)
                    }
                }
                HStack(spacing: 6) {
                    Text(verbatim: details.joined(separator: " · ")).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text(verbatim: changes(row)).foregroundStyle(dirty ? Color.signalOrange : Color.secondary)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func changes(_ row: WorktreeRow) -> String {
        if row.isMissing { return String(localized: "map ontbreekt") }
        guard let status = row.status else { return "—" }
        return status.isClean ? String(localized: "schoon") : String(localized: "\(status.changedFiles) niet gecommit")
    }

    // MARK: Areas

    private var areaSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Onderdelen").font(.headline)
                Spacer()
                Button("Onderdeel toevoegen…", systemImage: "plus") {
                    model.editingArea = AreaEditRequest(area: Area(projectId: projectId, name: ""))
                }
                .controlSize(.small)
            }
            Card {
                VStack(spacing: 0) {
                    ForEach(Array((branch?.areas ?? []).enumerated()), id: \.element.id) { index, area in
                        if index > 0 { Divider() }
                        areaRow(area)
                    }
                }
            }
        }
    }

    private func areaRow(_ area: AreaBranch) -> some View {
        let goals = area.nodes.filter(\.isGoal).count
        let features = area.nodes.filter { if case .feature = $0.kind { true } else { false } }.count
        let waiting = workspace.waiting(areaId: area.id).count
        var counts: [String] = []
        if goals > 0 { counts.append(goals == 1 ? String(localized: "1 doel") : String(localized: "\(goals) doelen")) }
        if features > 0 {
            counts.append(features == 1 ? String(localized: "1 eigen feature") : String(localized: "\(features) eigen features"))
        }
        let paths = area.area.isCross ? "" : area.paths.map(\.path).joined(separator: " · ")
        return Button {
            model.show(.area(area.id))
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(area.area.displayName).fontWeight(.medium).lineLimit(1)
                    Spacer(minLength: 8)
                    if waiting > 0 {
                        Text(waiting == 1 ? String(localized: "1 wacht op jou") : String(localized: "\(waiting) wachten op jou"))
                            .font(.callout).foregroundStyle(.signalOrange)
                    }
                }
                HStack(spacing: 8) {
                    Text(verbatim: paths).font(.caption.monospaced()).lineLimit(1).truncationMode(.tail)
                    Spacer(minLength: 8)
                    Text(counts.isEmpty ? String(localized: "stil") : counts.joined(separator: " · ")).font(.caption)
                }
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Cleanup

    @ViewBuilder private var cleanupCard: some View {
        let clean = ProjectCleanupSheet.cleanable(rows, workspace: workspace)
        let dirty = ProjectCleanupSheet.dirtyMerged(rows)
        if !clean.isEmpty || !dirty.isEmpty {
            Card {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Opruimen").font(.headline)
                        if !clean.isEmpty {
                            Text(clean.count == 1 ? "1 worktree is gemerged en schoon. Weggooien kan zonder iets te verliezen."
                                 : "\(clean.count) worktrees zijn gemerged en schoon. Weggooien kan zonder iets te verliezen.")
                        }
                        ForEach(dirty) { row in
                            let count = row.status?.changedFiles ?? 0
                            Text(count == 1
                                 ? "\(row.branch ?? "") heeft 1 bestand dat niet gecommit is. Die blijft staan tot jij kiest."
                                 : "\(row.branch ?? "") heeft \(count) bestanden die niet gecommit zijn. Die blijft staan tot jij kiest.")
                        }
                    }
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button(clean.isEmpty ? String(localized: "Bekijken") : String(localized: "\(clean.count) opruimen…")) {
                        showCleanup = true
                    }
                }
                .padding(12)
            }
        }
    }

    // MARK: Finished goals

    @ViewBuilder private var finishedSection: some View {
        let goals = repos.flatMap { model.orchestrator?.history(repoId: $0.id ?? -1) ?? [] }
            .sorted { ($0.endedAt ?? $0.createdAt) > ($1.endedAt ?? $1.createdAt) }
        if !goals.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Afgeronde doelen").font(.headline)
                ForEach(goals.prefix(12)) { goal in
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: goal.status == .done ? "checkmark" : "stop.circle")
                            .foregroundStyle(goal.status == .done ? Color.signalGreen : Color.secondary)
                        Text(goal.title).lineLimit(1)
                        Text((goal.endedAt ?? goal.createdAt).formatted(date: .abbreviated, time: .omitted))
                            .font(.caption).foregroundStyle(.secondary)
                        if let id = model.areaId(of: goal), let area = model.area(id: id), !area.isCross {
                            Text(area.displayName).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .help(goal.summary ?? "")
                }
            }
        }
    }
}

/// *Opruimen*: merged work that still has a worktree. Clean ones go in one go; one with
/// uncommitted changes stays until the user chooses: look at it, stash the changes, or throw them away after a
/// confirmation. Kestrel never removes such a worktree by itself.
struct ProjectCleanupSheet: View {
    var project: Project
    var workspace: Workspace

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String> = []
    @State private var files: [String: [String]] = [:]
    @State private var discard: WorktreeRow?
    @State private var working = false

    private var rows: [WorktreeRow] {
        model.repos(projectId: project.id ?? -1).flatMap { model.rows[$0.id ?? -1] ?? [] }
            .filter(Self.isListed(model))
    }

    /// A worktree of Kestrel (not a main checkout or the orchestrator's) that is still there; the record is read
    /// fresh, because the rows only update with the next status check.
    @MainActor static func isListed(_ model: AppModel) -> (WorktreeRow) -> Bool {
        { row in
            guard let id = row.worktree?.id, let worktree = model.worktree(id: id) else { return false }
            return !worktree.isOrchestrator && worktree.status != .removed
        }
    }

    /// Clean worktrees whose work is merged and that no session uses.
    static func cleanable(_ rows: [WorktreeRow], workspace: Workspace) -> [WorktreeRow] {
        rows.filter { row in
            guard row.canCleanUp || (row.isMissing && row.worktree?.status == .merged) else { return false }
            let state = row.worktree?.id.flatMap { workspace.node(worktreeId: $0) }?.state
            return state != .running && state != .waiting && state != .queued
        }
    }

    /// Merged worktrees with uncommitted changes.
    static func dirtyMerged(_ rows: [WorktreeRow]) -> [WorktreeRow] {
        rows.filter { $0.worktree?.status == .merged && $0.status?.isClean == false }
    }

    var body: some View {
        let clean = Self.cleanable(rows, workspace: workspace)
        let dirty = Self.dirtyMerged(rows)
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(project.name).font(.caption).foregroundStyle(.secondary)
                        Text("Worktrees opruimen").font(.title2.weight(.semibold))
                        Text("Gemerged werk dat nog een worktree heeft. Opruimen verwijdert de map en de lokale branch.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if clean.isEmpty && dirty.isEmpty {
                        Text("Er is niets op te ruimen.").font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach(clean) { row in
                        Toggle(isOn: Binding(get: { chosen.contains(row.id) },
                                             set: { if $0 { chosen.insert(row.id) } else { chosen.remove(row.id) } })) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.branch ?? "").font(.body.monospaced())
                                Text(detail(row, clean: true)).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.checkbox)
                    }
                    ForEach(dirty) { row in dirtyRow(row) }
                    Text("Een worktree met niet-gecommitte wijzigingen ruimt Kestrel nooit vanzelf op. Weggooien kan alleen hier, na bevestiging.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                if working { ProgressView().controlSize(.small) }
                Spacer()
                Button("Annuleren") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(String(localized: "\(chosen.intersection(clean.map(\.id)).count) opruimen")) {
                    let targets = clean.filter { chosen.contains($0.id) }.compactMap(\.worktree)
                    working = true
                    Task {
                        for worktree in targets { await model.remove(worktree) }
                        await model.refreshStatus()
                        working = false
                        dismiss()
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(working || chosen.intersection(clean.map(\.id)).isEmpty)
            }
            .padding(16)
        }
        .frame(width: 620, height: 540)
        .onAppear { chosen = Set(clean.map(\.id)) }
        .task(id: dirty.map(\.id)) {
            guard let git = model.git else { return }
            for row in dirty { files[row.id] = (try? await git.changedPaths(row.path)) ?? [] }
        }
        .confirmationDialog("Wijzigingen in \(discard?.branch ?? "") weggooien?", isPresented: Binding(
            get: { discard != nil }, set: { if !$0 { discard = nil } })) {
            Button("Weggooien", role: .destructive) {
                guard let worktree = discard?.worktree else { return }
                working = true
                Task {
                    await model.removeDiscardingChanges(worktree)
                    working = false
                }
            }
        } message: {
            Text("De bestanden die niet gecommit zijn gaan verloren. Dit kun je niet ongedaan maken.")
        }
    }

    private func dirtyRow(_ row: WorktreeRow) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(row.branch ?? "").font(.body.monospaced())
            Text(detail(row, clean: false)).font(.caption).foregroundStyle(.signalOrange)
            VStack(alignment: .leading, spacing: 1) {
                ForEach(files[row.id] ?? [], id: \.self) { line in
                    Text(line).font(.caption.monospaced()).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 8) {
                Button("Bekijken") {
                    if let id = row.worktree?.id {
                        if let node = workspace.node(worktreeId: id) { model.reveal(node) } else { model.selection = .worktree(id) }
                    }
                    dismiss()
                }
                Button("Stash maken en opruimen") {
                    guard let worktree = row.worktree else { return }
                    working = true
                    Task {
                        await model.stashAndRemove(worktree)
                        working = false
                    }
                }
                .help("Bewaart de wijzigingen in git stash van de repo en ruimt de worktree daarna op")
                Button("Toch weggooien…", role: .destructive) { discard = row }
            }
            .controlSize(.small)
            .disabled(working)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.signalOrange.opacity(0.07), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.signalOrange.opacity(0.3)))
    }

    /// "Dienstroosters importeren · #48 gemerged · schoon"
    private func detail(_ row: WorktreeRow, clean: Bool) -> String {
        var parts: [String] = []
        if let id = row.worktree?.id, let node = workspace.node(worktreeId: id) { parts.append(node.title) }
        if let pr = row.worktree?.prNumber { parts.append(String(localized: "#\(pr) gemerged")) } else { parts.append(String(localized: "gemerged")) }
        if row.isMissing {
            parts.append(String(localized: "map ontbreekt"))
        } else {
            let count = row.status?.changedFiles ?? 0
            parts.append(clean ? String(localized: "schoon")
                         : count == 1 ? String(localized: "1 bestand niet gecommit")
                         : String(localized: "\(count) bestanden niet gecommit"))
        }
        return parts.joined(separator: " · ")
    }
}

/// *Project-instellingen*: name and colour; a project without repos can be removed.
struct ProjectSettingsSheet: View {
    var project: Project

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color: ProjectColor = .blue
    @State private var confirmDelete = false

    private var hasRepos: Bool { !model.repos(projectId: project.id ?? -1).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Project-instellingen").font(.title2.weight(.semibold))
            FieldLabel(title: "Naam") {
                TextField("Naam", text: $name).textFieldStyle(.roundedBorder).frame(maxWidth: 320)
            }
            FieldLabel(title: "Kleur in de zijbalk") {
                Picker("Kleur", selection: $color) {
                    ForEach(ProjectColor.allCases) { choice in
                        Label { Text(choice.displayName) } icon: { Image(systemName: "circle.fill").foregroundStyle(choice.tint) }
                            .tag(choice)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 200)
            }
            if !hasRepos {
                Text("Dit project heeft geen repo meer.").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack {
                if !hasRepos {
                    Button("Project verwijderen…", role: .destructive) { confirmDelete = true }
                }
                Spacer()
                Button("Annuleren") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Bewaren") {
                    var copy = project
                    copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    copy.color = color
                    model.update(copy)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460, height: 300)
        .onAppear {
            name = project.name
            color = project.color
        }
        .confirmationDialog("\(project.name) verwijderen?", isPresented: $confirmDelete) {
            Button("Verwijderen", role: .destructive) {
                if let id = project.id { model.deleteProject(id: id) }
                dismiss()
            }
        } message: {
            Text("Zijn onderdelen en hun notities gaan verloren.")
        }
    }
}
