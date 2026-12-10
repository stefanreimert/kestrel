import SwiftUI
import KestrelCore

/// Werkruimte · Worktree (NieuweWorktree.html): setup result and log, starting a session, its sessions, and
/// removing the worktree.
struct WorktreeDetailView: View {
    var worktree: Worktree

    @Environment(AppModel.self) private var model
    @State private var task = ""
    @State private var taskImages: [PromptImage] = []
    @State private var confirmRemove = false

    private var id: Int64 { worktree.id ?? -1 }
    private var repo: Repo? { model.repo(id: worktree.repoId) }
    private var row: WorktreeRow? { model.row(for: worktree) }
    private var isRunning: Bool { model.runningSetups.contains(id) }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    banners
                    composer
                    sessionsSection
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            ScrollView {
                sidePanel.padding(20)
            }
            .frame(width: 320)
        }
        .confirmationDialog("Worktree \(worktree.branch) verwijderen?", isPresented: $confirmRemove) {
            Button("Verwijderen", role: .destructive) { Task { await model.remove(worktree) } }
            Button("Annuleren", role: .cancel) {}
        } message: {
            Text("De map \(Format.path(worktree.path)) wordt verwijderd. De branch blijft bestaan zolang die niet gemerged is.")
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(repo?.name ?? "") › \(worktree.branch) › \(Format.path(worktree.path))")
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(worktree.branch).font(.largeTitle.weight(.semibold))
                    Text(model.openSessions(worktreeId: id).isEmpty ? "Worktree · geen sessie" : "Worktree")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Open in Finder") { model.openInFinder(worktree.url) }
            }
        }
    }

    // MARK: Banners

    @ViewBuilder private var banners: some View {
        VStack(alignment: .leading, spacing: 8) {
            if row?.isMissing == true {
                Banner(style: .warning, text: "De map van deze worktree bestaat niet meer. Verwijder hem om git en Kestrel op te ruimen.")
            }
            setupBanner
            if let repo, model.worktreeTrust[id] == .changedSinceTrust {
                Banner(style: .warning, text: "Wat de repo meebrengt is in deze worktree anders dan toen je hem vertrouwde.") {
                    Button("Bekijk…") { model.trustReview = TrustReviewRequest(repo: repo, folder: worktree.url) }
                }
            }
        }
    }

    @ViewBuilder private var setupBanner: some View {
        let port = worktree.port.map { " · " + String(localized: "dev-server-poort \($0)") } ?? ""
        if isRunning {
            Banner(style: .progress, text: "Setup-script loopt…\(port)")
        } else {
            switch worktree.setupState {
            case .succeeded:
                Banner(style: .success, text: "Worktree klaar · setup-script liep in \(Format.duration(worktree.setupDuration ?? 0))\(port)")
            case .skipped:
                Banner(style: .success, text: "Worktree klaar · geen setup-script\(port)")
            case .failed:
                Banner(style: .failure, text: worktree.setupExitCode.map { String(localized: "Setup-script mislukt (exit \($0))") }
                       ?? String(localized: "Setup-script mislukt")) {
                    Button("Opnieuw") { Task { await model.runSetup(worktree) } }
                }
            case .pending:
                Banner(style: .info, text: "Setup-script heeft nog niet gedraaid.") {
                    Button("Nu draaien") { Task { await model.runSetup(worktree) } }
                }
            case .running:
                Banner(style: .progress, text: "Setup-script loopt…")
            }
        }
    }

    // MARK: Composer and sessions

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Wat moet Claude hier doen?").font(.title3.weight(.semibold))
            Text("De sessie start in deze worktree; je hoofd-checkout blijft onaangeroerd.")
                .font(.callout).foregroundStyle(.secondary)
            PromptEditor(text: $task, images: $taskImages, placeholder: "Beschrijf de opdracht…", height: 110...110)
            HStack(spacing: 10) {
                if let writer = model.sessions?.writer(worktreeId: id) {
                    Label("‘\(writer.title)’ schrijft al hier: een nieuwe sessie mag alleen plannen.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.signalOrange)
                        .lineLimit(2)
                } else {
                    Text("\(repo?.defaultModel.displayName ?? "") · \(model.settings.defaultPermissionMode.displayName)")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Meer opties…") {
                    model.newSession = NewSessionRequest(worktreeId: worktree.id, prompt: task, images: taskImages)
                }
                Button("Start sessie", action: start)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canStart)
            }
            if isRunning || model.pendingStarts[id] != nil {
                Text(model.pendingStarts[id] != nil
                     ? "De sessie start zodra het setup-script klaar is."
                     : "Wacht tot het setup-script klaar is.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var canStart: Bool {
        (!task.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !taskImages.isEmpty) && !isRunning
            && model.pendingStarts[id] == nil
            && row?.isMissing != true
    }

    private func start() {
        guard canStart else { return }
        let text = task.trimmingCharacters(in: .whitespacesAndNewlines)
        if model.startSession(worktree: worktree, prompt: text, images: taskImages, model: repo?.defaultModel ?? .opus,
                              mode: model.settings.defaultPermissionMode) != nil {
            task = ""
            taskImages = []
        }
    }

    @ViewBuilder private var sessionsSection: some View {
        let all = model.sessions?.sessions(worktreeId: id) ?? []
        if !all.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("Sessies").font(.title3.weight(.semibold))
                Card {
                    ForEach(Array(all.reversed().enumerated()), id: \.element.id) { index, session in
                        if index > 0 { Divider() }
                        Button {
                            if let sid = session.id { model.selection = .session(sid) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(session.title).lineLimit(1)
                                    Text("\(session.model.displayName) · \(session.lastActivityAt.formatted(.relative(presentation: .named)))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                StatusBadge(status: session.status)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: Side panel

    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                PanelHeading(title: "Worktree")
                Text(Format.path(worktree.path))
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(2).truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(worktree.path)
                KeyValueRow(label: "Vanaf", value: worktree.baseBranch)
                KeyValueRow(label: "Status", value: statusLine)
                KeyValueRow(label: "Poort", value: worktree.port.map(String.init) ?? "—")
                KeyValueRow(label: "Aangemaakt", value: worktree.createdAt.formatted(date: .abbreviated, time: .shortened))
            }
            pullRequestPanel
            SignalSection(worktree: worktree)
            VStack(alignment: .leading, spacing: 8) {
                PanelHeading(title: "Setup-log")
                LogView(text: logText, placeholder: worktree.setupState == .skipped ? "Deze repo heeft geen setup-script." : "Nog geen uitvoer.")
                    .frame(height: 220)
            }
            VStack(alignment: .leading, spacing: 8) {
                PanelHeading(title: "Niet meer nodig?")
                Button("Worktree verwijderen…") { confirmRemove = true }
                    .disabled(isRunning || model.busyWorktrees.contains(id))
                Text("Kan alleen zolang er geen niet-gecommitte wijzigingen zijn.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// The pull request of the worktree, also before it has a session (one fetched from GitHub).
    @ViewBuilder private var pullRequestPanel: some View {
        if let number = worktree.prNumber, worktree.status == .prOpen || worktree.status == .merged {
            let status = model.pullRequests?.statuses[id]
            VStack(alignment: .leading, spacing: 8) {
                PanelHeading(title: "Pull request")
                HStack {
                    if let link = (status?.info.url ?? worktree.prUrl).flatMap(URL.init(string:)) {
                        Link("#\(number)", destination: link)
                    } else {
                        Text("#\(number)")
                    }
                    if let title = status?.info.title { Text(verbatim: title).lineLimit(1).foregroundStyle(.secondary) }
                }
                .font(.callout)
                if worktree.status == .merged {
                    Text("Gemerged").font(.callout).foregroundStyle(.secondary)
                } else if let status {
                    ChecksLabel(summary: status.summary)
                }
            }
        }
    }

    private var statusLine: String {
        guard let status = row?.status else { return row?.isMissing == true ? String(localized: "map ontbreekt") : "…" }
        var text = Format.status(status)
        if status.ahead == 0 { text += " · " + String(localized: "0 vooruit") }
        return text
    }

    private var logText: String {
        if isRunning { return (model.liveSetupLogs[id] ?? []).joined(separator: "\n") }
        var text = worktree.setupLog
        if let code = worktree.setupExitCode {
            text += (text.isEmpty ? "" : "\n") + (code == 0 ? "✓ " + String(localized: "klaar (exit 0)") : "✗ " + String(localized: "mislukt (exit \(code))"))
        }
        return text
    }
}
