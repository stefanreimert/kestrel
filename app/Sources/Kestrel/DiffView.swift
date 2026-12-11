import AppKit
import SwiftUI
import KestrelCore

/// Diff-review (Diff.html): files with *Bekeken*, the unified diff with comments per line, Claude's summary,
/// checks and your comments.
struct DiffView: View {
    var session: Session
    var worktree: Worktree
    var store: ReviewStore
    /// Runs a command in a terminal tab of the worktree.
    var runInTerminal: (String) -> Void
    var commitAndPR: () -> Void

    @Environment(AppModel.self) private var model
    @State private var selectedPath: String?
    /// Nil: the side panel shows when there is room for it.
    @State private var showPanel: Bool?
    @State private var isWide = true

    private var selected: FileDiff? {
        store.files.first { $0.path == selectedPath } ?? store.files.first
    }

    var body: some View {
        VStack(spacing: 0) {
            toolbar
            Divider()
            if let changes = store.changes, !changes.isEmpty {
                GeometryReader { geometry in
                    let wide = geometry.size.width >= 980
                    let panel = showPanel ?? wide
                    HStack(spacing: 0) {
                        // Narrow windows: a smaller file list, more so when the panel is shown anyway.
                        fileList.frame(width: geometry.size.width >= 760 ? 230 : panel ? 160 : 190)
                        Divider()
                        if let file = selected {
                            FileDiffView(file: file, store: store, session: session, worktree: worktree)
                                .id(file.path)
                                .frame(maxWidth: .infinity)
                        }
                        if panel {
                            Divider()
                            ReviewSidePanel(session: session, store: store, select: { selectedPath = $0 }, runInTerminal: runInTerminal)
                                .frame(width: 270)
                        }
                    }
                    .onAppear { isWide = wide }
                    .onChange(of: wide) { isWide = wide; showPanel = nil }
                }
            } else if let error = store.error {
                ContentUnavailableView("De diff kon niet worden gelezen", systemImage: "exclamationmark.triangle", description: Text(error))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.changes == nil {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Geen wijzigingen", systemImage: "checkmark.circle",
                                       description: Text("Deze worktree is gelijk aan \(worktree.baseBranch)."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: worktree.id) { await store.refresh() }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            if let changes = store.changes, !changes.isEmpty {
                Text("\(changes.files.count) \(changes.files.count == 1 ? "bestand" : "bestanden")")
                HStack(spacing: 4) {
                    Text("+\(changes.additions)").foregroundStyle(.signalGreen)
                    Text("−\(changes.deletions)").foregroundStyle(.signalRed)
                }
                .monospacedDigit()
            }
            if store.isLoading { ProgressView().controlSize(.small) }
            Spacer()
            if let status = model.pullRequests?.statuses[worktree.id ?? -1] {
                Link("Pull request #\(status.info.number)", destination: URL(string: status.info.url) ?? worktree.url)
            }
            Button("Vernieuwen") { Task { await store.refresh() } }
                .help("Lees de diff opnieuw")
            Button {
                showPanel = !(showPanel ?? isWide)
            } label: {
                Label(store.comments.isEmpty ? "Paneel" : "Paneel (\(store.comments.count))", systemImage: "sidebar.right")
            }
            .help("Samenvatting van Claude, controles en je opmerkingen tonen of verbergen")
            if worktree.parentWorktreeId == nil {
                Button("Code opruimen") {
                    Task { await model.cleanUpCode(session: session, worktree: worktree) }
                }
                .help("De agent draait /simplify en /code-review over zijn hele branch en lost op wat eruit komt")
                .disabled(!canCleanUp)
            }
            Button("Commit & PR maken", action: commitAndPR)
                .buttonStyle(.borderedProminent)
                .disabled(store.changes?.isEmpty ?? true)
        }
        .font(.callout)
        .padding(.horizontal, 24)
        .padding(.vertical, 8)
    }

    /// *Code opruimen* needs the session idle: its three messages each wait for the answer to the one before.
    private var canCleanUp: Bool {
        guard session.status != .done, let id = session.id, model.codeCleanups[worktree.id ?? -1]?.isRunning != true else { return false }
        return model.sessions?.runtime(id)?.isWorking != true
    }

    private var fileList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Bestanden").font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(store.reviewedCount) van \(store.files.count) bekeken")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            List(selection: Binding(get: { selected?.path }, set: { selectedPath = $0 })) {
                ForEach(store.files) { file in
                    FileRow(file: file, reviewed: store.isReviewed(file), comments: store.comments(for: file.path).count)
                        .tag(file.path)
                }
            }
            .listStyle(.sidebar)
            Divider()
            Toggle("Witruimte negeren", isOn: Binding(get: { store.ignoreWhitespace }, set: { store.ignoreWhitespace = $0 }))
                .toggleStyle(.checkbox)
                .font(.callout)
                .padding(12)
        }
    }
}

