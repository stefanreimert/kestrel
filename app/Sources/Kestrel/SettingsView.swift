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

/// Instellingen › Toezicht (InstellingenTz.html; decisions W and X): what Toezicht does, when it speaks up, the
/// daily report, the default budgets and the limits.
private struct SupervisionSettingsView: View {
    @Environment(AppModel.self) private var model

    private func binding<Value>(_ path: WritableKeyPath<SupervisionSettings, Value>) -> Binding<Value> {
        Binding(get: { model.settings.supervision[keyPath: path] },
                set: { value in model.update { $0.supervision[keyPath: path] = value } })
    }

    private func money(_ path: WritableKeyPath<AppSettings, Double>) -> Binding<Double> {
        Binding(get: { model.settings[keyPath: path] },
                set: { value in if value > 0 { model.update { $0[keyPath: path] = value } } })
    }

    /// A value and its stepper together on the right, the label (and its explanation) on the left.
    private func stepperRow<Value: View, Label: View>(_ value: Binding<Int>, in range: ClosedRange<Int>, step: Int = 1,
                                                      @ViewBuilder value shown: () -> Value,
                                                      @ViewBuilder label: () -> Label) -> some View {
        LabeledContent {
            HStack(spacing: 6) {
                shown().monospacedDigit()
                Stepper("", value: value, in: range, step: step).labelsHidden()
            }
        } label: {
            label()
        }
    }

    var body: some View {
        let settings = model.settings.supervision
        ScrollView {
            Form {
                Section {
                    Picker("Model", selection: binding(\.model)) {
                        ForEach(ModelChoice.allCases) { Text($0.displayName).tag($0) }
                    }
                    Picker(selection: binding(\.wake)) {
                        ForEach(SupervisionSettings.Wake.allCases) { Text($0.displayName).tag($0) }
                    } label: {
                        Text("Wakker worden")
                        Text("Tussendoor kost Toezicht niets.")
                    }
                    Toggle(isOn: binding(\.mayPause)) {
                        Text("Mag pauzeren")
                        Text("Toezicht stopt een agent nooit; pauzeren kun je altijd hervatten.")
                    }
                } header: {
                    Text("Wat Toezicht doet")
                }
                Section {
                    stepperRow(binding(\.stuckRepeats), in: 2...10) {
                        Text(verbatim: "\(settings.stuckRepeats)×")
                    } label: {
                        Text("Vastloper")
                        Text("Dezelfde fout vaker dan dit, zonder dat de code verandert: pauzeren.")
                    }
                    stepperRow(binding(\.budgetWarnPercent), in: 50...95, step: 5) {
                        Text(verbatim: "\(settings.budgetWarnPercent)% · \(settings.budgetPausePercent)%")
                    } label: {
                        Text("Budget")
                        Text("Bij \(settings.budgetWarnPercent)% melden, bij \(settings.budgetPausePercent)% pauzeren tot jij kiest.")
                    }
                    Toggle(isOn: binding(\.reportOverlap)) {
                        Text("Overlap tussen doelen")
                        Text("Twee doelen in dezelfde paden: melden en een volgorde voorstellen.")
                    }
                    stepperRow(binding(\.contextPercent), in: 50...99, step: 5) {
                        Text(verbatim: "\(settings.contextPercent)%")
                    } label: {
                        Text("Context bijna vol")
                        Text("Een agent wiens context bijna vol is, laten samenvatten of fris beginnen.")
                    }
                    stepperRow(binding(\.quietMinutes), in: 5...120, step: 5) {
                        Text("\(settings.quietMinutes) min")
                    } label: {
                        Text("Lang stil")
                        Text("Een agent die zo lang niets doet terwijl zijn beurt loopt.")
                    }
                } header: {
                    Text("Signalen")
                }
                Section {
                    Toggle(isOn: binding(\.dailyReport)) {
                        Text("Dagelijks overzicht")
                        Text("Om \(settings.dailyReportHour):00: wat klaar is, wat wacht, wat het kostte.")
                    }
                    stepperRow(binding(\.dailyReportHour), in: 6...23) {
                        Text(verbatim: "\(settings.dailyReportHour):00")
                    } label: {
                        Text("Tijd")
                    }
                    .disabled(!settings.dailyReport)
                } header: {
                    Text("Rapport")
                }
                Section {
                    LabeledContent("Per doel") {
                        HStack(spacing: 4) {
                            Text(verbatim: "$").foregroundStyle(.secondary)
                            TextField("Per doel", value: money(\.goalBudgetUsd), format: .number.precision(.fractionLength(0...2)))
                                .labelsHidden().frame(width: 70).multilineTextAlignment(.trailing)
                        }
                    }
                    LabeledContent("Per eigen feature") {
                        HStack(spacing: 4) {
                            Text(verbatim: "$").foregroundStyle(.secondary)
                            TextField("Per eigen feature", value: money(\.featureBudgetUsd), format: .number.precision(.fractionLength(0...2)))
                                .labelsHidden().frame(width: 70).multilineTextAlignment(.trailing)
                        }
                    }
                } header: {
                    Text("Budget")
                } footer: {
                    Text("Geschatte dollars: wat het werk via de API gekost zou hebben. Een onderdeel kan eigen bedragen hebben; een doel of feature kun je zelf verhogen.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Section {
                    stepperRow(binding(\.limitWarnPercent), in: 50...95, step: 5) {
                        Text(verbatim: "\(settings.limitWarnPercent)%")
                    } label: {
                        Text("Melden bij")
                    }
                    stepperRow(binding(\.limitHoldPercent), in: 60...100, step: 5) {
                        Text(verbatim: "\(settings.limitHoldPercent)%")
                    } label: {
                        Text("Geen nieuwe agents bij")
                    }
                    stepperRow(binding(\.weekHoldPercent), in: 50...100, step: 5) {
                        Text(verbatim: "\(settings.weekHoldPercent)%")
                    } label: {
                        Text("Weeklimiet: alleen vastgezette doelen bij")
                    }
                } header: {
                    Text("Limieten van je abonnement")
                } footer: {
                    Text("Het 5-uurslimiet en de weeklimiet komen uit Claude Code. Lopende agents maken hun beurt altijd af.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 560, height: 520)
    }
}

