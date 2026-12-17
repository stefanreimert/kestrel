import SwiftUI
import KestrelCore

/// Asks for a branch name and shows where the worktree will go before creating it.
struct NewWorktreeSheet: View {
    var repo: Repo

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var branch = ""
    @State private var plan: WorktreePlan?
    @State private var planError: String?
    @State private var creating = false
    @State private var createError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Nieuwe worktree in \(repo.name)").font(.headline)
            FieldLabel(title: "Branch") {
                TextField("feat/naam", text: $branch)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(create)
            }
            VStack(alignment: .leading, spacing: 4) {
                if let planError, !branch.isEmpty {
                    Label(planError, systemImage: "xmark.circle.fill").foregroundStyle(.signalRed)
                } else if let plan {
                    Text("Wordt aangemaakt in \(Format.path(plan.path.path))")
                    Text("Vanaf \(plan.startDescription)")
                    Text(details(plan))
                } else {
                    Text("Wordt aangemaakt in \(Format.path(repo.worktreeRootURL.path))/…")
                    Text(repo.remote == nil ? "Vanaf \(repo.defaultBranch)" : "Eerst ophalen van origin, dan vanaf origin/\(repo.defaultBranch)")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading)

            if let createError {
                Label(createError, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.signalRed)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if creating {
                    ProgressView().controlSize(.small)
                    Text("Ophalen en aanmaken…").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Annuleren") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Aanmaken", action: create)
                    .keyboardShortcut(.defaultAction)
                    .disabled(plan == nil || creating)
            }
        }
        .padding(20)
        .frame(width: 480)
        .task(id: branch) { await updatePlan() }
    }

    private func details(_ plan: WorktreePlan) -> String {
        let script = repo.setupScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? String(localized: "Geen setup-script") : String(localized: "Setup-script draait eerst")
        let port = plan.port.map { String(localized: "dev-server krijgt poort \($0)") }
            ?? String(localized: "geen vrije poort in \(Format.ports(repo.portRange))")
        return "\(script) · \(port)"
    }

    private func updatePlan() async {
        let name = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            plan = nil
            planError = nil
            return
        }
        try? await Task.sleep(for: .milliseconds(200))
        guard !Task.isCancelled, let service = model.worktreeService else { return }
        do {
            plan = try await service.plan(repo: repo, branch: name)
            planError = nil
        } catch {
            plan = nil
            planError = error.localizedDescription
        }
    }

    private func create() {
        guard plan != nil, !creating else { return }
        creating = true
        createError = nil
        Task {
            do {
                try await model.createWorktree(repo: repo, branch: branch)
                dismiss()
            } catch {
                createError = error.localizedDescription
            }
            creating = false
        }
    }
}

/// Edits a linked repo's options, with whether its worktrees update themselves.
struct RepoSettingsSheet: View {
    @State var repo: Repo

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Instellingen voor \(repo.name)").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    repoFields
                    Divider()
                    updateFields
                    Divider()
                    reviewFields
                }
                .padding(.trailing, 12)
            }
            .frame(maxHeight: 620)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.signalRed)
            }
            HStack {
                Spacer()
                Button("Annuleren") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Bewaar", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 600)
    }

    @ViewBuilder private var repoFields: some View {
            FieldLabel(title: "Naam") {
                TextField("Naam", text: $repo.name).textFieldStyle(.roundedBorder)
            }
            FieldLabel(title: "Map voor worktrees", caption: "Geldt voor nieuwe worktrees; bestaande blijven waar ze zijn.") {
                TextField("~/.worktrees/naam", text: $repo.worktreeRoot).textFieldStyle(.roundedBorder)
            }
            FieldLabel(title: "Setup-script per nieuwe worktree",
                       caption: "Draait in elke nieuwe worktree, met $PORT, $WORKTREE en $REPO_ROOT.") {
                ScriptEditor(text: $repo.setupScript).frame(height: 110)
            }
            FieldLabel(title: "Dev-server-commando",
                       caption: "Start in een terminaltab van de worktree, met $PORT. Leeg: Claude zoekt het bij de eerste start en Kestrel vult het hier in.") {
                TextField("npm run dev", text: $repo.devCommand)
                    .font(.system(.body, design: .monospaced))
                    .textFieldStyle(.roundedBorder)
            }
            HStack(alignment: .top, spacing: 16) {
                FieldLabel(title: "Poortbereik dev-server") {
                    PortRangeFields(start: $repo.portRangeStart, end: $repo.portRangeEnd)
                }
                FieldLabel(title: "Standaardbranch") {
                    TextField("main", text: $repo.defaultBranch).textFieldStyle(.roundedBorder).frame(width: 130)
                }
            }
    }

    /// How *Bijwerken met main* works in this repo (Besluiten, *Bijwerken met main*): never by itself, merge or rebase.
    @ViewBuilder private var updateFields: some View {
        Text("Bijwerken met \(repo.defaultBranch)").font(.headline)
        Picker("Bijwerken met \(repo.defaultBranch)", selection: $repo.updateMethod) {
            ForEach(UpdateMethod.allCases, id: \.self) { method in
                Text(method.label).tag(method)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        Text("Alleen als jij het kiest, bij de agent. Merge maakt een merge-commit; rebase zet de commits bovenop \(repo.defaultBranch) en kan niet zolang uitbestede agents niet zijn samengevoegd. In het menu van de knop staat altijd ook de andere manier.")
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// Which skills *Nalopen* shows for this repo (Besluiten, *Nalopen*).
    @ViewBuilder private var reviewFields: some View {
        Text("Nalopen").font(.headline)
        FieldLabel(title: "Skills", caption: "Knoppen in het blok Nalopen van een hoofdagent, gescheiden door komma's. Leeg: /simplify en /code-review. Ook skills uit de repo, bijv. een eigen controle-skill.") {
            TextField(ReviewSkills.defaults.joined(separator: ", "), text: $repo.reviewSkills)
                .font(.system(.body, design: .monospaced))
                .textFieldStyle(.roundedBorder)
        }
    }

    private func save() {
        repo.reviewSkills = Repo.skillNames(repo.reviewSkills).joined(separator: ", ")
        repo.name = repo.name.trimmingCharacters(in: .whitespacesAndNewlines)
        repo.worktreeRoot = repo.worktreeRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        repo.defaultBranch = repo.defaultBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        repo.devCommand = repo.devCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !repo.name.isEmpty, !repo.worktreeRoot.isEmpty, !repo.defaultBranch.isEmpty else {
            error = String(localized: "Naam, map en standaardbranch mogen niet leeg zijn.")
            return
        }
        guard repo.portRangeStart > 0, repo.portRangeEnd >= repo.portRangeStart, repo.portRangeEnd <= 65535 else {
            error = String(localized: "Het poortbereik klopt niet.")
            return
        }
        model.save(repo)
        dismiss()
    }
}
