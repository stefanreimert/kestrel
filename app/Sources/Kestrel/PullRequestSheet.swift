import AppKit
import SwiftUI
import KestrelCore

/// Progress of *Commit, push en PR maken*, updated from the steps as they run.
@MainActor @Observable
private final class PullRequestProgress {
    var steps: [PullRequestStep: PullRequestStepState] = [:]

    /// Updates arrive in tasks; a late *running* never hides a result.
    func set(_ step: PullRequestStep, _ state: PullRequestStepState) {
        if state == .running, let current = steps[step], current != .running { return }
        steps[step] = state
    }
}

/// Commit & pull request: texts proposed by Claude in the same session, base branch, reviewers,
/// labels, then commit → push → `gh pr create` with progress.
struct PullRequestSheet: View {
    var session: Session
    var worktree: Worktree

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var commitMessage = ""
    @State private var title = ""
    @State private var prBody = ""
    @State private var base = ""
    @State private var reviewers = ""
    @State private var labels = ""
    @State private var isDraft = false
    @State private var cleanupAfterMerge = true
    @State private var archiveAfterMerge = true
    /// *Code opruimen* as the first step (spec, Besluiten, *Code opruimen vóór de PR*).
    @State private var cleanCode = true
    /// Whether this sheet started a *Code opruimen*: only then its state shows in the steps.
    @State private var cleaning = false
    @State private var delegated: [DelegatedWork] = []

    @State private var proposing = false
    @State private var proposalNote: String?
    @State private var login: String?
    @State private var progress = PullRequestProgress()
    @State private var running = false
    @State private var created: PullRequestInfo?
    @State private var error: String?
    /// Height of everything between the heading and the footer; the scroll view is never taller than that.
    @State private var middleHeight: CGFloat?
    /// Height the scroll view got: less than `middleHeight` when the window is too low for the whole sheet.
    @State private var visibleHeight: CGFloat?

    private var repo: Repo? { model.repo(id: worktree.repoId) }
    /// One pull request per main agent; a delegated agent's work goes into his.
    private var isMainAgent: Bool { worktree.parentWorktreeId == nil }
    private var codeCleanup: CodeCleanup? { cleaning ? model.codeCleanups[worktree.id ?? -1] : nil }
    private var changes: WorktreeChanges? { model.reviewStore(for: worktree.id ?? -1)?.changes }
    /// The pull request that was already open when the sheet appeared; new commits go into it.
    @State private var existingPR: Int?

