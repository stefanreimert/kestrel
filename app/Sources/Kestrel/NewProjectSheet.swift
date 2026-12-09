import AppKit
import SwiftUI
import KestrelCore

/// *Nieuw project* (NieuwProject; SPEC *Projecten en onderdelen*): name and repos, then the areas
/// suggested from their folders, then trust, worktree folder and setup script per new repo.
struct NewProjectSheet: View {
    /// A repo of the project: one that is linked already (it moves in), or a new one with its draft options.
    struct RepoEntry: Identifiable {
        var inspection: RepoInspection
        var linked: Repo?
        var draft: Repo?
        var id: String { inspection.root.path }
        var name: String { linked?.name ?? draft?.name ?? inspection.name }
    }

    /// An area as step 2 edits it.
    struct AreaEntry: Identifiable {
        var name: String
        var folders: [AreaSuggestion.Folder]
        var selected: Bool
        /// Came from the suggester: replaced when the repos change. Areas the user added stay.
        var suggested = false
        let id = UUID()
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var step = 1
    @State private var name = ""
    @State private var color: ProjectColor = .blue
    @State private var repos: [RepoEntry] = []
    @State private var pathText = ""
    @State private var adding = false
    @State private var addError: String?
    @State private var showClone = false
    @State private var areas: [AreaEntry] = []
    @State private var suggestedFor: [String] = []
    @State private var suggesting = false
    @State private var editingPaths: UUID?
    @State private var creating = false
    @State private var createError: String?
    @State private var preview: FilePreview?

