import Foundation
import Observation

/// When a built update replaces the running app.
public enum SwapMoment: String, CaseIterable, Sendable {
    /// Once no session is busy or waiting for the user.
    case whenIdle
    /// At once: sessions stop with SIGINT and continue after the restart.
    case now
}

/// The update flow of the running app: check, report, build, wait, back up, swap, restart
/// (SPEC, "Hoe de app zichzelf bijwerkt"). The UI only shows this state and calls its actions.
@MainActor @Observable
public final class UpdateManager {
    public enum Phase: Equatable, Sendable {
        case idle
        case building(AvailableUpdate)
        /// Built; waiting until no agent is busy.
        case waitingForAgents(InstalledApp)
        /// The swap script runs and the app is quitting.
        case swapping
        case buildFailed(String)
    }

    /// Nil when running as a bare binary (`swift run`): nothing to update.
    public let installed: InstalledApp?
    public private(set) var source: URL?
    /// Why there is no usable source folder.
    public private(set) var sourceProblem: String?
    public private(set) var channel: UpdateChannel = .releases
    public private(set) var isChecking = false
    public private(set) var lastCheck: UpdateCheck?
    public private(set) var checkError: String?
    public private(set) var phase: Phase = .idle
    /// Lines of the running (or failed) build.
    public private(set) var buildLog: [String] = []
    /// A finished build that has not been swapped in yet.
    public private(set) var built: InstalledApp?
    public private(set) var previous: [PreviousApp] = []
    public var swapMoment: SwapMoment = .whenIdle
    /// A problem to show once (a failed swap, say).
    public var problem: String?

    public var available: AvailableUpdate? { lastCheck?.available }
    public var buildLogFile: URL { paths.updatesDirectory.appendingPathComponent("build.log") }
    public var previousDirectory: URL? { installed.map { UpdateService.previousDirectory(for: $0.appURL) } }
    public var isBusy: Bool {
        switch phase {
        case .building, .waitingForAgents, .swapping: true
        case .idle, .buildFailed: false
        }
    }

    /// Sessions that are busy or waiting for the user.
    @ObservationIgnored public var activeAgents: @MainActor () -> Int = { 0 }
    /// A check found an update that the previous check did not have.
    @ObservationIgnored public var onNewUpdate: (@MainActor (AvailableUpdate) -> Void)?
    /// Quits the app (gracefully: sessions stop with SIGINT and resume after the restart).
    @ObservationIgnored public var quit: @MainActor () -> Void = {}
    /// Starts the swap script; replaced in tests.
    @ObservationIgnored public var launchSwap: (AppSwap) throws -> Void
    @ObservationIgnored public var checkInterval: Duration = .seconds(6 * 60 * 60)
    @ObservationIgnored public var agentPollInterval: Duration = .seconds(2)

    private let service: UpdateService
    private let paths: AppPaths
    private let database: AppDatabase?
    private let pid: Int32
    private var sourceSetting: String?
    @ObservationIgnored private var loopTask: Task<Void, Never>?
    @ObservationIgnored private var buildTask: Task<Void, Never>?
    @ObservationIgnored private var waitTask: Task<Void, Never>?

    public init(
        installed: InstalledApp?, service: UpdateService, paths: AppPaths, database: AppDatabase?,
        pid: Int32 = ProcessInfo.processInfo.processIdentifier
    ) {
        self.installed = installed
        self.service = service
        self.paths = paths
        self.database = database
        self.pid = pid
        let updates = paths.updatesDirectory
        launchSwap = { swap in
            try swap.launch(scriptDirectory: updates, log: updates.appendingPathComponent("swap.log"))
        }
        resolveSource()
        reloadPrevious()
    }

    // MARK: Settings

    /// Takes the source folder and channel from the settings; a different channel checks again.
    public func configure(sourcePath: String?, channel: UpdateChannel) {
        let sourceChanged = sourcePath != sourceSetting
        let channelChanged = channel != self.channel
        sourceSetting = sourcePath
        self.channel = channel
        if sourceChanged { resolveSource() }
        if (sourceChanged || channelChanged), loopTask != nil {
            lastCheck = nil
            Task { await check(fetch: sourceChanged) }
        }
    }

