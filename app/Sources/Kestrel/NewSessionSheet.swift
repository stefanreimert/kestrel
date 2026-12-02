import SwiftUI
import KestrelCore

/// Nieuwe sessie (NieuweSessie.html): prompt, repo, new or existing worktree, model and permission mode.
struct NewSessionSheet: View {
    var request: NewSessionRequest

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var prompt = ""
    @State private var repoId: Int64?
    @State private var newWorktree = true
    @State private var branch = ""
    @State private var branchEdited = false
    @State private var plan: WorktreePlan?
    @State private var planError: String?
    @State private var worktreeId: Int64?
    @State private var chosenModel: ModelChoice = .opus
    @State private var mode: PermissionMode = .acceptEdits
    @State private var planFirst = false
    @State private var waitForSlot = true
    @State private var starting = false
    @State private var startError: String?
    @FocusState private var promptFocused: Bool

    private var repo: Repo? { model.repo(id: repoId) }
    private var worktrees: [Worktree] {
        guard let repoId else { return [] }
        return (model.worktrees[repoId] ?? []).filter { $0.status != .removed }
    }
    private var activeCount: Int { model.sessions?.activeCount ?? 0 }
    private var maxParallel: Int { model.settings.maxParallel }
    private var slotsFull: Bool { activeCount >= maxParallel }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 0) {
                main.padding(20).frame(maxWidth: .infinity, alignment: .topLeading)
                Divider()
                aside.padding(20).frame(width: 270, alignment: .topLeading)
            }
            Divider()
            footer.padding(16)
        }
        .frame(width: 780)
        .onAppear(perform: setUp)
        .onChange(of: prompt) {
            if !branchEdited { branch = BranchName.suggest(from: prompt) }
        }
        .onChange(of: repoId) {
            chosenModel = repo?.defaultModel ?? chosenModel
            if !worktrees.contains(where: { $0.id == worktreeId }) { worktreeId = worktrees.last?.id }
        }
        .task(id: "\(repoId ?? -1)|\(branch)|\(newWorktree)") { await updatePlan() }
    }

    // MARK: Main column

    private var main: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Nieuwe sessie").font(.title2.weight(.semibold))
            FieldLabel(title: "Opdracht voor Claude") {
                PromptEditor(text: $prompt, placeholder: "Bijvoorbeeld: voeg een knop toe om de lijst te exporteren als CSV, met tests.")
                    .frame(height: 130)
                    .focused($promptFocused)
            }
            FieldLabel(title: "Repo") {
                Picker("Repo", selection: $repoId) {
                    ForEach(model.repos) { Text($0.name).tag(Optional($0.id ?? -1)) }
                }
                .labelsHidden()
                .frame(maxWidth: 280)
            }
            FieldLabel(title: "Worktree") {
                Picker("Worktree", selection: $newWorktree) {
                    Text("Nieuwe worktree").tag(true)
                    Text("Bestaande").tag(false)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
            }
            if newWorktree { newWorktreeFields } else { existingWorktreeFields }
        }
    }

    private var newWorktreeFields: some View {
        VStack(alignment: .leading, spacing: 6) {
            FieldLabel(title: "Branch") {
                TextField("feat/naam", text: Binding(get: { branch }, set: { branch = $0; branchEdited = true }))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 320)
            }
            Group {
                if let planError, !branch.isEmpty {
                    Label(planError, systemImage: "xmark.circle.fill").foregroundStyle(.red)
                } else if let plan, let repo {
                    Text("Vanaf \(plan.startDescription) · wordt aangemaakt in \(Format.path(plan.path.path))")
                    Text(setupLine(repo, plan))
                } else {
                    Text("Kies een branchnaam.")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .truncationMode(.middle)
        }
    }

    @ViewBuilder private var existingWorktreeFields: some View {
        if worktrees.isEmpty {
            Text("Deze repo heeft nog geen worktrees van Kestrel. Kies Nieuwe worktree.")
                .font(.callout).foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Picker("Bestaande worktree", selection: $worktreeId) {
                    ForEach(worktrees) { Text($0.branch).tag(Optional($0.id ?? -1)) }
                }
                .labelsHidden()
                .frame(maxWidth: 320)
                if let worktreeId, let writer = model.sessions?.writer(worktreeId: worktreeId) {
                    Label("‘\(writer.title)’ schrijft al in deze worktree; deze sessie mag alleen plannen.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let worktreeId, model.pendingStarts[worktreeId] != nil || model.runningSetups.contains(worktreeId) {
                    Text("Het setup-script van deze worktree loopt nog.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Aside

    private var aside: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Model").font(.callout.weight(.medium))
                Picker("Model", selection: $chosenModel) {
                    ForEach(ModelChoice.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            VStack(alignment: .leading, spacing: 8) {
                Text("Toestemmingen").font(.callout.weight(.medium))
                ForEach([PermissionMode.default, .acceptEdits, .auto]) { option in
                    Button {
                        mode = option
                    } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: mode == option ? "largecircle.fill.circle" : "circle")
                                .foregroundStyle(mode == option ? Color.accentColor : Color.secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(option.displayName)
                                Text(option.explanation).font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                if mode == .default {
                    Text("Goedkeuren in de app komt nog; tot dan worden acties die toestemming nodig hebben geweigerd.")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Toggle(isOn: $planFirst) {
                Text("Eerst een plan maken, wacht op mijn akkoord")
            }
            .toggleStyle(.checkbox)
            Toggle(isOn: $waitForSlot) {
                Text("In wachtrij als alle plekken bezet zijn (nu \(activeCount) van \(maxParallel))")
            }
            .toggleStyle(.checkbox)
            if slotsFull {
                Text(waitForSlot ? "Alle \(maxParallel) plekken zijn bezet: deze sessie start in de wachtrij."
                                 : "Alle plekken zijn bezet; deze sessie start toch meteen.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack {
            if let startError {
                Label(startError, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.red)
                    .lineLimit(2)
            } else if starting {
                ProgressView().controlSize(.small)
                Text("Worktree aanmaken…").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Annuleren") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Start sessie", action: start)
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!canStart)
        }
    }

    private var canStart: Bool {
        guard !starting, repo != nil, !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return newWorktree ? plan != nil : worktreeId != nil
    }

    // MARK: Actions

    private func setUp() {
        let settings = model.settings
        mode = settings.defaultPermissionMode == .plan ? .acceptEdits : settings.defaultPermissionMode
        planFirst = settings.defaultPermissionMode == .plan
        prompt = request.prompt
        if let wid = request.worktreeId, let worktree = model.worktree(id: wid) {
            repoId = worktree.repoId
            worktreeId = wid
            newWorktree = false
        } else {
            repoId = request.repoId ?? model.selectedRepoId ?? model.repos.first?.id
            worktreeId = worktrees.last?.id
        }
        chosenModel = repo?.defaultModel ?? .opus
        branch = BranchName.suggest(from: prompt)
        promptFocused = true
    }

    private func setupLine(_ repo: Repo, _ plan: WorktreePlan) -> String {
        let script = repo.setupScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Geen setup-script" : "Setup-script draait eerst"
        let port = plan.port.map { "dev-server krijgt poort \($0)" } ?? "geen vrije poort in \(Format.ports(repo.portRange))"
        return "\(script) · \(port)"
    }

    private func updatePlan() async {
        let name = branch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard newWorktree, let repo, !name.isEmpty else {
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

    private func start() {
        guard canStart, let repo else { return }
        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let effective: PermissionMode = planFirst ? .plan : mode
        if !newWorktree, let worktreeId, let worktree = model.worktree(id: worktreeId) {
            model.startSession(worktree: worktree, prompt: text, model: chosenModel, mode: effective, waitForSlot: waitForSlot)
            dismiss()
            return
        }
        starting = true
        startError = nil
        Task {
            do {
                try await model.startSessionInNewWorktree(repo: repo, branch: branch.trimmingCharacters(in: .whitespacesAndNewlines),
                                                          prompt: text, model: chosenModel, mode: effective, waitForSlot: waitForSlot)
                dismiss()
            } catch {
                startError = error.localizedDescription
            }
            starting = false
        }
    }
}
