import SwiftUI
import KestrelCore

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

/// The signals of one worktree (fase 5): conflicts and overlap, each with the files.
struct SignalList: View {
    var worktreeId: Int64
    var signals: RepoSignals

    var body: some View {
        let item = signals.worktree(worktreeId)
        let overlaps = signals.overlaps(of: worktreeId)
        VStack(alignment: .leading, spacing: 5) {
            if let item, !item.baseConflicts.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    SignalChip(text: Text("Botst met \(signals.baseName)"), tint: .signalRed)
                    files(item.baseConflicts)
                }
            }
            ForEach(overlaps.filter { !$0.conflicts.isEmpty }, id: \.second) { pair in
                VStack(alignment: .leading, spacing: 2) {
                    SignalChip(text: Text("Botst met \(name(pair.other(than: worktreeId)))"), tint: .signalOrange)
                    files(pair.conflicts)
                }
            }
            ForEach(overlaps.filter(\.conflicts.isEmpty), id: \.second) { pair in
                VStack(alignment: .leading, spacing: 2) {
                    SignalChip(text: Text("Raakt ook \(name(pair.other(than: worktreeId)))"), tint: .signalBlue)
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
struct SignalActions: View {
    var worktree: Worktree
    /// The default branch, for the button text.
    var base: String
    /// How the buttons and the line under them line up: trailing in the table, leading under a worktree.
    var alignment: HorizontalAlignment = .trailing

    @Environment(AppModel.self) private var model

    var body: some View {
        let id = worktree.id ?? -1
        let item = model.signalMonitor?.signals[worktree.repoId]?.worktree(id)
        if model.signalMonitor?.updating.contains(id) == true {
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
        switch model.signalMonitor?.blocker(worktreeId: item.worktreeId) {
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

/// The signals in the inspector of a session or worktree: how far behind, what conflicts, and the buttons.
struct SignalSection: View {
    var worktree: Worktree

    @Environment(AppModel.self) private var model

    var body: some View {
        let id = worktree.id ?? -1
        if let signals = model.signalMonitor?.signals[worktree.repoId], let item = signals.worktree(id) {
            VStack(alignment: .leading, spacing: 8) {
                PanelHeading(title: "Signalen")
                if let error = item.error {
                    Text(error).font(.caption).foregroundStyle(.signalRed)
                } else {
                    KeyValueRow(label: "Achterstand",
                                value: item.behind > 0 ? String(localized: "\(item.behind) commits op \(signals.base)") : String(localized: "geen"))
                    SignalList(worktreeId: id, signals: signals)
                    SignalActions(worktree: worktree, base: model.repo(id: worktree.repoId)?.defaultBranch ?? "main")
                }
            }
        }
    }
}
