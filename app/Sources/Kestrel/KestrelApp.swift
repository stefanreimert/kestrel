import AppKit
import SwiftUI
import KestrelCore

@main
struct KestrelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
        // First start under the name Kestrel: settings first, so a reopened app starts in the chosen language.
        StartUnderNewName.copySettings()
        if StartUnderNewName.renameBundleAndRelaunch() { exit(0) }
        // Core's texts in the language macOS chose for the app (Instellingen › Algemeen › Taal), before any of
        // them is made.
        Localization.language = Localization.preferredLanguage(of: .main)
        _model = State(initialValue: AppModel())
    }

    var body: some Scene {
        Window("Kestrel", id: "main") {
            ContentView()
                .environment(model)
                .onAppear { appDelegate.model = model }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Nieuw…") { model.openNewWork() }
                    .keyboardShortcut("n")
                    .disabled(model.projects.isEmpty)
                Button("Nieuwe sessie…") { model.newSession = NewSessionRequest(repoId: model.selectedRepoId) }
                    .keyboardShortcut("n", modifiers: [.command, .option])
                    .disabled(model.repos.isEmpty)
                Button("Repo koppelen…") { model.showLinkRepo = true }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
            }
            CommandGroup(before: .sidebar) {
                Button("Toezicht") { model.show(.toezicht) }
                    .keyboardShortcut("1")
                Button("Gebruik") { model.show(.usage) }
                    .keyboardShortcut("2")
                Button("Voor jou") { model.show(.inbox) }
                    .keyboardShortcut("3")
                Divider()
            }
            CommandMenu("Sessie") {
                Button("Onderbreek") {
                    if let id = model.selectedSessionId { model.sessions?.interrupt(id) }
                }
                .keyboardShortcut(".")
                .disabled(model.selectedSessionId.flatMap { model.sessions?.runtime($0)?.turnActive } != true)
                Button("Stop") {
                    if let id = model.selectedSessionId { model.sessions?.stop(id) }
                }
                .disabled(model.selectedSessionId == nil)
                Divider()
                Button("Claude Code koppelen…") { model.showClaudeSetup = true }
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    var model: AppModel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // When started as a bare binary (swift run) there is no bundle telling macOS this is a regular app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    /// Sessions stop with SIGINT before quitting; busy turns continue at the next launch.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, model.hasLiveProcesses else {
            return .terminateNow
        }
        Task { @MainActor in
            await model.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
