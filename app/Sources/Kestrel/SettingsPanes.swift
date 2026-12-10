import AppKit
import SwiftUI
import KestrelCore

/// A setting of `AppSettings.preferences`, saved at once.
@MainActor
private func preferenceBinding<Value>(_ model: AppModel, _ path: WritableKeyPath<AppPreferences, Value>) -> Binding<Value> {
    Binding(get: { model.settings.preferences[keyPath: path] },
            set: { value in model.update { $0.preferences[keyPath: path] = value } })
}

@MainActor
private func settingBinding<Value>(_ model: AppModel, _ path: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
    Binding(get: { model.settings[keyPath: path] }, set: { value in model.update { $0[keyPath: path] = value } })
}

private struct Caption: View {
    var text: LocalizedStringKey

    init(_ text: LocalizedStringKey) { self.text = text }

    var body: some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Algemeen

/// Instellingen › Algemeen (Instellingen.dc.html): Weergave, Editor en worktrees, Afsluiten, Claude Code.
struct GeneralSettings: View {
    @Environment(AppModel.self) private var model
    @State private var showClaudeSetup = false

    var body: some View {
        Form {
            Section("Weergave") {
                Picker("Thema", selection: settingBinding(model, \.theme)) {
                    ForEach(ThemeChoice.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Taal", selection: Binding(get: { model.languageChoice }, set: { model.setLanguage($0) })) {
                    ForEach(LanguageChoice.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                if model.languageNeedsRestart {
                    HStack {
                        Caption("De nieuwe taal geldt na een herstart van Kestrel. Lopende sessies stoppen netjes en gaan daarna verder.")
                        Spacer()
                        if model.canRelaunch {
                            Button("Nu herstarten") { model.relaunch() }
                        }
                    }
                }
                Picker("Boom of bord bij openen", selection: preferenceBinding(model, \.startLayout)) {
                    ForEach(StartLayout.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Section {
                EditorPicker()
                LabeledContent("Map voor worktrees") {
                    HStack {
                        Text(model.settings.worktreeBaseDir)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                        Button("Wijzig…", action: chooseFolder)
                    }
                }
            } header: {
                Text("Editor en worktrees")
            } footer: {
                Caption("Nieuwe repo's krijgen een eigen map voor hun worktrees in deze map. Worktrees met niet-gecommitte wijzigingen blijven altijd staan.")
            }
            Section("Afsluiten") {
                Picker("Bij afsluiten met lopende agents", selection: preferenceBinding(model, \.quitWithAgents)) {
                    ForEach(QuitChoice.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle("Mac wakker houden zolang agents werken", isOn: settingBinding(model, \.keepAwake))
                Toggle("In de menubalk blijven na sluiten van het venster", isOn: preferenceBinding(model, \.stayInMenuBar))
            }
            Section {
                LabeledContent("Programma") {
                    Text([model.claude.executable.map { Format.path($0.path) } ?? String(localized: "niet gevonden"),
                          model.claude.version?.description].compactMap { $0 }.joined(separator: " · "))
                        .font(.callout.monospaced())
                        .textSelection(.enabled)
                }
                LabeledContent("Login") {
                    switch model.claude.auth?.loggedIn {
                    case true?: Text("via claude, Kestrel bewaart niets").foregroundStyle(.secondary)
                    case false?: Text("Niet ingelogd").foregroundStyle(.signalOrange)
                    case nil: Text("Onbekend").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Spacer()
                    Button("Koppelen en testen…") { showClaudeSetup = true }
                }
            } header: {
                Text("Claude Code")
            } footer: {
                Caption("Bijwerken doe je bij Updates.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
        .sheet(isPresented: $showClaudeSetup) { ClaudeSetupSheet().environment(model) }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = String(localized: "Kies")
        panel.directoryURL = PathFormatting.url(model.settings.worktreeBaseDir)
        if panel.runModal() == .OK, let url = panel.url {
            model.update { $0.worktreeBaseDir = PathFormatting.abbreviate(url.path) }
        }
    }
}

/// *Editor*: the editors on this Mac, the app macOS chooses, or another app.
private struct EditorPicker: View {
    @Environment(AppModel.self) private var model

    /// Editors Kestrel looks for, by bundle id.
    private static let known: [(name: String, bundleId: String)] = [
        ("Visual Studio Code", "com.microsoft.VSCode"),
        ("Cursor", "com.todesktop.230313mzl4w4u92"),
        ("Zed", "dev.zed.Zed"),
        ("Windsurf", "com.exafunction.windsurf"),
        ("Xcode", "com.apple.dt.Xcode"),
        ("Sublime Text", "com.sublimetext.4"),
        ("Nova", "com.panic.Nova"),
        ("BBEdit", "com.barebones.bbedit"),
        ("TextEdit", "com.apple.TextEdit"),
    ]

    private static let other = "\u{0}other"

    private var installed: [(name: String, path: String)] {
        Self.known.compactMap { editor in
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: editor.bundleId).map { (editor.name, $0.path) }
        }
    }

    var body: some View {
        let installed = installed
        let current = model.settings.defaultEditor.flatMap { $0.isEmpty ? nil : PathFormatting.expand($0) }
        Picker("Editor", selection: Binding(
            get: { current ?? "" },
            set: { value in
                if value == Self.other {
                    chooseApp()
                } else {
                    model.update { $0.defaultEditor = value.isEmpty ? nil : value }
                }
            }
        )) {
            Text("Wat macOS kiest").tag("")
            ForEach(installed, id: \.path) { Text(verbatim: $0.name).tag($0.path) }
            if let current, !installed.contains(where: { $0.path == current }) {
                Text(verbatim: FileManager.default.displayName(atPath: current)).tag(current)
            }
            Divider()
            Text("Andere app…").tag(Self.other)
        }
    }

    private func chooseApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = String(localized: "Kies")
        if panel.runModal() == .OK, let url = panel.url {
            model.update { $0.defaultEditor = url.path }
        }
    }
}

// MARK: - Agents

/// Instellingen › Agents (Instellingen.dc.html): the model per role, limits and permissions.
struct AgentSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Picker("Orchestrator", selection: preferenceBinding(model, \.orchestratorModel)) {
                    ForEach(ModelChoice.allCases) { Text($0.displayName).tag($0) }
                }
                Picker(selection: preferenceBinding(model, \.featureModel)) {
                    ForEach(ModelChoice.allCases) { Text($0.displayName).tag($0) }
                } label: {
                    Text("Hoofdagent van een feature")
                    Text("Voor nieuwe repo's; per repo aan te passen. De orchestrator mag per feature een ander model kiezen.")
                }
                Picker(selection: settingBinding(model, \.subagentModel)) {
                    ForEach(ModelChoice.allCases) { Text($0.displayName).tag($0) }
                } label: {
                    Text("Hulpagents")
                    Text("Tenzij de agent die ze start zelf een model kiest.")
                }
                Picker(selection: preferenceBinding(model, \.escalation)) {
                    ForEach(ModelEscalation.allCases) { Text($0.displayName).tag($0) }
                } label: {
                    Text("Overstappen naar een zwaarder model")
                    Text("Is het budget bijna op, dan vraagt Kestrel het altijd aan jou.")
                }
            } header: {
                Text("Standaardmodel per rol")
            } footer: {
                Caption("Een repo of onderdeel kan een eigen orchestrator-model hebben. Geldt voor agents die daarna starten.")
            }
            Section {
                Stepper(value: settingBinding(model, \.maxParallel), in: 1...16) {
                    LabeledContent("Agents tegelijk", value: "\(model.settings.maxParallel)")
                }
                Stepper(value: settingBinding(model, \.maxSubagentDepth), in: 1...3) {
                    LabeledContent {
                        Text(verbatim: "\(model.settings.maxSubagentDepth)")
                    } label: {
                        Text("Hulpagents diep")
                        Text("Bij 2 mag een hulpagent nog één laag hulpagents starten.")
                    }
                }
            } header: {
                Text("Grenzen")
            } footer: {
                Caption("Meer agents tegelijk maakt je abonnementslimiet sneller op; de rest wacht in de wachtrij. Budgetten per doel en feature staan bij Toezicht.")
            }
            Section {
                Picker("Permissiemodus", selection: settingBinding(model, \.defaultPermissionMode)) {
                    ForEach(PermissionMode.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle(isOn: preferenceBinding(model, \.autoAllowSafe)) {
                    Text("Veilige commando's vanzelf toestaan")
                    Text("ls, cat, git status, tests en lint uit de repo. Niet bij Handmatig en Alleen plannen.")
                }
                Toggle(isOn: preferenceBinding(model, \.approveFromNotification)) {
                    Text("Goedkeuren vanuit een melding")
                    Text("Alleen voor veilige commando's.")
                }
            } header: {
                Text("Toestemmingen")
            } footer: {
                Caption("Verwijderen, pushen, installeren en netwerk keur je altijd zelf goed in de app.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Projecten

/// Instellingen › Projecten: the projects with their repos, whether each repo is trusted, and where to change them.
struct ProjectsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            if model.projects.isEmpty {
                Section {
                    Text("Nog geen projecten.").foregroundStyle(.secondary)
                }
            }
            ForEach(model.projects) { project in
                Section {
                    let repos = project.id.map { model.repos(projectId: $0) } ?? []
                    let areas = model.areas.filter { $0.projectId == project.id }
                    LabeledContent("Onderdelen") {
                        Text(areas.isEmpty ? String(localized: "geen") : areas.map(\.displayName).joined(separator: ", "))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }
                    ForEach(repos) { repo in
                        LabeledContent {
                            HStack(spacing: 8) {
                                Text(repo.trustedAt == nil ? "Niet vertrouwd" : "Vertrouwd")
                                    .font(.caption)
                                    .foregroundStyle(repo.trustedAt == nil ? Color.signalOrange : .secondary)
                                Button("Instellingen…") { show { model.repoSettings = repo } }
                            }
                        } label: {
                            Text(verbatim: repo.name)
                            Text(verbatim: Format.path(repo.path)).font(.caption.monospaced())
                        }
                    }
                } header: {
                    HStack {
                        Text(verbatim: project.name)
                        Spacer()
                        Button("Tonen") { show { if let id = project.id { model.show(.project(id)) } } }
                            .buttonStyle(.link)
                    }
                }
            }
            Section {
                HStack {
                    Button("Nieuw project…") { show { model.showNewProject = true } }
                    Button("Repo koppelen…") { show { model.showLinkRepo = true } }
                }
            } footer: {
                Caption("Hooks en MCP-servers van een repo gebruikt Kestrel pas als je de repo vertrouwt. Onderdelen, notities en budgetten pas je aan in het hoofdvenster.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 520)
    }

    /// Does it in the main window, which comes forward.
    private func show(_ action: () -> Void) {
        model.bringMainWindowForward()
        action()
    }
}

// MARK: - Meldingen

/// Instellingen › Meldingen (Menubalk.dc.html): on or off, per kind, and the sound.
struct NotificationSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Toggle("Meldingen tonen", isOn: settingBinding(model, \.notificationsEnabled))
                Toggle("Geluid", isOn: preferenceBinding(model, \.notificationSound))
                    .disabled(!model.settings.notificationsEnabled)
                if !Notifier.available {
                    Caption("Meldingen werken alleen in de geïnstalleerde app, niet via swift run.")
                }
            } footer: {
                Caption("Nooit per tool-call. Toestaan vanuit een melding kan alleen voor veilige commando's (Agents › Toestemmingen).")
            }
            Section("Melden bij") {
                ForEach(NotificationKind.allCases) { kind in
                    Toggle(kind.displayName, isOn: Binding(
                        get: { model.settings.preferences.notifies(kind) },
                        set: { on in model.update { $0.preferences.set(kind, on: on) } }
                    ))
                }
            }
            .disabled(!model.settings.notificationsEnabled)
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }
}
