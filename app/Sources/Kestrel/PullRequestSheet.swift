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

/// Commit & pull request (PullRequest.html): texts proposed by Claude in the same session, base branch, reviewers,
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

    @State private var proposing = false
    @State private var proposalNote: String?
    @State private var login: String?
    @State private var progress = PullRequestProgress()
    @State private var running = false
    @State private var created: PullRequestInfo?
    @State private var error: String?

    private var repo: Repo? { model.repo(id: worktree.repoId) }
    private var changes: WorktreeChanges? { model.reviewStore(for: worktree.id ?? -1)?.changes }
    /// The pull request that was already open when the sheet appeared; new commits go into it.
    @State private var existingPR: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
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
            if let existingPR, created == nil {
                Banner(style: .info, text: "Er is al een pull request (#\(existingPR)); nieuwe commits komen daarin.")
            }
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
            footer
        }
        .padding(20)
        .frame(width: 640)
        .task { await prepare() }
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
            stepRow(1, .commit, "Commit", "git add -A · git commit" + (changes.map { " — " + ($0.files.count == 1 ? String(localized: "1 bestand") : String(localized: "\($0.files.count) bestanden")) + ", +\($0.additions) −\($0.deletions)" } ?? ""))
            stepRow(2, .push, "Push", "git push -u origin \(worktree.branch)")
            if let existingPR {
                stepRow(3, .create, "Pull request", "gh pr view \(existingPR) — " + String(localized: "bestaat al, geen gh pr create"))
            } else {
                stepRow(3, .create, "Pull request", "gh pr create --base \(base.isEmpty ? "…" : base)")
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                stepNumber(4, state: created == nil ? nil : .running)
                VStack(alignment: .leading, spacing: 2) {
                    Text("CI volgen").font(.callout.weight(.medium))
                    Text("Status verschijnt in de sidebar en inspector; bij een rode build kun je de fout met één klik naar Claude sturen.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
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
