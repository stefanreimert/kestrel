import SwiftUI
import KestrelCore

/// Werkruimte · Repo-overzicht: worktrees with status and port, the repo's options and what it brings along.
struct RepoOverviewView: View {
    var repo: Repo

    @Environment(AppModel.self) private var model
    @State private var preview: FilePreview?
    @State private var confirmRemove: Worktree?

    private var repoId: Int64 { repo.id ?? -1 }
    private var rows: [WorktreeRow] { model.rows[repoId] ?? fallbackRows }
    private var report: TrustReport? { model.trustReports[repoId] }

    /// Until git status is in, show the database's worktrees without status.
    private var fallbackRows: [WorktreeRow] {
        [WorktreeRow(path: repo.url, branch: repo.defaultBranch, worktree: nil, status: nil, isMissing: false, canCleanUp: false)]
            + (model.worktrees[repoId] ?? []).map {
                WorktreeRow(path: $0.url, branch: $0.branch, worktree: $0, status: nil, isMissing: false, canCleanUp: false)
            }
    }

    var body: some View {
        HStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    worktreesSection
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            ScrollView {
                sidePanel.padding(20)
            }
            .frame(width: 300)
        }
        .sheet(item: $preview) { FilePreviewSheet(preview: $0) }
        .confirmationDialog(
            "Worktree \(confirmRemove?.branch ?? "") verwijderen?",
            isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
            presenting: confirmRemove
        ) { worktree in
            Button("Verwijderen", role: .destructive) { Task { await model.remove(worktree) } }
            Button("Annuleren", role: .cancel) {}
        } message: { worktree in
            Text("De map \(Format.path(worktree.path)) wordt verwijderd. Dat kan alleen zonder niet-gecommitte wijzigingen; de branch blijft bestaan zolang die niet gemerged is.")
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(repo.name).font(.largeTitle.weight(.semibold))
                    Label(repo.trustLine(report), systemImage: repo.isTrusted ? "checkmark.shield" : "shield.slash")
                        .font(.callout)
                        .foregroundStyle(repo.isTrusted ? Color.secondary : Color.orange)
                }
                Spacer()
                Button("Repo-instellingen") { model.repoSettings = repo }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.path(repo.path))
                if let remote = repo.remote { Text("origin: \(RemoteFormatting.display(remote))") }
                Text("standaardbranch \(repo.defaultBranch)")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.middle)
            .textSelection(.enabled)
        }
    }

    // MARK: Worktrees

    private var worktreesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Worktrees").font(.title3.weight(.semibold))
                Text("\(rows.count) · map \(Format.path(repo.worktreeRootURL.path))/")
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(repo.worktreeRootURL.path)
                Spacer()
                Button("+ Worktree") { model.newWorktreeRepo = repo }
            }
            Card {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
                    GridRow {
                        Text("Branch")
                        Text("Status")
                        Text("Poort")
                        Text("")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
                    ForEach(rows) { row in
                        Divider().gridCellUnsizedAxes(.horizontal)
                        worktreeRow(row)
                    }
                }
                .padding(.horizontal, 14)
            }
            ForEach(rows.filter(\.canCleanUp)) { row in
                Text("\(row.branch ?? "") is gemerged en schoon: opruimen verwijdert de worktree en de lokale branch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if (model.worktrees[repoId] ?? []).isEmpty {
                Text("Nog geen worktrees. Met + Worktree maak je er een vanaf origin/\(repo.defaultBranch); het setup-script draait daarna vanzelf.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private func worktreeRow(_ row: WorktreeRow) -> some View {
        GridRow(alignment: .center) {
            HStack(spacing: 8) {
                Image(systemName: row.isMain ? "house" : "arrow.triangle.branch")
                    .foregroundStyle(.secondary)
                    .frame(width: 16)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.branch ?? String(localized: "losgekoppelde HEAD")).fontWeight(.medium)
                        .lineLimit(1).truncationMode(.middle)
                        .fixedSize(horizontal: true, vertical: false)
                    if row.isMain {
                        Text("hoofd-checkout").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            statusText(row)
            Text(row.worktree?.port.map(String.init) ?? "—")
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(.secondary)
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if let worktree = row.worktree {
                    if row.canCleanUp {
                        Button("Opruimen") { Task { await model.remove(worktree) } }
                            .disabled(model.busyWorktrees.contains(worktree.id ?? -1))
                    }
                    Button("Open") { if let id = worktree.id { model.selection = .worktree(id) } }
                }
                Menu {
                    Button("Open in Finder") { model.openInFinder(row.path) }
                    if let worktree = row.worktree {
                        Divider()
                        Button("Worktree verwijderen…") { confirmRemove = worktree }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
            }
            .gridColumnAlignment(.trailing)
        }
        .font(.callout)
        .padding(.vertical, 9)
    }

    @ViewBuilder private func statusText(_ row: WorktreeRow) -> some View {
        if row.isMissing {
            Label("map ontbreekt", systemImage: "questionmark.folder").foregroundStyle(.orange)
        } else if let worktree = row.worktree, model.runningSetups.contains(worktree.id ?? -1) {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("setup loopt")
            }
            .foregroundStyle(.secondary)
        } else if row.worktree?.setupState == .failed {
            Text("setup mislukt").foregroundStyle(.red)
        } else if row.worktree?.status == .merged {
            Text("gemerged").foregroundStyle(.secondary)
        } else {
            Text(Format.status(row.status))
                .foregroundStyle(row.status?.isClean == false ? Color.orange : Color.secondary)
        }
    }

    // MARK: Side panel

    private var sidePanel: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 8) {
                PanelHeading(title: "Instellingen")
                KeyValueRow(label: "Standaardmodel", value: repo.defaultModel.displayName)
                KeyValueRow(label: "Poortbereik", value: Format.ports(repo.portRange))
                Text("Setup-script").font(.callout).foregroundStyle(.secondary)
                Text(repo.setupScript.isEmpty ? String(localized: "Geen") : repo.setupScript)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(repo.setupScript.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                Button("Wijzig…") { model.repoSettings = repo }
                    .buttonStyle(.link)
            }
            VStack(alignment: .leading, spacing: 10) {
                PanelHeading(title: "Wat de repo meebrengt")
                if let report {
                    TrustSummaryList(report: report, folder: repo.url) { preview = $0 }
                }
                if repo.isTrusted {
                    Button("Vertrouwen intrekken") { model.setTrusted(repo, false) }
                } else {
                    Text("Niet vertrouwd: sessies starten zonder hooks en MCP-servers.")
                        .font(.caption).foregroundStyle(.secondary)
                    Button("Vertrouwen…") { model.trustReview = TrustReviewRequest(repo: repo, folder: repo.url) }
                }
            }
        }
    }
}
