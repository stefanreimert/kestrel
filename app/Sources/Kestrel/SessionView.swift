import SwiftUI
import KestrelCore

/// Werkruimte · gesprek (Main.html): header with status and controls, Gesprek and Logs, composer and inspector.
struct SessionView: View {
    var session: Session

    @Environment(AppModel.self) private var model
    @State private var tab: Tab = .conversation

    enum Tab: Hashable { case conversation, logs }

    private var id: Int64 { session.id ?? -1 }
    private var manager: SessionManager? { model.sessions }
    private var runtime: SessionRuntime? { manager?.runtime(id) }
    private var worktree: Worktree? { model.worktree(id: session.worktreeId) }
    private var repo: Repo? { model.repo(id: worktree?.repoId) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                    .padding(.bottom, 10)
                banners.padding(.horizontal, 24)
                Picker("Weergave", selection: $tab) {
                    Text("Gesprek").tag(Tab.conversation)
                    Text("Logs").tag(Tab.logs)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 24)
                .padding(.vertical, 8)
                Divider()
                if let runtime {
                    switch tab {
                    case .conversation:
                        ConversationView(runtime: runtime, session: session, worktreePath: worktree?.path ?? "")
                        Divider()
                        Composer(session: session, runtime: runtime)
                    case .logs:
                        SessionLogsView(session: session, runtime: runtime)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if tab == .conversation {
                // The Logs tab has its own side panel (Logs.html).
                Divider()
                SessionInspector(session: session)
                    .frame(width: 290)
            }
        }
        .onAppear { manager?.prepare(id) }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text([repo?.name, worktree?.branch, worktree.map { Format.path($0.path) }].compactMap { $0 }.joined(separator: " › "))
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.title)
                        .font(.title2.weight(.semibold))
                        .lineLimit(2)
                        .textSelection(.enabled)
                    // No fixedSize here: a status line wider than the column leaves the whole window blank.
                    // Why a plan-only session may only plan is in the banner below.
                    HStack(spacing: 8) {
                        StatusBadge(status: session.status).fixedSize()
                        Text(session.model.displayName)
                        Text(session.effectiveMode.displayName)
                        if session.status == .running, let since = runtime?.turnStartedAt {
                            TimelineView(.periodic(from: .now, by: 30)) { context in
                                Text(Format.elapsed(since: since, now: context.date))
                            }
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                Spacer(minLength: 8)
                Button("Pauzeer") { manager?.interrupt(id) }
                    .disabled(runtime?.turnActive != true)
                    .help("Onderbreek de beurt; het proces blijft en je typt direct verder (⌘.)")
                Button("Stop") { manager?.stop(id) }
                    .disabled(!(runtime?.hasProcess == true || session.status == .queued))
                    .help(session.status == .queued ? "Haal de sessie uit de wachtrij" : "Stop het claude-proces; een volgend bericht hervat de sessie")
                Menu {
                    Button("Toon transcript in Finder") { model.revealTranscript(session) }
                        .disabled(!session.cliStarted)
                    if let worktree {
                        Button("Open worktree in Finder") { model.openInFinder(worktree.url) }
                        Button("Ga naar worktree") { if let wid = worktree.id { model.selection = .worktree(wid) } }
                    }
                    Divider()
                    Button("Archiveren") { manager?.archive(id) }
                        .disabled(session.status == .done)
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuIndicator(.hidden)
                .fixedSize()
            }
        }
    }

    // MARK: Banners

    @ViewBuilder private var banners: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch session.status {
            case .failed:
                Banner(style: .failure, text: (session.lastError ?? "De sessie stopte met een fout.") + " Stuur een bericht om het opnieuw te proberen.") {
                    if session.lastError.map(isLoginProblem) == true {
                        Button("Claude Code koppelen…") { model.showClaudeSetup = true }
                    }
                }
            case .queued:
                if let until = manager?.pausedUntil {
                    Banner(style: .info, text: "Abonnementslimiet bereikt. De wachtrij gaat verder om \(until.formatted(date: .omitted, time: .shortened)).")
                } else {
                    Banner(style: .info, text: queueText)
                }
            case .done:
                Banner(style: .info, text: "Gearchiveerd. Stuur een bericht om de sessie te hervatten.")
            default:
                EmptyView()
            }
            if session.status != .done, let note = modeNote {
                Banner(style: .info, text: note)
            }
        }
        .padding(.bottom, 4)
    }

    private var queueText: String {
        let queue = manager?.queue ?? []
        let place = (queue.firstIndex { $0.id == id } ?? 0) + 1
        return "In de wachtrij (plek \(place) van \(queue.count)): de sessie start zodra er een plek vrij is."
    }

    /// A plan-only session says why it may only plan.
    private var modeNote: String? {
        guard session.planOnly else { return nil }
        let writer = manager?.writer(worktreeId: session.worktreeId)?.title
        return "Eén schrijvende sessie per worktree\(writer.map { ": \($0) schrijft hier al" } ?? ""). Deze sessie mag hier alleen plannen; na akkoord bouwt een nieuwe sessie het plan in een eigen worktree."
    }

    private func isLoginProblem(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("login") || lower.contains("logged in") || lower.contains("niet gevonden") || lower.contains("api key")
    }
}

