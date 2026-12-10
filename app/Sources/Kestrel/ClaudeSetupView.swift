import AppKit
import SwiftUI
import KestrelCore

/// Claude Code koppelen (Onboarding.html): find Claude Code, version, login via Terminal, test session.
struct ClaudeSetupView: View {
    @Environment(AppModel.self) private var model
    var showsIntro = true

    private var claude: ClaudeSetup { model.claude }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showsIntro {
                Text("Kestrel gebruikt je eigen Claude Code met je eigen abonnement. Je login blijft bij Claude Code; Kestrel ziet die nooit.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            foundRow
            loginRow
            testRow
            if claude.executable == nil || showsIntro {
                installHelp
            }
            if let problem = claude.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout).foregroundStyle(.signalOrange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text("Alleen voor jouw eigen gebruik: deel Kestrel niet met anderen.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var foundRow: some View {
        StepRow(state: claude.checking ? .busy : (claude.executable == nil ? .problem : (claude.isTooOld ? .warning : .done))) {
            if let url = claude.executable {
                Text("Claude Code gevonden").fontWeight(.medium)
                Text([Format.path(url.path), claude.version.map { String(localized: "versie \($0.description)") }, claude.channel].compactMap { $0 }.joined(separator: " · "))
                    .font(.callout.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                if claude.isTooOld {
                    Text("Ouder dan de laagste geteste versie (\(ClaudeVersion.lowestTested.description)). Werk bij met `brew upgrade --cask claude-code`.")
                        .font(.caption).foregroundStyle(.signalOrange)
                } else if claude.channel != nil {
                    Text("Homebrew werkt Claude Code niet vanzelf bij.").font(.caption).foregroundStyle(.secondary)
                }
            } else if claude.checking {
                Text("Claude Code zoeken…").fontWeight(.medium)
            } else {
                Text("Claude Code niet gevonden").fontWeight(.medium)
                if let path = model.settings.claudePath {
                    Text("Gezocht in /opt/homebrew/bin, /usr/local/bin en \(path).")
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    Text("Gezocht in /opt/homebrew/bin en /usr/local/bin.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        } actions: {
            Button("Ander pad…", action: choosePath)
            if model.settings.claudePath != nil {
                Button("Homebrew") { model.update { $0.claudePath = nil } }
                    .help("Zoek weer in de Homebrew-mappen")
            }
        }
    }

    private var loginRow: some View {
        StepRow(state: loginState) {
            switch claude.auth?.loggedIn {
            case true?:
                Text("Ingelogd met je Claude-abonnement").fontWeight(.medium)
                Text([claude.auth?.subscriptionName, claude.auth?.authMethod].compactMap { $0 }.joined(separator: " · "))
                    .font(.callout).foregroundStyle(.secondary)
                Text("Ander account? Log in Terminal opnieuw in met claude; Kestrel neemt het daarna over.")
                    .font(.caption).foregroundStyle(.secondary)
            case false?:
                Text("Niet ingelogd").fontWeight(.medium)
                Text("Open Terminal, log in met je Pro- of Max-account en kom terug; Kestrel controleert het opnieuw.")
                    .font(.callout).foregroundStyle(.secondary)
            case nil:
                Text("Inloggen").fontWeight(.medium)
                Text(claude.executable == nil ? "Eerst Claude Code installeren." : "Status onbekend.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } actions: {
            Button("Open Terminal") { claude.openTerminalLogin() }
                .disabled(claude.executable == nil)
            Button("Opnieuw controleren") { Task { await claude.check() } }
                .disabled(claude.checking)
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

    private var testRow: some View {
        StepRow(state: testState) {
            if let test = claude.test {
                Text(test.succeeded ? "Testsessie gelukt" : "Testsessie mislukt").fontWeight(.medium)
                Text(test.succeeded
                     ? [String(localized: "Korte prompt in een tijdelijke map"), test.model, Format.seconds(test.duration)].compactMap { $0 }.joined(separator: " · ")
                     : test.message)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Testsessie").fontWeight(.medium)
                Text("Een korte prompt met Haiku in een lege tijdelijke map.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } actions: {
            Button(claude.test == nil ? "Testen" : "Opnieuw testen") { Task { await claude.runTest() } }
                .disabled(claude.executable == nil || claude.testing)
        }
    }

    private var testState: StepState {
        if claude.testing { return .busy }
        guard let test = claude.test else { return .pending }
        return test.succeeded ? .done : .problem
    }

    private var installHelp: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Nog geen Claude Code? Zo installeer je het").font(.callout.weight(.medium))
            Text("brew install --cask claude-code   # stabiel, ongeveer een week achter\nclaude                              # één keer inloggen via de browser")
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func choosePath() {
        Self.chooseClaude(model)
    }

    /// *Ander pad…*: an open panel for the `claude` program; it goes into the settings.
    static func chooseClaude(_ model: AppModel) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.treatsFilePackagesAsDirectories = true
        panel.showsHiddenFiles = true
        panel.prompt = String(localized: "Kies")
        panel.message = String(localized: "Kies het claude-programma")
        if panel.runModal() == .OK, let url = panel.url {
            guard FileManager.default.isExecutableFile(atPath: url.path) else {
                model.errorMessage = String(localized: "\(url.lastPathComponent) is geen uitvoerbaar programma.")
                return
            }
            model.update { $0.claudePath = url.path }
        }
    }
}

/// A step with a status icon, text and buttons on the right.
enum StepState { case done, warning, problem, pending, busy }

struct StepRow<Content: View, Actions: View>: View {
    var state: StepState
    @ViewBuilder var content: Content
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            icon.frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 3) { content }
            Spacer(minLength: 8)
            HStack(spacing: 8) { actions }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
    }

    @ViewBuilder private var icon: some View {
        switch state {
        case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.signalGreen)
        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.signalOrange)
        case .problem: Image(systemName: "xmark.circle.fill").foregroundStyle(.signalRed)
        case .pending: Image(systemName: "circle").foregroundStyle(.secondary)
        case .busy: ProgressView().controlSize(.small)
        }
    }
}

/// The sheet shown at first start (and from the menu) until Claude Code works.
struct ClaudeSetupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Claude Code koppelen").font(.title2.weight(.semibold))
            ClaudeSetupView()
            HStack {
                Spacer()
                Button(model.claude.needsAttention ? "Later" : "Klaar") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 620)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Back from Terminal: check the login again.
            Task { await model.claude.check() }
        }
    }
}
