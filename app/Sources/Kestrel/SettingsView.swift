import AppKit
import SwiftUI
import KestrelCore

/// The tabs of Instellingen; the selected one is remembered (and set when a notification opens Updates).
enum SettingsTab: String {
    case general, agents, claude, updates

    static let storageKey = "settingsTab"
}

/// Instellingen: Algemeen (theme, sessions, worktrees), Agents, Claude Code and Updates.
struct SettingsView: View {
    @AppStorage(SettingsTab.storageKey) private var tab = SettingsTab.general.rawValue

    var body: some View {
        TabView(selection: $tab) {
            GeneralSettings()
                .tabItem { Label("Algemeen", systemImage: "gearshape") }
                .tag(SettingsTab.general.rawValue)
            AgentSettings()
                .tabItem { Label("Agents", systemImage: "point.3.connected.trianglepath.dotted") }
                .tag(SettingsTab.agents.rawValue)
            ScrollView {
                ClaudeSetupView(showsIntro: false).padding(20)
            }
            .frame(width: 620, height: 440)
            .tabItem { Label("Claude Code", systemImage: "terminal") }
            .tag(SettingsTab.claude.rawValue)
            UpdatesSettings()
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
                .tag(SettingsTab.updates.rawValue)
        }
    }
}

/// Instellingen › Agents: the model of subagents and how deep they may go (decisions Z and AA).
private struct AgentSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section {
                Picker("Model", selection: Binding(
                    get: { model.settings.subagentModel },
                    set: { value in model.update { $0.subagentModel = value } }
                )) {
                    ForEach(ModelChoice.allCases) { Text($0.displayName).tag($0) }
                }
                Stepper(value: Binding(get: { model.settings.maxSubagentDepth },
                                       set: { value in model.update { $0.maxSubagentDepth = value } }),
                        in: 1...3) {
                    LabeledContent("Hulpagents diep", value: "\(model.settings.maxSubagentDepth)")
                }
            } header: {
                Text("Hulpagents")
            } footer: {
                Text("Hulpagents krijgen dit model, tenzij de agent die ze start zelf een model kiest. Bij 2 mag een hulpagent nog één laag starten; een diepere aanroep weigert Kestrel met een reden. Geldt voor sessies die daarna starten.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct GeneralSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Form {
            Section("Weergave") {
                Picker("Thema", selection: Binding(
                    get: { model.settings.theme },
                    set: { value in model.update { $0.theme = value } }
                )) {
                    ForEach(ThemeChoice.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Taal", selection: Binding(get: { model.languageChoice }, set: { model.setLanguage($0) })) {
                    ForEach(LanguageChoice.allCases) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                if model.languageNeedsRestart {
                    HStack {
                        Text("De nieuwe taal geldt na een herstart van Kestrel. Lopende sessies stoppen netjes en gaan daarna verder.")
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if model.canRelaunch {
                            Button("Nu herstarten") { model.relaunch() }
                        }
                    }
                }
            }
            Section {
                Stepper(value: Binding(get: { model.settings.maxParallel }, set: { value in model.update { $0.maxParallel = value } }),
                        in: 1...10) {
                    LabeledContent("Tegelijk actief", value: "\(model.settings.maxParallel)")
                }
                Picker("Toestemmingen bij een nieuwe sessie", selection: Binding(
                    get: { model.settings.defaultPermissionMode },
                    set: { value in model.update { $0.defaultPermissionMode = value } }
                )) {
                    ForEach(PermissionMode.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle("Mac wakker houden zolang agents bezig zijn", isOn: Binding(
                    get: { model.settings.keepAwake },
                    set: { value in model.update { $0.keepAwake = value } }
                ))
            } header: {
                Text("Sessies")
            } footer: {
                Text("Meer sessies tegelijk maakt je abonnementslimiet sneller op; de rest wacht in de wachtrij. Een stil claude-proces stopt na 15 minuten en hervat bij je volgende bericht.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Meldingen tonen", isOn: Binding(
                    get: { model.settings.notificationsEnabled },
                    set: { value in model.update { $0.notificationsEnabled = value } }
                ))
                if !Notifier.available {
                    Text("Meldingen werken alleen in de geïnstalleerde app, niet via swift run.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Meldingen")
            } footer: {
                Text("Alleen als een sessie op je wacht, klaar is voor review, met een fout stopt of je abonnementslimiet bereikt. Toestaan vanuit een melding kan alleen voor veilige commando's; verwijderen, pushen, installeren en netwerk keur je goed in de app.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                LabeledContent("Standaardmap") {
                    HStack {
                        Text(model.settings.worktreeBaseDir)
                            .font(.system(.body, design: .monospaced))
                            .textSelection(.enabled)
                        Button("Wijzig…", action: chooseFolder)
                    }
                }
            } header: {
                Text("Worktrees")
            } footer: {
                Text("Nieuwe repo's krijgen hier een eigen map voor hun worktrees. Worktrees met niet-gecommitte wijzigingen blijven altijd staan.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .fixedSize(horizontal: false, vertical: true)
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
