import SwiftUI
import KestrelCore

extension AppModel {
    /// *Ophalen van GitHub…* for the project (and area) in view; with several projects the sheet lets you choose.
    func openFetchFromGitHub(projectId: Int64? = nil, areaId: Int64? = nil) {
        guard !projects.isEmpty else {
            errorMessage = String(localized: "Maak eerst een project met een repo; daarna kun je ophalen van GitHub.")
            return
        }
        var project = projectId
        var area = areaId
        if project == nil {
            switch scope {
            case .project(let id): project = id
            case .area(let id):
                area = area ?? id
                project = workspace.area(id)?.area.projectId
            default: break
            }
        }
        showSearch = false
        fetchFromGitHub = FetchFromGitHubRequest(projectId: project ?? projects.first?.id, areaId: area)
    }

    var remoteWork: RemoteWorkService? {
        guard let database, let git, let worktreeService else { return nil }
        return RemoteWorkService(database: database, git: git, gh: gh, worktrees: worktreeService)
    }

    /// Makes the worktrees, runs their setup scripts and follows their pull requests. Returns what went wrong, per
    /// branch; a notice tells what was fetched.
    func fetchRemoteWork(_ items: [FetchableItem], repo: Repo, areaId: Int64?) async -> [FetchOutcome] {
        guard let remoteWork else { return [] }
        let outcomes = await remoteWork.fetch(items, repo: repo, areaId: areaId)
        reload()
        if let repoId = repo.id { signalMonitor?.scheduleScan(repoId: repoId) }
        for outcome in outcomes {
            guard let worktree = outcome.worktree, let id = worktree.id else { continue }
            if outcome.created, worktree.setupState == .pending { Task { await runSetup(worktree) } }
            if worktree.status == .prOpen { Task { await pullRequests?.refresh(id) } }
        }
        let fetched = outcomes.filter { $0.error == nil }
        if fetched.count == 1, let id = fetched.first?.worktree?.id {
            selection = .worktree(id)
        }
        var lines: [String] = []
        if fetched.count == 1, let branch = fetched.first?.item.branch {
            lines.append(String(localized: "\(branch) is opgehaald van GitHub."))
        } else if fetched.count > 1 {
            lines.append(String(localized: "\(fetched.count) worktrees opgehaald van GitHub."))
        }
        lines += fetched.compactMap(\.note)
        if !lines.isEmpty { show(lines.joined(separator: " ")) }
        return outcomes
    }
}

/// *Ophalen van GitHub…*: the open pull requests and the branches on origin without a worktree on this Mac, with a
/// checkbox each and the area the worktrees go to (PLAN, patch v0.10.1).
struct FetchFromGitHubSheet: View {
    var request: FetchFromGitHubRequest

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var projectId: Int64?
    @State private var repoId: Int64?
    @State private var areaId: Int64?
    @State private var list: RemoteWorkList?
    @State private var loading = false
    @State private var loadError: String?
    @State private var chosen: Set<String> = []
    @State private var working = false
    @State private var failures: [String] = []