    private func resolveSource() {
        source = nil
        sourceProblem = nil
        guard installed != nil else { return }
        guard let path = sourceSetting ?? installed?.sourcePath else {
            sourceProblem = localized("Onbekend waar de bron staat. Kies de map met je checkout van Kestrel.")
            return
        }
        let url = PathFormatting.url(path)
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent(".git").path) else {
            sourceProblem = localized("\(PathFormatting.abbreviate(url.path)) is geen git-checkout. Kies de map met je checkout van Kestrel.")
            return
        }
        source = url
    }

    // MARK: Checking

    /// Checks at once and then every `checkInterval`.
    public func startAutomaticChecks(initialDelay: Duration = .seconds(3)) {
        guard installed != nil, loopTask == nil else { return }
        loopTask = Task { [weak self] in
            try? await Task.sleep(for: initialDelay)
            while !Task.isCancelled {
                await self?.check()
                guard let interval = self?.checkInterval else { return }
                try? await Task.sleep(for: interval)
            }
        }
    }

    /// The GitHub page of the source, for *Over Kestrel*; nil without a source or when it isn't on GitHub.
    public func repositoryURL() async -> URL? {
        guard let source else { return nil }
        return await service.repositoryURL(source)
    }

    public func check(fetch: Bool = true) async {
        guard let installed, let source, !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        do {
            let before = lastCheck?.available?.commit
            let result = try await service.check(source: source, channel: channel, installed: installed, fetch: fetch)
            lastCheck = result
            checkError = nil
            if let update = result.available, update.commit != before { onNewUpdate?(update) }
        } catch {
            checkError = Self.message(error)
        }
    }

    // MARK: Building and swapping

    /// Builds the available update next to the running app, then swaps it in now or once the agents are done.
    public func buildAndInstall() {
        guard let update = available, let installed, let source else { return }
        switch phase {
        case .idle, .buildFailed: break
        default: return
        }
        if let built, built.commit.map({ update.commit.hasPrefix($0) }) == true,
           FileManager.default.fileExists(atPath: built.appURL.path) {
            proceed(with: built)
            return
        }
        phase = .building(update)
        buildLog = []
        built = nil
        let (lines, sink) = AsyncStream<String>.makeStream()
        let service = service
        let paths = paths
        buildTask = Task { [weak self] in
            let reader = Task { @MainActor [weak self] in
                for await line in lines { self?.appendLog(line) }
            }
            do {
                let app = try await service.build(
                    update, source: source, buildDirectory: paths.updateBuildDirectory,
                    output: paths.updatesDirectory.appendingPathComponent("ready", isDirectory: true),
                    bundleIdentifier: installed.bundleIdentifier, log: paths.updatesDirectory.appendingPathComponent("build.log"),
                    onLine: { sink.yield($0) })
                sink.finish()
                await reader.value
                self?.built = app
                self?.proceed(with: app)
            } catch {
                sink.finish()
                await reader.value
                self?.phase = .buildFailed(Self.message(error))
            }
        }
    }

    /// Waits for a running build (for tests).
    public func waitForBuild() async {
        await buildTask?.value
    }

    private func appendLog(_ line: String) {
        buildLog.append(line)
        if buildLog.count > 400 { buildLog.removeFirst(buildLog.count - 400) }
    }

    private func proceed(with app: InstalledApp) {
        if swapMoment == .now || activeAgents() == 0 {
            swap(to: app.appURL, label: "voor-\(app.version)")
            return
        }
        phase = .waitingForAgents(app)
        waitTask?.cancel()
        waitTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.activeAgents() == 0 {
                    self.swap(to: app.appURL, label: "voor-\(app.version)")
                    return
                }
                try? await Task.sleep(for: self.agentPollInterval)
            }
        }
    }

    /// While waiting for the agents: swap now (sessions stop and resume after the restart).
    public func swapNow() {
        guard case .waitingForAgents(let app) = phase else { return }
        waitTask?.cancel()
        swap(to: app.appURL, label: "voor-\(app.version)")
    }

    /// While waiting for the agents: do not swap. The build stays ready for the next *Bijwerken*.
    public func cancelWaiting() {
        guard case .waitingForAgents = phase else { return }
        waitTask?.cancel()
        phase = .idle
    }

    /// Puts a saved earlier version back and restarts. The data stays as it is.
    public func restore(_ previous: PreviousApp) {
        guard !isBusy else { return }
        swap(to: previous.app.appURL, label: "voor-terugzetten-\(previous.app.version)")
    }

    private func swap(to replacement: URL, label: String) {
        guard let installed, let previousDirectory else { return }
        let parent = installed.appURL.deletingLastPathComponent().path
        guard FileManager.default.isWritableFile(atPath: parent) else {
            problem = localized("Kestrel kan niet schrijven in \(parent); er is niets gewisseld.")
            phase = .idle
            return
        }
        phase = .swapping
        do {
            try database?.backup(to: paths.backupDirectory, label: label)
            try launchSwap(AppSwap(
                pid: pid, current: installed.appURL, replacement: replacement, previousDirectory: previousDirectory,
                currentVersion: installed.version.description, supportDirectory: paths.supportOverride))
        } catch {
            problem = localized("Wisselen is niet gelukt: \(Self.message(error))")
            phase = .idle
            return
        }
        quit()
    }

    public func reloadPrevious() {
        previous = previousDirectory.map(UpdateService.previousApps(in:)) ?? []
    }

    static func message(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
