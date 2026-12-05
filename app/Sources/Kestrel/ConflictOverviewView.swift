import SwiftUI
import KestrelCore

/// Werkruimte · Conflictoverzicht (Conflictoverzicht.html): per repo which worktrees touch the same files, which conflict with the base
/// branch or each other, how far behind they are, the merge order, and updating.
struct ConflictOverviewView: View {
    var repo: Repo

    @Environment(AppModel.self) private var model

    private var repoId: Int64 { repo.id ?? -1 }
    private var signals: RepoSignals? { model.conflictOverview?.signals[repoId] }
    private var isScanning: Bool { model.conflictOverview?.scanning.contains(repoId) == true }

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
                        ConflictOverviewSidePanel(repo: repo, isBeside: true).padding(20)
                    }
                    .frame(width: 300)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        overview
                        Divider()
                        ConflictOverviewSidePanel(repo: repo, isBeside: false)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .task {
            if signals == nil { await model.conflictOverview?.scan(repoId: repoId) }
        }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 22) {
            header
            ConflictOverviewGoalSection(repo: repo)
            if let signals {
                content(signals)
            } else {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Het conflictoverzicht kijkt naar de worktrees…").foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The buttons go under the title when they do not fit beside it.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    title
                    Spacer(minLength: 16)
                    headerButtons
                }
                VStack(alignment: .leading, spacing: 10) {
                    title
                    headerButtons
                }
            }
            TimelineView(.periodic(from: .now, by: 30)) { context in
                Text(metaLine(now: context.date))
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let error = model.conflictOverview?.fetchErrors[repoId] {
                Banner(style: .warning, text: String(localized: "Ophalen mislukte: \(error) Het conflictoverzicht gebruikt wat eerder is opgehaald."))
            }
            if let signals { summaryChips(signals) }
        }
    }

    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("Conflictoverzicht").font(.largeTitle.weight(.semibold))
            Text(repo.name).font(.title3).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    private var headerButtons: some View {
        let updatable = model.conflictOverview?.updatable(repoId: repoId).count ?? 0
        return HStack(spacing: 10) {
            if isScanning { ProgressView().controlSize(.small) }
            Button("Nu ophalen") { Task { await model.conflictOverview?.refresh(repoId: repoId) } }
                .disabled(isScanning)
                .help("git fetch origin \(repo.defaultBranch), daarna alles opnieuw controleren")
            Button("Alles bijwerken (\(updatable))") { model.updateAll(repoId: repoId) }
                .buttonStyle(.borderedProminent)
                .disabled(updatable == 0)
                .help("Werkt elke worktree bij die achterloopt en dat zonder conflict, zonder lopende beurt en zonder niet-gecommitte wijzigingen kan")
        }
        .fixedSize()
    }

    private func metaLine(now: Date) -> String {
        var parts: [String] = []
        if let signals { parts.append(String(localized: "Vergeleken met \(signals.base)")) }
        if let fetched = model.conflictOverview?.fetchedAt[repoId] {
            parts.append(String(localized: "opgehaald \(fetched.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))) · elke 5 minuten"))
        } else if repo.remote == nil {
            parts.append(String(localized: "geen remote; vergelijkt met de lokale branch"))
        }
        if let scanned = signals?.scannedAt {
            parts.append(String(localized: "gecontroleerd \(scanned.formatted(date: .omitted, time: .shortened))"))
        }
        parts.append(String(localized: "zonder tokens"))
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private func summaryChips(_ signals: RepoSignals) -> some View {
        let base = signals.worktrees.filter { !$0.baseConflicts.isEmpty }.count
        let pairs = signals.overlaps.filter { !$0.conflicts.isEmpty }.count
        let touching = signals.overlaps.filter(\.conflicts.isEmpty).count
        let behind = signals.worktrees.filter { $0.behind > 0 }.count
        FlowLayout(spacing: 6) {
            if base > 0 { SignalChip(text: Text("\(base) botst met main"), tint: .red) }
            if pairs > 0 { SignalChip(text: Text(pairs == 1 ? "1 paar botst" : "\(pairs) paren botsen"), tint: .orange) }
            if touching > 0 { SignalChip(text: Text(touching == 1 ? "1 paar raakt elkaar" : "\(touching) paren raken elkaar"), tint: .blue) }
            if behind > 0 { SignalChip(text: Text(behind == 1 ? "1 loopt achter" : "\(behind) lopen achter"), tint: .gray) }
            if base + pairs + touching + behind == 0, !signals.worktrees.isEmpty {
                SignalChip(text: Text("Alles bij en niets botst"), tint: .green)
            }
        }
    }

    // MARK: Content

    @ViewBuilder private func content(_ signals: RepoSignals) -> some View {
        worktreesSection(signals)
        if !signals.overlaps.isEmpty || !signals.mergeOrder.isEmpty {
            // Side by side when both fit, else one under the other.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    if !signals.overlaps.isEmpty { sharedFiles(signals).frame(maxWidth: .infinity) }
                    if !signals.mergeOrder.isEmpty { mergeOrder(signals).frame(maxWidth: .infinity) }
                }
                VStack(alignment: .leading, spacing: 22) {
                    if !signals.overlaps.isEmpty { sharedFiles(signals) }
                    if !signals.mergeOrder.isEmpty { mergeOrder(signals) }
                }
            }
        }
    }

    private func worktreesSection(_ signals: RepoSignals) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("Worktrees").font(.title3.weight(.semibold))
                Text("\(signals.worktrees.count) actief · gemerged en opgeruimd tellen niet mee")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if signals.worktrees.isEmpty {
                Text("Nog geen actieve worktrees. Het conflictoverzicht kijkt naar de worktrees die Kestrel maakte en die nog niet gemerged zijn.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                Card {
                    // The widest layout that fits: the table with the buttons in their own column, the table with
                    // the buttons under each row, or one block per worktree.
                    ViewThatFits(in: .horizontal) {
                        worktreeTable(signals, actionsBelow: false)
                        worktreeTable(signals, actionsBelow: true)
                        worktreeList(signals)
                    }
                }
                Text("Bijwerken doet git merge \(signals.base), alleen zonder lopende beurt en zonder niet-gecommitte wijzigingen. Bij een voorspeld conflict of niet-gecommit werk begint Kestrel niet zelf: Claude doet het in de eigen sessie, met approvals zoals altijd.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The worktrees as a table; with `actionsBelow` the buttons get a line of their own under each row.
    private func worktreeTable(_ signals: RepoSignals, actionsBelow: Bool) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 0) {
            GridRow {
                Text("Branch")
                Text("Gewijzigd")
                Text("Achter")
                Text("Botst of raakt")
                if !actionsBelow { Text("") }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .padding(.vertical, 8)
            ForEach(signals.worktrees) { item in
                let worktree = model.worktree(id: item.worktreeId)
                Divider().gridCellUnsizedAxes(.horizontal)
                GridRow(alignment: .top) {
                    branchCell(item, worktree: worktree)
                        .tableCell(maxWidth: 300)
                        .frame(minWidth: 160, alignment: .leading)
                    changedCell(item)
                        .tableCell(maxWidth: 180)
                    behindCell(item)
                    SignalList(worktreeId: item.worktreeId, signals: signals)
                        .tableCell(maxWidth: 220)
                    if !actionsBelow {
                        HStack {
                            Spacer(minLength: 0)
                            if let worktree { ConflictOverviewActions(worktree: worktree, base: repo.defaultBranch) }
                        }
                        .gridColumnAlignment(.trailing)
                    }
                }
                .font(.callout)
                .padding(.vertical, 9)
                if actionsBelow, let worktree, hasActions(item) {
                    GridRow {
                        HStack {
                            Spacer(minLength: 0)
                            ConflictOverviewActions(worktree: worktree, base: repo.defaultBranch)
                        }
                        .gridCellColumns(4)
                    }
                    .font(.callout)
                    .padding(.bottom, 9)
                }
            }
        }
        .padding(.horizontal, 14)
    }

    /// The worktrees one under the other, for when even the table with the buttons under each row is too wide.
    private func worktreeList(_ signals: RepoSignals) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(signals.worktrees.enumerated()), id: \.element.id) { index, item in
                let worktree = model.worktree(id: item.worktreeId)
                if index > 0 { Divider() }
                VStack(alignment: .leading, spacing: 6) {
                    branchCell(item, worktree: worktree)
                    if let error = item.error {
                        Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    } else {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                LineCounts(files: item.files.count, additions: item.additions, deletions: item.deletions)
                                Text(verbatim: "·").foregroundStyle(.secondary)
                                behindCell(item)
                            }
                            if item.hasUncommittedChanges {
                                Text("niet-gecommit werk telt mee").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if !item.baseConflicts.isEmpty || !signals.overlaps(of: item.worktreeId).isEmpty {
                        SignalList(worktreeId: item.worktreeId, signals: signals)
                    }
                    if let worktree, hasActions(item) {
                        ConflictOverviewActions(worktree: worktree, base: repo.defaultBranch, alignment: .leading)
                    }
                }
                .font(.callout)
                .padding(.vertical, 10)
            }
        }
        .padding(.horizontal, 14)
    }

    private func branchCell(_ item: WorktreeSignals, worktree: Worktree?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Button {
                model.selection = .worktree(item.worktreeId)
            } label: {
                Text(item.branch).font(.system(.callout, design: .monospaced).weight(.medium))
                    .lineLimit(1).truncationMode(.middle)
            }
            .buttonStyle(.plain)
            .help("Open de worktree")
            if let worktree { WorktreeSubline(worktree: worktree) }
        }
    }

    private func changedCell(_ item: WorktreeSignals) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let error = item.error {
                Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            } else {
                LineCounts(files: item.files.count, additions: item.additions, deletions: item.deletions)
                if item.hasUncommittedChanges {
                    Text("niet-gecommit werk telt mee").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder private func behindCell(_ item: WorktreeSignals) -> some View {
        if item.behind > 0 {
            Text("\(item.behind) achter").monospacedDigit()
        } else {
            Text("bij").foregroundStyle(.secondary)
        }
    }

    /// Whether `ConflictOverviewActions` shows more than *Niets te doen*; without that the narrow layouts leave the buttons out.
    private func hasActions(_ item: WorktreeSignals) -> Bool {
        model.conflictOverview?.updating.contains(item.worktreeId) == true
            || (item.error == nil && (item.behind > 0 || !item.baseConflicts.isEmpty))
    }

    private func sharedFiles(_ signals: RepoSignals) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Dezelfde bestanden").font(.title3.weight(.semibold))
            Card {
                ForEach(Array(signals.overlaps.enumerated()), id: \.offset) { index, pair in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(branch(pair.first, signals)).font(.system(.callout, design: .monospaced))
                            Image(systemName: "arrow.left.arrow.right").font(.caption).foregroundStyle(.secondary)
                            Text(branch(pair.second, signals)).font(.system(.callout, design: .monospaced))
                            Spacer()
                            if pair.conflicts.isEmpty {
                                SignalChip(text: Text("raakt"), tint: .blue)
                            } else {
                                SignalChip(text: Text("botst"), tint: .orange)
                            }
                        }
                        .lineLimit(1)
                        FlowLayout(spacing: 8) {
                            ForEach(pair.files.prefix(8), id: \.self) { file in
                                HStack(spacing: 3) {
                                    Text(file).font(.system(.caption, design: .monospaced))
                                    if pair.conflicts.contains(file) {
                                        Text("botst").font(.caption).foregroundStyle(.red)
                                    }
                                }
                                .foregroundStyle(.secondary)
                            }
                            if pair.files.count > 8 {
                                Text("en \(pair.files.count - 8) meer").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        if pair.conflicts.isEmpty {
                            Text("Git voegt deze wijzigingen zelf samen.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
        }
    }

    private func mergeOrder(_ signals: RepoSignals) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mergevolgorde").font(.title3.weight(.semibold))
            Card {
                ForEach(Array(signals.mergeOrder.enumerated()), id: \.element) { index, id in
                    if index > 0 { Divider() }
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: "\(index + 1)").font(.callout.weight(.semibold)).monospacedDigit()
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                if let worktree = model.worktree(id: id), let number = worktree.prNumber {
                                    if let url = worktree.prUrl.flatMap(URL.init(string:)) {
                                        Link("#\(number)", destination: url)
                                    } else {
                                        Text(verbatim: "#\(number)")
                                    }
                                }
                                Text(branch(id, signals)).font(.system(.callout, design: .monospaced))
                            }
                            Text(orderNote(id, signals)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                }
            }
            Text("De PR die met de minste andere worktrees botst eerst.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func orderNote(_ id: Int64, _ signals: RepoSignals) -> String {
        if let item = signals.worktree(id), !item.baseConflicts.isEmpty {
            return String(localized: "botst met \(signals.baseName): eerst bijwerken")
        }
        let others = signals.overlaps(of: id).filter { !$0.conflicts.isEmpty }.compactMap { $0.other(than: id) }
        guard !others.isEmpty else { return String(localized: "botst met niemand") }
        return String(localized: "botst met \(others.map { branch($0, signals) }.joined(separator: ", "))")
    }

    private func branch(_ id: Int64, _ signals: RepoSignals) -> String {
        signals.worktree(id)?.branch ?? model.worktree(id: id)?.branch ?? "?"
    }
}

// MARK: - Pieces

private extension View {
    /// A table cell that takes the width its content wants, at most `maxWidth`: wider text wraps or shortens there.
    /// The table then never squeezes a branch name while there is room, and its measured width is what it needs.
    func tableCell(maxWidth: CGFloat) -> some View {
        CappedWidth(maxWidth: maxWidth) { self }
    }
}

/// Lays out its one child at the child's ideal width, or at `maxWidth` when that is less.
private struct CappedWidth: Layout {
    var maxWidth: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first.map(size(of:)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        child.place(at: bounds.origin, proposal: ProposedViewSize(size(of: child)))
    }

    private func size(of child: LayoutSubview) -> CGSize {
        let ideal = child.sizeThatFits(.unspecified)
        return ideal.width <= maxWidth ? ideal : child.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
    }
}

/// A small coloured label: "Botst met main", "raakt".
struct SignalChip: View {
    var text: Text
    var tint: Color

    var body: some View {
        text
            .font(.caption.weight(.semibold))
            .foregroundStyle(tint == .gray ? Color.secondary : tint)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

/// "7 bestanden +240 −31".
private struct LineCounts: View {
    var files: Int
    var additions: Int
    var deletions: Int

    var body: some View {
        HStack(spacing: 5) {
            Text(files == 1 ? "1 bestand" : "\(files) bestanden")
            if additions > 0 { Text(verbatim: "+\(additions)").foregroundStyle(.green).monospacedDigit() }
            if deletions > 0 { Text(verbatim: "−\(deletions)").foregroundStyle(.red).monospacedDigit() }
        }
    }
}

/// The session or pull request of a worktree, under its branch.
private struct WorktreeSubline: View {
    var worktree: Worktree

    @Environment(AppModel.self) private var model

    var body: some View {
        let session = model.openSessions(worktreeId: worktree.id ?? -1).last
        HStack(spacing: 5) {
            if let session {
                Circle().fill(session.status.tint).frame(width: 6, height: 6)
                Text(verbatim: session.title).lineLimit(1)
            } else {
                Text("nog geen sessie")
            }
            if let number = worktree.prNumber, worktree.status == .prOpen {
                Text(verbatim: "· PR #\(number)")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

/// What the conflict overview says about one worktree: conflicts and overlap, each with the files.
struct SignalList: View {
    var worktreeId: Int64
    var signals: RepoSignals

    var body: some View {
        let item = signals.worktree(worktreeId)
        let overlaps = signals.overlaps(of: worktreeId)
        VStack(alignment: .leading, spacing: 5) {
            if let item, !item.baseConflicts.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    SignalChip(text: Text("Botst met \(signals.baseName)"), tint: .red)
                    files(item.baseConflicts)
                }
            }
            ForEach(overlaps.filter { !$0.conflicts.isEmpty }, id: \.second) { pair in
                VStack(alignment: .leading, spacing: 2) {
                    SignalChip(text: Text("Botst met \(name(pair.other(than: worktreeId)))"), tint: .orange)
                    files(pair.conflicts)
                }
            }
            ForEach(overlaps.filter(\.conflicts.isEmpty), id: \.second) { pair in
                VStack(alignment: .leading, spacing: 2) {
                    SignalChip(text: Text("Raakt ook \(name(pair.other(than: worktreeId)))"), tint: .blue)
                    Text(pair.files.count == 1 ? "1 bestand, botst niet" : "\(pair.files.count) bestanden, botst niet")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if (item?.baseConflicts.isEmpty ?? true) && overlaps.isEmpty {
                Text(verbatim: "—").foregroundStyle(.secondary)
            }
        }
    }

    private func files(_ paths: [String]) -> some View {
        Text(verbatim: paths.prefix(3).joined(separator: ", ") + (paths.count > 3 ? " …" : ""))
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .help(paths.joined(separator: "\n"))
    }

    private func name(_ id: Int64?) -> String {
        id.flatMap { signals.worktree($0)?.branch } ?? "?"
    }
}

/// The buttons to bring a worktree up to date: Kestrel itself, or Claude when it needs help.
struct ConflictOverviewActions: View {
    var worktree: Worktree
    /// The default branch, for the button text.
    var base: String
    /// How the buttons and the line under them line up: trailing in the table, leading under a worktree.
    var alignment: HorizontalAlignment = .trailing

    @Environment(AppModel.self) private var model

    var body: some View {
        let id = worktree.id ?? -1
        let item = model.conflictOverview?.signals[worktree.repoId]?.worktree(id)
        if model.conflictOverview?.updating.contains(id) == true {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text("Bijwerken…").foregroundStyle(.secondary)
            }
        } else if let item, item.error == nil {
            if item.behind == 0 && item.baseConflicts.isEmpty {
                Text("Niets te doen").font(.caption).foregroundStyle(.secondary).fixedSize()
            } else {
                buttons(item)
            }
        }
    }

    @ViewBuilder private func buttons(_ item: WorktreeSignals) -> some View {
        switch model.conflictOverview?.blocker(worktreeId: item.worktreeId) {
        case nil:
            Button("Bijwerken met \(base)") { model.updateWithBase(worktree) }
                .buttonStyle(.borderedProminent)
                .fixedSize()
        case .busy:
            VStack(alignment: alignment, spacing: 3) {
                HStack(spacing: 6) {
                    Button("Bijwerken") {}.disabled(true)
                    if !item.baseConflicts.isEmpty {
                        Button("Laat Claude oplossen") { model.askClaudeToUpdate(worktree) }
                            .help("Het bericht gaat naar de sessie zodra deze beurt klaar is")
                    }
                }
                .fixedSize()
                Text("Claude is bezig").font(.caption).foregroundStyle(.secondary)
            }
        case .uncommittedChanges:
            VStack(alignment: alignment, spacing: 3) {
                Button("Laat Claude bijwerken") { model.askClaudeToUpdate(worktree) }
                    .help("Claude commit eerst het werk, merget dan \(base) en draait de tests")
                    .fixedSize()
                Text("Niet-gecommit werk").font(.caption).foregroundStyle(.secondary)
            }
        case .conflictPredicted:
            Button("Laat Claude oplossen") { model.askClaudeToUpdate(worktree) }
                .help("Claude merget \(base), lost de conflicten op en draait de tests")
                .fixedSize()
        case .worktreeMissing:
            EmptyView()
        }
    }
}

/// The conflict overview in the inspector of a session or worktree: how far behind, what conflicts, and the buttons.
struct ConflictOverviewSection: View {
    var worktree: Worktree

    @Environment(AppModel.self) private var model

    var body: some View {
        let id = worktree.id ?? -1
        if let signals = model.conflictOverview?.signals[worktree.repoId], let item = signals.worktree(id) {
            VStack(alignment: .leading, spacing: 8) {
                PanelHeading(title: "Conflictoverzicht")
                if let error = item.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                } else {
                    KeyValueRow(label: "Achterstand",
                                value: item.behind > 0 ? String(localized: "\(item.behind) commits op \(signals.base)") : String(localized: "geen"))
                    SignalList(worktreeId: id, signals: signals)
                    ConflictOverviewActions(worktree: worktree, base: model.repo(id: worktree.repoId)?.defaultBranch ?? "main")
                }
                Button("Open het conflictoverzicht") { model.selection = .conflictOverview(worktree.repoId) }
                    .buttonStyle(.link)
            }
        }
    }
}

/// The right-hand panel of the conflict overview: automatic updating and how it works. In a narrow window it sits under the
/// overview instead, with its two parts side by side.
private struct ConflictOverviewSidePanel: View {
    var repo: Repo
    /// Beside the overview (the parts one under the other) or under it (side by side).
    var isBeside: Bool

    @Environment(AppModel.self) private var model

    var body: some View {
        if isBeside {
            VStack(alignment: .leading, spacing: 24) {
                OrchestratorPanel(repo: repo)
                updating
                howItWorks
            }
        } else {
            HStack(alignment: .top, spacing: 24) {
                OrchestratorPanel(repo: repo).frame(maxWidth: .infinity, alignment: .leading)
                updating.frame(maxWidth: .infinity, alignment: .leading)
                howItWorks.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var updating: some View {
        let repoId = repo.id ?? -1
        let _ = model.conflictOverviewRevision
        let settings = model.seinhuisSettings(repoId: repoId)
        return VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Bijwerken")
            Toggle(isOn: Binding(get: { settings.autoUpdate }, set: { value in
                var copy = settings
                copy.autoUpdate = value
                model.save(copy)
            })) {
                Text("Automatisch bijwerken met \(repo.defaultBranch)")
            }
            Text("Als het zonder conflict kan, er geen beurt loopt en alles gecommit is. Staat standaard uit.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var howItWorks: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelHeading(title: "Hoe het werkt")
            Text("Het conflictoverzicht kijkt na elke beurt en commit, na een merge, en elke 5 minuten na git fetch. Het voorspelt merges met git merge-tree; geen worktree verandert. Eén melding per nieuw conflict.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
