import SwiftUI
import KestrelCore

/// *Klaar om te mergen* (Mergen.html; PLAN fase 9 task 7): the orchestrator's order of the pull requests with a
/// note per feature, how to merge, cleaning up afterwards and what the goal cost.
struct GoalMergeView: View {
    var goal: OrchestratorGoal

    @Environment(AppModel.self) private var model
    @State private var method = MergeMethod.squash
    @State private var cleanUp = true

    private var goalId: Int64 { goal.id ?? -1 }

    var body: some View {
        let tasks = (try? model.database?.tasks(goalId: goalId)) ?? []
        if let plan = goal.mergePlan {
            VStack(alignment: .leading, spacing: 14) {
                Card {
                    VStack(alignment: .leading, spacing: 10) {
                        header(plan)
                        if let note = plan.note, !note.isEmpty {
                            Text(note).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                                if index > 0 { Divider() }
                                stepRow(step, task: tasks.first { $0.id == step.taskId })
                            }
                        }
                        if let problem = plan.problem, plan.state == .stopped {
                            Label(problem, systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.signalRed)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if plan.waitsForUser {
                            Divider()
                            choices(plan, tasks: tasks)
                        } else {
                            stateLine(plan)
                        }
                    }
                    .padding(14)
                }
                costs(tasks)
            }
            .onAppear {
                if let chosen = plan.method { method = chosen }
            }
        }
    }

    private func header(_ plan: MergePlan) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Klaar om te mergen").font(.headline)
            switch plan.state {
            case .proposed: Text("voorstel van de orchestrator").font(.callout).foregroundStyle(.secondary)
            case .stopped: SignalChip(text: Text("Gestopt"), tint: .signalRed).fixedSize()
            case .merging: SignalChip(text: Text("Wordt gemerged"), tint: .signalBlue).fixedSize()
            case .merged: SignalChip(text: Text("Gemerged"), tint: .signalGreen).fixedSize()
            case .byUser: SignalChip(text: Text("Je merget zelf"), tint: .gray).fixedSize()
            }
        }
    }

    private func stepRow(_ step: MergePlan.Step, task: OrchestratorTask?) -> some View {
        let worktree = task?.worktreeId.flatMap { model.worktree(id: $0) }
        let status = worktree?.id.flatMap { model.pullRequests?.statuses[$0] }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: task?.label ?? "?")
                .font(.headline.monospacedDigit())
                .frame(minWidth: 22, alignment: .trailing)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(task?.title ?? String(localized: "Deeltaak bestaat niet meer")).fontWeight(.medium)
                    if let number = worktree?.prNumber {
                        if let link = (status?.info.url ?? worktree?.prUrl).flatMap(URL.init(string:)) {
                            Link("#\(number)", destination: link)
                        } else {
                            Text(verbatim: "#\(number)").foregroundStyle(.secondary)
                        }
                    }
                }
                if let note = step.note, !note.isEmpty {
                    Text(note).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 8)
            if step.mergedAt != nil || worktree?.status == .merged {
                Label("Gemerged", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(.signalGreen)
            } else if let status {
                ChecksLabel(summary: status.summary)
            }
            if let id = worktree?.id, worktree?.status != .removed {
                Button("Bekijken") { model.selection = .worktree(id) }.controlSize(.small)
            }
        }
        .padding(.vertical, 8)
    }

    private func choices(_ plan: MergePlan, tasks: [OrchestratorTask]) -> some View {
        let open = plan.steps.filter { $0.mergedAt == nil }.count
        return VStack(alignment: .leading, spacing: 10) {
            Text("Hoe mergen").font(.callout.weight(.semibold))
            Picker("Hoe mergen", selection: $method) {
                Text("Squash per feature").tag(MergeMethod.squash)
                Text("Merge-commit per feature").tag(MergeMethod.mergeCommit)
                Text("Zelf mergen op GitHub, Kestrel ruimt daarna op").tag(MergeMethod.github)
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
            Toggle(open == 1 ? String(localized: "Na het mergen de worktree opruimen")
                   : String(localized: "Na het mergen \(open) worktrees opruimen"), isOn: $cleanUp)
                .help("Nooit een worktree met wijzigingen die nog niet gecommit zijn")
            HStack(spacing: 8) {
                Button("Eerst zelf bekijken") {
                    let first = plan.steps.first { $0.mergedAt == nil }
                    if let id = tasks.first(where: { $0.id == first?.taskId })?.worktreeId { model.selection = .worktree(id) }
                }
                Button(method == .github ? String(localized: "Zelf mergen") : String(localized: "Mergen in deze volgorde")) {
                    let (method, cleanUp, goalId) = (method, cleanUp, goalId)
                    Task { await model.orchestrator?.merge(goalId: goalId, method: method, cleanUp: cleanUp) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder private func stateLine(_ plan: MergePlan) -> some View {
        switch plan.state {
        case .merging:
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Kestrel merget de pull requests één voor één…").foregroundStyle(.secondary)
            }
        case .merged:
            Text("Alle pull requests zijn gemerged.").foregroundStyle(.secondary)
        case .byUser:
            Text("Je merget zelf op GitHub. Kestrel ziet de merges en ruimt daarna op.").foregroundStyle(.secondary)
        case .proposed, .stopped:
            EmptyView()
        }
    }

    /// *Kosten van dit doel*: per feature and for the orchestrator.
    private func costs(_ tasks: [OrchestratorTask]) -> some View {
        let report = model.costs
        let status = report.budgetStatus(goal: goal)
        return Card {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Kosten van dit doel").fontWeight(.semibold)
                    Spacer()
                    Text("\(Money.format(status.spentUsd)) van \(Money.format(status.budgetUsd))")
                        .monospacedDigit()
                }
                ForEach(tasks) { task in
                    HStack {
                        Text(verbatim: "\(task.label) · \(task.title)").lineLimit(1)
                        Spacer()
                        Text(Money.format(report.task(task))).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .font(.callout)
                }
                HStack {
                    Text("Orchestrator")
                    Spacer()
                    Text(Money.format(report.orchestrator(goal: goal))).monospacedDigit().foregroundStyle(.secondary)
                }
                .font(.callout)
                Text("Geschat: wat het werk via de API gekost zou hebben.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(14)
        }
    }
}