extension FileDiff.Change {
    var tint: Color {
        switch self {
        case .added: .signalGreen
        case .deleted: .signalRed
        case .renamed, .copied: .signalPurple
        case .modified: .signalOrange
        }
    }
}

private struct FileRow: View {
    var file: FileDiff
    var reviewed: Bool
    var comments: Int

    var body: some View {
        HStack(spacing: 8) {
            Text(file.change.letter)
                .font(.caption.weight(.bold).monospaced())
                .foregroundStyle(file.change.tint)
                .frame(width: 14)
            VStack(alignment: .leading, spacing: 1) {
                Text(file.fileName).lineLimit(1).truncationMode(.middle)
                let dir = (file.path as NSString).deletingLastPathComponent
                if !dir.isEmpty {
                    Text(dir).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                }
            }
            Spacer(minLength: 4)
            if comments > 0 {
                Label("\(comments)", systemImage: "text.bubble").labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.secondary)
            }
            if file.isBinary {
                Text("bin").font(.caption).foregroundStyle(.secondary)
            } else {
                HStack(spacing: 3) {
                    if file.additions > 0 { Text("+\(file.additions)").foregroundStyle(.signalGreen) }
                    if file.deletions > 0 { Text("−\(file.deletions)").foregroundStyle(.signalRed) }
                }
                .font(.caption).monospacedDigit()
            }
            Image(systemName: "checkmark")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.signalGreen)
                .opacity(reviewed ? 1 : 0)
        }
        .help(file.path)
    }
}

/// One file: header with *Bekeken*, hunks with line numbers, comments under their line.
private struct FileDiffView: View {
    var file: FileDiff
    var store: ReviewStore
    var session: Session
    var worktree: Worktree

