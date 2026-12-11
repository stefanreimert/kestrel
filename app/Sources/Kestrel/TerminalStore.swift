import AppKit
import Observation
import SwiftTerm
import KestrelCore

/// One terminal tab of a worktree (Terminal.html): a login shell in a pseudo-terminal. A dev-server tab and a
/// rerun of Claude's command type their command into that shell, so the shell stays when the command ends.
@MainActor @Observable
final class TerminalTab: Identifiable {
    enum Kind: Equatable {
        case shell
        case devServer
        /// A command of Claude's, run again by the user.
        case command(String)
    }

    let id = UUID()
    let worktreeId: Int64
    let kind: Kind
    var title: String
    private(set) var startedAt = Date()
    /// The shell itself stopped (exit or closed).
    private(set) var exited = false
    private(set) var exitCode: Int32?
    /// The command typed into the shell at start (dev server, Claude's command).
    let command: String?

    @ObservationIgnored let view: LocalProcessTerminalView
    @ObservationIgnored private var delegate: Delegate?

    init(worktreeId: Int64, kind: Kind, title: String, command: String?, directory: String, environment: [String: String]) {
        self.worktreeId = worktreeId
        self.kind = kind
        self.title = title
        self.command = command
        view = WorktreeTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        let delegate = Delegate(tab: self)
        self.delegate = delegate
        view.processDelegate = delegate
        start(directory: directory, environment: environment)
    }

    private func start(directory: String, environment: [String: String]) {
        let shell = TerminalEnvironment.shell()
        let name = "-" + (shell as NSString).lastPathComponent
        // A login shell (argv[0] starting with "-"), so the user's profile sets PATH and the rest.
        view.startProcess(
            executable: shell, args: [], environment: environment.map { "\($0.key)=\($0.value)" }, execName: name,
            currentDirectory: directory)
        startedAt = Date()
        if let command { type(command + "\r") }
    }

    /// Types text into the shell.
    func type(_ text: String) {
        view.send(txt: text)
    }

    /// Ctrl-C for what runs in the foreground (SIGINT, like stopping a session).
    func interrupt() {
        view.send(txt: "\u{03}")
    }

    /// Whether a command runs in the foreground instead of the shell waiting at its prompt.
    var isBusy: Bool {
        guard !exited, let process = view.process, process.running else { return false }
        let foreground = tcgetpgrp(process.childfd)
        return foreground > 0 && foreground != process.shellPid
    }

    /// Stops the command and types it again.
    func restart() {
        guard let command, !exited else { return }
        interrupt()
        Task { @MainActor in
            let deadline = ContinuousClock.now + .seconds(5)
            while isBusy, ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(100)) }
            startedAt = Date()
            type(command + "\r")
        }
    }

    /// Closes the tab: hang up the shell, as a terminal window does when it closes.
    func close() {
        guard !exited, let process = view.process, process.running else { return }
        let pid = process.shellPid
        if pid > 0 { kill(pid, SIGHUP) }
    }

    /// The text of the terminal (scrollback and screen), for sharing with Claude.
    var text: String {
        String(decoding: view.getBufferAsData(), as: UTF8.self)
    }

    fileprivate func terminated(_ code: Int32?) {
        exited = true
        exitCode = code
    }

    @MainActor
    private final class Delegate: LocalProcessTerminalViewDelegate {
        weak var tab: TerminalTab?

        init(tab: TerminalTab) {
            self.tab = tab
        }

        func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
        func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
        func processTerminated(source: TerminalView, exitCode: Int32?) {
            tab?.terminated(exitCode)
        }
    }
}

/// The terminal tabs of all worktrees; they live as long as the app, also when another screen is shown.
@MainActor @Observable
final class TerminalStore {
    private(set) var tabs: [Int64: [TerminalTab]] = [:]
    /// The tab in front, per worktree.
    var selected: [Int64: UUID] = [:]

    func tabs(for worktreeId: Int64) -> [TerminalTab] { tabs[worktreeId] ?? [] }

    func selectedTab(for worktreeId: Int64) -> TerminalTab? {
        let list = tabs(for: worktreeId)
        return list.first { $0.id == selected[worktreeId] } ?? list.first
    }

    var devServers: [TerminalTab] {
        tabs.values.flatMap { $0 }.filter { $0.kind == .devServer && !$0.exited }
    }

    @discardableResult
    func open(_ kind: TerminalTab.Kind, worktree: Worktree, repo: Repo?) -> TerminalTab? {
        guard let id = worktree.id else { return nil }
        if kind == .devServer, let existing = tabs(for: id).first(where: { $0.kind == .devServer && !$0.exited }) {
            selected[id] = existing.id
            return existing
        }
        let environment = TerminalEnvironment.make(worktree: worktree, repo: repo)
        let title: String
        let command: String?
        switch kind {
        case .shell:
            let shells = tabs(for: id).filter { $0.kind == .shell }.count
            title = (TerminalEnvironment.shell() as NSString).lastPathComponent + (shells > 0 ? " \(shells + 1)" : "")
            command = nil
        case .devServer:
            title = worktree.port.map { "dev server · :\($0)" } ?? "dev server"
            let devCommand = repo?.devCommand.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            command = devCommand.isEmpty ? nil : devCommand
        case .command(let text):
            let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
            title = String(first.prefix(24)) + (first.count > 24 ? "…" : "") + " (Claude)"
            command = text
        }
        let tab = TerminalTab(
            worktreeId: id, kind: kind, title: title, command: command, directory: worktree.path, environment: environment)
        tabs[id, default: []].append(tab)
        selected[id] = tab.id
        return tab
    }

    func close(_ tab: TerminalTab) {
        tab.close()
        tabs[tab.worktreeId]?.removeAll { $0.id == tab.id }
        if selected[tab.worktreeId] == tab.id { selected[tab.worktreeId] = tabs[tab.worktreeId]?.last?.id }
    }

    /// All tabs of a worktree, when it is removed.
    func closeAll(worktreeId: Int64) {
        for tab in tabs(for: worktreeId) { tab.close() }
        tabs[worktreeId] = nil
        selected[worktreeId] = nil
    }

    func closeEverything() {
        for id in Array(tabs.keys) { closeAll(worktreeId: id) }
    }
}

/// A terminal view in the system's text colors, light or dark with the app.
final class WorktreeTerminalView: LocalProcessTerminalView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        applyColors()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    /// Dark in light and dark mode alike (spec, Besluiten *Donkere modus*; Terminal.html).
    private func applyColors() {
        nativeForegroundColor = NSColor(srgbRed: 0xDC / 255, green: 0xE3 / 255, blue: 0xEE / 255, alpha: 1)
        nativeBackgroundColor = NSColor(srgbRed: 0x14 / 255, green: 0x18 / 255, blue: 0x24 / 255, alpha: 1)
        caretColor = NSColor(srgbRed: 0x0A / 255, green: 0x84 / 255, blue: 0xFF / 255, alpha: 1)
    }
}