    private var projectsWithRepos: [Project] {
        model.projects.filter { !model.repos(projectId: $0.id ?? -1).isEmpty }
    }
    private var repos: [Repo] { projectId.map { model.repos(projectId: $0) } ?? [] }
    private var repo: Repo? { repos.first { $0.id == repoId } }
    private var areas: [AreaBranch] { projectId.flatMap { model.workspace.project($0)?.areas } ?? [] }
    private var items: [FetchableItem] { (list?.pullRequests ?? []) + (list?.branches ?? []) }
    private var selected: [FetchableItem] { items.filter { $0.canFetch && chosen.contains($0.id) } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                heading
                pickers
            }
            .padding([.horizontal, .top], 24)
            .padding(.bottom, 12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    content
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer.padding(16)
        }
        .frame(width: 660, height: 600)
        .onAppear(perform: prepare)
        .task(id: repoId) {
            list = nil
            chosen = []
            await load()
        }
    }

    // MARK: Parts

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Ophalen van GitHub").font(.title2.weight(.semibold))
            Text("Open pull requests en branches op origin zonder worktree op deze Mac. Kestrel maakt er een worktree van; een pull request blijft eraan gekoppeld, voor CI, mergen en opruimen na de merge.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var pickers: some View {
        HStack(alignment: .top, spacing: 14) {
            if projectsWithRepos.count > 1 {
                FieldLabel(title: "Project") {
                    Picker("Project", selection: $projectId) {
                        ForEach(projectsWithRepos) { project in Text(verbatim: project.name).tag(project.id) }
                    }
                    .labelsHidden().frame(width: 170)
                }
            }
            if repos.count > 1 {
                FieldLabel(title: "Repo") {
                    Picker("Repo", selection: $repoId) {
                        ForEach(repos) { repo in Text(verbatim: repo.name).tag(repo.id) }
                    }
                    .labelsHidden().frame(width: 170)
                }
            }
            FieldLabel(title: "In onderdeel") {
                Picker("In onderdeel", selection: $areaId) {
                    ForEach(areas) { area in Text(verbatim: area.area.displayName).tag(area.area.id) }
                }
                .labelsHidden().frame(width: 200)
            }
            Spacer()
        }
        // Not for the first project, set when the sheet appears: that keeps the area it was opened for.
        .onChange(of: projectId) { old, _ in if old != nil { chooseDefaults(keepArea: false) } }
    }

    @ViewBuilder private var content: some View {
        if let loadError {
            Banner(style: .failure, text: loadError)
        }
        if let warning = list?.fetchWarning {
            Banner(style: .warning, text: warning)
        }
        if !failures.isEmpty {
            Banner(style: .failure, text: failures.joined(separator: "\n"))
        }
        if loading && list == nil {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Kestrel haalt origin op en vraagt de open pull requests aan GitHub…")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } else if let list {
            section(title: "Open pull requests", items: list.pullRequests,
                    empty: list.pullRequestError == nil ? "Geen open pull requests." : nil)
            if let error = list.pullRequestError {
                Banner(style: .warning, text: error)
            }
            section(title: "Branches zonder worktree", items: list.branches,
                    empty: "Geen branches op origin zonder worktree hier. Branches die al in \(repo?.defaultBranch ?? "main") zitten, staan er niet bij.")
            Text("Een gesprek met Claude gaat niet mee naar deze Mac: Claude Code bewaart het op de Mac waar de sessie liep. In een opgehaalde worktree start je een nieuwe sessie; de commits en de pull request zijn de overdracht.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func section(title: LocalizedStringKey, items: [FetchableItem], empty: LocalizedStringKey?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.headline)
                if !items.isEmpty { Text(verbatim: "\(items.count)").foregroundStyle(.secondary) }
            }
            if items.isEmpty {
                if let empty { Text(empty).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            } else {
                Card {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { Divider() }
                        row(item).padding(.horizontal, 12).padding(.vertical, 8)
                    }
                }
            }
        }
    }

    private func row(_ item: FetchableItem) -> some View {
        Toggle(isOn: Binding(get: { item.canFetch && chosen.contains(item.id) },
                             set: { if $0 { chosen.insert(item.id) } else { chosen.remove(item.id) } })) {
            VStack(alignment: .leading, spacing: 2) {
                switch item.kind {
                case .pullRequest(let pr):
                    HStack(spacing: 6) {
                        Text(verbatim: "#\(pr.number)").foregroundStyle(.secondary)
                        Text(verbatim: pr.title).lineLimit(1)
                        if pr.isDraft { SignalChip(text: Text("Concept"), tint: .secondary).fixedSize() }
                    }
                    Text(verbatim: detail(pr)).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                case .branch(let branch):
                    Text(verbatim: branch.name).font(.body.monospaced()).lineLimit(1)
                    Text(verbatim: detail(branch)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                if let note = item.note {
                    Text(verbatim: note).font(.caption).foregroundStyle(item.canFetch ? .signalBlue : .secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.checkbox)
        .disabled(!item.canFetch || working)
    }

    private func detail(_ pr: RemotePullRequest) -> String {
        var parts = [pr.headRefName]
        if let base = pr.baseRefName { parts[0] += " → " + base }
        if let login = pr.author?.login { parts.append(String(localized: "door \(login)")) }
        if let date = pr.updatedAt { parts.append(date.formatted(.relative(presentation: .named))) }
        return parts.joined(separator: " · ")
    }

    private func detail(_ branch: RemoteBranch) -> String {
        var parts: [String] = []
        if !branch.subject.isEmpty { parts.append(branch.subject) }
        if let date = branch.date { parts.append(date.formatted(.relative(presentation: .named))) }
        return parts.joined(separator: " · ")
    }

    private var footer: some View {
        HStack {
            if working || (loading && list != nil) { ProgressView().controlSize(.small) }
            Button("Vernieuwen") { Task { await load() } }
                .disabled(loading || working || repo == nil)
            Spacer()
            Button("Annuleren") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(selected.count == 1 ? String(localized: "1 ophalen") : String(localized: "\(selected.count) ophalen"), action: fetch)
                .keyboardShortcut(.defaultAction)
                .disabled(selected.isEmpty || working || loading || areaId == nil)
        }
    }

    // MARK: Actions

    private func prepare() {
        let ids = projectsWithRepos.compactMap(\.id)
        projectId = request.projectId.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first
        areaId = request.areaId
        chooseDefaults(keepArea: true)
    }

    /// The first repo of the project, and its area: the one asked for, else *Meerdere onderdelen*.
    private func chooseDefaults(keepArea: Bool) {
        if !repos.contains(where: { $0.id == repoId }) { repoId = repos.first?.id }
        let ids = areas.compactMap(\.area.id)
        if !(keepArea && areaId.map(ids.contains) == true) {
            areaId = areas.first { $0.area.isCross }?.area.id ?? ids.first
        }
    }

    private func load() async {
        guard let repo, let remoteWork = model.remoteWork else { return }
        loading = true
        defer { loading = false }
        do {
            let fresh = try await remoteWork.list(repo: repo)
            guard repo.id == repoId else { return }
            list = fresh
            loadError = nil
            chosen = chosen.filter { id in (fresh.pullRequests + fresh.branches).contains { $0.id == id && $0.canFetch } }
        } catch {
            list = nil
            loadError = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    private func fetch() {
        guard let repo, let areaId, !selected.isEmpty else { return }
        let items = selected
        working = true
        failures = []
        Task {
            let outcomes = await model.fetchRemoteWork(items, repo: repo, areaId: areaId)
            working = false
            failures = outcomes.compactMap { outcome in outcome.error.map { "\(outcome.item.branch): \($0)" } }
            if failures.isEmpty {
                if let projectId = model.workspace.area(areaId)?.area.projectId { model.showInTree(areaId: areaId, projectId: projectId) }
                dismiss()
            } else {
                chosen = []
                await load()
            }
        }
    }
}
