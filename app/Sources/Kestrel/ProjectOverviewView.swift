import SwiftUI
import KestrelCore

/// *Project-overzicht*: the repos with their trust, all worktrees and what can be cleaned
/// up.
struct ProjectOverviewView: View {
    var project: Project
    var workspace: Workspace

    @Environment(AppModel.self) private var model
    @State private var showCleanup = false
    @State private var showSettings = false
    /// The repo of *Uit Kestrel verwijderen…*, with what that means.
    @State private var repoToRemove: (repo: Repo, check: RepoRemovalCheck)?
    /// What *Project verwijderen…* means, while its confirmation is open.
    @State private var projectRemoval: ProjectRemovalCheck?
    /// *Verwijderen…* of an agent in *Agents en worktrees*, while its confirmation is open.
    @State private var agentRemoval: AgentRemovalRequest?

    private var projectId: Int64 { project.id ?? -1 }
    private var branch: ProjectBranch? { workspace.project(projectId) }
    private var repos: [Repo] { model.repos(projectId: projectId) }
    /// Worktrees of the project's repos (not the main checkouts), newest first.
    private var rows: [WorktreeRow] {
        repos.flatMap { model.rows[$0.id ?? -1] ?? [] }
            .filter(ProjectCleanupSheet.isListed(model))
            .sorted { ($0.worktree?.createdAt ?? .distantPast) > ($1.worktree?.createdAt ?? .distantPast) }
    }

