import AppKit
import SwiftUI
import KestrelCore

/// Werkruimte · terminal: terminal tabs of the session's worktree, its processes, Claude's commands
/// and the environment.
struct TerminalPane: View {
    var session: Session
    var worktree: Worktree
    /// Back to the conversation after sharing output with Claude.
    var onShared: () -> Void

    @Environment(AppModel.self) private var model

    /// Nil: the side panel shows when there is room for it.
    @State private var showPanel: Bool?
    @State private var isWide = true

    private var store: TerminalStore { model.terminals }
    private var worktreeId: Int64 { worktree.id ?? -1 }
    private var repo: Repo? { model.repo(id: worktree.repoId) }

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 900
            content(showPanel: showPanel ?? wide)
                .onAppear { isWide = wide }
                .onChange(of: wide) { isWide = wide; showPanel = nil }
        }
        .onAppear {
            if store.tabs(for: worktreeId).isEmpty { store.open(.shell, worktree: worktree, repo: repo) }
        }
    }

    private func content(showPanel: Bool) -> some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                tabBar
                Divider()
                if let tab = store.selectedTab(for: worktreeId) {
                    TerminalHost(tab: tab) { model.showFile($0, folder: worktree.path) }
                        .id(tab.id)
                        .padding(.leading, 8)
                        // Not past its edges: under the light sidebar the dark color would shine through.
                        .background(Color.terminalBackground, ignoresSafeAreaEdges: [])
                    Divider()
                    footer(tab)
                } else {
                    ContentUnavailableView {
                        Label("Geen terminal", systemImage: "terminal")
                    } actions: {
                        Button("Nieuwe terminal") { store.open(.shell, worktree: worktree, repo: repo) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            if showPanel {
                Divider()
                TerminalSidePanel(session: session, worktree: worktree)
                    .frame(width: 290)
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(store.tabs(for: worktreeId)) { tab in
                        TabButton(tab: tab, selected: tab.id == store.selectedTab(for: worktreeId)?.id) {
                            store.selected[worktreeId] = tab.id
                        } close: {
                            store.close(tab)
                        }
                    }
                }
            }
            Menu {
                Button("Nieuwe terminal") { store.open(.shell, worktree: worktree, repo: repo) }
                Button("Dev-server starten") { model.startDevServer(worktree) }
                    .disabled(model.devServerWaits(worktree))
            } label: {
                Image(systemName: "plus")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Nieuwe terminal of dev-server")
            Spacer(minLength: 8)
            Text("cwd: \(Format.path(worktree.path))")
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .help(worktree.path)
            Button {
                showPanel = !(showPanel ?? isWide)
            } label: {
                Image(systemName: "sidebar.right")
            }
            .buttonStyle(.borderless)
            .help("Processen, commando's van Claude en omgeving tonen of verbergen")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }

    private func footer(_ tab: TerminalTab) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "lock").foregroundStyle(.secondary)
            Text("Deze terminal is van jou; Claude ziet de output alleen als je hem deelt.")
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer(minLength: 8)
            Button("Laatste 50 regels naar Claude sturen") { share(tab) }
                .fixedSize()
                .disabled(session.status == .done)
                .help(session.status == .done ? "De sessie is gearchiveerd" : "Stuurt de laatste 50 regels van dit tabblad naar \(session.title)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    private func share(_ tab: TerminalTab) {
        guard let id = session.id else { return }
        guard let message = TerminalShare.message(title: tab.title, text: tab.text) else {
            model.show(String(localized: "Er is nog geen output om te delen."))
            return
        }
        model.sessions?.send(message, to: id, delivery: .duringTurn)
        model.updateKeepAwake()
        model.show(String(localized: "Output gedeeld met Claude."))
        onShared()
    }
}

private struct TabButton: View {
    var tab: TerminalTab
    var selected: Bool
    var select: () -> Void
    var close: () -> Void

    @State private var hovering = false

    private var state: DevServerWatch.State? { tab.exited ? nil : tab.devServer.state }

    var body: some View {
        HStack(spacing: 6) {
            if tab.kind == .devServer {
                Circle().fill(state.tint).frame(width: 6, height: 6)
                    .help(state.label)
            }
            Text(tab.title).lineLimit(1)
                .foregroundStyle(tab.exited ? .secondary : .primary)
            Button(action: close) {
                Image(systemName: "xmark").font(.caption2.weight(.semibold))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .opacity(hovering || selected ? 1 : 0)
            .help("Sluit dit tabblad")
        }
        .font(.callout)
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(selected ? Color(nsColor: .selectedControlColor).opacity(0.6) : .clear, in: RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hovering = $0 }
    }
}

/// Hosts a tab's terminal view; the view itself lives in the tab, so its output stays when SwiftUI rebuilds.
private struct TerminalHost: NSViewRepresentable {
    var tab: TerminalTab
    /// ⌘-click on the name of a file.
    var openFile: (FileLink) -> Void

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if container.subviews.first !== tab.view { attach(to: container) }
        tab.view.openFile = openFile
    }

    private func attach(to container: NSView) {
        container.subviews.forEach { $0.removeFromSuperview() }
        let view = tab.view
        view.openFile = openFile
        view.removeFromSuperview()
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
    }
}

/// Processen, Commando's van Claude, Omgeving.
private struct TerminalSidePanel: View {
    var session: Session
    var worktree: Worktree

    @Environment(AppModel.self) private var model
    @State private var shownCommand: ClaudeCommand?

