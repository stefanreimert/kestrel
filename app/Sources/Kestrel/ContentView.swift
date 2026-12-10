import AppKit
import SwiftUI
import KestrelCore

/// The main window (PLAN fase 7): the sidebar with Toezicht, *Voor jou* and the projects; the tree
/// or *Voor jou* beside a focus panel, or the board.
struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var model = model
        Group {
            if let error = model.startupError {
                ContentUnavailableView("Kestrel kan niet starten", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                let workspace = model.workspace
                if model.scope == .usage {
                    NavigationSplitView {
                        WorkspaceSidebar(workspace: workspace)
                            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
                    } detail: {
                        UsageView()
                    }
                } else if model.layout == .board {
                    NavigationSplitView {
                        WorkspaceSidebar(workspace: workspace)
                            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
                    } detail: {
                        BoardView(workspace: workspace)
                    }
                } else {
                    NavigationSplitView {
                        WorkspaceSidebar(workspace: workspace)
                            .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
                    } content: {
                        Group {
                            if model.scope == .inbox {
                                InboxList(workspace: workspace)
                            } else {
                                AgentTreeView(workspace: workspace)
                            }
                        }
                        .navigationSplitViewColumnWidth(min: 290, ideal: 370, max: 560)
                    } detail: {
                        FocusView(workspace: workspace)
                    }
                }
            }
        }
        .frame(minWidth: 1100, minHeight: 660)
        .overlay(alignment: .bottom) { noticeBar }
        .overlay {
            if model.showSearch { SearchPanel() }
        }
        .sheet(isPresented: $model.showLinkRepo, onDismiss: { model.linkRepoProject = nil }) { LinkRepoSheet() }
        .sheet(item: $model.newWorktreeRepo) { NewWorktreeSheet(repo: $0) }
        .sheet(item: $model.repoSettings) { RepoSettingsSheet(repo: $0) }
        .sheet(item: $model.trustReview) { TrustReviewSheet(request: $0) }
        .sheet(isPresented: $model.showClaudeSetup) { ClaudeSetupSheet() }
        .sheet(isPresented: $model.showWelcome, onDismiss: { model.closeWelcome() }) { WelcomeSheet() }
        .sheet(item: $model.newSession) { NewSessionSheet(request: $0) }
        .sheet(item: $model.newWork) { NewWorkSheet(request: $0) }
        .sheet(isPresented: $model.showNewProject) { NewProjectSheet() }
        .sheet(item: $model.fetchFromGitHub) { FetchFromGitHubSheet(request: $0) }
        .sheet(item: $model.editingArea) { AreaEditorSheet(request: $0) }
        .toolbar { toolbar }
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

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        @Bindable var model = model
        ToolbarItem(placement: .principal) {
            Picker("Weergave", selection: $model.layout) {
                Text("Boom").tag(AppModel.Layout.tree)
                Text("Bord").tag(AppModel.Layout.board)
            }
            .pickerStyle(.segmented)
            .fixedSize()
            .help("De boom per onderdeel, of het bord met de features per status")
        }
        ToolbarItem(placement: .primaryAction) {
            StatusLine()
        }
        ToolbarItem(placement: .primaryAction) {
            NewWorkButton()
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

/// "3 agents bezig · 2 wachten op jou" in the toolbar; a click opens *Voor jou*.
private struct StatusLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let workspace = model.workspace
        let busy = workspace.busyCount
        let waiting = workspace.waiting.count
        Button {
            model.openInbox()
        } label: {
            HStack(spacing: 6) {
                Circle().fill(busy > 0 ? Color.signalGreen : Color.secondary).frame(width: 7, height: 7)
                Text(Self.text(busy: busy, waiting: waiting, queued: model.sessions?.queue.count ?? 0,
                               fiveHour: model.sessions?.rateLimit?.fiveHourUtilization))
                    .monospacedDigit()
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .help("Voor jou openen")
    }

    static func text(busy: Int, waiting: Int, queued: Int, fiveHour: Double? = nil) -> String {
        var parts = [busy == 1 ? String(localized: "1 agent bezig") : String(localized: "\(busy) agents bezig")]
        if queued > 0 { parts.append(String(localized: "\(queued) in wachtrij")) }
        parts.append(waiting == 1 ? String(localized: "1 wacht op jou") : String(localized: "\(waiting) wachten op jou"))
        if let fiveHour { parts.append(String(localized: "5 uur \(Int((fiveHour * 100).rounded()))%")) }
        return parts.joined(separator: " · ")
    }
}

/// *+ Nieuw* (⌘N), or *+ Nieuw in Users* when an area is in view.
struct NewWorkButton: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let area = model.contextAreaId.flatMap { model.area(id: $0) }
        Button {
            model.openNewWork()
        } label: {
            Label(area.map { String(localized: "Nieuw in \($0.displayName)") } ?? String(localized: "Nieuw"), systemImage: "plus")
                .labelStyle(.titleAndIcon)
        }
        .help("Een doel, een eigen feature of een taak bij een lopend doel (⌘N)")
        .disabled(model.projects.isEmpty)
    }
}

// MARK: - Sidebar

/// Toezicht, *Voor jou* with its count, and the projects with their areas and how much runs there.
struct WorkspaceSidebar: View {
    var workspace: Workspace

    @Environment(AppModel.self) private var model