    var body: some View {
        // The heading and the buttons stay in view; in a low window the part between them scrolls.
        VStack(alignment: .leading, spacing: 0) {
            heading
                .padding([.horizontal, .top], 20)
                .padding(.bottom, 12)
            if scrolls { Divider() }
            ScrollViewReader { proxy in
                ScrollView {
                    middle
                        // Room for focus rings at the edges of the scroll view.
                        .padding(.vertical, 4)
                        .padding(.horizontal, 20)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self, of: \.size.height) { middleHeight = $0 }
                        .id(Self.middleID)
                }
                .frame(maxHeight: middleHeight)
                .onGeometryChange(for: CGFloat.self, of: \.size.height) { visibleHeight = $0 }
                .scrollBounceBehavior(.basedOnSize)
                // The steps and their outcome are at the end: show them once they change.
                .onChange(of: running) { showEnd(proxy) }
                .onChange(of: error) { showEnd(proxy) }
            }
            if scrolls { Divider() }
            footer
                .padding([.horizontal, .bottom], 20)
                .padding(.top, 12)
        }
        .frame(width: 640)
        .fitsInParentWindow()
        .task { await prepare() }
    }

    private static let middleID = "middle"

    /// Whether part of the middle is out of view; lines then mark where it scrolls under the heading and the footer.
    private var scrolls: Bool {
        guard let middleHeight, let visibleHeight else { return false }
        return middleHeight > visibleHeight + 1
    }

    private func showEnd(_ proxy: ScrollViewProxy) {
        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(Self.middleID, anchor: .bottom) }
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Commit & pull request · \(session.title)").font(.headline).lineLimit(1)
            if proposing {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Claude stelt de teksten voor op basis van de diff…")
                    Button("Zelf invullen") { proposing = false }.buttonStyle(.link)
                }
                .font(.callout).foregroundStyle(.secondary)
            } else {
                Text(proposalNote ?? String(localized: "Teksten voorgesteld door Claude op basis van de diff. Pas gerust aan."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }

    private var middle: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let existingPR, created == nil {
                Banner(style: .info, text: "Er is al een pull request (#\(existingPR)); nieuwe commits komen daarin.")
            }
            if !delegated.isEmpty { delegatedWork }
            form.disabled(running || created != nil)
            steps
            options.disabled(running || created != nil)
            if let created {
                Banner(style: .success, text: existingPR == created.number
                       ? "Pull request #\(created.number) is bijgewerkt. De status van de CI verschijnt in de inspector."
                       : "Pull request #\(created.number) staat klaar. De status van de CI verschijnt in de inspector.") {
                    if let url = URL(string: created.url) { Button("Open op GitHub") { NSWorkspace.shared.open(url) } }
                }
            } else if let error {
                Banner(style: .failure, text: error)
            }
        }
    }

    // MARK: Fields

    private var form: some View {
        VStack(alignment: .leading, spacing: 12) {
            FieldLabel(title: "Commit-bericht") {
                TextEditor(text: $commitMessage)
                    .font(.system(.callout, design: .monospaced))
                    .frame(height: 70)
                    .scrollContentBackground(.hidden)
                    .padding(4)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
            }
            if existingPR == nil { pullRequestFields }
        }
        .disabled(proposing)
    }

    /// Title, text, base, reviewers and labels: only for a new pull request. An open one keeps its own on GitHub.
    @ViewBuilder private var pullRequestFields: some View {
        FieldLabel(title: "Titel pull request") {
            TextField("Titel", text: $title).textFieldStyle(.roundedBorder)
        }
        FieldLabel(title: "Beschrijving") {
            TextEditor(text: $prBody)
                .font(.system(.callout, design: .monospaced))
                .frame(height: 130)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
        }
        HStack(alignment: .top, spacing: 12) {
            FieldLabel(title: "Naar branch") {
                TextField("main", text: $base).textFieldStyle(.roundedBorder).frame(width: 140)
            }
            FieldLabel(title: "Reviewers") {
                TextField("GitHub-namen, met komma's", text: $reviewers).textFieldStyle(.roundedBorder)
            }
            FieldLabel(title: "Labels") {
                TextField("bijv. feature", text: $labels).textFieldStyle(.roundedBorder)
            }
        }
        Toggle("Als concept-PR openen", isOn: $isDraft).toggleStyle(.checkbox)
    }

    // MARK: Steps

    private var steps: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Wat er gebeurt")
            let first = isMainAgent ? 2 : 1
            if isMainAgent { cleanupRow }
            stepRow(first, .commit, "Commit", "git add -A · git commit" + (changes.map { " — " + ($0.files.count == 1 ? String(localized: "1 bestand") : String(localized: "\($0.files.count) bestanden")) + ", +\($0.additions) −\($0.deletions)" } ?? ""))
            stepRow(first + 1, .push, "Push", "git push -u origin \(worktree.branch)")
            if let existingPR {
                stepRow(first + 2, .create, "Pull request", "gh pr view \(existingPR) — " + String(localized: "bestaat al, geen gh pr create"))
            } else {
                stepRow(first + 2, .create, "Pull request", "gh pr create --base \(base.isEmpty ? "…" : base)")
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                stepNumber(first + 3, state: created == nil ? nil : .running)
                VStack(alignment: .leading, spacing: 2) {
                    Text("CI volgen").font(.callout.weight(.medium))
                    Text("Status verschijnt in de sidebar en inspector; bij een rode build kun je de fout met één klik naar Claude sturen.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// Step 1 of a main agent: `/simplify`, `/code-review` and fixing what they found, with a checkbox.
    private var cleanupRow: some View {
        let state = Self.state(of: codeCleanup)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            stepNumber(1, state: state)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Toggle("Code opruimen", isOn: $cleanCode)
                        .toggleStyle(.checkbox).font(.callout.weight(.medium))
                        .disabled(running || created != nil)
                    if let codeCleanup, codeCleanup.isRunning,
                       let step = CodeCleanup.Step.allCases.first(where: { codeCleanup.states[$0] == .running }) {
                        Text(step.title).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text("De agent draait /simplify en /code-review over de hele branch, ook het werk van zijn agents, en lost op wat eruit komt.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if case .failed(let message) = state {
                    Text(message).font(.caption).foregroundStyle(.signalRed).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    /// The state of *Code opruimen* as a step: the first failure, running, or done.
    static func state(of cleanup: CodeCleanup?) -> PullRequestStepState? {
        guard let cleanup, cleanup.startedAt != nil else { return nil }
        for step in CodeCleanup.Step.allCases {
            if case .failed(let message) = cleanup.states[step] { return .failed("\(step.title): \(message)") }
        }
        if cleanup.isRunning { return .running }
        return cleanup.succeeded ? .done(String(localized: "Klaar")) : nil
    }

    // MARK: Work of his agents

    /// What is merged into this branch, and a warning for agents that still run or are not merged.
    private var delegatedWork: some View {
        let warnings = delegated.filter(\.state.isWarning)
        return VStack(alignment: .leading, spacing: 6) {
            PanelHeading(title: "Werk van zijn agents")
            ForEach(delegated) { agent in
                HStack(spacing: 8) {
                    Image(systemName: agent.state.isWarning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(agent.state.isWarning ? Color.signalOrange : Color.signalGreen)
                    Text(agent.name).font(.callout)
                    Text(agent.branch).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    Spacer()
                    Text(Self.label(agent.state)).font(.caption).foregroundStyle(.secondary)
                }
            }
            if !warnings.isEmpty {
                Banner(style: .warning, text: warnings.count == 1
                       ? "1 agent is nog niet samengevoegd; zijn werk komt niet in deze PR."
                       : "\(warnings.count) agents zijn nog niet samengevoegd; hun werk komt niet in deze PR.")
            }
        }
    }

    static func label(_ state: DelegatedWork.State) -> String {
        switch state {
        case .finished: String(localized: "samengevoegd en opgeruimd")
        case .merged: String(localized: "samengevoegd")
        case .running: String(localized: "loopt nog")
        case .notMerged: String(localized: "niet samengevoegd")
        }
    }

    private func stepRow(_ number: Int, _ step: PullRequestStep, _ name: String, _ detail: String) -> some View {
        let state = progress.steps[step]
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            stepNumber(number, state: state)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name).font(.callout.weight(.medium))
                    switch state {
                    case .done(let text), .skipped(let text): Text(text).font(.caption).foregroundStyle(.secondary)
                    default: EmptyView()
                    }
                }
                Text(detail).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if case .failed(let message) = state {
                    Text(message).font(.caption).foregroundStyle(.signalRed).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private func stepNumber(_ number: Int, state: PullRequestStepState?) -> some View {
        Group {
            switch state {
            case .running: ProgressView().controlSize(.mini)
            case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.signalGreen)
            case .skipped: Image(systemName: "minus.circle.fill").foregroundStyle(.secondary)
            case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.signalRed)
            case nil: Text("\(number)").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .frame(width: 16, height: 16)
                .overlay(Circle().strokeBorder(Color.secondary.opacity(0.5)))
            }
        }
        .frame(width: 18)
    }

    // MARK: Options and buttons

    private var options: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Na merge worktree en lokale branch opruimen", isOn: $cleanupAfterMerge).toggleStyle(.checkbox)
                .help("Alleen als er niets ongecommit in de worktree staat")
            Toggle("Sessie archiveren na merge", isOn: $archiveAfterMerge).toggleStyle(.checkbox)
        }
    }

    private var footer: some View {
        HStack {
            if model.pullRequests == nil {
                Label("gh is niet gevonden. Installeer het met `brew install gh`.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.signalOrange)
            } else {
                Text(login.map { "gh ingelogd als \($0)" } ?? "gh is niet ingelogd (gh auth login)")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if created != nil {
                Button("Klaar") { dismiss() }.keyboardShortcut(.defaultAction)
            } else {
                Button("Terug naar diff") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(running ? String(localized: "Bezig…")
                       : existingPR.map { String(localized: "Commit en push naar #\($0)") } ?? String(localized: "Commit, push en PR maken"),
                       action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
            }
        }
    }

    private var canSubmit: Bool {
        !running && !proposing && model.pullRequests != nil
            && (existingPR != nil
                || (!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
    }

    // MARK: Actions

    private func prepare() async {
        existingPR = worktree.status == .prOpen ? worktree.prNumber : nil
        base = Self.branchName(worktree.baseBranch).isEmpty ? (repo?.defaultBranch ?? "main") : Self.branchName(worktree.baseBranch)
        cleanupAfterMerge = worktree.cleanupAfterMerge
        archiveAfterMerge = worktree.archiveAfterMerge
        cleanCode = isMainAgent
        if isMainAgent, let database = model.database, let git = model.git {
            delegated = await DelegatedWork.of(worktree, database: database, sessions: model.sessions, git: git)
        }
        commitMessage = session.title
        title = session.title
        if model.pullRequests != nil, let gh = model.gh, let git = model.git {
            login = await PullRequestService(git: git, gh: gh).login(in: worktree.url)
        }
        await propose()
    }

    /// Asks Claude in this session for the texts; keeps the defaults when that is not possible now.
    private func propose() async {
        guard let sessions = model.sessions, let id = session.id else { return }
        guard session.status != .done else {
            proposalNote = String(localized: "De sessie is gearchiveerd; vul de teksten zelf in.")
            return
        }
        guard sessions.runtime(id)?.isWorking != true else {
            proposalNote = String(localized: "Claude is nog bezig; vul de teksten zelf in of wacht tot de beurt klaar is.")
            return
        }
        proposing = true
        let answer = await sessions.ask(PullRequestProposal.prompt(base: base), sessionId: id, timeout: .seconds(240))
        guard proposing else { return }
        proposing = false
        if let answer, let parsed = PullRequestProposal.parse(answer) {
            commitMessage = parsed.commit
            title = parsed.title
            prBody = parsed.body
        } else {
            proposalNote = String(localized: "Claude gaf geen bruikbaar voorstel; vul de teksten zelf in.")
        }
    }

    private func submit() {
        guard let monitor = model.pullRequests, canSubmit else { return }
        running = true
        error = nil
        progress.steps = [:]
        let draft = PullRequestDraft(
            commitMessage: commitMessage.isEmpty ? title : commitMessage, title: title.trimmingCharacters(in: .whitespacesAndNewlines),
            body: prBody, base: base.trimmingCharacters(in: .whitespacesAndNewlines),
            reviewers: PullRequestDraft.names(reviewers), labels: PullRequestDraft.names(labels), isDraft: isDraft)
        let progress = progress
        let cleanFirst = cleanCode && isMainAgent
        Task {
            defer { running = false }
            if cleanFirst {
                cleaning = true
                guard await model.cleanUpCode(session: session, worktree: worktree) else {
                    error = String(localized: "Code opruimen is niet afgerond. Probeer het opnieuw, of zet het vinkje uit.")
                    return
                }
            }
            do {
                let info = try await monitor.create(
                    draft, for: worktree, cleanupAfterMerge: cleanupAfterMerge, archiveAfterMerge: archiveAfterMerge
                ) { step, state in
                    Task { @MainActor in progress.set(step, state) }
                }
                created = info
                model.reload()
                if let id = worktree.id { model.worktreeChanged(id) }
            } catch {
                self.error = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            }
        }
    }

    /// `origin/main` → `main`.
    static func branchName(_ ref: String) -> String {
        ref.hasPrefix("origin/") ? String(ref.dropFirst("origin/".count)) : ref
    }
}
