import SwiftUI
import KestrelCore

/// *Onderdeel bewerken*: name, paths per repo, notes for agents and the model of a new
/// orchestrator. *Meerdere onderdelen* keeps its name and has no paths; it cannot be removed.
struct AreaEditorSheet: View {
    var request: AreaEditRequest

    /// A path as the editor holds it.
    private struct PathRow: Identifiable {
        var repoId: Int64
        var path: String
        let id = UUID()
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var paths: [PathRow] = []
    @State private var notes = ""
    @State private var orchestratorModel: ModelChoice?
    @State private var goalBudget: Double?
    @State private var featureBudget: Double?
    @State private var confirmDelete = false
    @State private var saveError: String?

    private var area: Area { request.area }
    private var isNew: Bool { area.id == nil }
    private var repos: [Repo] { model.repos(projectId: area.projectId) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.project(id: area.projectId)?.name ?? "").font(.caption).foregroundStyle(.secondary)
                        Text(isNew ? "Onderdeel toevoegen" : "Onderdeel bewerken").font(.title2.weight(.semibold))
                    }
                    if area.isCross {
                        Text("Meerdere onderdelen bestaat altijd. Doelen die meer dan één onderdeel raken komen hier, en krijgen de notities van elk onderdeel mee.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    } else {
                        FieldLabel(title: "Naam") {
                            TextField("Bijvoorbeeld: Users", text: $name)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 300)
                        }
                        pathFields
                    }
                    FieldLabel(title: "Notities voor agents",
                               caption: "Elke orchestrator en agent die hier werkt, krijgt dit mee in zijn opdracht. Geldt voor sessies die daarna starten.") {
                        TextEditor(text: $notes)
                            .font(.body)
                            .scrollContentBackground(.hidden)
                            .padding(6)
                            .frame(height: 120)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                    }
                    FieldLabel(title: "Model van de orchestrator", caption: "Voor nieuwe doelen in dit onderdeel.") {
                        Picker("Model van de orchestrator", selection: $orchestratorModel) {
                            Text("Zoals ingesteld bij de repo").tag(ModelChoice?.none)
                            Divider()
                            ForEach([ModelChoice.haiku, .sonnet, .opus]) { Text($0.displayName).tag(Optional($0)) }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 260)
                    }
                    FieldLabel(title: "Budget", caption: "Geschatte dollars voor nieuwe doelen en eigen features hier. Leeg = de standaard uit Instellingen › Toezicht.") {
                        HStack(spacing: 16) {
                            budgetField("Per doel", value: $goalBudget, placeholder: model.settings.goalBudgetUsd)
                            budgetField("Per eigen feature", value: $featureBudget, placeholder: model.settings.featureBudgetUsd)
                        }
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer.padding(16)
        }
        .frame(width: 600, height: area.isCross ? 500 : 660)
        .onAppear(perform: setUp)
        .confirmationDialog("\(area.displayName) verwijderen?", isPresented: $confirmDelete) {
            Button("Verwijderen", role: .destructive) {
                if let id = area.id { model.deleteArea(id: id) }
                dismiss()
            }
        } message: {
            Text("Zijn doelen en eigen features gaan naar Meerdere onderdelen. De notities en paden gaan verloren.")
        }
    }

    private var pathFields: some View {
        FieldLabel(title: "Paden", caption: "Mappen vanaf de root van hun repo. Toezicht gebruikt de paden om botsingen tussen doelen te zien.") {
            VStack(alignment: .leading, spacing: 6) {
                ForEach($paths) { $row in
                    HStack(spacing: 6) {
                        Picker("Repo", selection: $row.repoId) {
                            ForEach(repos) { Text($0.name).tag($0.id ?? -1) }
                        }
                        .labelsHidden()
                        .frame(width: 170)
                        TextField("src/naam", text: $row.path)
                            .textFieldStyle(.roundedBorder)
                            .font(.body.monospaced())
                        Button {
                            paths.removeAll { $0.id == row.id }
                        } label: {
                            Image(systemName: "minus.circle")
                        }
                        .buttonStyle(.plain)
                        .help("Haal dit pad weg")
                    }
                }
                Button("Pad toevoegen", systemImage: "plus") {
                    if let id = repos.first?.id { paths.append(PathRow(repoId: id, path: "")) }
                }
                .disabled(repos.isEmpty)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if !isNew, !area.isCross {
                Button("Onderdeel verwijderen…", role: .destructive) { confirmDelete = true }
            }
            if let saveError {
                Label(saveError, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.signalRed).lineLimit(2)
            }
            Spacer()
            Button("Annuleren") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(isNew ? "Toevoegen" : "Bewaren", action: save)
                .keyboardShortcut(.defaultAction)
                .disabled(!area.isCross && name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func budgetField(_ title: LocalizedStringKey, value: Binding<Double?>, placeholder: Double) -> some View {
        HStack(spacing: 6) {
            Text(title)
            Text(verbatim: "$").foregroundStyle(.secondary)
            TextField(Money.format(placeholder), value: value, format: .number.precision(.fractionLength(0...2)))
                .frame(width: 70)
        }
    }

    private func setUp() {
        name = area.name
        notes = area.notes
        orchestratorModel = area.orchestratorModel
        goalBudget = area.goalBudgetUsd
        featureBudget = area.featureBudgetUsd
        paths = (area.id.flatMap { model.areaPaths[$0] } ?? []).map { PathRow(repoId: $0.repoId, path: $0.path) }
    }

    private func save() {
        var copy = area
        if !area.isCross { copy.name = name.trimmingCharacters(in: .whitespacesAndNewlines) }
        copy.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.orchestratorModel = orchestratorModel
        copy.goalBudgetUsd = goalBudget.flatMap { $0 > 0 ? $0 : nil }
        copy.featureBudgetUsd = featureBudget.flatMap { $0 > 0 ? $0 : nil }
        let cleaned = paths.compactMap { row -> (Int64, String)? in
            let path = row.path.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return path.isEmpty ? nil : (row.repoId, path)
        }
        do {
            try model.saveArea(copy, paths: cleaned)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}