    var body: some View {
        List(selection: Binding(get: { model.scope }, set: { if let scope = $0 { model.show(scope) } })) {
            Section {
                toezichtRow.tag(AppModel.Scope.toezicht)
                inboxRow.tag(AppModel.Scope.inbox)
                Label("Gebruik", systemImage: "chart.bar").tag(AppModel.Scope.usage)
            }
            Section("Projecten") {
                // One flat list: project and area ids overlap, and nested ForEach in a List mixes up rows with the
                // same id.
                ForEach(rows) { row in
                    switch row {
                    case .project(let project): projectRow(project).tag(AppModel.Scope.project(project.id))
                    case .area(let area): areaRow(area).tag(AppModel.Scope.area(area.id))
                    }
                }
                Button {
                    model.showNewProject = true
                } label: {
                    Label("Nieuw project…", systemImage: "plus")
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .selectionDisabled()
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { footer }
    }

    private enum Row: Identifiable {
        case project(ProjectBranch)
        case area(AreaBranch)

        var id: String {
            switch self {
            case .project(let project): "project-\(project.id)"
            case .area(let area): "area-\(area.id)"
            }
        }
    }

    private var rows: [Row] {
        workspace.projects.flatMap { project in [Row.project(project)] + project.areas.map(Row.area) }
    }

    private var toezichtRow: some View {
        let attention = (model.supervisor?.attentionCount ?? 0)
            + model.repos.compactMap { $0.id.flatMap { model.signalMonitor?.signals[$0]?.attentionCount } }.reduce(0, +)
        return HStack {
            Label("Toezicht", systemImage: "eye")
            Spacer()
            if attention > 0 {
                CountBadge(count: attention, tint: .signalOrange)
                    .help(attention == 1 ? "1 punt vraagt aandacht" : "\(attention) punten vragen aandacht")
            }
        }
    }

    private var inboxRow: some View {
        let count = workspace.waiting.count
        return HStack {
            Label {
                Text("Voor jou")
            } icon: {
                Image(systemName: count > 0 ? "circle.fill" : "circle")
                    .foregroundStyle(count > 0 ? Color.signalOrange : Color.secondary)
                    .imageScale(.small)
            }
            Spacer()
            if count > 0 { CountBadge(count: count, tint: .signalOrange) }
        }
    }

    private func projectRow(_ branch: ProjectBranch) -> some View {
        let busy = workspace.busyCount(branch.nodes)
        return HStack(spacing: 6) {
            Label {
                Text(branch.project.name).fontWeight(.medium).lineLimit(1)
            } icon: {
                RoundedRectangle(cornerRadius: 3)
                    .fill(branch.project.color.tint)
                    .frame(width: 10, height: 10)
            }
            Spacer(minLength: 4)
            busyText(busy)
        }
        .contextMenu {
            Button("Project-overzicht") { model.show(.project(branch.id)) }
            Button("Onderdeel toevoegen…") {
                model.editingArea = AreaEditRequest(area: Area(projectId: branch.id, name: ""))
            }
            Button("Repo toevoegen…") {
                model.linkRepoProject = branch.id
                model.showLinkRepo = true
            }
        }
    }

    private func areaRow(_ branch: AreaBranch) -> some View {
        let busy = workspace.busyCount(branch.nodes)
        let waiting = !workspace.waiting(areaId: branch.id).isEmpty
        return HStack(spacing: 6) {
            Text(branch.area.displayName)
                .lineLimit(1)
                .foregroundStyle(branch.area.isCross ? .secondary : .primary)
            Spacer(minLength: 4)
            if waiting {
                Circle().fill(Color.signalOrange).frame(width: 6, height: 6)
                    .help("Hier wacht iets op jou")
            }
            busyText(busy)
        }
        .padding(.leading, 18)
        .contextMenu {
            Button("Nieuw doel…") { model.newWork = NewWorkRequest(areaId: branch.id, kind: .goal) }
            Button("Nieuwe eigen feature…") { model.newWork = NewWorkRequest(areaId: branch.id, kind: .feature) }
            Divider()
            Button("Onderdeel bewerken…") { model.editingArea = AreaEditRequest(area: branch.area) }
        }
    }

    private func busyText(_ busy: Int) -> some View {
        Text(busy > 0 ? "\(busy)" : String(localized: "stil"))
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .help(busy == 1 ? "1 agent bezig" : busy > 1 ? "\(busy) agents bezig" : "Niets bezig")
    }

    private var footer: some View {
        VStack(spacing: 0) {
            if let update = model.updates.available {
                Divider()
                Button {
                    model.showUpdates()
                } label: {
                    Label("Kestrel \(update.version.description) is beschikbaar", systemImage: "arrow.down.circle.fill")
                        .font(.caption)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderless)
                .help("Instellingen › Updates")
                .padding(12)
                .background(.bar)
            }
        }
    }
}

/// A small coloured count, as next to Toezicht and *Voor jou*.
struct CountBadge: View {
    var count: Int
    var tint: Color

    var body: some View {
        Text(verbatim: "\(count)")
            .font(.caption2.weight(.bold)).monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 1)
            .background(tint, in: Capsule())
    }
}

extension ProjectColor {
    var tint: Color {
        switch self {
        case .blue: .signalBlue
        case .green: .signalGreen
        case .orange: .projectRust
        case .purple: .signalPurple
        case .gray: .gray
        }
    }
}
