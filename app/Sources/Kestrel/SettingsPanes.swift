import AppKit
import SwiftUI
import KestrelCore

/// A setting of `AppSettings.preferences`, saved at once.
@MainActor
func preferenceBinding<Value>(_ model: AppModel, _ path: WritableKeyPath<AppPreferences, Value>) -> Binding<Value> {
    Binding(get: { model.settings.preferences[keyPath: path] },
            set: { value in model.update { $0.preferences[keyPath: path] = value } })
}

@MainActor
func settingBinding<Value>(_ model: AppModel, _ path: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
    Binding(get: { model.settings[keyPath: path] }, set: { value in model.update { $0[keyPath: path] = value } })
}

/// A setting of `AppSettings.supervision`, saved at once.
@MainActor
func supervisionBinding<Value>(_ model: AppModel, _ path: WritableKeyPath<SupervisionSettings, Value>) -> Binding<Value> {
    Binding(get: { model.settings.supervision[keyPath: path] },
            set: { value in model.update { $0.supervision[keyPath: path] = value } })
}

/// A setting with its label and explanation on the left, and on the right its value, a stepper and (when given) a
/// switch; the value dims while the switch is off. With a switch the row is the form's own toggle, so the switch is
/// the native one (and answers to accessibility like the others).
struct SettingRow: View {
    var title: LocalizedStringKey
    var detail: LocalizedStringKey?
    var value: Binding<Int>
    var range: ClosedRange<Int>
    var step = 1
    var shown: String
    var isOn: Binding<Bool>?

    private var controls: some View {
        HStack(spacing: 6) {
            Text(verbatim: shown).monospacedDigit().foregroundStyle(isOn?.wrappedValue == false ? .tertiary : .primary)
            Stepper("", value: value, in: range, step: step).labelsHidden()
                .disabled(isOn?.wrappedValue == false)
        }
    }

    var body: some View {
        if let isOn {
            Toggle(isOn: isOn) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                        if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                    controls
                }
            }
        } else {
            LabeledContent {
                controls
            } label: {
                Text(title)
                if let detail { Text(detail) }
            }
        }
    }
}

/// A fact of how Kestrel works, shown as a setting without a choice: "1 laag", "auto mode".
struct FixedSettingRow<Label: View>: View {
    var value: LocalizedStringKey
    @ViewBuilder var label: Label

    var body: some View {
        LabeledContent {
            Text(value).foregroundStyle(.secondary)
        } label: {
            label
        }
    }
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
        let supervision = model.settings.supervision
        Form {
            Section {
                Picker(selection: preferenceBinding(model, \.featureModel)) {
                    ForEach(ModelChoice.allCases) { Text($0.displayName).tag($0) }
                } label: {
                    Text("Nieuwe agents")
                    Text("Voor een agent die je start met de + achter een project. In de chat kies je per agent het model en de effort.")
                }
                Picker(selection: preferenceBinding(model, \.delegateModel)) {
                    ForEach(ModelChoice.allCases) { Text($0.displayName).tag($0) }
                } label: {
                    Text("Uitbestede agents")
                    Text("Voor agents die een agent start in een eigen worktree, afgesplitst van zijn branch.")
                }
                FixedSettingRow(value: "door Claude") {
                    Text("Hulpagents")
                    Text("Claude kiest zelf, vaak Haiku. Ze werken in dezelfde worktree als hun agent.")
                }
            } header: {
                Text("Standaardmodel")
            }
            Section {
                SettingRow(title: "Maximum aantal agents tegelijk",
                           detail: "Daarboven wacht een nieuwe agent tot er plek is. Hulpagents tellen niet mee.",
                           value: settingBinding(model, \.maxParallel), range: 1...16, shown: "\(model.settings.maxParallel)")
                FixedSettingRow(value: "1 laag") {
                    Text("Uitbesteden")
                    Text("Eén laag: een uitbestede agent besteedt zelf niet uit, maar mag wel hulpagents starten.")
                }
            } header: {
                Text("Grenzen")
            }
            Section {
                Toggle(isOn: supervisionBinding(model, \.limitWarn)) {
                    Text("Bij \(supervision.limitWarnPercent)%")
                    Text("Melding, en Toezicht noemt de zwaarste agents.")
                }
                Toggle(isOn: supervisionBinding(model, \.limitHold)) {
                    Text("Bij \(supervision.limitHoldPercent)%")
                    Text("Geen nieuwe agents starten; lopende maken hun beurt af.")
                }
                Picker(selection: supervisionBinding(model, \.atLimit)) {
                    ForEach(SupervisionSettings.LimitAction.allCases) { Text($0.displayName).tag($0) }
                } label: {
                    Text("Limiet bereikt")
                    switch supervision.atLimit {
                    case .waitForReset: Text("Of: alle agents pauzeren tot jij ze hervat.")
                    case .pauseAll: Text("Of: wachten tot de reset, dan vanzelf verder.")
                    }
                }
            } header: {
                Text("Bij het 5-uurslimiet")
            }
            Section {
                FixedSettingRow(value: "auto mode") {
                    Text("Agents starten in auto mode")
                    Text("Dat geldt voor elke agent, ook uitbestede agents en hulpagents; er is geen keuze per agent. Hooks en MCP-servers van een repo pas na vertrouwen, onder Projecten.")
                }
                Toggle(isOn: preferenceBinding(model, \.autoAllowSafe)) {
                    Text("Veilige commando's vanzelf toestaan")
                    Text("Als auto mode na blokkades toch om toestemming vraagt: ls, cat, git status, tests en lint uit de repo.")
                }
                Toggle(isOn: preferenceBinding(model, \.approveFromNotification)) {
                    Text("Goedkeuren vanuit een melding")
                    Text("Alleen voor veilige commando's.")
                }
            } header: {
                Text("Toestemming")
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
                        Button("Tonen") { show { if let id = project.id { model.showProject(id) } } }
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
                Caption("Hooks en MCP-servers van een repo gebruikt Kestrel pas als je de repo vertrouwt.")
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
