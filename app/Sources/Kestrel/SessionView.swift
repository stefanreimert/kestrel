import SwiftUI
import KestrelCore

/// Werkruimte · gesprek (Main.html): header with status and controls, Gesprek and Logs, composer and inspector.
struct SessionView: View {
    var session: Session

    @Environment(AppModel.self) private var model
    @State private var tab: Tab = .conversation
    @State private var showPullRequest = false

    enum Tab: Hashable { case conversation, diff, terminal, logs }

    private var id: Int64 { session.id ?? -1 }
    private var manager: SessionManager? { model.sessions }
    private var runtime: SessionRuntime? { manager?.runtime(id) }
    private var worktree: Worktree? { model.worktree(id: session.worktreeId) }
    private var repo: Repo? { model.repo(id: worktree?.repoId) }
    private var review: ReviewStore? { model.reviewStore(for: session.worktreeId) }
    /// The orchestrator of a goal (PLAN, fase 6).
    private var isOrchestrator: Bool { worktree?.isOrchestrator == true }
    /// Diff and terminal need the worktree folder.
    private var liveWorktree: Worktree? {
        guard let worktree, worktree.status != .removed, FileManager.default.fileExists(atPath: worktree.path) else { return nil }
        return worktree
    }

    /// Below this width the inspector stays away, so the conversation keeps its room in the focus panel.
    private static let inspectorMinWidth: CGFloat = 860

    var body: some View {
        GeometryReader { proxy in
            content(showsInspector: proxy.size.width >= Self.inspectorMinWidth)
        }
        .onAppear {
            manager?.prepare(id)
            if let review, review.changes == nil, liveWorktree != nil { Task { await review.refresh() } }
        }
        .sheet(isPresented: $showPullRequest) {
            if let worktree { PullRequestSheet(session: session, worktree: worktree) }
        }
    }

    private func content(showsInspector: Bool) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                header
                    .padding(.horizontal, 24)
                    .padding(.top, 16)
                    .padding(.bottom, 10)
                banners.padding(.horizontal, 24)
                Picker("Weergave", selection: $tab) {
                    Text("Gesprek").tag(Tab.conversation)
                    // The orchestrator's worktree is a checkout of main without a branch: nothing to review there.
                    if !isOrchestrator {
                        Text(diffLabel).tag(Tab.diff)
                        Text("Terminal").tag(Tab.terminal)
                    }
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
                        Composer(session: session, runtime: runtime, worktreeGone: liveWorktree == nil)
                    case .diff:
                        if let worktree = liveWorktree, let review {
                            DiffView(session: session, worktree: worktree, store: review, runInTerminal: { command in
                                model.terminals.open(.command(command), worktree: worktree, repo: repo)
                                tab = .terminal
                            }, commitAndPR: { showPullRequest = true })
                        } else {
                            worktreeGone
                        }
                    case .terminal:
                        if let worktree = liveWorktree {
                            TerminalPane(session: session, worktree: worktree, onShared: { tab = .conversation })
                        } else {
                            worktreeGone
                        }
                    case .logs:
                        SessionLogsView(session: session, runtime: runtime)
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if tab == .conversation, showsInspector {
                // The Logs tab has its own side panel (Logs.html).
                Divider()
                SessionInspector(session: session)
                    .frame(width: 290)
            }
        }
    }

    private var diffLabel: String {
        guard let count = review?.changes?.files.count, count > 0 else { return "Diff" }
        return "Diff \(count)"
    }

    private var worktreeGone: some View {
        ContentUnavailableView("De worktree is opgeruimd", systemImage: "tray",
                               description: Text("De map van deze worktree bestaat niet meer."))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    Button("Commit & PR maken…") { showPullRequest = true }
                        .disabled(liveWorktree == nil)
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
                Banner(style: .failure, text: (session.lastError ?? String(localized: "De sessie stopte met een fout.")) + " "
                       + String(localized: "Stuur een bericht om het opnieuw te proberen.")) {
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
                Banner(style: .info, text: liveWorktree == nil
                       ? "Gearchiveerd. De worktree is opgeruimd, dus deze sessie kan niet verder; het gesprek blijft hier te lezen."
                       : "Gearchiveerd. Stuur een bericht om de sessie te hervatten.")
            default:
                EmptyView()
            }
            if isOrchestrator {
                Banner(style: .info, text: "Het gesprek van de orchestrator. Hij leest alleen en werkt met de tools van Kestrel; zijn plan en deeltaken staan bij het doel.") {
                    if let goalId = goalId {
                        Button("Open het doel") { model.selection = .goal(goalId) }
                    }
                }
            } else if session.status != .done, let note = modeNote {
                Banner(style: .info, text: note)
            }
        }
        .padding(.bottom, 4)
    }

    /// The goal whose orchestrator this session is.
    private var goalId: Int64? {
        model.orchestrator?.goal(sessionId: id)?.id ?? (try? model.database?.goal(sessionId: id))?.flatMap(\.id)
    }

    private var queueText: String {
        let queue = manager?.queue ?? []
        let place = (queue.firstIndex { $0.id == id } ?? 0) + 1
        return String(localized: "In de wachtrij (plek \(place) van \(queue.count)): de sessie start zodra er een plek vrij is.")
    }

    /// A plan-only session says why it may only plan.
    private var modeNote: String? {
        guard session.planOnly else { return nil }
        let writer = manager?.writer(worktreeId: session.worktreeId)?.title
        return writer.map {
            String(localized: "Eén schrijvende sessie per worktree: \($0) schrijft hier al. Deze sessie mag hier alleen plannen; na akkoord bouwt een nieuwe sessie het plan in een eigen worktree.")
        } ?? String(localized: "Eén schrijvende sessie per worktree. Deze sessie mag hier alleen plannen; na akkoord bouwt een nieuwe sessie het plan in een eigen worktree.")
    }

    private func isLoginProblem(_ text: String) -> Bool {
        let lower = text.lowercased()
        return lower.contains("login") || lower.contains("logged in") || lower.contains("niet gevonden") || lower.contains("not found")
            || lower.contains("api key")
    }
}

