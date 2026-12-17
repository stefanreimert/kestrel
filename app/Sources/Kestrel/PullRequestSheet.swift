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

/// Commit & pull request: kind, issue and texts proposed by Claude in the same session, the branch name, base branch,
/// reviewers, labels, then commit → push → `gh pr create` with progress (Besluiten, *Namen van branch, commit en PR*).
struct PullRequestSheet: View {
    var session: Session
    var worktree: Worktree

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var commitMessage = ""
    @State private var kind: ChangeKind = .feat
    /// What you type as issue: `#48`, `WEB-48` or a link; empty for none.
    @State private var issueText = ""
    /// The title without kind and issue.
    @State private var title = ""
    /// The name the branch is pushed under.
    @State private var branchName = ""
    /// Whether the branch may still get another name: not on origin and no pull request. Nil while unknown, or when
    /// origin could not be reached.
    @State private var renameable: Bool?
    /// You typed the branch name yourself: kind and issue no longer change it.
    @State private var branchEdited = false
    @State private var prBody = ""
    @State private var base = ""
    @State private var reviewers = ""
    @State private var labels = ""
    @State private var isDraft = false
    @State private var cleanupAfterMerge = true
    @State private var archiveAfterMerge = true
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
    private var issue: IssueRef? { IssueRef(issueText) }
    private var issueIsInvalid: Bool { !issueText.trimmingCharacters(in: .whitespaces).isEmpty && issue == nil }
    private var fullTitle: String { ChangeTitle.compose(kind: kind, issue: issue, subject: title) }
    private var trimmedBranch: String { branchName.trimmingCharacters(in: .whitespacesAndNewlines) }
    /// The new name, when the branch gets one before the push.
    private var newBranch: String? {
        renameable == true && !trimmedBranch.isEmpty && trimmedBranch != worktree.branch ? trimmedBranch : nil
    }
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
        .onChange(of: kind) { namesChanged(oldIssue: issue) }
        .onChange(of: issueText) { old, _ in namesChanged(oldIssue: IssueRef(old)) }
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

