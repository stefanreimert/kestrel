import AppKit
import SwiftUI
import KestrelCore

/// Instellingen (basis): theme and the default folder for worktrees.
struct SettingsView: View {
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
        panel.prompt = "Kies"
        panel.directoryURL = PathFormatting.url(model.settings.worktreeBaseDir)
        if panel.runModal() == .OK, let url = panel.url {
            model.update { $0.worktreeBaseDir = PathFormatting.abbreviate(url.path) }
        }
    }
}
