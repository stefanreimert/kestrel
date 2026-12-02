import AppKit
import SwiftUI
import KestrelCore

/// The main window: sidebar repo → worktree, and the selected repo or worktree.
struct ContentView: View {
    @Environment(AppModel.self) private var model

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
        .alert("Dat lukte niet", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .onAppear { model.applyTheme() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reload()
        }
        .onChange(of: model.selection) { Task { await model.refreshStatus() } }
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
                ForEach(model.repos) { repo in
                    let id = repo.id ?? -1
                    repoRow(repo, expanded: !collapsed.contains(id))
                        .tag(AppModel.Selection.repo(id))
                    if !collapsed.contains(id) {
                        ForEach(model.worktrees[id] ?? []) { worktree in
                            worktreeRow(worktree)
                                .padding(.leading, 22)
                                .tag(AppModel.Selection.worktree(worktree.id ?? -1))
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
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

    private func worktreeRow(_ worktree: Worktree) -> some View {
        let running = model.runningSetups.contains(worktree.id ?? -1)
        return VStack(alignment: .leading, spacing: 1) {
            Text(worktree.branch).lineLimit(1).truncationMode(.middle)
            HStack(spacing: 4) {
                if running {
                    ProgressView().controlSize(.mini)
                    Text("Setup loopt")
                } else if worktree.setupState == .failed {
                    Text("Setup mislukt").foregroundStyle(.red)
                } else {
                    Text("Nog geen sessie")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 1)
        .contextMenu {
            Button("Open in Finder") { model.openInFinder(worktree.url) }
        }
    }
}
