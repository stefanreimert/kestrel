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
                    Label(planError, systemImage: "xmark.circle.fill").foregroundStyle(.red)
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
                    .font(.callout).foregroundStyle(.red)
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

/// Edits a linked repo's options, with its conflict overview options.
struct RepoSettingsSheet: View {
    @State var repo: Repo

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var conflictOverview: ConflictOverviewSettings?
    @State private var numberingRule = ""
    @State private var series: [NumberSeries] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Instellingen voor \(repo.name)").font(.headline)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    repoFields
                    Divider()
                    conflictOverviewFields
                }
                .padding(.trailing, 12)
            }
            .frame(maxHeight: 620)
            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Annuleren") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Bewaar", action: save).keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 600)
        .onAppear(perform: load)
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
                       caption: "Start in een terminaltab van de worktree, met $PORT. Bijvoorbeeld: npm run dev -- --port $PORT") {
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
                FieldLabel(title: "Standaardmodel") {
                    Picker("", selection: $repo.defaultModel) {
                        ForEach(ModelChoice.allCases) { Text($0.displayName).tag($0) }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                }
            }
    }

    @ViewBuilder private var conflictOverviewFields: some View {
        Text("Conflictoverzicht").font(.headline)
        if let binding = Binding($conflictOverview) {
            Toggle(isOn: binding.autoUpdate) {
                Text("Worktrees automatisch bijwerken met \(repo.defaultBranch)")
            }
            Text("Als het zonder conflict kan, er geen beurt loopt en alles gecommit is. Staat standaard uit.")
                .font(.caption).foregroundStyle(.secondary)
        }
        FieldLabel(title: "Nummerafspraak",
                   caption: "Elke sessie van deze repo krijgt dit mee. Een wijziging geldt voor nieuwe sessies. Leeg: geen afspraak.") {
            PromptEditor(text: $numberingRule).frame(height: 70)
            if numberingRule != ConflictOverviewSettings.standardNumberingRule {
                Button("Standaardtekst terugzetten") { numberingRule = ConflictOverviewSettings.standardNumberingRule }
                    .buttonStyle(.link)
            }
        }
        FieldLabel(title: "Genummerde lijsten",
                   caption: "Het conflictoverzicht meldt een nummer dat twee branches, of een branch en main, voor iets anders gebruiken. Pad: een bestand (docs/BUGS.md) of een map met één bestand per punt (docs/bugs/). Patroon: een reguliere expressie; de eerste groep is het nummer, bijvoorbeeld B-(\\d+) of ^(\\d+)-.") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach($series) { $item in
                    HStack(spacing: 6) {
                        TextField("Naam", text: $item.name).frame(width: 110)
                        TextField(text: $item.path, prompt: Text(verbatim: "docs/BUGS.md")) { Text("Pad") }
                            .font(.system(.body, design: .monospaced))
                        TextField(text: $item.pattern, prompt: Text(verbatim: "B-(\\d+)")) { Text("Patroon") }
                            .font(.system(.body, design: .monospaced))
                            .frame(width: 130)
                            .foregroundStyle(item.pattern.isEmpty || item.isValidPattern ? Color.primary : Color.red)
                        Button {
                            series.removeAll { $0.id == item.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .help("Lijst verwijderen")
                    }
                    .textFieldStyle(.roundedBorder)
                }
                Button("+ Lijst") {
                    // Temporary negative ids keep rows apart until they are saved.
                    let next = (series.compactMap(\.id).min() ?? 0) - 1
                    series.append(NumberSeries(id: min(next, -1), repoId: repo.id ?? -1, name: "", path: "", pattern: ""))
                }
            }
        }
    }

    private func load() {
        guard let id = repo.id else { return }
        let settings = model.seinhuisSettings(repoId: id)
        conflictOverview = settings
        numberingRule = settings.numberingRule ?? ConflictOverviewSettings.standardNumberingRule
        series = model.numberSeries(repoId: id)
    }

    private func save() {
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
        let lists = series.map { item -> NumberSeries in
            var copy = item
            copy.name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.path = item.path.trimmingCharacters(in: .whitespacesAndNewlines)
            copy.pattern = item.pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            return copy
        }.filter { !($0.name.isEmpty && $0.path.isEmpty && $0.pattern.isEmpty) }
        guard lists.allSatisfy({ !$0.name.isEmpty && !$0.path.isEmpty && !$0.pattern.isEmpty }) else {
            error = String(localized: "Geef elke genummerde lijst een naam, een pad en een patroon.")
            return
        }
        if let bad = lists.first(where: { !$0.isValidPattern }) {
            error = String(localized: "Het patroon van \(bad.name) is geen geldige reguliere expressie.")
            return
        }
        model.save(repo)
        if var settings = conflictOverview {
            // The standard text stays "standard", so it follows the app's language.
            settings.numberingRule = numberingRule == ConflictOverviewSettings.standardNumberingRule ? nil : numberingRule
            model.save(settings, series: lists)
        }
        dismiss()
    }
}
