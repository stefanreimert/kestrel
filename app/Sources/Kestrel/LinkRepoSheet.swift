import AppKit
import SwiftUI
import KestrelCore

/// Repo koppelen: choose a local folder or clone from GitHub, set the repo's options, then the trust step.
struct LinkRepoSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case local, clone
        var id: String { rawValue }

        var title: LocalizedStringKey {
            switch self {
            case .local: "Lokale map"
            case .clone: "Klonen van GitHub"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var mode: Mode = .local
    @State private var folderText = ""
    @State private var inspection: RepoInspection?
    @State private var draft: Repo?
    @State private var inspecting = false
    @State private var inspectError: String?
    @State private var trusted = false
    @State private var linkError: String?
    @State private var preview: FilePreview?
    @State private var settling = Settling()

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let project = model.linkRepoProject.flatMap({ model.project(id: $0) }) {
                    Text("Repo toevoegen aan \(project.name)")
                } else {
                    Text("Repo koppelen")
                }
            }
            .font(.headline)
            .padding(.vertical, 12)
            Divider()
            HStack(alignment: .top, spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Picker("", selection: $mode) {
                            ForEach(Mode.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()

                        switch mode {
                        case .local: localFolder
                        case .clone: CloneFromGitHub { folder in
                                mode = .local
                                folderText = Format.path(folder.path)
                            }
                        }

                        if draft != nil {
                            Divider()
                            repoOptions
                        }
                    }
                    .padding(20)
                }
                .frame(width: 460)
                Divider()
                trustStep
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .background(Color(nsColor: .windowBackgroundColor).opacity(0.5))
            }
            Divider()
            HStack {
                if let linkError {
                    Label(linkError, systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.signalRed).font(.callout).lineLimit(5)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Annuleren") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Repo koppelen") { link() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft == nil || inspecting || settling.isActive)
            }
            .padding(16)
        }
        .frame(width: 860, height: 600)
        .sheet(item: $preview) { FilePreviewSheet(preview: $0) }
        .task(id: folderText) {
            // Check the folder shortly after typing stops, so Return or "Kies…" is not needed.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled, mode == .local else { return }
            await inspect()
        }
    }

    // MARK: Local folder

    private var localFolder: some View {
        FieldLabel(title: "Map") {
            HStack {
                TextField("~/Code/mijn-project", text: $folderText)
                    .textFieldStyle(.roundedBorder)
                Button("Kies…") { chooseFolder() }
            }
            inspectionStatus
        }
    }

    @ViewBuilder private var inspectionStatus: some View {
        if inspecting {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Controleren…").font(.caption).foregroundStyle(.secondary)
            }
        } else if let inspectError {
            Label(inspectError, systemImage: "xmark.circle.fill")
                .font(.caption).foregroundStyle(.signalRed)
        } else if let inspection {
            VStack(alignment: .leading, spacing: 3) {
                Label("Git-repo", systemImage: "checkmark.circle.fill").foregroundStyle(.signalGreen)
                Text("Standaardbranch \(inspection.defaultBranch)")
                Text(inspection.remote.map { "Remote \(RemoteFormatting.display($0))" } ?? "Geen remote: worktrees starten vanaf de lokale \(inspection.defaultBranch)")
                Text(inspection.status.isClean
                    ? "Schoon, geen open wijzigingen"
                    : "\(inspection.status.changedFiles) open wijzigingen in de hoofd-checkout (worktrees hebben daar geen last van)")
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Kies")
        panel.message = String(localized: "Kies de map van een git-repo")
        if panel.runModal() == .OK, let url = panel.url {
            folderText = Format.path(url.path)
        }
    }

    private func inspect() async {
        guard let service = model.repoService else { return }
        let path = folderText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else {
            inspection = nil
            draft = nil
            inspectError = nil
            return
        }
        if let inspection, inspection.root.path == PathFormatting.expand(path) { return }
        inspecting = true
        inspectError = nil
        linkError = nil
        defer { inspecting = false }
        do {
            let result = try await service.inspect(PathFormatting.url(path))
            inspection = result
            draft = try service.draft(for: result)
            // Ask explicitly when the repo would run code; nothing to decide otherwise.
            trusted = !result.trust.runsCode
        } catch {
            inspection = nil
            draft = nil
            inspectError = error.localizedDescription
        }
    }

    // MARK: Options

    /// A field of the draft. Not `Binding($draft)`: that one force-unwraps, and a text field still reads it in the
    /// update in which a new folder makes the draft nil, which crashed the app.
    private func field<Value>(_ keyPath: WritableKeyPath<Repo, Value>, _ fallback: Value) -> Binding<Value> {
        Binding(get: { draft?[keyPath: keyPath] ?? fallback }, set: { draft?[keyPath: keyPath] = $0 })
    }

    @ViewBuilder private var repoOptions: some View {
        if draft != nil {
            VStack(alignment: .leading, spacing: 14) {
                FieldLabel(title: "Map voor worktrees") {
                    TextField("~/.worktrees/naam", text: field(\.worktreeRoot, ""))
                        .textFieldStyle(.roundedBorder)
                }
                FieldLabel(title: "Setup-script per nieuwe worktree",
                           caption: "Draait automatisch in elke nieuwe worktree, voordat de sessie start. Je krijgt $PORT, $WORKTREE en $REPO_ROOT mee.") {
                    ScriptEditor(text: field(\.setupScript, ""))
                        .frame(height: 90)
                }
                FieldLabel(title: "Dev-server-commando", caption: "Voor de terminal van een worktree, met $PORT. Leeg laten mag: Claude zoekt het bij de eerste start.") {
                    TextField("npm run dev", text: field(\.devCommand, ""))
                        .font(.system(.body, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                }
                FieldLabel(title: "Poortbereik dev-server") {
                    PortRangeFields(start: field(\.portRangeStart, 3000), end: field(\.portRangeEnd, 3010))
                }
            }
        }
    }

    // MARK: Trust step

    @ViewBuilder private var trustStep: some View {
        if let inspection {
            VStack(alignment: .leading, spacing: 14) {
                Text("Vertrouw je deze repo?").font(.title3.weight(.semibold))
                Text("Sessies voeren de hooks en MCP-servers uit die de repo meebrengt. Controleer ze voordat je ze toestaat.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView {
                    TrustSummaryList(report: inspection.trust, folder: inspection.root) { preview = $0 }
                        .padding(12)
                }
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
                Toggle(isOn: $trusted) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Ik vertrouw deze repo: hooks en MCP-servers mogen draaien")
                        Text("Niet aangevinkt? Dan starten sessies zonder de hooks en MCP-servers van de repo. Je eigen koppelingen werken wel, met een vraag per actie. Je kunt dit later per repo aanpassen.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox)
            }
            .padding(20)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("Vertrouwensstap").font(.title3.weight(.semibold))
                Text("Kies eerst een map. Dan zie je hier wat de repo meebrengt: CLAUDE.md, hooks, MCP-servers en andere instellingen.")
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
        }
    }

    private func link() {
        guard var draft else { return }
        draft.worktreeRoot = draft.worktreeRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !draft.worktreeRoot.isEmpty else {
            linkError = String(localized: "Geef een map voor worktrees op.")
            return
        }
        guard draft.portRangeStart > 0, draft.portRangeEnd >= draft.portRangeStart, draft.portRangeEnd <= 65535 else {
            linkError = String(localized: "Het poortbereik klopt niet.")
            return
        }
        do {
            try model.link(draft, approving: trusted ? inspection?.trust : nil)
            dismiss()
        } catch let change as TrustChangedError {
            linkError = change.localizedDescription
            guard let report = change.changes.first?.report else { return }
            inspection?.trust = report
            trusted = !report.runsCode
            settling.begin()
        } catch {
            linkError = error.localizedDescription
        }
    }
}

/// Picks a repo from `gh repo list` (or takes a typed owner/name or URL) and clones it.
struct CloneFromGitHub: View {
    var onCloned: (URL) -> Void

    @Environment(AppModel.self) private var model
    @State private var state: LoadState = .loading
    @State private var repos: [GitHubRepo] = []
    @State private var query = ""
    @State private var parentText = ""
    @State private var cloning = false
    @State private var cloneError: String?

    enum LoadState: Equatable {
        case loading, loaded, noGh, notLoggedIn
        case failed(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            FieldLabel(title: "Repository", caption: "Kies uit je repo's of typ eigenaar/naam of een URL.") {
                TextField("eigenaar/naam", text: $query)
                    .textFieldStyle(.roundedBorder)
                list
            }
            FieldLabel(title: "Klonen naar", caption: destination.map { "Wordt gekloond naar \(Format.path($0.path))" }) {
                HStack {
                    TextField("~/Code", text: $parentText).textFieldStyle(.roundedBorder)
                    Button("Kies…") { chooseParent() }
                }
            }
            HStack {
                if cloning {
                    ProgressView().controlSize(.small)
                    Text("Klonen…").font(.caption).foregroundStyle(.secondary)
                }
                if let cloneError {
                    Label(cloneError, systemImage: "xmark.circle.fill").font(.caption).foregroundStyle(.signalRed).lineLimit(3)
                }
                Spacer()
                Button("Klonen") { Task { await clone() } }
                    .disabled(destination == nil || cloning || model.gh == nil)
            }
        }
        .task { await load() }
    }

    @ViewBuilder private var list: some View {
        switch state {
        case .loading:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Repo's ophalen met gh…").font(.caption).foregroundStyle(.secondary)
            }
            .frame(height: 160)
        case .noGh:
            message(String(localized: "De GitHub CLI (gh) is niet gevonden. Installeer die met `brew install gh`."))
        case .notLoggedIn:
            message(String(localized: "Je bent niet ingelogd bij gh. Voer `gh auth login` uit in Terminal en open dit venster opnieuw."))
        case .failed(let text):
            message(text)
        case .loaded:
            List(filtered, selection: Binding(get: { selectedName }, set: { if let name = $0 { query = name } })) { repo in
                HStack {
                    Image(systemName: repo.isPrivate ? "lock" : "book.closed").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(repo.nameWithOwner)
                        if let text = repo.description, !text.isEmpty {
                            Text(text).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .tag(repo.nameWithOwner)
            }
            .listStyle(.bordered)
            .frame(height: 160)
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var filtered: [GitHubRepo] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty, !repos.contains(where: { $0.nameWithOwner.lowercased() == q }) else { return repos }
        return repos.filter { $0.nameWithOwner.lowercased().contains(q) }
    }

    private var selectedName: String? {
        repos.first { $0.nameWithOwner == query }?.nameWithOwner
    }

    private var destination: URL? {
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let parent = parentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !parent.isEmpty else { return nil }
        return RepoService.cloneDestination(for: name, in: PathFormatting.url(parent))
    }

    private func load() async {
        if parentText.isEmpty {
            let parent = model.repos.max(by: { $0.createdAt < $1.createdAt })?.url.deletingLastPathComponent().path ?? "~/Code"
            parentText = Format.path(parent)
        }
        guard let gh = model.gh else {
            state = .noGh
            return
        }
        guard await gh.isLoggedIn() else {
            state = .notLoggedIn
            return
        }
        do {
            repos = try await gh.listRepos()
            state = .loaded
        } catch {
            state = .failed(error.localizedDescription)
        }
    }

    private func chooseParent() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Kies")
        if panel.runModal() == .OK, let url = panel.url {
            parentText = Format.path(url.path)
        }
    }

    private func clone() async {
        guard let gh = model.gh, let destination else { return }
        if FileManager.default.fileExists(atPath: destination.path) {
            cloneError = RepoError.folderExists(destination.path).localizedDescription
            return
        }
        cloning = true
        cloneError = nil
        defer { cloning = false }
        do {
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            try await gh.clone(query.trimmingCharacters(in: .whitespacesAndNewlines), to: destination)
            onCloned(destination)
        } catch {
            cloneError = error.localizedDescription
        }
    }
}

/// Monospaced editor for a setup script.
struct ScriptEditor: View {
    @Binding var text: String

    var body: some View {
        TextEditor(text: $text)
            .font(.system(.callout, design: .monospaced))
            .scrollContentBackground(.hidden)
            .padding(6)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
            .autocorrectionDisabled()
    }
}

struct PortRangeFields: View {
    @Binding var start: Int
    @Binding var end: Int

    var body: some View {
        HStack(spacing: 6) {
            TextField("3001", value: $start, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
            Text("–")
            TextField("3010", value: $end, format: .number.grouping(.never))
                .textFieldStyle(.roundedBorder)
                .frame(width: 70)
        }
    }
}
