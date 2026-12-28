import KestrelCore
import SwiftUI

/// *Project draaien* above the conversation of the project chat (Besluiten, *Project draaien*), with the output of the
/// setup script or the dev server under it when you ask for it.
struct ProjectRunBar: View {
    var projectId: Int64

    @Environment(AppModel.self) private var model

    var body: some View {
        if let repo = model.shownRunRepo(projectId: projectId) {
            VStack(spacing: 0) {
                ProjectRunControls(repo: repo, choices: model.repos(projectId: projectId))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                if model.openRunOutputs.contains(repo.id ?? -1) {
                    Divider()
                    ProjectRunOutput(repo: repo)
                }
                Divider()
            }
        }
    }
}

/// The card in the conversation, in place of a `run_project` call: the same controls, for the repo Claude named.
struct ProjectRunCard: View {
    var repo: Repo

    var body: some View {
        Card {
            ProjectRunControls(repo: repo, choices: [])
                .padding(14)
        }
        .font(.body)
    }
}

/// What runs, how far it is, and *Starten*, *Openen in browser* and *Stop*.
private struct ProjectRunControls: View {
    var repo: Repo
    /// The repos you can choose from; none in a card.
    var choices: [Repo]

    @Environment(AppModel.self) private var model

    private var state: ProjectRunState { model.projectRunState(repo) }
    private var run: ProjectRun? { model.projectRuns[repo.id ?? -1] }
    private var tab: TerminalTab? { model.projectRunTab(repo) }

    var body: some View {
        let state = state
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Image(systemName: "play.circle").foregroundStyle(.secondary)
                Text("Project draaien").font(.callout.weight(.semibold)).fixedSize()
                if choices.count > 1 { repoMenu } else if choices.isEmpty { Text(repo.name).font(.callout).foregroundStyle(.secondary).lineLimit(1) }
                Text(state.label)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(state.tint)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(state.tint.opacity(0.14), in: RoundedRectangle(cornerRadius: 4))
                    .fixedSize()
                if let address = state.address {
                    Text(verbatim: address.absoluteString.replacingOccurrences(of: "http://", with: ""))
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(1)
                }
                if state.isBusy { ProgressView().controlSize(.small) }
                Spacer(minLength: 8)
                buttons(state).fixedSize()
            }
            .controlSize(.small)
            if case .confirm(let command) = state, let checkout = run?.checkout {
                DevCommandConfirmation(command: command, worktree: checkout)
            } else {
                // No fixedSize: at the smallest width that would push the window apart (see `Banner`).
                Text(line(state))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .help(line(state))
            }
        }
    }

    private var repoMenu: some View {
        Menu {
            ForEach(choices) { item in
                Button {
                    if let id = item.id, let projectId = model.projectOfRepo[id] { model.shownRuns[projectId] = id }
                } label: {
                    if item.id == repo.id { Label(item.name, systemImage: "checkmark") } else { Text(item.name) }
                }
            }
        } label: {
            Text(repo.name)
        }
        .fixedSize()
        .help("De repo die je draait")
    }

    @ViewBuilder
    private func buttons(_ state: ProjectRunState) -> some View {
        HStack(spacing: 6) {
            if hasOutput {
                Button(isOutputOpen ? "Verberg uitvoer" : "Toon uitvoer") { model.toggleRunOutput(repo) }
            }
            switch state {
            case .setupFailed:
                Button("Toch starten") { model.runProjectAnyway(repo) }
                    .help("Start de dev-server zonder dat het setup-script gelukt is")
                Button("Starten") { model.runProject(repo) }
            case .stopped, .failed:
                Button("Repo-instellingen…") { model.repoSettings = repo }
                Button("Starten") { model.runProject(repo) }
            case .off:
                Button("Starten") { model.runProject(repo) }
            case .running:
                Button("Stop") { model.stopProject(repo) }
                if let address = state.address {
                    Button("Openen in browser") { NSWorkspace.shared.open(address) }
                        .buttonStyle(.borderedProminent)
                }
            case .updating, .settingUp, .starting:
                Button("Stop") { model.stopProject(repo) }
            case .searching, .confirm:
                EmptyView()
            }
        }
    }

    private var hasOutput: Bool { tab != nil || run?.setupLog.isEmpty == false }
    private var isOutputOpen: Bool { model.openRunOutputs.contains(repo.id ?? -1) }

    /// One line on what happens or happened, and what you can do.
    private func line(_ state: ProjectRunState) -> String {
        let branch = repo.defaultBranch
        let folder = PathFormatting.abbreviate(repo.path)
        let update = run?.update?.note(branch: branch)
        switch state {
        case .off:
            return String(localized: "Starten werkt je map \(folder) bij met de nieuwste \(branch) en start daar de dev-server.")
        case .updating:
            return String(localized: "Je map \(folder) wordt bijgewerkt met de nieuwste \(branch)…")
        case .settingUp:
            return String(localized: "Het setup-script draait…")
        case .setupFailed:
            return String(localized: "Het setup-script is mislukt, dus de dev-server is niet gestart. De uitvoer zegt waarom.")
        case .searching:
            return String(localized: "Claude zoekt het startcommando…")
        case .confirm:
            return ""
        case .starting(let port):
            if tab?.devServer.isSlow == true, let port {
                return String(localized: "Op poort \(String(port)) luistert nog niets. Duurt het te lang, kijk dan in de uitvoer of het startcommando $PORT gebruikt.")
            }
            return update ?? ""
        case .running:
            return update ?? ""
        case .stopped:
            let stopped = String(localized: "Het startcommando is gestopt. De uitvoer zegt waarom.")
            guard repo.setupScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return stopped }
            return stopped + " " + String(localized: "Moet er eerst iets geïnstalleerd worden, zet dat dan in het setup-script van de repo.")
        case .failed(let reason):
            return reason
        }
    }
}

/// The dev server's terminal, or before that what the setup script says.
private struct ProjectRunOutput: View {
    var repo: Repo

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let tab = model.projectRunTab(repo) {
                    TerminalHost(tab: tab) { model.showFile($0, folder: repo.path) }
                        .id(tab.id)
                        .padding(.leading, 8)
                        .background(Color.terminalBackground, ignoresSafeAreaEdges: [])
                } else {
                    LogView(text: (model.projectRuns[repo.id ?? -1]?.setupLog ?? []).joined(separator: "\n"))
                        .padding(8)
                }
            }
            .frame(height: 200)
            HStack(spacing: 10) {
                Text("Claude ziet de uitvoer alleen als je hem deelt.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button("Laatste 50 regels naar Claude sturen") { Task { await model.shareRunOutput(repo) } }
                    .controlSize(.small)
                    .fixedSize()
                    .help("Stuurt de laatste 50 regels naar deze projectchat")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
        }
    }
}

private extension ProjectRunState {
    var label: String {
        switch self {
        case .off: String(localized: "uit")
        case .updating: String(localized: "bijwerken…")
        case .settingUp: String(localized: "installeren…")
        case .searching, .starting: String(localized: "start…")
        case .confirm: String(localized: "wacht op jou")
        case .running: String(localized: "draait")
        case .stopped: String(localized: "gestopt")
        case .setupFailed, .failed: String(localized: "mislukt")
        }
    }

    var tint: Color {
        switch self {
        case .off, .stopped: .secondary
        case .updating, .settingUp, .searching, .starting: .signalBlue
        case .confirm: .signalOrange
        case .running: .signalGreen
        case .setupFailed, .failed: .signalRed
        }
    }

    /// Something happens without you.
    var isBusy: Bool {
        switch self {
        case .updating, .settingUp, .searching, .starting: true
        default: false
        }
    }
}
