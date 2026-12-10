import SwiftUI
import KestrelCore

/// *Voor jou* (Kaarten; PLAN fase 7): everything that waits for you, from every project, oldest
/// first, grouped by where it is. The focus panel shows one item big; once it is handled the next one comes.
struct InboxList: View {
    var workspace: Workspace

    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        let items = workspace.waiting
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Voor jou").font(.title3.weight(.semibold))
                Text(items.isEmpty ? String(localized: "alles afgehandeld")
                     : items.count == 1 ? String(localized: "1 wacht op jou · uit alle projecten")
                     : String(localized: "\(items.count) wachten op jou · uit alle projecten"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.top, 12)
            .padding(.bottom, 8)
            Divider()
            if items.isEmpty && model.recentlyHandled.isEmpty {
                ContentUnavailableView("Niets wacht op je", systemImage: "checkmark.circle",
                                       description: Text("Alles loopt. Kies links een project om mee te kijken."))
            } else {
                List(selection: $model.inboxSelection) {
                    ForEach(groups(items), id: \.label) { group in
                        Section(group.label) {
                            ForEach(group.items) { item in
                                WaitingRow(item: item).tag(item.id)
                            }
                        }
                    }
                    if !model.recentlyHandled.isEmpty {
                        Section("Net afgehandeld") {
                            ForEach(model.recentlyHandled.prefix(8)) { handled in
                                Button {
                                    if let node = workspace.node(id: handled.nodeId) { model.reveal(node) }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "checkmark").foregroundStyle(.signalGreen)
                                        Text(handled.title).lineLimit(1)
                                        Text(handled.kind.displayName).foregroundStyle(.secondary)
                                    }
                                    .font(.callout)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .selectionDisabled()
                            }
                        }
                    }
                }
                .listStyle(.inset)
            }
            Divider()
            Text("↑ ↓ kiezen · ⌘↩ toestaan")
                .font(.caption).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
        }
        .onChange(of: items) { old, new in model.waitingChanged(from: old, to: new) }
        .onAppear {
            if !items.contains(where: { $0.id == model.inboxSelection }) { model.inboxSelection = items.first?.id }
        }
    }

    /// "Project › Onderdeel" groups, in the order of their oldest item.
    private func groups(_ items: [WaitingItem]) -> [(label: String, items: [WaitingItem])] {
        var result: [(label: String, items: [WaitingItem])] = []
        for item in items {
            let label = workspace.place(projectId: item.projectId, areaId: item.areaId)
            if let index = result.firstIndex(where: { $0.label == label }) {
                result[index].items.append(item)
            } else {
                result.append((label, [item]))
            }
        }
        return result
    }
}

/// One item in *Voor jou*: its kind, what it belongs to, what it is about and how long it waits.
private struct WaitingRow: View {
    var item: WaitingItem

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle().fill(item.kind.tint).frame(width: 8, height: 8).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.kind.displayName).fontWeight(.semibold)
                    Spacer(minLength: 4)
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(Format.waiting(since: item.since, now: context.date))
                            .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                Text(item.title).lineLimit(1)
                if !item.detail.isEmpty {
                    Text(item.detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
        }
        .padding(.vertical, 3)
    }
}

/// The item *Voor jou* shows big: a request with the conversation that led to it (⌘↩ answers it), the plan or a
/// message of a goal, the changes of an own feature, or the agent that stopped with an error.
struct WaitingFocusView: View {
    var workspace: Workspace

    @Environment(AppModel.self) private var model
    @State private var showPullRequest = false

    private var items: [WaitingItem] { workspace.waiting }

    var body: some View {
        if let item = items.first(where: { $0.id == model.inboxSelection }) ?? items.first {
            VStack(spacing: 0) {
                header(item)
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                    .padding(.bottom, 12)
                Divider()
                content(item)
            }
            .id(item.id)
        } else {
            ContentUnavailableView("Niets wacht op je", systemImage: "checkmark.circle",
                                   description: Text("Alles loopt. Kies links een project om mee te kijken."))
        }
    }

    // MARK: Header