    private var newRepos: [RepoEntry] { repos.filter { $0.linked == nil } }
    private var anyRunsCode: Bool { newRepos.contains { $0.inspection.trust.runsCode } }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Nieuw project · stap \(step) van 3")
                .font(.caption).foregroundStyle(.secondary)
                .padding(.horizontal, 24).padding(.top, 18)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    switch step {
                    case 1: namesAndRepos
                    case 2: areaStep
                    default: trustStep
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer.padding(16)
        }
        .frame(width: 720, height: 620)
        .onAppear { color = .next(after: model.projects.count) }
        .sheet(isPresented: $showClone) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Klonen van GitHub").font(.headline)
                CloneFromGitHub { folder in
                    showClone = false
                    Task { await add(folder) }
                }
                HStack {
                    Spacer()
                    Button("Annuleren") { showClone = false }.keyboardShortcut(.cancelAction)
                }
            }
            .padding(20)
            .frame(width: 520, height: 460)
        }
        .sheet(item: $preview) { FilePreviewSheet(preview: $0) }
    }

    // MARK: Step 1

    private var namesAndRepos: some View {
        VStack(alignment: .leading, spacing: 18) {
            StepHeading(title: "Naam en repo’s", text: "Een project is één klant of product. Het kan uit één of meer repo’s bestaan.")
            FieldLabel(title: "Naam") {
                TextField("Bijvoorbeeld: Fietsverhuur", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 360)
            }
            FieldLabel(title: "Repo’s") {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(repos) { entry in repoRow(entry) }
                    HStack(spacing: 8) {
                        Button("Map kiezen…", action: chooseFolder)
                        Button("Klonen van GitHub…") { showClone = true }
                        TextField("of een pad: ~/Code/naam", text: $pathText)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit(addTypedPath)
                        Button("Toevoegen", action: addTypedPath)
                            .disabled(pathText.trimmingCharacters(in: .whitespaces).isEmpty)
                        if adding { ProgressView().controlSize(.small) }
                    }
                    if let addError {
                        Label(addError, systemImage: "xmark.circle.fill").font(.caption).foregroundStyle(.signalRed)
                    }
                }
            }
            FieldLabel(title: "Kleur in de zijbalk") {
                HStack(spacing: 10) {
                    ForEach(ProjectColor.allCases) { choice in
                        Button { color = choice } label: {
                            Circle().fill(choice.tint).frame(width: 18, height: 18)
                                .overlay(Circle().strokeBorder(Color.primary.opacity(choice == color ? 0.8 : 0), lineWidth: 2).padding(-4))
                                .padding(4)
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .help(choice.displayName)
                        .accessibilityLabel(choice.displayName)
                        .accessibilityAddTraits(choice == color ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func repoRow(_ entry: RepoEntry) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.signalGreen).padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.name).fontWeight(.medium)
                    Text("git-repo").font(.caption).foregroundStyle(.secondary)
                }
                Text(repoLine(entry.inspection)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if let linked = entry.linked {
                    Text(moveLine(linked)).font(.caption).foregroundStyle(.signalOrange).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Button {
                repos.removeAll { $0.id == entry.id }
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Haal deze repo uit het project")
        }
        .padding(10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
    }

    /// "~/Development/fietsverhuur · main · schoon · origin github.com/…/fietsverhuur"
    private func repoLine(_ inspection: RepoInspection) -> String {
        var parts = [Format.path(inspection.root.path), inspection.defaultBranch]
        parts.append(inspection.status.isClean ? String(localized: "schoon")
                     : String(localized: "\(inspection.status.changedFiles) gewijzigd"))
        if let remote = inspection.remote { parts.append("origin \(RemoteFormatting.display(remote))") }
        return parts.joined(separator: " · ")
    }

    private func moveLine(_ repo: Repo) -> String {
        guard let id = repo.id, let projectId = model.projectOfRepo[id], let project = model.project(id: projectId) else {
            return String(localized: "Al gekoppeld; gaat naar dit project.")
        }
        return String(localized: "Al gekoppeld in \(project.name); gaat naar dit project. Houdt \(project.name) dan geen repo en niets van jou over, dan verdwijnt het.")
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = String(localized: "Kies")
        panel.message = String(localized: "Kies de map van een git-repo")
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        Task { for url in urls { await add(url) } }
    }

    private func addTypedPath() {
        let path = pathText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return }
        Task {
            await add(PathFormatting.url(path))
            if addError == nil { pathText = "" }
        }
    }

    private func add(_ folder: URL) async {
        guard let service = model.repoService else { return }
        adding = true
        addError = nil
        defer { adding = false }
        do {
            let inspection = try await service.inspect(folder)
            guard !repos.contains(where: { $0.id == inspection.root.path }) else { return }
            if let linked = model.repos.first(where: { $0.path == inspection.root.path }) {
                repos.append(RepoEntry(inspection: inspection, linked: linked))
            } else {
                let draft = try service.draft(for: inspection, alongside: repos.compactMap(\.draft))
                repos.append(RepoEntry(inspection: inspection, draft: draft))
            }
            if name.trimmingCharacters(in: .whitespaces).isEmpty, repos.count == 1 {
                name = inspection.name.prefix(1).uppercased() + inspection.name.dropFirst()
            }
        } catch {
            addError = error.localizedDescription
        }
    }

    // MARK: Step 2

    private var areaStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            StepHeading(title: "Onderdelen", text: "Kestrel stelt onderdelen voor op basis van de mappen. Vink uit wat geen onderdeel is en pas namen aan.")
            if suggesting {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Mappen bekijken…").font(.callout).foregroundStyle(.secondary)
                }
            } else if areas.isEmpty {
                Text("Geen mappen gevonden die op een onderdeel lijken. Voeg er zelf een toe, of ga verder: alles komt dan in Meerdere onderdelen.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 6) {
                ForEach($areas) { $area in areaRow($area) }
            }
            Button("Onderdeel toevoegen", systemImage: "plus") {
                areas.append(AreaEntry(name: "", folders: [], selected: true))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Meerdere onderdelen").fontWeight(.medium)
                Text("Bestaat altijd. Doelen die meer dan één onderdeel raken komen hier, en krijgen de notities van elk onderdeel mee.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }
        .task(id: repos.map(\.id)) { await suggest() }
    }

    private func areaRow(_ area: Binding<AreaEntry>) -> some View {
        HStack(spacing: 10) {
            Toggle("", isOn: area.selected).toggleStyle(.checkbox).labelsHidden()
            TextField("Naam", text: area.name)
                .textFieldStyle(.roundedBorder)
                .frame(width: 170)
            Text(folderLine(area.wrappedValue.folders))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 6)
            Button("Paden") { editingPaths = area.wrappedValue.id }
                .controlSize(.small)
                .popover(isPresented: Binding(get: { editingPaths == area.wrappedValue.id },
                                              set: { if !$0 { editingPaths = nil } })) {
                    PathsEditor(folders: area.folders, repos: repos.map { ($0.inspection.root, $0.name) })
                }
        }
        .opacity(area.wrappedValue.selected ? 1 : 0.6)
    }

    private func folderLine(_ folders: [AreaSuggestion.Folder]) -> String {
        guard !folders.isEmpty else { return String(localized: "geen paden") }
        let several = Set(folders.map(\.repo.path)).count > 1 || repos.count > 1
        return folders.map { several ? "\($0.repo.lastPathComponent)/\($0.path)" : $0.path }.joined(separator: " · ")
    }

    private func suggest() async {
        let roots = repos.map(\.inspection.root)
        guard roots.map(\.path) != suggestedFor, let git = model.git else { return }
        suggesting = true
        let found = await AreaSuggester.suggest(repos: roots, git: git)
        guard !Task.isCancelled else { return }
        // The suggestions follow the repos; areas the user added stay.
        areas = found.map { AreaEntry(name: $0.name, folders: $0.folders, selected: $0.selected, suggested: true) }
            + areas.filter { !$0.suggested }
        suggestedFor = roots.map(\.path)
        suggesting = false
    }

    // MARK: Step 3

    private var trustStep: some View {
        VStack(alignment: .leading, spacing: 18) {
            StepHeading(title: "Vertrouwen en worktrees", text: "Hooks en MCP-servers voeren code uit op je Mac. Ze draaien pas als je de repo vertrouwt.")
            if newRepos.isEmpty {
                Text("Alle repo’s van dit project zijn al gekoppeld; hun instellingen en vertrouwen blijven zoals ze zijn.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach($repos) { $entry in
                if entry.linked == nil, entry.draft != nil {
                    VStack(alignment: .leading, spacing: 12) {
                        if repos.count > 1 { Text(entry.name).font(.headline) }
                        FieldLabel(title: "Wat deze repo meebrengt") {
                            TrustSummaryList(report: entry.inspection.trust, folder: entry.inspection.root) { preview = $0 }
                                .padding(12)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
                        }
                        FieldLabel(title: "Map voor worktrees") {
                            TextField("~/.worktrees/naam", text: draftField($entry, \.worktreeRoot, ""))
                                .textFieldStyle(.roundedBorder)
                        }
                        FieldLabel(title: "Setup-script voor een nieuwe worktree",
                                   caption: "Dit vul je zelf in. Het draait in elke nieuwe worktree, vóór de agent begint. Je krijgt $PORT, $WORKTREE en $REPO_ROOT mee.") {
                            ScriptEditor(text: draftField($entry, \.setupScript, "")).frame(height: 80)
                        }
                    }
                }
            }
        }
    }

    private func draftField<Value>(_ entry: Binding<RepoEntry>, _ keyPath: WritableKeyPath<Repo, Value>, _ fallback: Value) -> Binding<Value> {
        Binding(get: { entry.wrappedValue.draft?[keyPath: keyPath] ?? fallback },
                set: { entry.wrappedValue.draft?[keyPath: keyPath] = $0 })
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if let createError {
                Label(createError, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.signalRed).lineLimit(2)
            } else if creating {
                ProgressView().controlSize(.small)
            }
            Spacer()
            if step == 1 {
                Button("Annuleren") { dismiss() }.keyboardShortcut(.cancelAction)
            } else {
                Button("Terug") { step -= 1 }
            }
            if step < 3 {
                Button("Volgende") { step += 1 }
                    .keyboardShortcut(.defaultAction)
                    .disabled(step == 1 && !canContinue)
            } else if anyRunsCode {
                Button("Zonder vertrouwen") { create(trust: false) }.disabled(creating)
                Button("Vertrouwen en toevoegen") { create(trust: true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(creating)
            } else {
                Button("Project maken") { create(trust: true) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(creating)
            }
        }
    }

    private var canContinue: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !repos.isEmpty && !adding
    }

    private func create(trust: Bool) {
        for entry in newRepos {
            guard let draft = entry.draft, !draft.worktreeRoot.trimmingCharacters(in: .whitespaces).isEmpty else {
                createError = String(localized: "Geef \(entry.name) een map voor worktrees.")
                return
            }
        }
        let setup = ProjectSetup(
            name: name, color: color,
            linkedRepoIds: repos.compactMap { $0.linked?.id },
            newRepos: newRepos.compactMap { entry in
                entry.draft.map { draft in
                    var copy = draft
                    copy.worktreeRoot = draft.worktreeRoot.trimmingCharacters(in: .whitespacesAndNewlines)
                    // A repo that brings no hooks or MCP servers has nothing to trust: it is simply trusted.
                    return .init(draft: copy, trusted: trust || !entry.inspection.trust.runsCode)
                }
            },
            areas: areas.filter(\.selected).map { .init(name: $0.name, folders: $0.folders) })
        creating = true
        createError = nil
        do {
            try model.createProject(setup)
            dismiss()
        } catch {
            createError = error.localizedDescription
        }
        creating = false
    }
}

/// Title and explanation at the top of a step.
private struct StepHeading: View {
    var title: LocalizedStringKey
    var text: LocalizedStringKey

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.title2.weight(.semibold))
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The folders of an area: a repo and a path in it, per row.
struct PathsEditor: View {
    @Binding var folders: [AreaSuggestion.Folder]
    /// The project's repos: their root and name.
    var repos: [(root: URL, name: String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Paden").font(.headline)
            Text("Mappen van dit onderdeel, vanaf de root van hun repo.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(folders.indices, id: \.self) { index in
                HStack(spacing: 6) {
                    if repos.count > 1 {
                        Picker("Repo", selection: Binding(get: { folders.indices.contains(index) ? folders[index].repo.path : "" },
                                                          set: { path in
                                                              guard folders.indices.contains(index) else { return }
                                                              folders[index].repo = URL(fileURLWithPath: path, isDirectory: true)
                                                          })) {
                            ForEach(repos, id: \.root.path) { Text($0.name).tag($0.root.path) }
                        }
                        .labelsHidden()
                        .frame(width: 130)
                    }
                    TextField("src/naam", text: Binding(get: { folders.indices.contains(index) ? folders[index].path : "" },
                                                        set: { if folders.indices.contains(index) { folders[index].path = $0 } }))
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                    Button {
                        folders.remove(at: index)
                    } label: {
                        Image(systemName: "minus.circle")
                    }
                    .buttonStyle(.plain)
                    .help("Haal dit pad weg")
                }
            }
            Button("Pad toevoegen", systemImage: "plus") {
                if let first = repos.first { folders.append(.init(repo: first.root, path: "")) }
            }
            .disabled(repos.isEmpty)
        }
        .padding(14)
        .frame(width: 400)
    }
}
