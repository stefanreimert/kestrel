import SwiftUI
import KestrelCore

/// Werkruimte · Repo-overzicht: worktrees with status and port, the repo's options and what it brings along.
struct RepoOverviewView: View {
    var repo: Repo

    @Environment(AppModel.self) private var model
    @State private var preview: FilePreview?
    @State private var confirmRemove: Worktree?
    @State private var lostCommits: Int?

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

    /// Below this width the side panel moves under the overview, so the worktree table keeps its room
    /// (at the window's minimum width the panel would leave it barely 400 points).
    private static let sidePanelMinWidth: CGFloat = 1000

    var body: some View {
        GeometryReader { proxy in
            if proxy.size.width >= Self.sidePanelMinWidth {
                HStack(spacing: 0) {
                    ScrollView {
                        overview
                            .padding(24)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Divider()
                    ScrollView {
                        sidePanel(isBeside: true).padding(20)
                    }
                    .frame(width: 300)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        overview
                        Divider()
                        sidePanel(isBeside: false)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .sheet(item: $preview) { FilePreviewSheet(preview: $0) }
        .confirmationDialog(
            "Worktree \(confirmRemove?.branch ?? "") verwijderen?",
            isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }),
            presenting: confirmRemove
        ) { worktree in
            Button("Verwijderen", role: .destructive) { Task { await model.remove(worktree, evenIfUnmerged: true) } }
            Button("Annuleren", role: .cancel) {}
        } message: { worktree in
            Text(Format.removal(worktree, lostCommits: lostCommits))
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 22) {
            header
            worktreesSection
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The button goes under the title when it does not fit beside it.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    title
                    Spacer(minLength: 16)
                    settingsButton
                }
                VStack(alignment: .leading, spacing: 10) {
                    title
                    settingsButton
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.path(repo.path)).help(repo.path)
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

    private var title: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(repo.name).font(.largeTitle.weight(.semibold))
                .lineLimit(1).truncationMode(.middle)
                .help(repo.name)
            Label(repo.trustLine(report), systemImage: repo.isTrusted ? "checkmark.shield" : "shield.slash")
                .font(.callout)
                .foregroundStyle(repo.isTrusted ? Color.secondary : Color.signalOrange)
        }
    }

    private var settingsButton: some View {
        Button("Repo-instellingen") { model.repoSettings = repo }
            .fixedSize()
    }

    // MARK: Worktrees

    private var worktreesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Worktrees").font(.title3.weight(.semibold))
                    .fixedSize()
                Text("\(rows.count) · map \(Format.path(repo.worktreeRootURL.path))/")
                    .font(.callout).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle)
                    .help(repo.worktreeRootURL.path)
                Spacer()
                Button("+ Worktree") { model.newWorktreeRepo = repo }
                    .fixedSize()
            }
            Card {
                // The table as in the design when it fits whole; otherwise one row per worktree, with the status and
                // the port under the branch and a long branch name shortened in the middle.
                ViewThatFits(in: .horizontal) {
                    worktreeTable
                    worktreeList
                }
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

    /// The worktrees as a table: branch, status, port and the buttons. Only used when it fits at its full width, so
    /// its cells never shorten.
    private var worktreeTable: some View {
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
                GridRow(alignment: .center) {
                    HStack(spacing: 8) {
                        branchIcon(row)
                        VStack(alignment: .leading, spacing: 1) {
                            branchName(row)
                            if row.isMain {
                                Text("hoofd-checkout").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .fixedSize()
                    statusText(row).fixedSize()
                    Text(row.worktree?.port.map(String.init) ?? "—")
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        actions(row)
                    }
                    .gridColumnAlignment(.trailing)
                }
                .font(.callout)
                .padding(.vertical, 9)
            }
        }
        .padding(.horizontal, 14)
    }

    /// The worktrees one under the other, for when the table is too wide: the branch with its status and port under
    /// it, the buttons on the right.
    private var worktreeList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                if row.id != rows.first?.id { Divider() }
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        branchIcon(row)
                        VStack(alignment: .leading, spacing: 2) {
                            branchName(row)
                            subline(row)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    actions(row)
                }
                .font(.callout)
                .padding(.vertical, 9)
            }
        }
        .padding(.horizontal, 14)
    }

    private func branchIcon(_ row: WorktreeRow) -> some View {
        Image(systemName: row.isMain ? "house" : "arrow.triangle.branch")
            .foregroundStyle(.secondary)
            .frame(width: 16)
    }

    private func branchName(_ row: WorktreeRow) -> some View {
        let name = row.branch ?? String(localized: "losgekoppelde HEAD")
        return Text(name).fontWeight(.medium)
            .lineLimit(1).truncationMode(.middle)
            .help(name)
    }

    /// "hoofd-checkout · schoon" or "3 gewijzigd · 1 ↑ · poort 3004", under the branch in the narrow list.
    private func subline(_ row: WorktreeRow) -> some View {
        HStack(spacing: 5) {
            if row.isMain {
                Text("hoofd-checkout").foregroundStyle(.secondary)
                Text(verbatim: "·").foregroundStyle(.secondary)
            }
            statusText(row)
            if let port = row.worktree?.port {
                Text(verbatim: "·").foregroundStyle(.secondary)
                // As a string: a number would get a thousands separator ("3.004").
                Text("poort \(String(port))").foregroundStyle(.secondary)
            }
        }
        .font(.caption)
    }

    private func actions(_ row: WorktreeRow) -> some View {
        HStack(spacing: 8) {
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
                    Button("Worktree verwijderen…") {
                        Task {
                            lostCommits = await model.commitsLostByRemoving(worktree)
                            confirmRemove = worktree
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
        }
        .fixedSize()
    }

    @ViewBuilder private func statusText(_ row: WorktreeRow) -> some View {
        if row.isMissing {
            Label("map ontbreekt", systemImage: "questionmark.folder").foregroundStyle(.signalOrange)
        } else if let worktree = row.worktree, model.runningSetups.contains(worktree.id ?? -1) {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text("setup loopt")
            }
            .foregroundStyle(.secondary)
        } else if row.worktree?.setupState == .failed {
            Text("setup mislukt").foregroundStyle(.signalRed)
        } else if row.worktree?.status == .merged {
            Text("gemerged").foregroundStyle(.secondary)
        } else {
            Text(Format.status(row.status))
                .foregroundStyle(row.status?.isClean == false ? Color.signalOrange : Color.secondary)
        }
    }

    // MARK: Side panel

    /// The repo's settings and what it brings along: beside the overview one under the other, or under the overview
    /// side by side.
    @ViewBuilder private func sidePanel(isBeside: Bool) -> some View {
        if isBeside {
            VStack(alignment: .leading, spacing: 24) {
                settingsPanel
                trustPanel
            }
        } else {
            HStack(alignment: .top, spacing: 24) {
                settingsPanel.frame(maxWidth: .infinity, alignment: .leading)
                trustPanel.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var settingsPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Instellingen")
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
    }

    private var trustPanel: some View {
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
