import AppKit
import SwiftUI
import KestrelCore

/// The tabs of Instellingen (Instellingen.dc.html); the selected one is remembered (and set when a notification opens
/// Updates).
enum SettingsTab: String {
    case general, agents, toezicht, projects, notifications, updates

    static let storageKey = "settingsTab"
}

/// Instellingen: Algemeen, Agents, Toezicht, Projecten, Meldingen and Updates (PLAN, fase 10 task 4).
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
            SupervisionSettingsView()
                .tabItem { Label("Toezicht", systemImage: "eye") }
                .tag(SettingsTab.toezicht.rawValue)
            ProjectsSettings()
                .tabItem { Label("Projecten", systemImage: "folder") }
                .tag(SettingsTab.projects.rawValue)
            NotificationSettings()
                .tabItem { Label("Meldingen", systemImage: "bell") }
                .tag(SettingsTab.notifications.rawValue)
            UpdatesSettings()
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
                .tag(SettingsTab.updates.rawValue)
        }
        .onAppear {
            // "claude" was a tab before v0.10.0: Claude Code is now in Algemeen and Updates.
            if SettingsTab(rawValue: tab) == nil { tab = SettingsTab.general.rawValue }
        }
    }
}

/// Instellingen › Toezicht (InstellingenTz.html; spec, *Toezicht en Gebruik*): what Toezicht does, its signals and the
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
                Picker("Model", selection: binding(\.model)) {
                    ForEach(ModelChoice.allCases) { Text($0.displayName).tag($0) }
                }
                Picker(selection: binding(\.wake)) {
                    ForEach(SupervisionSettings.Wake.allCases) { Text($0.displayName).tag($0) }
                } label: {
                    Text("Wakker worden")
                    switch settings.wake {
                    case .signals: Text("Of elke 10 minuten. Tussendoor kost Toezicht niets.")
                    case .everyTenMinutes: Text("Of alleen bij signalen. Elke keer kost een korte beurt.")
                    }
                }
                Toggle(isOn: binding(\.mayPause)) {
                    Text("Mag pauzeren")
                    Text("Toezicht stopt een agent nooit; pauzeren kun je altijd hervatten.")
                }
            } header: {
                Text("Wat Toezicht doet")
            }
            Section {
                SettingRow(title: "Vastloper", detail: "Dezelfde fout vaker dan dit, zonder dat de code verandert: pauzeren.",
                           value: binding(\.stuckRepeats), range: 2...10, shown: "\(settings.stuckRepeats)×",
                           isOn: binding(\.reportStuck))
                Toggle(isOn: binding(\.reportOverlap)) {
                    Text("Botsing tussen hoofdagents")
                    Text("Twee hoofdagents in dezelfde bestanden: melden, zodat jij kiest wie eerst gaat.")
                }
                SettingRow(title: "Context bijna vol",
                           detail: "Een agent wiens context bijna vol is, laten samenvatten of fris beginnen.",
                           value: binding(\.contextPercent), range: 50...99, step: 5, shown: "\(settings.contextPercent)%",
                           isOn: binding(\.reportContext))
                SettingRow(title: "Lang stil", detail: "Een agent die zo lang niets doet terwijl zijn beurt loopt.",
                           value: binding(\.quietMinutes), range: 5...120, step: 5,
                           shown: String(localized: "\(settings.quietMinutes) min"), isOn: binding(\.reportQuiet))
            } header: {
                Text("Signalen")
            }
            Section {
                Toggle(isOn: binding(\.dailyReport)) {
                    Text("Dagelijks overzicht")
                    Text("Om \(settings.dailyReportHour):00: wat klaar is, wat wacht, wat het kostte.")
                }
                SettingRow(title: "Tijd", value: binding(\.dailyReportHour), range: 6...23, shown: "\(settings.dailyReportHour):00")
                .disabled(!settings.dailyReport)
            } header: {
                Text("Rapport")
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .fixedSize(horizontal: false, vertical: true)
    }
}