/// The message field with model, mode and context below it.
private struct Composer: View {
    var session: Session
    var runtime: SessionRuntime
    /// The worktree folder is gone: the session cannot run again.
    var worktreeGone = false

    @Environment(AppModel.self) private var model
    @State private var draft = ""
    @State private var images: [PromptImage] = []
    @State private var problem: String?

    private var id: Int64 { session.id ?? -1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    if !images.isEmpty {
                        AttachmentStrip(images: $images)
                    }
                    PromptTextView(text: $draft, acceptsImages: true, submitsOnReturn: true, maxLines: 8,
                                   focusOnAppear: true, onImages: attach, onSubmit: send)
                        .padding(.horizontal, -5)
                        .overlay(alignment: .topLeading) {
                            if draft.isEmpty {
                                Text(placeholder)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                                    .allowsHitTesting(false)
                            }
                        }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
                .help(promptAttachmentHelp)
                .disabled(worktreeGone)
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
            if let problem {
                AttachmentProblem(text: problem)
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
        .onChange(of: draft) { problem = nil }
        .onChange(of: images) { problem = nil }
    }

    private var placeholder: String {
        if worktreeGone { return String(localized: "De worktree is opgeruimd; deze sessie kan niet verder.") }
        if waitingPlan != nil { return String(localized: "Of geef feedback op het plan…") }
        return runtime.turnActive
            ? String(localized: "Typ alvast verder; het bericht gaat mee na deze beurt…") : String(localized: "Geef een vervolgopdracht…")
    }

    /// A plan that waits for approval: what you type is feedback on it.
    private var waitingPlan: PendingRequest? {
        runtime.pending.first { $0.kind == .plan }
    }

    private var canSend: Bool {
        !worktreeGone && (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !images.isEmpty)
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
            // The answer to a plan is a permission answer: text only (SPEC, Besluiten).
            guard images.isEmpty else {
                problem = String(localized: "Feedback op een plan gaat zonder afbeeldingen. Haal ze weg, of stuur ze na het plan als vervolgbericht.")
                return
            }
            model.revisePlan(plan, feedback: draft)
            draft = ""
            return
        }
        model.sessions?.send(UserMessage(text: draft, images: images), to: id)
        draft = ""
        images = []
        model.updateKeepAwake()
    }

    private func attach(_ inputs: [PromptImageInput]) {
        Task { problem = await attachImages(inputs, to: $images) }
    }