    private var store: TerminalStore { model.terminals }
    private var repo: Repo? { model.repo(id: worktree.repoId) }
    private var devTab: TerminalTab? { store.devServer(for: worktree.id ?? -1) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                processes
                claudeCommands
                environment
                Button("Open in Terminal.app") { openInTerminalApp() }
            }
            .padding(20)
        }
    }

    // MARK: Processen

    private var processes: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Processen in deze worktree")
            let devCommand = repo?.devCommand.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let tab = devTab {
                let state: DevServerWatch.State? = tab.devServer.state
                TimelineView(.periodic(from: .now, by: 5)) { context in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Circle().fill(state.tint).frame(width: 7, height: 7)
                            Text("dev server").font(.callout.weight(.medium))
                            Spacer()
                            if let port = worktree.port { Text(verbatim: ":\(port)").font(.callout).monospacedDigit() }
                        }
                        Text(verbatim: "\(devCommand) · \(state == .running ? running(tab, now: context.date) : state.label)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    }
                }
                if tab.devServer.isSlow { DevServerSlowHint(port: tab.port) }
                if let port = worktree.port, let url = URL(string: "http://localhost:\(port)") {
                    Button("Open localhost:\(String(port)) ↗") { NSWorkspace.shared.open(url) }
                        .disabled(state != .running)
                }
                HStack(spacing: 6) {
                    Button("Herstart") { tab.restart() }
                    Button("Stop") { tab.interrupt() }
                    Button("Toon") { store.selected[worktree.id ?? -1] = tab.id }
                }
                .controlSize(.small)
            } else if model.devServerStart(worktree) == .searching {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Claude zoekt het startcommando…").font(.callout).foregroundStyle(.secondary)
                }
            } else if case .confirm(let command) = model.devServerStart(worktree) {
                DevCommandConfirmation(command: command, worktree: worktree)
            } else {
                if devCommand.isEmpty {
                    Text("Claude zoekt bij de eerste start het commando op; Kestrel onthoudt het voor deze repo.")
                        .font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(devCommand).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2)
                }
                if case .failed(let reason) = model.devServerStart(worktree) {
                    Text(reason).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let repo { Button("Repo-instellingen…") { model.repoSettings = repo } }
                }
                Button("Dev-server starten") { model.startDevServer(worktree) }
            }
        }
    }

    private func running(_ tab: TerminalTab, now: Date) -> String {
        String(localized: "loopt \(Format.elapsed(since: tab.startedAt, now: now))")
    }

    // MARK: Commando's van Claude

    private var claudeCommands: some View {
        let commands = model.sessions?.runtime(session.id ?? -1).map { ClaudeCommand.list(from: $0.conversation) } ?? []
        return VStack(alignment: .leading, spacing: 8) {
            PanelHeading(title: "Commando's van Claude")
            if commands.isEmpty {
                Text("Claude heeft in deze sessie nog geen commando's gedraaid.").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(commands.prefix(30)) { command in
                    Button {
                        shownCommand = command
                    } label: {
                        CommandRow(command: command)
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: Binding(get: { shownCommand?.id == command.id }, set: { if !$0 { shownCommand = nil } })) {
                        CommandDetail(command: command) {
                            shownCommand = nil
                            store.open(.command(command.command), worktree: worktree, repo: repo)
                        }
                    }
                }
                Text("Klik op een commando om de volledige output te zien of het zelf opnieuw te draaien.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Omgeving

    private var environment: some View {
        VStack(alignment: .leading, spacing: 6) {
            PanelHeading(title: "Omgeving")
            ForEach(TerminalEnvironment.shown(TerminalEnvironment.make(worktree: worktree, repo: repo, base: [:])), id: \.key) { entry in
                Text("\(entry.key)=\(entry.key == "PORT" ? entry.value : Format.path(entry.value))")
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(entry.value)
            }
        }
    }

    private func openInTerminalApp() {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([worktree.url], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }
}

/// One of Claude's commands: state, first line, duration.
struct CommandRow: View {
    var command: ClaudeCommand

    var body: some View {
        HStack(spacing: 8) {
            CommandStateIcon(state: command.state)
            Text(command.title)
                .font(.system(.caption, design: .monospaced))
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: 4)
            if let duration = command.duration {
                Text(Format.duration(duration)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
        }
        .contentShape(Rectangle())
        .help(command.description ?? command.command)
    }
}

struct CommandStateIcon: View {
    var state: ClaudeCommand.State

    var body: some View {
        switch state {
        case .running: ProgressView().controlSize(.mini)
        case .succeeded: Image(systemName: "checkmark").foregroundStyle(.signalGreen)
        case .failed: Image(systemName: "xmark").foregroundStyle(.signalRed)
        }
    }
}

/// The whole command and its output, with *Opnieuw draaien*.
struct CommandDetail: View {
    var command: ClaudeCommand
    var rerun: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let description = command.description {
                Text(description).font(.headline)
            }
            Text(command.command)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            LogView(text: command.output, placeholder: command.state == .running ? "Loopt nog…" : "Geen uitvoer.")
                .frame(minHeight: 120, maxHeight: 320)
            HStack {
                CommandStateIcon(state: command.state)
                if let duration = command.duration { Text(Format.duration(duration)).foregroundStyle(.secondary) }
                Spacer()
                Button("Opnieuw draaien in een terminal", action: rerun)
            }
            .font(.callout)
        }
        .padding(14)
        .frame(width: 480)
    }
}