/// The message field with model, mode and context below it.
private struct Composer: View {
    var session: Session
    var runtime: SessionRuntime

    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @FocusState private var focused: Bool

    private var id: Int64 { session.id ?? -1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                TextField(placeholder, text: $draft, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(1...8)
                    .focused($focused)
                    .onSubmit(send)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
                Button(action: send) {
                    Image(systemName: "arrow.up.circle.fill").font(.title)
                }
                .buttonStyle(.plain)
                .foregroundStyle(canSend ? Color.accentColor : Color.secondary)
                .disabled(!canSend)
                // While a card waits, ⌘↩ belongs to its main button.
                .keyboardShortcut(runtime.pending.isEmpty ? .approve : nil)
                .help("Versturen (↩ of ⌘↩; ⌥↩ voor een nieuwe regel)")
            }
            HStack(spacing: 12) {
                Picker("Model", selection: Binding(get: { session.model }, set: { model.sessions?.setModel($0, for: id) })) {
                    ForEach(ModelChoice.allCases) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                Picker("Modus", selection: Binding(get: { session.effectiveMode }, set: changeMode)) {
                    ForEach(PermissionMode.allCases) { Text($0.displayName).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
                .help(session.effectiveMode.explanation)
                Spacer()
                if let context = contextText {
                    Text(context).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
        .onAppear { focused = true }
    }

    private var placeholder: String {
        if waitingPlan != nil { return "Of geef feedback op het plan…" }
        return runtime.turnActive ? "Typ alvast verder; het bericht gaat mee na deze beurt…" : "Geef een vervolgopdracht…"
    }

    /// A plan that waits for approval: what you type is feedback on it.
    private var waitingPlan: PendingRequest? {
        runtime.pending.first { $0.kind == .plan }
    }

    private var canSend: Bool {
        !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var contextText: String? {
        guard let tokens = runtime.contextTokens ?? session.contextTokens, tokens > 0 else { return nil }
        guard let window = session.contextWindow, window > 0 else { return "Context \(Format.tokens(tokens))" }
        let percent = Int((Double(tokens) / Double(window) * 100).rounded())
        return "Context \(percent)% · \(Format.tokens(tokens)) / \(Format.tokens(window))"
    }

    private func send() {
        guard canSend else { return }
        if let plan = waitingPlan {
            model.revisePlan(plan, feedback: draft)
            draft = ""
            return
        }
        model.sessions?.send(draft, to: id)
        draft = ""
        model.updateKeepAwake()
    }

    private func changeMode(_ mode: PermissionMode) {
        if model.sessions?.setMode(mode, for: id) == false {
            model.show("Deze worktree heeft al een schrijvende sessie; deze sessie mag alleen plannen.")
        }
    }
}

/// Right-hand panel: worktree, changes, context, tokens and other sessions here.
private struct SessionInspector: View {
    var session: Session

    @Environment(AppModel.self) private var model

    private var worktree: Worktree? { model.worktree(id: session.worktreeId) }
    private var runtime: SessionRuntime? { model.sessions?.runtime(session.id ?? -1) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if let worktree { worktreeSection(worktree) }
                contextSection
                tokensSection
                limitsSection
                othersSection
            }
            .padding(20)
        }
    }

    private func worktreeSection(_ worktree: Worktree) -> some View {
        let row = model.row(for: worktree)
        return VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Worktree")
            Text(Format.path(worktree.path))
                .font(.system(.caption, design: .monospaced))
                .lineLimit(2).truncationMode(.middle)
                .textSelection(.enabled)
                .help(worktree.path)
            KeyValueRow(label: "Basis", value: worktree.baseBranch)
            KeyValueRow(label: "Wijzigingen", value: Format.status(row?.status))
            if let port = worktree.port { KeyValueRow(label: "Poort", value: String(port)) }
            Button("Open in Finder") { model.openInFinder(worktree.url) }
        }
    }

    @ViewBuilder private var contextSection: some View {
        if let tokens = runtime?.contextTokens ?? session.contextTokens, tokens > 0 {
            VStack(alignment: .leading, spacing: 8) {
                PanelHeading(title: "Context")
                if let window = session.contextWindow, window > 0 {
                    ProgressView(value: min(1, Double(tokens) / Double(window)))
                    Text("\(Format.tokens(tokens)) van \(Format.tokens(window)) tokens")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("\(Format.tokens(tokens)) tokens").font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var tokensSection: some View {
        let usage = runtime?.totalUsage ?? TokenUsage()
        return VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Tokens deze sessie")
            Text(Format.tokens(usage.total)).font(.title2.weight(.semibold)).monospacedDigit()
            KeyValueRow(label: "Input", value: Format.tokens(usage.input))
            KeyValueRow(label: "Output", value: Format.tokens(usage.output))
            KeyValueRow(label: "Cache", value: Format.tokens(usage.cacheRead + usage.cacheCreation))
            Text("Valt onder je abonnement; geen kosten per sessie.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var limitsSection: some View {
        if let limit = model.sessions?.rateLimit, limit.fiveHourUtilization != nil || limit.sevenDayUtilization != nil {
            VStack(alignment: .leading, spacing: 8) {
                PanelHeading(title: "Abonnement")
                if let five = limit.fiveHourUtilization {
                    LimitRow(label: "5 uur", value: five, resets: limit.fiveHourResetsAt)
                }
                if let week = limit.sevenDayUtilization {
                    LimitRow(label: "Week", value: week, resets: limit.sevenDayResetsAt)
                }
            }
        }
    }

    @ViewBuilder private var othersSection: some View {
        let others = model.openSessions(worktreeId: session.worktreeId).filter { $0.id != session.id }
        if !others.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                PanelHeading(title: "Ook in deze worktree")
                ForEach(others) { other in
                    Button {
                        if let oid = other.id { model.selection = .session(oid) }
                    } label: {
                        HStack {
                            Text(other.title).lineLimit(1)
                            Spacer()
                            StatusBadge(status: other.status)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .font(.callout)
                }
            }
        }
    }
}

private struct LimitRow: View {
    var label: String
    var value: Double
    var resets: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                Spacer()
                Text("\(Int((value * 100).rounded()))%").monospacedDigit()
            }
            .font(.callout)
            ProgressView(value: min(1, max(0, value)))
                .tint(value >= 0.9 ? .red : (value >= 0.7 ? .orange : .accentColor))
            if let resets {
                Text("Weer vrij \(resets.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