    private func header(_ item: WaitingItem) -> some View {
        let next = nextItem(after: item)
        return VStack(alignment: .leading, spacing: 6) {
            Crumb(parts: crumb(item))
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                SignalChip(text: Text(item.kind.displayName), tint: item.kind.tint).fixedSize()
                Text(item.title).font(.title2.weight(.semibold)).lineLimit(2)
                Spacer(minLength: 8)
                if let node = workspace.node(id: item.nodeId) {
                    Button("Toon in boom") { model.reveal(node) }
                        .help("Open dit in de boom van zijn onderdeel")
                }
            }
            HStack(spacing: 8) {
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    Text("Wacht \(Format.waiting(since: item.since, now: context.date))")
                }
                .foregroundStyle(.secondary)
                Spacer()
                if let next {
                    Button {
                        model.inboxSelection = next.id
                    } label: {
                        Text("Volgende: \(next.kind.displayName) · \(next.title)").lineLimit(1)
                    }
                    .controlSize(.small)
                }
            }
            .font(.callout)
        }
    }

    private func nextItem(after item: WaitingItem) -> WaitingItem? {
        guard items.count > 1, let index = items.firstIndex(of: item) else { return nil }
        return items[(index + 1) % items.count]
    }

    /// "Bus › Users › Inloggen met passkeys" for a subtask, "Bus › Users" otherwise.
    private func crumb(_ item: WaitingItem) -> [String] {
        var parts = [workspace.place(projectId: item.projectId, areaId: item.areaId)]
        if let goalId = item.goalId, let goal = workspace.node(id: "goal-\(goalId)"), goal.id != item.nodeId {
            parts.append(goal.title)
        }
        return parts
    }

    // MARK: Content

    @ViewBuilder private func content(_ item: WaitingItem) -> some View {
        switch item.reference {
        case .request:
            if let sessionId = item.sessionId, let session = model.session(id: sessionId),
               let runtime = model.sessions?.runtime(sessionId) {
                ConversationView(runtime: runtime, session: session, worktreePath: model.worktree(id: session.worktreeId)?.path ?? "")
                    .onAppear { model.sessions?.prepare(sessionId) }
            } else {
                missing
            }
        case .goal(let goalId):
            goal(goalId)
        case .card:
            if let goalId = item.goalId { goal(goalId) } else { missing }
        case .session(let sessionId):
            if let session = model.session(id: sessionId) {
                if item.kind == .review { review(session) } else { SessionView(session: session) }
            } else {
                missing
            }
        }
    }

    @ViewBuilder private func goal(_ goalId: Int64) -> some View {
        if let goal = model.orchestrator?.goals[goalId], let repo = model.repo(id: goal.repoId) {
            ScrollView {
                ActiveGoalView(repo: repo, goal: goal, goalId: goalId)
                    .environment(\.approvesFromKeyboard, true)
                    .padding(24)
                    .frame(maxWidth: 860, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let goal = model.orchestrator?.goalsToMerge.first(where: { $0.id == goalId }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(goal.title).font(.title2.weight(.semibold))
                    if let summary = goal.summary, !summary.isEmpty {
                        Card { MarkdownText(text: summary).textSelection(.enabled).padding(12) }
                    }
                    GoalMergeView(goal: goal)
                }
                .padding(24)
                .frame(maxWidth: 860, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            missing
        }
    }

    /// The changes of an own feature, to review and turn into a pull request.
    @ViewBuilder private func review(_ session: Session) -> some View {
        if let worktree = model.worktree(id: session.worktreeId), worktree.status != .removed,
           FileManager.default.fileExists(atPath: worktree.path), let store = model.reviewStore(for: session.worktreeId) {
            DiffView(session: session, worktree: worktree, store: store, runInTerminal: { command in
                let repo = model.repo(id: worktree.repoId)
                model.terminals.open(.command(command), worktree: worktree, repo: repo)
                if let node = workspace.node(sessionId: session.id ?? -1) { model.reveal(node) }
            }, commitAndPR: { showPullRequest = true })
            .task { if store.changes == nil { await store.refresh() } }
            .sheet(isPresented: $showPullRequest) { PullRequestSheet(session: session, worktree: worktree) }
        } else {
            SessionView(session: session)
        }
    }

    private var missing: some View {
        ContentUnavailableView("Dit is al afgehandeld", systemImage: "checkmark.circle")
    }
}

extension WaitingItem.Kind {
    var tint: Color {
        switch self {
        case .approval, .question, .plan, .goalPlan, .message, .model, .paused, .budget: .signalOrange
        case .goalDone: .signalGreen
        case .review: .signalPurple
        case .failed: .signalRed
        }
    }
}

extension Format {
    /// "6m", "2u 5m", or the date when it is older than a day.
    static func waiting(since date: Date, now: Date = Date()) -> String {
        now.timeIntervalSince(date) < 86_400 ? elapsed(since: date, now: now)
            : date.formatted(date: .abbreviated, time: .omitted)
    }
}

private struct ApprovesFromKeyboardKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// In *Voor jou*: the main button of a plan or message of a goal answers with ⌘↩.
    var approvesFromKeyboard: Bool {
        get { self[ApprovesFromKeyboardKey.self] }
        set { self[ApprovesFromKeyboardKey.self] = newValue }
    }
}
