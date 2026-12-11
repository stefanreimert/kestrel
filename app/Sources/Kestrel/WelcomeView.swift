import AppKit
import SwiftUI
import KestrelCore

/// *Welkom bij Kestrel* (EersteStart.dc.html; PLAN, fase 10 task 3): Claude Code, the login, git and gh, a test
/// session and the first project, with how Kestrel works beside it. Shown at the first start, after an update of
/// Claude Code, and when Claude Code needs you.
struct WelcomeSheet: View {
    @Environment(AppModel.self) private var model

    private var claude: ClaudeSetup { model.claude }

    var body: some View {
        HStack(alignment: .top, spacing: 32) {
            VStack(alignment: .leading, spacing: 0) {
                header
                VStack(spacing: 8) {
                    claudeRow
                    loginRow
                    toolsRow
                    testRow
                    projectRow
                }
                .padding(.top, 20)
                footer.padding(.top, 18)
            }
            .frame(width: 600)
            explainer.frame(width: 300)
        }
        .padding(28)
        .task {
            if model.tools == nil { await model.checkTools() }
            await runTestIfReady()
        }
        .onChange(of: claude.auth?.loggedIn) { Task { await runTestIfReady() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from Terminal: check the logins again.
            Task {
                await claude.check()
                await model.checkTools()
            }
        }
    }

    /// The test session runs by itself once Claude Code is found and logged in.
    private func runTestIfReady() async {
        guard claude.executable != nil, claude.auth?.loggedIn == true, !claude.testing,
              claude.test == nil || claude.testedVersion != claude.version else { return }
        await claude.runTest()
    }

    private var header: some View {
        HStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 64, height: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text("Welkom bij Kestrel").font(.largeTitle.weight(.bold))
                Text("We controleren eerst of alles klaarstaat.").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Steps

    private var claudeRow: some View {
        StepRow(state: claude.checking ? .busy : (claude.executable == nil ? .problem : (claude.isTooOld ? .warning : .done))) {
            if let url = claude.executable {
                Text("Claude Code gevonden").fontWeight(.medium)
                Text([Format.path(url.path), claude.version.map { String(localized: "versie \($0.description)") }, claude.channel]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                if claude.isTooOld {
                    Text("Ouder dan de laagste geteste versie (\(ClaudeVersion.lowestTested.description)). Werk bij in Instellingen › Updates.")
                        .font(.caption).foregroundStyle(.signalOrange)
                }
            } else if claude.checking {
                Text("Claude Code zoeken…").fontWeight(.medium)
            } else {
                Text("Claude Code niet gevonden").fontWeight(.medium)
                Text("Installeer het met Homebrew en kom terug:").font(.callout).foregroundStyle(.secondary)
                Text(verbatim: "brew install --cask claude-code")
                    .font(.callout.monospaced()).textSelection(.enabled)
            }
        } actions: {
            Button("Andere kiezen…") { ClaudeSetupView.chooseClaude(model) }
        }
    }

    private var loginRow: some View {
        StepRow(state: loginState) {
            switch claude.auth?.loggedIn {
            case true?:
                Text("Ingelogd bij Claude").fontWeight(.medium)
                Text("Kestrel gebruikt de login van Claude Code en bewaart zelf niets. Uitloggen of wisselen doe je met claude in Terminal.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case false?:
                Text("Niet ingelogd bij Claude").fontWeight(.medium)
                Text("Open Terminal, log in met je Pro- of Max-account en kom terug; Kestrel controleert het opnieuw.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            case nil:
                Text("Inloggen bij Claude").fontWeight(.medium)
                Text(claude.executable == nil ? "Eerst Claude Code installeren." : "Status onbekend.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } actions: {
            if claude.auth?.loggedIn != true {
                Button("Open Terminal") { claude.openTerminalLogin() }
                    .disabled(claude.executable == nil)
            }
        }
    }

    private var loginState: StepState {
        if claude.checking { return .busy }
        switch claude.auth?.loggedIn {
        case true?: return .done
        case false?: return .problem
        case nil: return .pending
        }
    }

    private var toolsRow: some View {
        StepRow(state: toolsState) {
            Text("git en gh").fontWeight(.medium)
            if let tools = model.tools {
                Text(tools.summary + " " + String(localized: "Nodig voor worktrees, commits en pull requests."))
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !tools.git.found {
                    Text(verbatim: "xcode-select --install").font(.callout.monospaced()).textSelection(.enabled)
                } else if !tools.gh.found {
                    Text(verbatim: "brew install gh").font(.callout.monospaced()).textSelection(.enabled)
                } else if tools.githubLoggedIn != true {
                    Text("Log in met gh auth login in Terminal; zonder kan Kestrel geen pull requests maken.")
                        .font(.caption).foregroundStyle(.signalOrange)
                }
            } else {
                Text("git en gh zoeken…").font(.callout).foregroundStyle(.secondary)
            }
        } actions: {
            Button("Opnieuw controleren") { Task { await model.checkTools() } }
                .disabled(model.checkingTools)
        }
    }

    private var toolsState: StepState {
        guard let tools = model.tools, !model.checkingTools else { return .busy }
        if !tools.git.found { return .problem }
        return tools.isComplete ? .done : .warning
    }

    private var testRow: some View {
        StepRow(state: testState) {
            if let test = claude.test {
                Text(test.succeeded ? "Testsessie gelukt" : "Testsessie mislukt").fontWeight(.medium)
                Text(test.succeeded
                     ? [String(localized: "Korte opdracht in een tijdelijke map"), test.model, Format.seconds(test.duration)].compactMap { $0 }.joined(separator: " · ")
                     : test.message)
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Testsessie").fontWeight(.medium)
                Text("Een korte opdracht op Haiku in een tijdelijke map, om te zien dat alles werkt.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } actions: {
            if claude.test != nil {
                Button("Opnieuw testen") { Task { await claude.runTest() } }
                    .disabled(claude.executable == nil || claude.testing)
            }
        }
    }

    private var testState: StepState {
        if claude.testing { return .busy }
        guard let test = claude.test else { return .pending }
        return test.succeeded ? .done : .problem
    }

    private var projectRow: some View {
        StepRow(state: model.projects.isEmpty ? .pending : .done) {
            Text("Je eerste project").fontWeight(.medium)
            if model.projects.isEmpty {
                Text("Geef het een naam en kies één of meer repo’s. Daarna start je met het plusje achter het project je eerste agent.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(model.projects.map(\.name).sorted().joined(separator: ", "))
                    .font(.callout).foregroundStyle(.secondary).lineLimit(2)
            }
        } actions: {
            EmptyView()
        }
    }

    private var footer: some View {
        HStack {
            Text("Dit scherm zie je alleen bij de eerste start en na een update van Claude Code.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            if model.projects.isEmpty {
                Button("Later") { model.closeWelcome() }
                Button("Project toevoegen") {
                    model.closeWelcome()
                    Task {
                        // After the sheet has gone: one sheet at a time.
                        try? await Task.sleep(for: .milliseconds(400))
                        model.showNewProject = true
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(claude.executable == nil)
            } else {
                Button("Aan de slag") { model.closeWelcome() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    // MARK: How Kestrel works

    private var explainer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ZO WERKT KESTREL")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.top, 8)
            // EersteStart.html, *Zo werkt Kestrel*.
            card("Projecten", "Een project groepeert één of meer repo’s. Notities per map horen in een CLAUDE.md in die map; Claude leest die zelf.")
            card("Agents", "Het plusje achter een project opent een lege chat. Bij je eerste bericht krijgt de agent een eigen worktree, branch en dev-serverpoort. Hij start in auto mode.")
            card("Uitbesteden", "Een agent kan werk uitbesteden aan agents in een eigen worktree. Hij voegt hun werk samen, let op main en botsingen, en maakt één PR.")
            card("Toezicht en Voor jou", "Toezicht houdt alles in de gaten: vastlopers, botsingen en limieten. Wat op jou wacht, zoals vragen, plannen, fouten en reviews, staat in Voor jou.")
        }
    }

    private func card(_ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).fontWeight(.semibold)
            Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)))
    }
}
