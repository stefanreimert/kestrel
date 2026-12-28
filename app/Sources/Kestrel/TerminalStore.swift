import AppKit
import Observation
import SwiftTerm
import KestrelCore

/// One terminal tab of a worktree: a login shell in a pseudo-terminal. A dev-server tab and a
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
    /// The port a dev server gets in `$PORT`.
    let port: Int?
    /// How far the dev server is; only looked after in a dev-server tab.
    private(set) var devServer = DevServerWatch(startedAt: Date())

    @ObservationIgnored let view: WorktreeTerminalView
    @ObservationIgnored private var delegate: Delegate?

    init(
        worktreeId: Int64, kind: Kind, title: String, command: String?, port: Int?, directory: String,
        environment: [String: String]
    ) {
        self.worktreeId = worktreeId
        self.kind = kind
        self.title = title
        self.command = command
        self.port = port
        view = WorktreeTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        let delegate = Delegate(tab: self)
        self.delegate = delegate
        view.processDelegate = delegate
        view.finder = { [weak view] in
            // The shell's folder now, after any `cd`; then the worktree.
            FileFinder(folders: [view?.process.flatMap { ProcessFolder.current(of: $0.shellPid) }, directory].compactMap { $0 })
        }
        start(directory: directory, environment: environment)
        if kind == .devServer { watchDevServer() }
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
            devServer = DevServerWatch(startedAt: startedAt)
            type(command + "\r")
        }
    }

    /// Keeps `devServer` up to date as long as the tab is there: often while the server starts, then now and then.
    private func watchDevServer() {
        Task { @MainActor [weak self] in
            while let pause = await self?.checkDevServer() {
                try? await Task.sleep(for: pause)
            }
        }
    }

    /// One look at the dev server; how long to wait for the next one, or nil when the shell is gone.
    private func checkDevServer() async -> Duration? {
        guard !exited else { return nil }
        let start = startedAt
        var listening = false
        if let port, devServer.needsPort(busy: isBusy) {
            listening = await Task.detached { LocalPort.answers(port) }.value
        } else if port == nil {
            // Nothing to ask: a command that runs is all there is to see.
            listening = isBusy
        }
        // Restarted meanwhile: this answer was about the server before.
        guard start == startedAt else { return .milliseconds(500) }
        var watch = devServer
        watch.update(busy: isBusy, listening: listening, at: Date())
        if watch != devServer { devServer = watch }
        return watch.state == .starting ? .milliseconds(500) : .seconds(1)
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

    /// The dev-server tab of a worktree, whose command may have ended.
    func devServer(for worktreeId: Int64) -> TerminalTab? {
        tabs(for: worktreeId).first { $0.kind == .devServer && !$0.exited }
    }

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
        if kind == .devServer, let existing = devServer(for: id) {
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
            worktreeId: id, kind: kind, title: title, command: command, port: worktree.port, directory: worktree.path,
            environment: environment)
        tabs[id, default: []].append(tab)
        selected[id] = tab.id
        return tab
    }

    func close(_ tab: TerminalTab) {
        tab.close()
        remove(tab)
    }

    private func remove(_ tab: TerminalTab) {
        tabs[tab.worktreeId]?.removeAll { $0.id == tab.id }
        if selected[tab.worktreeId] == tab.id { selected[tab.worktreeId] = tabs[tab.worktreeId]?.last?.id }
    }

    /// *Stop* of a dev server: Ctrl-C, and a moment later its shell goes. The tab leaves the list at once, so the next
    /// *Starten* begins anew.
    func stop(_ tab: TerminalTab) {
        tab.interrupt()
        remove(tab)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            tab.close()
        }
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

/// A terminal view in the system's text colors, light or dark with the app. ⌘-click on the name of a file shows it in
/// Kestrel (Besluiten, *Klikbare bestanden*).
final class WorktreeTerminalView: LocalProcessTerminalView {
    /// Where a name in the output is looked up.
    var finder: () -> FileFinder = { FileFinder(folders: []) }
    var openFile: (FileLink) -> Void = { _ in }

    private var pressedCell: Int?
    /// The file under a ⌘-click, while SwiftTerm handles that click.
    private var clickedFile: FileLink?
    private var linkWasHandled = false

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

    // MARK: Files

    override func mouseDown(with event: NSEvent) {
        pressedCell = characterIndex(for: event.locationInWindow)
        super.mouseDown(with: event)
    }

    /// SwiftTerm only sees a link in a path with a "/". A name such as "request.md" is looked up here.
    override func mouseUp(with event: NSEvent) {
        let isClick = event.modifierFlags.contains(.command) && event.clickCount == 1
            && pressedCell == characterIndex(for: event.locationInWindow)
        clickedFile = isClick ? file(at: event.locationInWindow) : nil
        linkWasHandled = false
        super.mouseUp(with: event)
        if let clickedFile, !linkWasHandled { openFile(clickedFile) }
        clickedFile = nil
        pressedCell = nil
    }

    private func file(at location: NSPoint) -> FileLink? {
        let size = terminalDimensions
        let index = characterIndex(for: location)
        // Right of the last column the index is that of the next row.
        guard size.cols > 0, index >= 0, convert(location, from: nil).x < getOptimalFrameSize().width else { return nil }
        let rows = TerminalRows(terminalStateSnapshot().visibleRows.map {
            TerminalRows.Row(text: $0.text, isWrapped: $0.isWrapped, cellWidths: $0.cellWidths)
        })
        guard let line = rows.line(row: index / size.cols, column: index % size.cols) else { return nil }
        return finder().match(in: line.text, at: line.index)?.link
    }

    /// A file shows in Kestrel, a folder in the Finder and the rest opens as SwiftTerm does, after its checks. A path to
    /// nothing does nothing.
    override func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        linkWasHandled = true
        switch target(of: request.link, isExplicit: request.isExplicit) {
        case .file(let file): openFile(file)
        case .folder(let path): request.openDefault(path)
        case .other: request.openDefault()
        case nil: break
        }
    }

    override func pointerShowsHand(overLink link: String, isExplicit: Bool) -> Bool {
        switch target(of: link, isExplicit: isExplicit) {
        case .file, .folder: true
        case .other: super.pointerShowsHand(overLink: link, isExplicit: isExplicit)
        case nil: false
        }
    }

    private enum Target {
        case file(FileLink), folder(String), other
    }

    private func target(of link: String, isExplicit: Bool) -> Target? {
        // The program chose where an OSC 8 link goes, whatever its text says.
        if isExplicit { return finder().file(link).flatMap { link.hasPrefix("file:") ? .file($0) : nil } ?? .other }
        // The name under the pointer goes first: SwiftTerm's link can run on into the next word.
        if let clickedFile { return .file(clickedFile) }
        let finder = finder()
        if let file = finder.file(link) { return .file(file) }
        if let folder = finder.folder(link) { return .folder(folder) }
        return link.contains(/^[A-Za-z][A-Za-z0-9+.\-]*:/) ? .other : nil
    }

    // MARK: Colors

    /// Dark in light and dark mode alike (spec, Besluiten *Kleuren en icoon*).
    private func applyColors() {
        nativeForegroundColor = NSColor(srgbRed: 0xDC / 255, green: 0xE3 / 255, blue: 0xEE / 255, alpha: 1)
        nativeBackgroundColor = NSColor(srgbRed: 0x14 / 255, green: 0x18 / 255, blue: 0x24 / 255, alpha: 1)
        caretColor = NSColor(srgbRed: 0x0A / 255, green: 0x84 / 255, blue: 0xFF / 255, alpha: 1)
    }
}