    @Environment(AppModel.self) private var model
    /// The line that gets a new comment.
    @State private var commenting: String?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if let note = emptyNote {
                        Text(note).foregroundStyle(.secondary).padding(20)
                    }
                    ForEach(Array(file.hunks.enumerated()), id: \.offset) { hunkIndex, hunk in
                        Text(hunk.header)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.accentColor.opacity(0.08))
                        ForEach(Array(hunk.lines.enumerated()), id: \.offset) { lineIndex, line in
                            let key = "\(hunkIndex)-\(lineIndex)"
                            DiffLineRow(line: line, canComment: ReviewStore.place(of: line) != nil) {
                                commenting = commenting == key ? nil : key
                            }
                            ForEach(store.comments(for: file.path, line: line)) { comment in
                                CommentBox(comment: comment, store: store, session: session)
                            }
                            if commenting == key {
                                CommentEditor(initial: "", placeholder: "Opmerking voor Claude bij deze regel…") { text in
                                    store.addComment(path: file.path, line: line, text: text)
                                    commenting = nil
                                } cancel: {
                                    commenting = nil
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 6)
                            }
                        }
                    }
                }
                .padding(.bottom, 20)
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Text(file.path)
                .font(.system(.callout, design: .monospaced).weight(.medium))
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
                .help(file.path)
            if let old = file.oldPath, file.change == .renamed || file.change == .copied {
                Text("← \(old)").font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if !file.isBinary {
                HStack(spacing: 4) {
                    Text("+\(file.additions)").foregroundStyle(.signalGreen)
                    Text("−\(file.deletions)").foregroundStyle(.signalRed)
                }
                .font(.callout).monospacedDigit()
                .fixedSize()
            }
            if let mode = file.modeChange {
                Text(mode).font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            Spacer(minLength: 8)
            Toggle("Bekeken", isOn: Binding(get: { store.isReviewed(file) }, set: { store.setReviewed(file, $0) }))
                .toggleStyle(.checkbox)
                .fixedSize()
            Button {
                model.openInEditor(worktree.url.appendingPathComponent(file.path))
            } label: {
                Image(systemName: "arrow.up.forward.app")
            }
            .help("Open in editor")
            .disabled(file.change == .deleted)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var emptyNote: String? {
        if file.isBinary { return String(localized: "Binair bestand; er is geen tekst-diff.") }
        if file.isTooLarge { return String(localized: "Dit bestand is te groot om hier te tonen.") }
        if file.hunks.isEmpty {
            switch file.change {
            case .renamed: return String(localized: "Hernoemd van \(file.oldPath ?? "?"); de inhoud is gelijk.")
            case .copied: return String(localized: "Gekopieerd van \(file.oldPath ?? "?"); de inhoud is gelijk.")
            default: return file.modeChange != nil ? String(localized: "Alleen de rechten zijn gewijzigd.") : String(localized: "Leeg bestand.")
            }
        }
        return nil
    }
}

private struct DiffLineRow: View {
    var line: DiffLine
    var canComment: Bool
    var comment: () -> Void

    @State private var hovering = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Button(action: comment) {
                Image(systemName: "plus.bubble.fill").font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .frame(width: 20)
            .opacity(hovering && canComment ? 1 : 0)
            .disabled(!canComment)
            .help("Opmerking bij deze regel")
            number(line.oldLine)
            number(line.newLine)
            Text(sign)
                .foregroundStyle(signColor)
                .frame(width: 16, alignment: .center)
            Text(line.kind == .noNewline ? String(localized: "\\ Geen nieuwe regel aan het einde") : (line.text.isEmpty ? " " : line.text))
                .foregroundStyle(line.kind == .noNewline ? .secondary : .primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.vertical, 1)
        .background(background)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) { if canComment { comment() } }
    }

    private func number(_ value: Int?) -> some View {
        Text(value.map(String.init) ?? "")
            .foregroundStyle(.tertiary)
            .frame(width: 34, alignment: .trailing)
            .padding(.trailing, 4)
    }

    private var sign: String {
        switch line.kind {
        case .added: "+"
        case .removed: "−"
        default: ""
        }
    }

    private var signColor: Color {
        line.kind == .added ? .signalGreen : (line.kind == .removed ? .signalRed : .secondary)
    }

    private var background: Color {
        switch line.kind {
        case .added: Color.signalGreen.opacity(0.12)
        case .removed: Color.signalRed.opacity(0.12)
        default: .clear
        }
    }
}

/// A comment of yours under its line: edit, delete, or send it alone.
private struct CommentBox: View {
    var comment: ReviewComment
    var store: ReviewStore
    var session: Session

    @Environment(AppModel.self) private var model
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if editing {
                CommentEditor(initial: comment.text, placeholder: "") { text in
                    store.updateComment(comment, text: text)
                    editing = false
                } cancel: {
                    editing = false
                }
            } else {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("JIJ").font(.caption2.weight(.bold)).foregroundStyle(Color.accentColor)
                    Text(comment.text).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 12) {
                    Button("Bewerken") { editing = true }
                    Button("Verwijderen") { store.deleteComment(comment) }
                    Button("Nu naar Claude sturen") { send() }
                        .disabled(session.status == .done)
                }
                .buttonStyle(.link)
                .font(.caption)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.4)))
        .padding(.horizontal, 16)
        .padding(.vertical, 4)
    }

    private func send() {
        guard let sessions = model.sessions, let id = session.id else { return }
        if store.send([comment], to: id, sessions: sessions) {
            model.updateKeepAwake()
            model.show(String(localized: "Opmerking naar Claude gestuurd."))
        }
    }
}

private struct CommentEditor: View {
    var initial: String
    var placeholder: LocalizedStringKey
    var save: (String) -> Void
    var cancel: () -> Void

    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            TextField(placeholder, text: $text, axis: .vertical)
                .textFieldStyle(.roundedBorder)
                .lineLimit(2...8)
                .focused($focused)
            HStack {
                Button("Annuleren", action: cancel).keyboardShortcut(.cancelAction)
                Button("Bewaar") { save(text) }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .controlSize(.small)
        }
        .onAppear {
            text = initial
            focused = true
        }
    }
}

/// What *Code opruimen* did, one row per step, with the answer in a popover.
private struct CodeCleanupRows: View {
    var cleanup: CodeCleanup
    @State private var shown: CodeCleanup.Step?

