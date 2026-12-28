import AppKit
import SwiftUI
import KestrelCore

/// The main window (spec, *Het hoofdscherm*): the tree on the left, the chosen agent, project,
/// Toezicht or Gebruik on the right; the status line with Toezicht, Gebruik and Instellingen in the toolbar.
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
                let tree = model.mainTree(workspace)
                NavigationSplitView {
                    TreeColumn(workspace: workspace, tree: tree)
                        .navigationSplitViewColumnWidth(min: 300, ideal: 340, max: 460)
                } detail: {
                    VStack(spacing: 0) {
                        if let report = model.crashNotice {
                            CrashStrip(report: report)
                            Divider()
                        }
                        FocusView(workspace: workspace)
                    }
                }
                .toolbar { toolbar(tree, workspace) }
            }
        }
        .frame(minWidth: 1100, minHeight: 660)
        .overlay(alignment: .bottom) { noticeBar }
        .overlay {
            if model.showSearch { SearchPanel() }
            if let folder = model.fileSearch { FileOpenPanel(folder: folder).id(folder) }
        }
        .sheet(isPresented: $model.showLinkRepo, onDismiss: { model.linkRepoProject = nil }) { LinkRepoSheet() }
        .sheet(item: $model.newWorktreeRepo) { NewWorktreeSheet(repo: $0) }
        .sheet(item: $model.repoSettings) { RepoSettingsSheet(repo: $0) }
        .sheet(item: $model.trustReview) { TrustReviewSheet(request: $0) }
        .sheet(isPresented: $model.showClaudeSetup) { ClaudeSetupSheet() }
        .sheet(isPresented: $model.showWelcome, onDismiss: { model.welcomeDismissed() }) { WelcomeSheet() }
        .sheet(isPresented: $model.showNewProject) { NewProjectSheet() }
        .sheet(item: $model.fetchFromGitHub) { FetchFromGitHubSheet(request: $0) }
        .sheet(item: $model.crashSheet) { CrashReportSheet(report: $0) }
        .sheet(item: $model.filePreview) { FilePreviewSheet(preview: $0) }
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

    @ToolbarContentBuilder private func toolbar(_ tree: MainTree, _ workspace: Workspace) -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            StatusLine(busy: tree.counts.busy, waiting: workspace.blocking.count, failed: workspace.failedCount,
                       reviews: workspace.reviews.count)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button {
                model.showToezicht()
            } label: {
                Label("Toezicht", systemImage: "eye")
            }
            .help("Toezicht (⌘1)")
            .overlay(alignment: .topTrailing) {
                if model.toezichtAttention > 0 {
                    Circle().fill(Color.signalOrange).frame(width: 7, height: 7).offset(x: 2, y: -1)
                        .allowsHitTesting(false)
                }
            }
            Button {
                model.showUsage()
            } label: {
                Label("Gebruik", systemImage: "chart.bar")
            }
            .help("Gebruik (⌘2)")
            Button {
                openSettings()
            } label: {
                Label("Instellingen", systemImage: "gearshape")
            }
            .help("Instellingen (⌘,)")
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

/// "● 4 bezig ● 2 wachten op jou ● 1 klaar voor review · 5 uur 42%" in the toolbar; a click goes to what waits.
/// *Wachten op jou* is what an agent stands still for, failed agents included: the same number as *Voor jou*, the
/// menu bar and the Dock.
private struct StatusLine: View {
    var busy: Int
    var waiting: Int
    var failed: Int
    var reviews: Int

    @Environment(AppModel.self) private var model

    var body: some View {
        Button {
            model.openWaiting()
        } label: {
            HStack(spacing: 10) {
                part(busy == 1 ? String(localized: "1 bezig") : String(localized: "\(busy) bezig"),
                     color: busy > 0 ? .signalGreen : .secondary)
                if let queued = model.sessions?.queue.count, queued > 0 {
                    part(String(localized: "\(queued) in wachtrij"), color: .secondary)
                }
                if waiting > 0 {
                    part(waiting == 1 ? String(localized: "1 wacht op jou") : String(localized: "\(waiting) wachten op jou"),
                         color: .signalOrange)
                }
                if failed > 0 {
                    part(String(localized: "waarvan \(failed) fout"), color: .signalRed)
                }
                if reviews > 0 {
                    part(String(localized: "\(reviews) klaar voor review"), color: .signalPurple)
                }
                if let five = model.sessions?.rateLimit?.fiveHourUtilization {
                    Text("5 uur \(Int((five * 100).rounded()))%")
                        .foregroundStyle(five >= 0.8 ? Color.signalOrange : Color.secondary)
                }
            }
            .font(.callout)
            .monospacedDigit()
            .padding(.horizontal, 6)
        }
        .buttonStyle(.plain)
        .help("Naar wat op je wacht (⌘3)")
    }

    private func part(_ text: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 7, height: 7)
            Text(text).foregroundStyle(.secondary)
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
