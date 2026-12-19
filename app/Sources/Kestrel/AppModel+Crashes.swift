import AppKit
import KestrelCore

/// Crashes of Kestrel itself (Besluiten, *Crashrapporten*): told once at the next launch, kept in Instellingen › Updates.
extension AppModel {
    /// The reports of this copy of Kestrel; nil for a bare binary (`swift run`), which macOS reports without an id.
    private var crashFolder: CrashReports? {
        guard updates.installed != nil else { return nil }
        return Bundle.main.bundleIdentifier.map { CrashReports(bundleIdentifier: $0) }
    }

    func loadCrashReports() async {
        guard let folder = crashFolder else { return }
        let reports = await Task.detached(priority: .utility) { folder.newest() }.value
        if reports != crashReports { crashReports = reports }
    }

    /// Looks at launch whether Kestrel crashed the time before. macOS needs some seconds to write a report, so after
    /// opening Kestrel again at once it comes later.
    func lookForCrash() async {
        for delay in [0, 10, 20] {
            try? await Task.sleep(for: .seconds(delay))
            await loadCrashReports()
            if let report = CrashReports.unseen(in: crashReports, after: settings.preferences.seenCrash) {
                crashNotice = report
                update { $0.preferences.seenCrash = report.date }
                return
            }
        }
    }

    /// Shows the report in the main window.
    func showCrash(_ report: CrashReport) {
        crashNotice = nil
        crashSheet = report
        bringMainWindowForward()
    }

    /// The linked repo Kestrel was built from, where an agent can solve it.
    func kestrelRepo(repository: URL?) -> Repo? {
        CrashReport.repo(in: repos, source: updates.source, repository: repository)
    }

    /// *Laat een agent het oplossen*: a new main agent in Kestrel's repo with the report as its first message. When
    /// it does not start you are back where you were, with the error on screen.
    func startCrashAgent(_ report: CrashReport, in repo: Repo) async {
        guard let repoId = repo.id, let projectId = projectOfRepo[repoId] else { return }
        let draft = AgentDraft(projectId: projectId, repoId: repoId, name: String(localized: "Crash oplossen"),
                               model: settings.preferences.featureModel)
        let before = selection
        addDraft(draft)
        selection = .draft(draft.id)
        if await start(draft, message: UserMessage(text: report.agentPrompt)) == nil {
            discard(draft)
            selection = before
        }
    }
}