    var body: some View {
        ForEach(CodeCleanup.Step.allCases) { step in
            if let state = cleanup.states[step] {
                Button { shown = step } label: { row(step, state) }
                    .buttonStyle(.plain)
                    .popover(isPresented: Binding(get: { shown == step }, set: { if !$0 { shown = nil } })) {
                        ScrollView {
                            Text(text(of: state)).font(.callout).textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                        }
                        .frame(width: 420, height: 300)
                    }
            }
        }
    }

    private func row(_ step: CodeCleanup.Step, _ state: CodeCleanup.State) -> some View {
        HStack(spacing: 8) {
            switch state {
            case .running: ProgressView().controlSize(.mini)
            case .done: Image(systemName: "checkmark").foregroundStyle(.signalGreen)
            case .failed: Image(systemName: "xmark").foregroundStyle(.signalRed)
            }
            Text(step.title).font(.system(.caption, design: .monospaced))
            Spacer(minLength: 4)
            Text(summary(of: state)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
        }
        .contentShape(Rectangle())
    }

    private func summary(of state: CodeCleanup.State) -> String {
        switch state {
        case .running: String(localized: "bezig…")
        case .done: state.summary ?? ""
        case .failed(let message): message
        }
    }

    private func text(of state: CodeCleanup.State) -> String {
        switch state {
        case .running: String(localized: "Claude is hiermee bezig.")
        case .done(let text): text
        case .failed(let message): message
        }
    }
}

/// Samenvatting van Claude, Controles, Jouw opmerkingen.
private struct ReviewSidePanel: View {
    var session: Session
    var store: ReviewStore
    var select: (String) -> Void
    var runInTerminal: (String) -> Void

    @Environment(AppModel.self) private var model
    @State private var shownCheck: String?

    private var runtime: SessionRuntime? { model.sessions?.runtime(session.id ?? -1) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                summary
                checks
                comments
            }
            .padding(20)
        }
    }

    @ViewBuilder private var summary: some View {
        // Claude's last text, but not its answer to *Commit & PR maken*.
        let text = runtime?.conversation.items.reversed().lazy.compactMap { item -> String? in
            if case .assistant(let text) = item.kind, PullRequestProposal.parse(text) == nil { return text }
            return nil
        }.first
        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Samenvatting van Claude")
            if let text {
                MarkdownText(text: text).font(.callout)
            } else {
                Text("Claude heeft in deze sessie nog niets samengevat.").font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var checks: some View {
        let list = runtime.map { ClaudeCommand.checks(from: $0.conversation) } ?? []
        let cleanup = model.codeCleanups[session.worktreeId]
        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Controles")
            if let cleanup { CodeCleanupRows(cleanup: cleanup) }
            if list.isEmpty, cleanup == nil {
                Text("Claude heeft geen tests, builds of linters gedraaid.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(list) { command in
                    Button { shownCheck = command.id } label: { CommandRow(command: command) }
                        .buttonStyle(.plain)
                        .popover(isPresented: Binding(get: { shownCheck == command.id }, set: { if !$0 { shownCheck = nil } })) {
                            CommandDetail(command: command) {
                                shownCheck = nil
                                runInTerminal(command.command)
                            }
                        }
                }
                Button("Opnieuw draaien") {
                    runInTerminal(list.reversed().map(\.command).joined(separator: "; "))
                }
                .help("Draait deze controles in een terminal van de worktree")
            }
        }
    }

    private var comments: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Jouw opmerkingen (\(store.comments.count))")
            if store.comments.isEmpty {
                Text("Klik op het plusje naast een regel (of dubbelklik de regel) voor een opmerking.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            ForEach(store.comments) { comment in
                Button { select(comment.path) } label: {
                    Text("\(comment.location) · \(Notifier.firstLine(of: comment.text))")
                        .font(.callout).lineLimit(1).truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(comment.text)
            }
            Button("Alle opmerkingen naar Claude sturen") { sendAll() }
                .buttonStyle(.borderedProminent)
                .disabled(store.comments.isEmpty || session.status == .done)
            Text("Claude verwerkt ze in dezelfde sessie; de status gaat terug naar Bezig.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func sendAll() {
        guard let sessions = model.sessions, let id = session.id else { return }
        let count = store.comments.count
        if store.send(to: id, sessions: sessions) {
            model.updateKeepAwake()
            model.show(count == 1 ? String(localized: "Opmerking naar Claude gestuurd.") : String(localized: "\(count) opmerkingen naar Claude gestuurd."))
        }
    }
}
