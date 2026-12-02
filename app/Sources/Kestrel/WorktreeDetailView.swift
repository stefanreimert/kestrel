import SwiftUI
import KestrelCore

/// Werkruimte · Worktree zonder sessie: setup result and log, details, and removing the worktree.
struct WorktreeDetailView: View {
    var worktree: Worktree

    @Environment(AppModel.self) private var model
    @State private var task = ""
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
                    Text("Worktree · geen sessie").font(.callout).foregroundStyle(.secondary)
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
        let port = worktree.port.map { " · dev-server-poort \($0)" } ?? ""
        if isRunning {
            Banner(style: .progress, text: "Setup-script loopt…\(port)")
        } else {
            switch worktree.setupState {
            case .succeeded:
                Banner(style: .success, text: "Worktree klaar · setup-script liep in \(Format.duration(worktree.setupDuration ?? 0))\(port)")
            case .skipped:
                Banner(style: .success, text: "Worktree klaar · geen setup-script\(port)")
            case .failed:
                Banner(style: .failure, text: worktree.setupExitCode.map { "Setup-script mislukt (exit \($0))" } ?? "Setup-script mislukt") {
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

    // MARK: Composer (sessions arrive in the next phase)

    private var composer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Wat moet Claude hier doen?").font(.title3.weight(.semibold))
            Text("De sessie start in deze worktree; je hoofd-checkout blijft onaangeroerd.")
                .font(.callout).foregroundStyle(.secondary)
            ScriptEditor(text: $task)
                .font(.body)
                .frame(height: 110)
                .disabled(true)
            HStack {
                Text("Sessies starten kan vanaf de volgende versie.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Start sessie") {}
                    .disabled(true)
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

    private var statusLine: String {
        guard let status = row?.status else { return row?.isMissing == true ? "map ontbreekt" : "…" }
        var text = Format.status(status)
        if status.ahead == 0 { text += " · 0 vooruit" }
        return text
    }

    private var logText: String {
        if isRunning { return (model.liveSetupLogs[id] ?? []).joined(separator: "\n") }
        var text = worktree.setupLog
        if let code = worktree.setupExitCode {
            text += (text.isEmpty ? "" : "\n") + (code == 0 ? "✓ klaar (exit 0)" : "✗ mislukt (exit \(code))")
        }
        return text
    }
}