    private func changeMode(_ mode: PermissionMode) {
        if model.sessions?.setMode(mode, for: id) == false {
            model.show(String(localized: "Deze worktree heeft al een schrijvende sessie; deze sessie mag alleen plannen."))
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
                if let worktree {
                    worktreeSection(worktree)
                    // The orchestrator's worktree has no branch of its own: no signals, no pull request.
                    if !worktree.isOrchestrator {
                        SignalSection(worktree: worktree)
                        PullRequestSection(session: session, worktree: worktree)
                    }
                }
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
            if let id = session.id {
                KeyValueRow(label: "Kosten (geschat)", value: Money.format(model.costs.session(id)))
            }
            Text("Met een abonnement betaal je dit niet per beurt; het bedrag is wat het via de API gekost zou hebben.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
    var label: LocalizedStringKey
    var value: Double
    var resets: Date?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(label)
                Spacer()
                Text(verbatim: "\(Int((value * 100).rounded()))%").monospacedDigit()
            }
            .font(.callout)
            ProgressView(value: min(1, max(0, value)))
                .tint(value >= 0.9 ? .signalRed : (value >= 0.7 ? .signalOrange : .accentColor))
            if let resets {
                Text("Weer vrij \(resets.formatted(.relative(presentation: .named)))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

/// The pull request of the worktree: state, CI checks, and a red build to Claude in one click.
struct PullRequestSection: View {
    var session: Session
    var worktree: Worktree

    @Environment(AppModel.self) private var model

    var body: some View {
        if let number = worktree.prNumber, worktree.status == .prOpen || worktree.status == .merged, let wid = worktree.id {
            let status = model.pullRequests?.statuses[wid]
            VStack(alignment: .leading, spacing: 8) {
                PanelHeading(title: "Pull request")
                HStack {
                    if let link = (status?.info.url ?? worktree.prUrl).flatMap(URL.init(string:)) {
                        Link("#\(number)", destination: link)
                    } else {
                        Text("#\(number)")
                    }
                    if let title = status?.info.title { Text(title).lineLimit(1).foregroundStyle(.secondary) }
                    Spacer()
                    Text(stateText(status)).foregroundStyle(.secondary)
                }
                .font(.callout)
                if worktree.status == .merged {
                    if let note = model.pullRequests?.mergeNotes[wid] {
                        Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                } else if let status {
                    ChecksLabel(summary: status.summary)
                    let failed = status.checks.filter { $0.bucket == .fail || $0.bucket == .cancel }
                    ForEach(failed) { check in
                        HStack {
                            Image(systemName: "xmark").foregroundStyle(.signalRed)
                            if let link = check.link.flatMap(URL.init(string:)), !(check.link ?? "").isEmpty {
                                Link(check.name, destination: link)
                            } else {
                                Text(check.name)
                            }
                        }
                        .font(.caption)
                    }
                    if !failed.isEmpty {
                        Button("Fout naar Claude sturen") {
                            if let id = session.id {
                                model.sessions?.send(ChecksSummary.failureMessage(status.checks, pullRequest: number), to: id)
                                model.updateKeepAwake()
                            }
                        }
                        .disabled(session.status == .done)
                    }
                    if let error = status.error {
                        Text(error).font(.caption).foregroundStyle(.signalOrange).lineLimit(3)
                    }
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text("Bijgewerkt \(Format.elapsed(since: status.checkedAt, now: context.date)) geleden")
                            .font(.caption).foregroundStyle(.tertiary)
                    }
                }
                if worktree.status == .prOpen {
                    Button("Vernieuwen") { Task { await model.pullRequests?.refresh(wid) } }
                        .controlSize(.small)
                }
            }
        }
    }

    private func stateText(_ status: PullRequestMonitor.Status?) -> String {
        if worktree.status == .merged { return String(localized: "Gemerged") }
        guard let info = status?.info else { return String(localized: "Open") }
        switch info.state {
        case .open: return info.isDraft == true ? String(localized: "Concept") : String(localized: "Open")
        case .closed: return String(localized: "Gesloten")
        case .merged: return String(localized: "Gemerged")
        }
    }
}

/// "3 controles geslaagd" with a coloured icon.
struct ChecksLabel: View {
    var summary: ChecksSummary

    var body: some View {
        Label {
            Text(summary.text)
        } icon: {
            switch summary {
            case .none: Image(systemName: "circle.dashed").foregroundStyle(.secondary)
            case .pending: Image(systemName: "clock").foregroundStyle(.signalOrange)
            case .passed: Image(systemName: "checkmark.circle.fill").foregroundStyle(.signalGreen)
            case .failed: Image(systemName: "xmark.octagon.fill").foregroundStyle(.signalRed)
            }
        }
        .font(.callout)
    }
}
