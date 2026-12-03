import AppKit
import SwiftUI
import KestrelCore

/// The main window: sidebar repo → worktree, and the selected repo or worktree.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var model = model
        Group {
            if let error = model.startupError {
                ContentUnavailableView("Kestrel kan niet starten", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                NavigationSplitView {
                    SidebarView()
                        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
                } detail: {
                    detail
                }
            }
        }
        .frame(minWidth: 980, minHeight: 640)
        .overlay(alignment: .bottom) { noticeBar }
        .sheet(isPresented: $model.showLinkRepo) { LinkRepoSheet() }
        .sheet(item: $model.newWorktreeRepo) { NewWorktreeSheet(repo: $0) }
        .sheet(item: $model.repoSettings) { RepoSettingsSheet(repo: $0) }
        .sheet(item: $model.trustReview) { TrustReviewSheet(request: $0) }
        .sheet(isPresented: $model.showClaudeSetup) { ClaudeSetupSheet() }
        .sheet(item: $model.newSession) { NewSessionSheet(request: $0) }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                WaitingMenu()
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.newSession = NewSessionRequest(repoId: model.selectedRepoId)
                } label: {
                    Label("Nieuwe sessie", systemImage: "square.and.pencil")
                }
                .help("Nieuwe sessie (⌘N)")
                .disabled(model.repos.isEmpty)
            }
        }
        .alert("Dat lukte niet", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onAppear {
            model.applyTheme()
            model.openSettingsAction = { openSettings() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reload()
        }
        .onChange(of: model.selection) { Task { await model.refreshStatus() } }
        .onChange(of: model.sessions?.isBusy) { model.updateKeepAwake() }
        .task {
            // Until the file watcher arrives, keep git status roughly current.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(10))
                if NSApp.isActive { await model.refreshStatus() }
            }
        }
    }

    @ViewBuilder private var detail: some View {
        switch model.selection {
        case .repo(let id):
            if let repo = model.repo(id: id) { RepoOverviewView(repo: repo).id(id) } else { placeholder }
        case .conflictOverview(let id):
            if let repo = model.repo(id: id) { ConflictOverviewView(repo: repo).id(id) } else { placeholder }
        case .worktree(let id):
            if let worktree = model.worktree(id: id) { WorktreeDetailView(worktree: worktree).id(id) } else { placeholder }
        case .session(let id):
            if let session = model.session(id: id) { SessionView(session: session).id(id) } else { placeholder }
        case nil:
            placeholder
        }
    }

    @ViewBuilder private var placeholder: some View {
        if model.repos.isEmpty {
            ContentUnavailableView {
                Label("Nog geen repo's", systemImage: "point.3.connected.trianglepath.dotted")
            } description: {
                Text("Koppel een git-repo. Daarna maak je per taak een worktree, zodat sessies elkaar niet in de weg zitten.")
            } actions: {
                Button("Repo koppelen…") { model.showLinkRepo = true }
            }
        } else {
            ContentUnavailableView("Kies een repo of worktree", systemImage: "sidebar.left",
                                   description: Text("Je repo's en hun worktrees staan links."))
        }
    }

    @ViewBuilder private var noticeBar: some View {
        if let notice = model.notice {
            Text(notice)
                .font(.callout)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color(nsColor: .separatorColor)))
                .padding(.bottom, 16)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(.default, value: model.notice)
        }
    }
}

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @State private var collapsed: Set<Int64> = []

    var body: some View {
        @Bindable var model = model
        List(selection: $model.selection) {
            Section("Repositories") {
                // One flat list with keys per kind: repo, worktree and session ids overlap, and nested
                // ForEach in a List mixes up rows with the same id.
                ForEach(items) { item in
                    switch item {
                    case .repo(let repo):
                        repoRow(repo, expanded: !collapsed.contains(repo.id ?? -1))
                            .tag(AppModel.Selection.repo(repo.id ?? -1))
                    case .conflictOverview(let repo):
                        conflictOverviewRow(repo)
                            .padding(.leading, 22)
                            .tag(AppModel.Selection.conflictOverview(repo.id ?? -1))
                    case .worktree(let worktree):
                        worktreeRow(worktree)
                            .padding(.leading, 22)
                            .tag(AppModel.Selection.worktree(worktree.id ?? -1))
                    case .session(let session):
                        SessionRow(session: session)
                            .padding(.leading, 40)
                            .tag(AppModel.Selection.session(session.id ?? -1))
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                if let update = model.updates.available {
                    Button {
                        model.showUpdates()
                    } label: {
                        Label("Kestrel \(update.version.description) is beschikbaar", systemImage: "arrow.down.circle.fill")
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.borderless)
                    .help("Instellingen › Updates")
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                }
                if let summary = sessionSummary {
                    Text(summary)
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                }
                Button {
                    model.showLinkRepo = true
                } label: {
                    Label("Repo koppelen…", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .padding(12)
            }
            .background(.bar)
        }
    }

    private enum Item: Identifiable {
        case repo(Repo)
        case conflictOverview(Repo)
        case worktree(Worktree)
        case session(Session)

        var id: String {
            switch self {
            case .repo(let repo): "repo-\(repo.id ?? -1)"
            case .conflictOverview(let repo): "conflictOverview-\(repo.id ?? -1)"
            case .worktree(let worktree): "worktree-\(worktree.id ?? -1)"
            case .session(let session): "session-\(session.id ?? -1)"
            }
        }
    }

    private var items: [Item] {
        var result: [Item] = []
        for repo in model.repos {
            result.append(.repo(repo))
            guard let id = repo.id, !collapsed.contains(id) else { continue }
            result.append(.conflictOverview(repo))
            for worktree in model.worktrees[id] ?? [] {
                result.append(.worktree(worktree))
                result += model.openSessions(worktreeId: worktree.id ?? -1).map(Item.session)
            }
        }
        return result
    }

    /// "1 van 3 bezig · 1 in wachtrij · 2 wachten op jou".
    private var sessionSummary: String? {
        guard let sessions = model.sessions else { return nil }
        let active = sessions.activeCount
        let queued = sessions.queue.count
        let waiting = sessions.openRequests.count
        guard active > 0 || queued > 0 || waiting > 0 || sessions.pausedUntil != nil else { return nil }
        var parts = [String(localized: "\(active) van \(model.settings.maxParallel) bezig")]
        if queued > 0 { parts.append(String(localized: "\(queued) in wachtrij")) }
        if waiting > 0 { parts.append(waiting == 1 ? String(localized: "1 wacht op jou") : String(localized: "\(waiting) wachten op jou")) }
        if let until = sessions.pausedUntil {
            parts.append(String(localized: "limiet tot \(until.formatted(date: .omitted, time: .shortened))"))
        }
        return parts.joined(separator: " · ")
    }

    private func repoRow(_ repo: Repo, expanded: Bool) -> some View {
        let id = repo.id ?? -1
        return HStack(spacing: 4) {
            Button {
                if expanded { collapsed.insert(id) } else { collapsed.remove(id) }
            } label: {
                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(expanded ? "Inklappen" : "Uitklappen")
            .accessibilityLabel(expanded ? "Inklappen" : "Uitklappen")
            Label(repo.name, systemImage: "folder")
            Spacer()
            Text("\(model.worktrees[id]?.count ?? 0)")
                .font(.caption).foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .contextMenu {
            Button("Nieuwe worktree…") { model.newWorktreeRepo = repo }
            Button("Repo-instellingen…") { model.repoSettings = repo }
            Button("Open in Finder") { model.openInFinder(repo.url) }
        }
    }

    /// The conflict overview of a repo, with how many things need a look.
    private func conflictOverviewRow(_ repo: Repo) -> some View {
        let id = repo.id ?? -1
        let count = model.conflictOverview?.signals[id]?.attentionCount ?? 0
        return HStack(spacing: 4) {
            Label("Conflictoverzicht", systemImage: "light.beacon.max")
            Spacer()
            if model.conflictOverview?.scanning.contains(id) == true, model.conflictOverview?.signals[id] == nil {
                ProgressView().controlSize(.mini)
            } else if count > 0 {
                Text(verbatim: "\(count)")
                    .font(.caption2.weight(.bold)).monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Color.orange, in: Capsule())
                    .help(count == 1 ? "1 punt vraagt aandacht" : "\(count) punten vragen aandacht")
            }
        }
        .contextMenu {
            Button("Nu ophalen en controleren") { Task { await model.conflictOverview?.refresh(repoId: id) } }
        }
    }

    /// "botst" or "5 achter" next to a worktree, from the conflict overview.
    @ViewBuilder private func signalMarker(_ worktree: Worktree) -> some View {
        let id = worktree.id ?? -1
        if let signals = model.conflictOverview?.signals[worktree.repoId] {
            if signals.hasConflict(id) {
                Label("botst", systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.caption2).foregroundStyle(.orange)
                    .help("Botst met main of een andere worktree; zie het conflictoverzicht")
            } else if let behind = signals.worktree(id)?.behind, behind > 0 {
                Text("\(behind) achter")
                    .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    .help("\(behind) commits achter op \(signals.base)")
            }
        }
    }

    @ViewBuilder private func ciIcon(_ summary: ChecksSummary?) -> some View {
        switch summary {
        case .passed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("CI geslaagd")
        case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).help("CI rood")
        case .pending: Image(systemName: "clock").foregroundStyle(.orange).help("CI bezig")
        case .some(.none), nil: Image(systemName: "arrow.triangle.pull").foregroundStyle(.secondary)
        }
    }

    private func worktreeRow(_ worktree: Worktree) -> some View {
        let running = model.runningSetups.contains(worktree.id ?? -1)
        let hasSessions = !model.openSessions(worktreeId: worktree.id ?? -1).isEmpty
        return VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 4) {
                Text(worktree.branch).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                signalMarker(worktree)
            }
            HStack(spacing: 4) {
                if running {
                    ProgressView().controlSize(.mini)
                    Text("Setup loopt")
                } else if worktree.setupState == .failed {
                    Text("Setup mislukt").foregroundStyle(.red)
                } else if worktree.status == .prOpen, let number = worktree.prNumber {
                    let summary = model.pullRequests?.statuses[worktree.id ?? -1]?.summary
                    ciIcon(summary)
                    Text("PR #\(number)")
                } else if worktree.status == .merged {
                    Image(systemName: "arrow.triangle.merge").foregroundStyle(.purple)
                    Text("Gemerged")
                } else if !hasSessions {
                    Text("Nog geen sessie")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 1)
        .contextMenu {
            Button("Nieuwe sessie…") { model.newSession = NewSessionRequest(worktreeId: worktree.id) }
            Button("Open in Finder") { model.openInFinder(worktree.url) }
        }
    }
}

/// The bell in the toolbar: what waits for you, and a jump to it.
private struct WaitingMenu: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let open = model.sessions?.openRequests ?? []
        Menu {
            if open.isEmpty {
                Text("Niets wacht op jou")
            }
            ForEach(open, id: \.requestId) { record in
                Button {
                    model.selection = .session(record.sessionId)
                } label: {
                    Text(verbatim: "\(model.session(id: record.sessionId)?.title ?? String(localized: "Sessie")) \(record.request.wantsTo)")
                }
            }
        } label: {
            Label(Self.waitingText(open.count), systemImage: open.isEmpty ? "bell" : "bell.badge.fill")
        }
        .help(Self.waitingText(open.count))
    }

    private static func waitingText(_ count: Int) -> LocalizedStringKey {
        switch count {
        case 0: "Niets wacht op jou"
        case 1: "1 wacht op jou"
        default: "\(count) wachten op jou"
        }
    }
}

/// A session in the sidebar: status dot, title, and the time it has been busy or its status.
private struct SessionRow: View {
    var session: Session

    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 6) {
            if session.status == .queued {
                Image(systemName: "clock").font(.caption2).foregroundStyle(.secondary)
            } else {
                Circle().fill(session.status.tint).frame(width: 7, height: 7)
            }
            Text(session.title)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 4)
            trailing
        }
        .font(.callout)
        .contextMenu {
            if model.sessions?.runtime(session.id ?? -1)?.turnActive == true {
                Button("Pauzeer") { model.sessions?.interrupt(session.id ?? -1) }
            }
            Button("Stop") { model.sessions?.stop(session.id ?? -1) }
            Button("Archiveren") { model.sessions?.archive(session.id ?? -1) }
        }
    }

    @ViewBuilder private var trailing: some View {
        if session.status == .running, let since = model.sessions?.runtime(session.id ?? -1)?.turnStartedAt {
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(Format.elapsed(since: since, now: context.date))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        } else if session.status != .idle {
            StatusBadge(status: session.status)
        }
    }
}