    var body: some View {
        // Wide: the project and its repos left, the table of agents and worktrees right.
        AdaptivePage(single: 920, minimums: (520, 660)) {
            header
            repoSection
            connectionSection
        } secondary: {
            worktreeSection
            cleanupCard
        }
        .sheet(isPresented: $showCleanup) { ProjectCleanupSheet(project: project, workspace: workspace) }
        .sheet(isPresented: $showSettings) { ProjectSettingsSheet(project: project) }
        .confirmationDialog(
            "\(repoToRemove?.repo.name ?? "") uit Kestrel verwijderen?",
            isPresented: Binding(get: { repoToRemove != nil }, set: { if !$0 { repoToRemove = nil } }),
            presenting: repoToRemove
        ) { target in
            Button("Verwijderen", role: .destructive) { model.removeFromKestrel(target.repo) }
            Button("Annuleren", role: .cancel) {}
        } message: { target in
            Text(target.check.confirmation(for: target.repo))
        }
        .modifier(ProjectRemovalDialog(project: project, check: $projectRemoval))
        .agentRemoval($agentRemoval)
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
            HStack(spacing: 8) {
                Button("Projectchat") { model.showProject(projectId) }
                    .disabled(repos.isEmpty)
                    .help("Vragen over de code; Claude leest, en vraagt je voor al het andere")
                Button("Repo toevoegen…") {
                    model.linkRepoProject = projectId
                    model.showLinkRepo = true
                }
                Button("Nieuwe agent") { model.newAgent(projectId: projectId) }
                    .buttonStyle(.borderedProminent)
                    .disabled(repos.isEmpty)
                Menu {
                    Button("Project-instellingen…") { showSettings = true }
                    Divider()
                    let open = model.openWorktreeCount(projectId: projectId)
                    Button("Project verwijderen…", role: .destructive) {
                        projectRemoval = model.projectRemovalCheck(project)
                    }
                    .disabled(open > 0)
                    if open > 0, let reason = RepoError.projectHasAgents(open).errorDescription {
                        Text(reason)
                    }
                } label: {
                    MoreMenuLabel()
                }
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    private var summary: String {
        let repoCount = repos.count
        let agentCount = branch?.nodes.count ?? 0
        return [
            String(localized: "Project"),
            repoCount == 1 ? String(localized: "1 repo") : String(localized: "\(repoCount) repo’s"),
            agentCount == 1 ? String(localized: "1 agent") : String(localized: "\(agentCount) agents"),
            rows.count == 1 ? String(localized: "1 worktree") : String(localized: "\(rows.count) worktrees"),
        ].joined(separator: " · ")
    }

    // MARK: Repos

    private var repoSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(repos.count == 1 ? "Repo" : "Repo’s").font(.headline)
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
                    Button("Openen") { model.selection = .repo(repo.id ?? -1) }.controlSize(.small)
                        .help("Het overzicht van \(repo.name), met zijn instellingen")
                    repoMenu(repo)
                }
                Text(verbatim: "\(Format.path(repo.path)) · \(repo.defaultBranch)")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let report, !report.isEmpty {
                    Text("Brengt mee: \(report.summary)").font(.caption).foregroundStyle(.secondary)
                }
                UntrustedRepoBar(repo: repo)
            }
            .padding(12)
        }
    }

    /// More for a repo: *Uit Kestrel verwijderen…*, off while the repo has agents with a worktree.
    private func repoMenu(_ repo: Repo) -> some View {
        let open = model.worktrees[repo.id ?? -1]?.count ?? 0
        return Menu {
            Button("Uit Kestrel verwijderen…", role: .destructive) {
                if let check = model.removalCheck(repo) { repoToRemove = (repo, check) }
            }
            .disabled(open > 0)
            if open > 0, let reason = RepoError.hasAgents(open).errorDescription {
                Text(reason)
            }
        } label: {
            MoreMenuLabel()
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .controlSize(.small)
        .help("Meer voor \(repo.name)")
    }

    // MARK: Koppelingen in de projectchat

    /// What this project's chat may read and do without a question; nothing until you allowed the first one on its card.
    @ViewBuilder private var connectionSection: some View {
        let reads = model.projectConnections.filter { $0.projectId == projectId }
        let rules = model.projectRules.filter { $0.projectId == projectId }
        if !reads.isEmpty || !rules.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Wat de projectchat zonder vragen mag").font(.headline)
                Card {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(reads) { connection in
                            allowedRow(connection.displayName, Text("lezen"), since: connection.allowedAt,
                                       help: "De projectchat vraagt het opnieuw voordat hij \(connection.displayName) leest") {
                                model.withdrawReading(connection)
                            }
                        }
                        ForEach(rules) { rule in
                            allowedRow(rule.place, rule.tool.map { Text(verbatim: $0) } ?? Text("webpagina's ophalen"), since: rule.allowedAt,
                                       help: "De projectchat vraagt het weer bij elke keer") {
                                model.withdraw(rule)
                            }
                        }
                    }
                    .padding(12)
                }
                Text("Voor al het andere op GitHub en met je koppelingen vraagt de projectchat het je per actie. De code verandert hij nooit; dat doen je agents.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func allowedRow(_ place: String, _ what: Text, since: Date, help: LocalizedStringKey,
                            withdraw: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: place).fontWeight(.semibold).lineLimit(1)
            what.lineLimit(1).truncationMode(.middle)
            Text("sinds \(since.formatted(date: .abbreviated, time: .omitted))")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 6)
            Button("Intrekken", action: withdraw)
                .controlSize(.small)
                .help(help)
        }
    }

    // MARK: Agents en worktrees

    private var worktreeSection: some View {
        let byId = Dictionary(rows.compactMap { row in row.worktree?.id.map { ($0, row) } }, uniquingKeysWith: { a, _ in a })
        let entries = WorktreeTable.order(rows.compactMap(\.worktree))
        let withAgent = rows.filter { $0.worktree?.id.flatMap { workspace.node(worktreeId: $0) } != nil }.count
        let merged = rows.filter { $0.worktree?.status == .merged }.count
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("Agents en worktrees").font(.headline)
                Text(merged == 0 ? String(localized: "\(withAgent) met een agent")
                     : String(localized: "\(withAgent) met een agent · \(merged) gemerged"))
                    .font(.callout).foregroundStyle(.secondary)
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
                    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 0) {
                        GridRow {
                            Text("Agent")
                            Text("Branch")
                            Text("Status")
                            Text("Poort")
                            Text("PR")
                            Text("Wijzigingen")
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 7)
                        ForEach(entries, id: \.worktreeId) { entry in
                            if let row = byId[entry.worktreeId] {
                                Divider().gridCellColumns(7)
                                worktreeRow(row, depth: entry.depth)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 4)
                }
                Text("Hulpagents werken in de worktree van hun agent. Agents van een agent zijn afgesplitst van zijn branch; hij voegt hun werk samen in één PR.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// One worktree: its agent (↳ under its main agent), branch, status, port, PR, changes and a menu with
    /// *Verwijderen…*. A click opens it.
    private func worktreeRow(_ row: WorktreeRow, depth: Int) -> some View {
        let worktree = row.worktree
        let node = worktree?.id.flatMap { workspace.node(worktreeId: $0) }
        let helpers = node?.sessionId.map { id in
            model.sessions?.agentTree(id).nodes.filter { $0.kind == .agent }.count ?? 0
        } ?? 0
        let dirty = row.status?.isClean == false
        return GridRow {
            HStack(spacing: 5) {
                if depth > 0 {
                    Text(verbatim: "↳").foregroundStyle(.tertiary)
                        .padding(.leading, CGFloat(depth - 1) * 12)
                }
                Button {
                    if let node { model.reveal(node) } else if let id = worktree?.id { model.selection = .worktree(id) }
                } label: {
                    Text(node?.title ?? worktree?.name ?? row.branch ?? "")
                        .fontWeight(depth == 0 ? .semibold : .regular)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .buttonStyle(.plain)
                if helpers > 0 {
                    Text(helpers == 1 ? "· 1 hulpagent" : "· \(helpers) hulpagents")
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }
            }
            .layoutPriority(1)
            Text(verbatim: row.branch ?? "")
                .font(.callout.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 5) {
                if let node {
                    StateDot(state: node.state)
                    Text(node.state.displayName)
                } else if worktree?.status == .merged {
                    Text("Gemerged").foregroundStyle(.secondary)
                } else {
                    Text(verbatim: "—").foregroundStyle(.tertiary)
                }
            }
            .fixedSize()
            Text(verbatim: worktree?.port.map { ":" + String($0) } ?? "—")
                .monospacedDigit()
                .foregroundStyle(worktree?.port == nil ? .tertiary : .secondary)
            Text(verbatim: pullRequest(worktree, node: node))
                .foregroundStyle(node?.state == .review ? Color.signalOrange : Color.secondary)
                .lineLimit(1)
            Text(verbatim: changes(row))
                .foregroundStyle(dirty ? Color.signalOrange : Color.secondary)
                .lineLimit(1)
            rowMenu(row, title: node?.title ?? worktree?.name ?? row.branch ?? "")
        }
        .font(.callout)
        .padding(.vertical, 7)
    }

    private func rowMenu(_ row: WorktreeRow, title: String) -> some View {
        Menu {
            if let worktree = row.worktree, let id = worktree.id {
                Button("Open worktree in Finder") { model.openInFinder(worktree.url) }
                    .disabled(row.isMissing)
                Divider()
                Button("Verwijderen…") { Task { agentRemoval = await model.removalRequest(worktree) } }
                    .disabled(!model.canRemoveAgent(worktreeId: id))
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Meer voor \(title)")
    }

    /// "#42 · wacht op jou", "#41 gemerged", or "—".
    private func pullRequest(_ worktree: Worktree?, node: AgentNode?) -> String {
        guard let worktree, let number = worktree.prNumber else { return "—" }
        if worktree.status == .merged { return String(localized: "#\(String(number)) gemerged") }
        if node?.state == .review || node?.state == .prOpen { return String(localized: "#\(String(number)) · wacht op jou") }
        return "#" + String(number)
    }

    private func changes(_ row: WorktreeRow) -> String {
        if row.isMissing { return String(localized: "map ontbreekt") }
        guard let status = row.status else { return "—" }
        return status.isClean ? String(localized: "schoon") : String(localized: "\(status.changedFiles) niet gecommit")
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

    /// A worktree of Kestrel (not a main checkout) that is still there; the record is read
    /// fresh, because the rows only update with the next status check.
    @MainActor static func isListed(_ model: AppModel) -> (WorktreeRow) -> Bool {
        { row in
            guard let id = row.worktree?.id, let worktree = model.worktree(id: id) else { return false }
            return worktree.status != .removed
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

/// *Project-instellingen*: name, colour and whether its agents hand bounded work to helper agents; a project without
/// repos can be removed.
struct ProjectSettingsSheet: View {
    var project: Project

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var color: ProjectColor = .blue
    @State private var usesHelpers = true
    @State private var projectRemoval: ProjectRemovalCheck?

    private var hasRepos: Bool { !model.repos(projectId: project.id ?? -1).isEmpty }
    private var openWorktrees: Int { model.openWorktreeCount(projectId: project.id ?? -1) }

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
            Toggle(isOn: $usesHelpers) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Afgebakend werk naar hulpagents")
                    Text("Agents in dit project geven zoekwerk, bouwen volgens een bestaand patroon, tests en documentatie aan een hulpagent op een lichter model. Uit: ze doen dat werk zelf. Geldt voor agents en gesprekken die hierna beginnen.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !hasRepos {
                Text("Dit project heeft geen repo meer.").font(.callout).foregroundStyle(.secondary)
            } else if openWorktrees > 0, let reason = RepoError.projectHasAgents(openWorktrees).errorDescription {
                Text("Verwijderen: \(reason)").font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Project verwijderen…", role: .destructive) { projectRemoval = model.projectRemovalCheck(project) }
                    .disabled(openWorktrees > 0)
                Spacer()
                Button("Annuleren") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Bewaren") {
                    var copy = project
                    copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    copy.color = color
                    copy.usesHelpers = usesHelpers
                    model.update(copy)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(24)
        .frame(width: 460, height: 390)
        .onAppear {
            name = project.name
            color = project.color
            usesHelpers = project.usesHelpers
        }
        .modifier(ProjectRemovalDialog(project: project, check: $projectRemoval) { dismiss() })
    }
}

/// The confirmation of *Project verwijderen…*: the project goes with its repos; the folders stay.
private struct ProjectRemovalDialog: ViewModifier {
    var project: Project
    @Binding var check: ProjectRemovalCheck?
    var onRemoved: () -> Void = {}

    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.confirmationDialog(
            "\(project.name) verwijderen?",
            isPresented: Binding(get: { check != nil }, set: { if !$0 { check = nil } }),
            presenting: check
        ) { _ in
            Button("Verwijderen", role: .destructive) {
                model.removeProject(project)
                onRemoved()
            }
            Button("Annuleren", role: .cancel) {}
        } message: { check in
            Text(check.confirmation)
        }
    }
}

/// Above a project or an agent while its repo is not trusted, or brings along something else than what you trusted: what
/// that turns off, and what Kestrel asks (Besluiten, *Niet-vertrouwde repo*). Above a project only when it turns
/// something off.
struct UntrustedRepoBar: View {
    var repo: Repo
    /// The agent's worktree; nil above a project.
    var worktree: Worktree?

    @Environment(AppModel.self) private var model

    var body: some View {
        if !repo.isTrusted {
            if model.trustReports[repo.id ?? -1]?.needsTrust == true {
                bar("\(repo.name) is nog niet vertrouwd. Wat de repo zelf meebrengt (hooks, MCP-servers, agents en skills) staat uit. Je eigen koppelingen werken wel; wat een agent daarmee wil doen, vraagt Kestrel je per actie.")
            } else if worktree != nil {
                bar("\(repo.name) is nog niet vertrouwd. Daarom vraagt Kestrel je bij elke actie via een koppeling of die mag.")
            }
        } else if let worktree, model.worktreeTrust[worktree.id ?? -1] == .changedSinceTrust {
            bar("Wat \(repo.name) meebrengt is hier anders dan toen je hem vertrouwde. De hooks, MCP-servers, agents en skills uit de repo staan hier uit tot je dat goedkeurt. Je eigen koppelingen werken wel; Kestrel vraagt je per actie.")
        }
    }

    private func bar(_ text: LocalizedStringKey) -> some View {
        WarningBar(text: text) {
            Button("Vertrouwen…") { model.trustReview = TrustReviewRequest(repo: repo, folder: worktree?.url ?? repo.url) }
        }
    }
}

/// Above the project chat while something of its repo is off. The user's own connections work, as everywhere.
struct UntrustedChatBar: View {
    var repo: Repo
    var state: TrustState

    @Environment(AppModel.self) private var model

    var body: some View {
        if state != .trusted, model.trustReports[repo.id ?? -1]?.needsTrust == true {
            WarningBar(text: state == .notTrusted
                ? "\(repo.name) is nog niet vertrouwd. Wat de repo zelf meebrengt (hooks, MCP-servers, agents en skills) staat uit. Je eigen koppelingen werken wel."
                : "Wat \(repo.name) meebrengt is veranderd sinds je hem vertrouwde. De hooks, MCP-servers, agents en skills uit de repo staan uit tot je dat goedkeurt. Je eigen koppelingen werken wel.") {
                Button("Vertrouwen…") { model.trustReview = TrustReviewRequest(repo: repo, folder: repo.url) }
            }
        }
    }
}

private struct WarningBar<Buttons: View>: View {
    var text: LocalizedStringKey
    @ViewBuilder var buttons: Buttons

    init(text: LocalizedStringKey, @ViewBuilder buttons: () -> Buttons) {
        self.text = text
        self.buttons = buttons()
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Color.signalOrange)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 6)
            buttons
        }
        .controlSize(.small)
        .padding(8)
        .background(Color.signalOrange.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
    }
}
