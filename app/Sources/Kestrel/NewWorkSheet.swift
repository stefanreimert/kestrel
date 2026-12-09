import SwiftUI
import KestrelCore

/// *+ Nieuw* (Main; PLAN fase 7): first where it belongs, then what it is: a goal with an
/// orchestrator, an own feature, or one more task for a goal that runs there.
struct NewWorkSheet: View {
    var request: NewWorkRequest

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var areaId: Int64?
    @State private var kind: NewWorkRequest.Kind = .goal
    @State private var goalId: Int64?
    @State private var repoId: Int64?
    @State private var text = ""
    @State private var images: [PromptImage] = []
    @State private var chosenModel: ModelChoice = .sonnet
    @State private var starting = false
    @State private var startError: String?

    private var workspace: Workspace { model.workspace }
    private var branch: AreaBranch? { areaId.flatMap { workspace.area($0) } }
    private var project: Project? { branch.flatMap { model.project(id: $0.area.projectId) } }
    /// Goals that run in the chosen area: a task can go to one of them.
    private var goals: [AgentNode] { branch?.nodes.filter(\.isGoal) ?? [] }
    private var goal: AgentNode? { goals.first { $0.goalId == goalId } ?? goals.first }
    private var effectiveKind: NewWorkRequest.Kind { kind == .task && goal == nil ? .goal : kind }
    private var repoIds: [Int64] { areaId.map { workspace.repoIds(areaId: $0) } ?? [] }
    private var repo: Repo? { model.repo(id: repoIds.contains(repoId ?? -1) ? repoId : repoIds.first) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Nieuw").font(.title2.weight(.semibold))
                    places
                    kinds
                    details
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            footer.padding(16)
        }
        .frame(width: 640, height: 640)
        .onAppear(perform: setUp)
        .onChange(of: areaId) {
            if !goals.contains(where: { $0.goalId == goalId }) { goalId = goals.first?.goalId }
            if !repoIds.contains(repoId ?? -1) { repoId = repoIds.first }
        }
        .onChange(of: repoId) { chosenModel = repo?.defaultModel ?? chosenModel }
    }

    // MARK: Where

    private var places: some View {
        FieldLabel(title: "Waar") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(workspace.projects) { project in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(project.project.color.tint).frame(width: 8, height: 8)
                            Text(project.project.name).lineLimit(1)
                        }
                        .frame(width: 140, alignment: .leading)
                        FlowLayout(spacing: 6, lineSpacing: 6) {
                            ForEach(project.areas) { area in
                                AreaChip(name: area.area.displayName, isOn: area.id == areaId) { areaId = area.id }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: What

    private var kinds: some View {
        FieldLabel(title: "Wat") {
            VStack(spacing: 6) {
                KindCard(title: "Doel met een orchestrator",
                         text: "Een orchestrator maakt een plan en verdeelt het over features, elk in een eigen worktree. Jij keurt het plan eerst goed.",
                         isOn: effectiveKind == .goal) { kind = .goal }
                KindCard(title: "Eigen feature",
                         text: "Eén agent in een eigen worktree, zonder orchestrator. Jij stuurt hem; hij mag zelf subagents starten.",
                         isOn: effectiveKind == .feature) { kind = .feature }
                if let goal {
                    KindCard(title: "Taak in \(goal.title)",
                             text: "De orchestrator van dit doel neemt het op in zijn plan en legt dat opnieuw aan je voor.",
                             isOn: effectiveKind == .task) { kind = .task }
                }
            }
        }
    }

    // MARK: Details

    @ViewBuilder private var details: some View {
        if effectiveKind == .task, goals.count > 1 {
            FieldLabel(title: "Doel") {
                Picker("Doel", selection: $goalId) {
                    ForEach(goals) { Text($0.title).tag($0.goalId) }
                }
                .labelsHidden()
                .frame(maxWidth: 360)
            }
        }
        FieldLabel(title: effectiveKind == .task ? "Wat moet de orchestrator erbij doen?" : "Opdracht") {
            PromptEditor(text: $text, images: $images,
                         placeholder: areaId == nil ? "Kies eerst waar het hoort"
                             : effectiveKind == .goal ? "Wat wil je bereiken? De orchestrator maakt er een plan van."
                             : effectiveKind == .feature ? "Wat moet er gebeuren? Bijvoorbeeld: voeg een knop toe om de lijst als CSV te exporteren, met tests."
                             : "Bijvoorbeeld: voeg ook een migratie toe voor de bestaande gebruikers.",
                         height: 110...110, focusOnAppear: true)
        }
        if effectiveKind != .task, repoIds.count > 1 {
            FieldLabel(title: "Repo", caption: "Dit onderdeel zit in meer dan één repo.") {
                Picker("Repo", selection: $repoId) {
                    ForEach(repoIds, id: \.self) { id in Text(model.repo(id: id)?.name ?? "").tag(Optional(id)) }
                }
                .labelsHidden()
                .frame(maxWidth: 280)
            }
        }
        if effectiveKind == .feature {
            FieldLabel(title: "Model") {
                HStack(spacing: 10) {
                    Picker("Model", selection: $chosenModel) {
                        ForEach([ModelChoice.haiku, .sonnet, .opus]) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                    Text(hint(chosenModel)).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func hint(_ choice: ModelChoice) -> String {
        switch choice {
        case .haiku: String(localized: "snel en goedkoop, voor kleine klussen")
        case .sonnet: String(localized: "voor het meeste werk")
        case .opus: String(localized: "voor lastig werk")
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if let startError {
                Label(startError, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.signalRed)
                    .lineLimit(2)
            } else if starting {
                ProgressView().controlSize(.small)
            } else {
                Text(whereLine).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button("Annuleren") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(startLabel, action: start)
                .keyboardShortcut(.return, modifiers: .command)
                .buttonStyle(.borderedProminent)
                .disabled(!canStart)
        }
    }

    private var whereLine: String {
        guard let branch, let project else { return String(localized: "Nog geen plek gekozen") }
        var parts = [project.name, branch.area.displayName]
        if effectiveKind == .task, let goal { parts.append(goal.title) }
        return parts.joined(separator: " › ")
    }

    private var startLabel: String {
        guard let branch else { return String(localized: "Start") }
        switch effectiveKind {
        case .goal: return String(localized: "Start doel in \(branch.area.displayName)")
        case .feature: return String(localized: "Start feature in \(branch.area.displayName)")
        case .task: return String(localized: "Geef door aan de orchestrator")
        }
    }

    private var canStart: Bool {
        guard !starting, branch != nil, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return effectiveKind == .task ? goal != nil : repo != nil
    }

    // MARK: Actions

    private func setUp() {
        areaId = request.areaId.flatMap { workspace.area($0)?.id }
            ?? request.goalId.flatMap { id in workspace.node(id: "goal-\(id)")?.areaId }
        if areaId == nil, workspace.projects.count == 1 { areaId = workspace.projects.first?.areas.first?.id }
        goalId = request.goalId.flatMap { id in goals.contains { $0.goalId == id } ? id : nil } ?? goals.first?.goalId
        kind = request.kind
        repoId = repoIds.first
        chosenModel = repo?.defaultModel ?? .sonnet
    }

    private func start() {
        guard canStart, let areaId, let branch else { return }
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let place = whereLine
        switch effectiveKind {
        case .task:
            guard let goal, let goalId = goal.goalId else { return }
            model.addTask(goalId: goalId, text: prompt, images: images)
            model.showInTree(areaId: areaId, projectId: branch.area.projectId)
            model.selection = .goal(goalId)
            model.show(String(localized: "Doorgegeven aan de orchestrator van \(goal.title)."))
            dismiss()
        case .goal:
            guard let repo, let repoId = repo.id else { return }
            starting = true
            startError = nil
            Task {
                if let started = await model.giveGoal(repoId: repoId, areaId: areaId, text: prompt, images: images),
                   let id = started.id {
                    model.showInTree(areaId: areaId, projectId: branch.area.projectId)
                    model.selection = .goal(id)
                    model.show(String(localized: "Doel gestart in \(place). De orchestrator maakt eerst een plan."))
                    dismiss()
                } else {
                    startError = model.errorMessage
                    model.errorMessage = nil
                }
                starting = false
            }
        case .feature:
            guard let repo else { return }
            starting = true
            startError = nil
            let mode = model.settings.defaultPermissionMode
            let choice = chosenModel
            Task {
                do {
                    let name = try await model.freeBranch(for: prompt, in: repo)
                    model.showInTree(areaId: areaId, projectId: branch.area.projectId)
                    try await model.startSessionInNewWorktree(repo: repo, branch: name, prompt: prompt, images: images,
                                                              model: choice, mode: mode, waitForSlot: true, areaId: areaId)
                    model.show(String(localized: "Feature gestart in \(place), op \(choice.displayName), in een eigen worktree."))
                    dismiss()
                } catch {
                    startError = error.localizedDescription
                }
                starting = false
            }
        }
    }
}

/// An area to choose, as a chip.
private struct AreaChip: View {
    var name: String
    var isOn: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(name)
                .font(.callout)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .foregroundStyle(isOn ? Color.white : Color.primary)
                .background(isOn ? Color.accentColor : Color.clear, in: Capsule())
                .overlay(Capsule().strokeBorder(isOn ? Color.accentColor : Color(nsColor: .separatorColor)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// One kind of work, as a card with a radio dot.
private struct KindCard: View {
    var title: LocalizedStringKey
    var text: LocalizedStringKey
    var isOn: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isOn ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).fontWeight(.medium)
                    Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isOn ? Color.accentColor.opacity(0.08) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(isOn ? Color.accentColor : Color(nsColor: .separatorColor)))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
