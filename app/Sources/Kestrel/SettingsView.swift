import AppKit
import SwiftUI
import KestrelCore

/// The tabs of Instellingen; the selected one is remembered (and set when a notification opens
/// Updates).
enum SettingsTab: String {
    case general, agents, connections, toezicht, notifications, updates

    static let storageKey = "settingsTab"
}

/// Instellingen: Algemeen, Agents, Koppelingen, Toezicht, Meldingen and Updates (Besluiten, *Instellingen zonder vaste regels*). What
/// belongs to a repo is in the project overview.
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
            ConnectionSettings()
                .tabItem { Label("Koppelingen", systemImage: "link") }
                .tag(SettingsTab.connections.rawValue)
            SupervisionSettingsView()
                .tabItem { Label("Toezicht", systemImage: "eye") }
                .tag(SettingsTab.toezicht.rawValue)
            NotificationSettings()
                .tabItem { Label("Meldingen", systemImage: "bell") }
                .tag(SettingsTab.notifications.rawValue)
            UpdatesSettings()
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
                .tag(SettingsTab.updates.rawValue)
        }
        .onAppear {
            // Tabs of older versions: "claude" (before v0.10.0, now in Updates) and "projects" (up to v0.34.0).
            if SettingsTab(rawValue: tab) == nil { tab = SettingsTab.general.rawValue }
        }
    }
}

/// Instellingen › Toezicht (spec, *Toezicht en Gebruik*): what Toezicht does, its signals and the
/// daily report. The limits are under Agents.
private struct SupervisionSettingsView: View {
    @Environment(AppModel.self) private var model

    private func binding<Value>(_ path: WritableKeyPath<SupervisionSettings, Value>) -> Binding<Value> {
        supervisionBinding(model, path)
    }

    var body: some View {
        let settings = model.settings.supervision
        Form {
            Section {
                Picker(selection: binding(\.model)) {
                    ForEach(ModelChoice.allCases) { Text($0.shortName).tag($0) }
                } label: {
                    Text("Model")
                    Text("Voor de uitleg bij een signaal, je vragen aan Toezicht en het dagelijks overzicht. Meekijken kost niets.")
                }
            }
            Section {
                SettingRow(title: "Vastloper", detail: "Zo vaak dezelfde fout, zonder dat de code verandert.",
                           value: binding(\.stuckRepeats), range: 2...10, shown: "\(settings.stuckRepeats)×",
                           isOn: binding(\.reportStuck))
                Toggle(isOn: binding(\.mayPause)) {
                    // A form dims only the switch of a disabled toggle.
                    Text("Mag pauzeren")
                        .foregroundStyle(settings.reportStuck ? .primary : .tertiary)
                    Text("Toezicht pauzeert een vastgelopen agent tot jij kiest hoe hij verdergaat. Staat dit uit, dan krijg je alleen het signaal.")
                        .foregroundStyle(settings.reportStuck ? .secondary : .tertiary)
                }
                .disabled(!settings.reportStuck)
                Toggle(isOn: binding(\.reportContext)) {
                    Text("Grote context")
                    Text("Vanaf \(SupervisionSettings.contextTokens / 1000)k tokens of \(SupervisionSettings.contextPercent)% van het venster. Laat de agent dan samenvatten of begin fris.")
                }
                Toggle(isOn: binding(\.reportQuiet)) {
                    Text("Lang stil")
                    Text("Een agent die \(SupervisionSettings.quietMinutes) minuten niets doet terwijl zijn beurt loopt.")
                }
            } header: {
                Text("Signalen")
            }
            Section {
                SettingRow(title: "Dagelijks overzicht", detail: "Wat klaar is, wat wacht, wat het kostte.",
                           value: binding(\.dailyReportHour), range: 6...23, shown: "\(settings.dailyReportHour):00",
                           isOn: binding(\.dailyReport))
            } header: {
                Text("Rapport")
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }
}
