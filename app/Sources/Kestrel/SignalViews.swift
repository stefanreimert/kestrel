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

/// The button to bring a worktree up to date with main (Besluiten, *Bijwerken met main*): it does what the repo chose
/// (merge or rebase), its menu has the other way and Claude. Nothing happens unless you click; while Claude is busy it
/// is *Na deze beurt*.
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
                VStack(alignment: alignment, spacing: 3) {
                    actions(item)
                    if let caption = caption(item) {
                        Text(caption).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    @ViewBuilder private func actions(_ item: WorktreeSignals) -> some View {
        let id = item.worktreeId
        let monitor = model.signalMonitor
        let preferred = monitor?.preferredMethod(worktreeId: id) ?? .merge
        let other: UpdateMethod = preferred == .merge ? .rebase : .merge
        let busy = model.sessions?.isWorking(worktreeId: id) == true
        let needsClaude = !item.baseConflicts.isEmpty || item.hasUncommittedChanges
        if let chosen = monitor?.afterTurn[id] {
            Button("Niet na deze beurt") { model.cancelUpdateAfterTurn(worktree) }
                .help(chosen == .merge ? "Kestrel merget \(base) als Claude klaar is" : "Kestrel rebaset op \(base) als Claude klaar is")
                .fixedSize()
        } else if needsClaude {
            Menu {
                Button(claudeLabel(other, item)) { model.askClaudeToUpdate(worktree, method: other) }
                    .disabled(other == .rebase && monitor?.rebaseBlocker(worktreeId: id) != nil)
                rebaseNote(item)
            } label: {
                Text(claudeLabel(preferred, item))
            } primaryAction: {
                model.askClaudeToUpdate(worktree, method: preferred)
            }
            .help(busy ? "Het bericht gaat naar de sessie zodra deze beurt klaar is"
                : "Claude commit eerst zijn werk, werkt bij met \(base), lost conflicten op en draait de tests")
            .fixedSize()
        } else if busy {
            Menu {
                Button(afterTurnLabel(other)) { model.updateAfterTurn(worktree, method: other) }
                    .disabled(other == .rebase && monitor?.rebaseBlocker(worktreeId: id) != nil)
                rebaseNote(item)
                Divider()
                Button("Laat Claude bijwerken") { model.askClaudeToUpdate(worktree, method: preferred) }
            } label: {
                Text("Na deze beurt")
            } primaryAction: {
                model.updateAfterTurn(worktree, method: preferred)
            }
            .help(preferred == .merge ? "Kestrel merget \(base) zodra Claude klaar is" : "Kestrel rebaset op \(base) zodra Claude klaar is")
            .fixedSize()
        } else {
            Menu {
                Button(label(other)) { model.updateWithBase(worktree, method: other) }
                    .disabled(other == .rebase && monitor?.rebaseBlocker(worktreeId: id) != nil)
                rebaseNote(item)
                Divider()
                Button("Laat Claude bijwerken") { model.askClaudeToUpdate(worktree, method: preferred) }
            } label: {
                Text(label(preferred))
            } primaryAction: {
                model.updateWithBase(worktree, method: preferred)
            }
            .help(preferred == .merge ? "Een merge-commit met \(base); je eigen commits blijven zoals ze zijn"
                : "Je commits komen bovenop \(base) en worden herschreven")
            .fixedSize()
        }
    }

    /// Under the button: why Claude is needed, or what Kestrel will do after the turn.
    private func caption(_ item: WorktreeSignals) -> String? {
        let id = item.worktreeId
        if let chosen = model.signalMonitor?.afterTurn[id] {
            return chosen == .merge ? String(localized: "Merget \(base) na deze beurt") : String(localized: "Rebaset op \(base) na deze beurt")
        }
        if !item.baseConflicts.isEmpty { return nil }
        if item.hasUncommittedChanges { return String(localized: "Niet-gecommit werk") }
        if model.sessions?.isWorking(worktreeId: id) == true { return String(localized: "Claude is bezig") }
        return nil
    }

    private func label(_ method: UpdateMethod) -> String {
        switch method {
        case .merge: String(localized: "Merge \(base)")
        case .rebase: String(localized: "Rebase op \(base)")
        }
    }

    private func afterTurnLabel(_ method: UpdateMethod) -> String {
        switch method {
        case .merge: String(localized: "Na deze beurt: merge \(base)")
        case .rebase: String(localized: "Na deze beurt: rebase op \(base)")
        }
    }

    private func claudeLabel(_ method: UpdateMethod, _ item: WorktreeSignals) -> String {
        let solve = !item.baseConflicts.isEmpty
        switch method {
        case .merge: return solve ? String(localized: "Laat Claude oplossen") : String(localized: "Laat Claude bijwerken")
        case .rebase: return solve ? String(localized: "Laat Claude oplossen met rebase") : String(localized: "Laat Claude rebasen")
        }
    }

    /// In the menu, under the rebase item: why it cannot, or that the pull request gets a force-push.
    @ViewBuilder private func rebaseNote(_ item: WorktreeSignals) -> some View {
        switch model.signalMonitor?.rebaseBlocker(worktreeId: item.worktreeId) {
        case .agentsNotMerged(let names):
            Text("Rebase kan pas als \(names.joined(separator: ", ")) is samengevoegd")
        case .delegatedAgent:
            Text("Een uitbestede agent wordt niet gerebaset")
        default:
            if item.ahead > 0 {
                Text(item.ahead == 1 ? "Rebase herschrijft 1 commit" : "Rebase herschrijft \(item.ahead) commits")
            }
            if worktree.prNumber != nil {
                Text("Na een rebase pusht Commit en PR met --force-with-lease")
            }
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
