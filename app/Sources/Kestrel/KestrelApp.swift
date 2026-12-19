import AppKit
import SwiftUI
import KestrelCore

@main
struct KestrelApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model: AppModel

    init() {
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
        .commands { KestrelCommands(model: model) }

        MenuBarExtra {
            MenuBarPanel()
                .environment(model)
        } label: {
            MenuBarLabel()
                .environment(model)
                .onAppear { appDelegate.model = model }
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// The menus: *Repo koppelen…*, ⌘K, the screens and the session.
struct KestrelCommands: Commands {
    var model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("Over Kestrel") { AboutPanel.show(model) }
        }
        CommandGroup(replacing: .newItem) {
            Button("Nieuwe agent") {
                openWindow(id: "main")
                NSApp.activate()
                if let id = model.projectForNewAgent { model.newAgent(projectId: id) }
            }
            .keyboardShortcut("n")
            .disabled(model.projects.isEmpty)
            Button("Nieuw project…") {
                openWindow(id: "main")
                NSApp.activate()
                model.showNewProject = true
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Repo koppelen…") { model.showLinkRepo = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
        }
        CommandGroup(before: .sidebar) {
            Button("Zoeken…") {
                openWindow(id: "main")
                NSApp.activate()
                model.showSearch = true
            }
            .keyboardShortcut("k")
            Divider()
            Button("Toezicht") { model.showToezicht() }
                .keyboardShortcut("1")
            Button("Gebruik") { model.showUsage() }
                .keyboardShortcut("2")
            Button("Voor jou") { model.openWaiting() }
                .keyboardShortcut("3")
            Divider()
            // The tabs of the agent on screen.
            ForEach(AgentTab.allCases) { tab in
                Button(tab.title) { model.showAgentTab(tab) }
                    .keyboardShortcut(KeyEquivalent(tab.key))
                    .disabled(model.selectedSessionId == nil)
            }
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
            if model.pausedByUser > 0 {
                Button("Alles hervatten") { model.resumeAll() }
            }
            Button("Alle agents pauzeren") { model.pauseAll() }
            Divider()
            Button("Claude Code koppelen…") { model.showClaudeSetup = true }
            Button("Welkomstscherm tonen…") {
                openWindow(id: "main")
                model.showWelcome = true
            }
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

    /// *In de menubalk blijven na sluiten van het venster* (Instellingen › Algemeen).
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !(model?.settings.preferences.stayInMenuBar ?? true)
    }

    /// Sessions stop with SIGINT before quitting; busy turns continue at the next launch. With agents at work,
    /// Kestrel asks first, unless you chose *Stoppen en later verder* (Instellingen › Algemeen).
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Also without a running agent: a session that stopped earlier can have left something running.
        guard let model else { return .terminateNow }
        let working = model.activeTurns
        if working > 0, !model.quitWithoutAsking, model.settings.preferences.quitWithAgents == .ask {
            let alert = NSAlert()
            alert.messageText = working == 1 ? String(localized: "Er werkt nog 1 agent") : String(localized: "Er werken nog \(working) agents")
            alert.informativeText = String(localized: "Kestrel stopt ze netjes. Bij de volgende start gaan ze verder waar ze waren.")
            alert.addButton(withTitle: String(localized: "Stoppen en later verder"))
            alert.addButton(withTitle: String(localized: "Annuleer"))
            alert.showsSuppressionButton = true
            alert.suppressionButton?.title = String(localized: "Niet meer vragen")
            guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
            if alert.suppressionButton?.state == .on {
                model.update { $0.preferences.quitWithAgents = .stopAndResume }
            }
        }
        Task { @MainActor in
            await model.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