    /// Kind, issue, title, text, branch, base, reviewers and labels: only for a new pull request. An open one keeps
    /// its own on GitHub.
    @ViewBuilder private var pullRequestFields: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Pull request").font(.callout.weight(.medium))
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Soort").font(.caption).foregroundStyle(.secondary)
                    Picker("Soort", selection: $kind) {
                        ForEach(ChangeKind.allCases) { kind in
                            Text(verbatim: "\(kind.rawValue) — \(kind.summary)").tag(kind)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Issue").font(.caption).foregroundStyle(.secondary)
                    TextField("#12 of ABC-12", text: $issueText)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 120)
                        .help("Een GitHub-issue (#12) of een sleutel uit Jira, Linear en dergelijke (ABC-12). Leeg als er geen is.")
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("Titel").font(.caption).foregroundStyle(.secondary)
                    TextField("Titel", text: $title).textFieldStyle(.roundedBorder)
                }
            }
            if issueIsInvalid {
                Text("Geen issue dat Kestrel herkent: gebruik #12 of ABC-12, of laat het leeg.")
                    .font(.caption).foregroundStyle(.signalRed)
            } else {
                Text("Op GitHub: \(fullTitle)")
                    .font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.tail).textSelection(.enabled)
            }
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
        branchField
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

    /// The name the branch is pushed under: to change while origin does not have it (Besluiten, *Namen van branch,
    /// commit en PR*).
    private var branchField: some View {
        FieldLabel(title: "Branch") {
            TextField(worktree.branch, text: Binding(get: { branchName }, set: { branchName = $0; branchEdited = true }))
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
                .disabled(renameable != true)
            Group {
                switch renameable {
                case true?:
                    if newBranch != nil {
                        Text("Nog niet op origin: Kestrel hernoemt hem vóór de push. Was \(worktree.branch).")
                    } else {
                        Text("Nog niet op origin: je kunt de naam nog aanpassen.")
                    }
                case false?: Text("Staat al op origin; de naam ligt vast.")
                case nil: Text("Kestrel kon niet nagaan of origin de branch heeft; hij houdt zijn naam.")
                }
            }
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Steps

    private var steps: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Wat er gebeurt")
            let first = 1
            stepRow(first, .commit, "Commit", "git add -A · git commit" + (changes.map { " — " + ($0.files.count == 1 ? String(localized: "1 bestand") : String(localized: "\($0.files.count) bestanden")) + ", +\($0.additions) −\($0.deletions)" } ?? ""))
            stepRow(first + 1, .push, "Push",
                    newBranch.map { "git branch -m · git push -u origin \($0)" } ?? "git push -u origin \(worktree.branch)")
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
                || (!title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !issueIsInvalid
                    && !base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    && (renameable != true || !trimmedBranch.isEmpty)))
    }

    // MARK: Actions

    private func prepare() async {
        existingPR = worktree.status == .prOpen ? worktree.prNumber : nil
        base = Self.branchName(worktree.baseBranch).isEmpty ? (repo?.defaultBranch ?? "main") : Self.branchName(worktree.baseBranch)
        cleanupAfterMerge = worktree.cleanupAfterMerge
        archiveAfterMerge = worktree.archiveAfterMerge
        if isMainAgent, let database = model.database, let git = model.git {
            delegated = await DelegatedWork.of(worktree, database: database, sessions: model.sessions, git: git)
        }
        // Until Claude proposes: what the branch and the session say.
        kind = worktree.branch.split(separator: "/").first.flatMap { ChangeKind(rawValue: String($0)) }
            ?? ChangeKind.guess(from: session.title)
        issueText = BranchName.issue(in: worktree.branch)?.text ?? ""
        title = session.title
        commitMessage = fullTitle
        branchName = worktree.branch
        if model.pullRequests != nil, let gh = model.gh, let git = model.git {
            login = await PullRequestService(git: git, gh: gh).login(in: worktree.url)
        }
        if existingPR == nil, let git = model.git {
            renameable = (try? await git.remoteBranchExists(worktree.branch, in: worktree.url)).map { !$0 }
            if renameable == true { retagBranch() }
        }
        await propose()
    }

    /// Kind or issue changed: the commit's first line, the issue line in the description and the branch follow.
    private func namesChanged(oldIssue: IssueRef?) {
        commitMessage = ChangeTitle.retag(commitMessage, kind: kind, issue: issue)
        prBody = PullRequestProposal.body(prBody, issue: issue, replacing: oldIssue)
        retagBranch()
    }

    private func retagBranch() {
        guard renameable == true, !branchEdited else { return }
        branchName = BranchName.retag(worktree.branch, kind: kind, issue: issue) ?? worktree.branch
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
        let prompt = PullRequestProposal.prompt(base: base, branch: worktree.branch)
        let answer = await sessions.ask(prompt, sessionId: id, timeout: .seconds(240))
        guard proposing else { return }
        proposing = false
        if let answer, let parsed = PullRequestProposal.parse(answer) {
            // An issue only when Claude or the branch knows it (Besluiten, *Commit- en PR-tekst*).
            let issue = parsed.issue ?? BranchName.issue(in: worktree.branch)
            kind = parsed.kind ?? kind
            issueText = issue?.text ?? ""
            title = parsed.title
            commitMessage = ChangeTitle.retag(parsed.commit, kind: kind, issue: issue)
            prBody = PullRequestProposal.body(parsed.body, issue: issue)
            retagBranch()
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
            commitMessage: commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fullTitle : commitMessage,
            title: fullTitle, body: prBody, base: base.trimmingCharacters(in: .whitespacesAndNewlines),
            reviewers: PullRequestDraft.names(reviewers), labels: PullRequestDraft.names(labels), isDraft: isDraft,
            branch: newBranch)
        let progress = progress
        Task {
            defer { running = false }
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
