import Foundation
import Observation

/// For whom a server is (Besluiten, *Koppelingen toevoegen en verwijderen*).
public enum ServerScope: Hashable, Sendable {
    /// All projects of the user; `user` in Claude Code.
    case everywhere
    /// One repo with all its worktrees, by its id; `local` in Claude Code.
    case repo(Int64)
}

/// The connections of Claude Code, and logging in to them, adding and removing them from Kestrel, for every session the
/// same (Besluiten, *Koppelingen en inloggen* and *Koppelingen toevoegen en verwijderen*). Claude Code keeps the servers
/// and the logins; Kestrel only opens the page it names in the browser and never sees a token. After a login the agents
/// that run connect again, and an agent that waited for it goes on.
@MainActor @Observable
public final class Connections {
    public struct Configuration: Sendable {
        /// How often Kestrel looks whether the login in the browser is done.
        public var pollInterval: Duration = .seconds(2)
        /// How long a login may take.
        public var loginTimeout: Duration = .seconds(10 * 60)
        public var leftoverGrace: Duration = .seconds(3)
        /// Added to the environment of the process (tests use it for the fake `claude`).
        public var extraEnvironment: [String: String] = [:]

        public init() {}
    }

    /// Where a login stands; there is none for a connection nobody logs in to now.
    public enum Login: Equatable, Sendable {
        case starting
        /// The page is open in the browser.
        case inBrowser(URL)
        case failed(String)

        public var isBusy: Bool {
            if case .failed = self { return false }
            return true
        }
    }

    /// How a login ended well; stays until the next `refresh`, so you see what your click did.
    public enum Confirmation: Hashable, Sendable {
        case loggedIn
        /// A server the user just added.
        case added
        /// Connected at once, so no page opened: the claude.ai account allowed the connector already.
        case withoutBrowser

        public var text: String {
            switch self {
            case .loggedIn: localized("Ingelogd. Elke agent kan deze koppeling nu gebruiken.")
            case .added: localized("Toegevoegd. In je terminal heeft Claude Code hem nu ook.")
            case .withoutBrowser: localized("Meteen verbonden, je hoefde niet in te loggen. Elke agent kan deze koppeling nu gebruiken.")
            }
        }
    }

    /// Whose connections `all` has: with `.everywhere` those of the user, with a repo also what counts only there.
    public private(set) var scope = ServerScope.everywhere
    /// The connections by name; empty before the first `refresh`.
    public private(set) var all: [Connection] = []
    public private(set) var isRefreshing = false
    /// The latest `refresh` failed.
    public private(set) var problem: String?
    /// Kestrel has asked Claude Code at least once.
    public private(set) var hasLoaded = false
    /// Logins that run or failed, by connection name.
    public private(set) var logins: [String: Login] = [:]
    /// Logins that just succeeded, by connection name.
    public private(set) var confirmations: [String: Confirmation] = [:]

    /// Opens the login page.
    @ObservationIgnored public var openURL: (@MainActor (URL) -> Void)?
    /// The `claude` to use; nil when it is not found.
    @ObservationIgnored public var claude: @MainActor () -> URL?
    /// An empty folder of Kestrel's own, so only the user's connections count.
    @ObservationIgnored let folder: URL
    @ObservationIgnored private weak var sessions: SessionManager?
    @ObservationIgnored let configuration: Configuration
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]
    /// Something changed since Kestrel last asked Claude Code for the list.
    @ObservationIgnored private var isStale = false
    /// Servers the user added that the list has not shown yet.
    @ObservationIgnored private var added: Set<String> = []

    public init(sessions: SessionManager, folder: URL, configuration: Configuration = Configuration(),
                claude: @escaping @MainActor () -> URL?) {
        self.sessions = sessions
        self.folder = folder
        self.configuration = configuration
        self.claude = claude
    }

    // MARK: Reading

    /// *Opnieuw controleren*: reads the user's shell again too, as a server may need a program or key from it.
    public func checkAgain() async {
        await sessions?.shell.read().value
        await refresh()
    }

    /// Kestrel could not read the user's shell, so a server may miss a program or key it has in a terminal.
    public var isShellUnread: Bool { sessions?.shell.state == .failed }

    /// Shows the connections of a repo, or those for all projects.
    public func show(_ scope: ServerScope) async {
        guard scope != self.scope else { return }
        choose(scope)
        await refresh()
    }

    private func choose(_ scope: ServerScope) {
        guard scope != self.scope else { return }
        self.scope = scope
        all = []
        confirmations = [:]
        problem = nil
        hasLoaded = false
    }

    /// Asks Claude Code for the connections.
    public func refresh() async {
        isStale = true
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        // The user can choose another repo or add a server while Claude Code still answers; then once more.
        while isStale {
            isStale = false
            // A repo that is no longer linked.
            if let id = Self.repoId(of: scope), (try? sessions?.database.repo(id: id)) == nil { choose(.everywhere) }
            do {
                let process = try await start(in: place(of: scope))
                defer { process.stop() }
                let found = Self.sorted(try await process.connections())
                if !isStale { show(found) }
            } catch {
                if !isStale { problem = error.localizedDescription }
            }
        }
    }

    private func show(_ found: [Connection]) {
        all = found
        hasLoaded = true
        let names = Set(found.map(\.name))
        confirmations = Dictionary(uniqueKeysWithValues: added.intersection(names).map { ($0, .added) })
        problem = added.subtracting(names).min().map { name in
            scope == .everywhere ? localized("Claude Code heeft \(name) bewaard, maar noemt hem nog niet. Controleer het straks opnieuw.")
                : localized("Claude Code heeft \(name) bewaard, maar gebruikt hem in deze repo nog niet. Vertrouw de repo, dan doet hij mee.")
        }
        added = []
    }

    /// Nil for all projects.
    private func place(of scope: ServerScope) async -> ConnectionPlace? {
        guard case .repo(let id) = scope else { return nil }
        return await sessions?.connectionPlace(ofRepo: id)
    }

    /// By name; what needs you first.
    static func sorted(_ list: [Connection]) -> [Connection] {
        func rank(_ connection: Connection) -> Int {
            switch connection.status {
            case .needsLogin: 0
            case .failed: 1
            case .connected, .pending, .disabled: 2
            }
        }
        return list.sorted {
            rank($0) != rank($1) ? rank($0) < rank($1)
                : $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
        }
    }

    // MARK: Logging in

    /// *Inloggen*: opens the login page in the browser and waits until Claude Code is connected. `sessionId`: the
    /// agent that asked, whose repo may have the connection.
    public func logIn(_ name: String, sessionId: Int64? = nil) {
        guard logins[name]?.isBusy != true else { return }
        logins[name] = .starting
        confirmations[name] = nil
        tasks[name] = Task { [weak self] in
            do {
                try await self?.runLogin(name, sessionId: sessionId)
                self?.logins[name] = nil
            } catch is CancellationError {
                self?.logins[name] = nil
            } catch {
                self?.logins[name] = Task.isCancelled ? nil : .failed(error.localizedDescription)
            }
            self?.tasks[name] = nil
        }
    }

    /// *Annuleren*.
    public func cancelLogin(_ name: String) {
        tasks[name]?.cancel()
        if logins[name]?.isBusy != true { logins[name] = nil }
    }

    /// *Opnieuw openen*: the login page, closed by accident.
    public func reopenLogin(_ name: String) {
        if case .inBrowser(let url) = logins[name] { openURL?(url) }
    }

    /// Stops the logins that run, when Kestrel quits.
    public func shutdown() {
        for task in tasks.values { task.cancel() }
    }

    private func runLogin(_ name: String, sessionId: Int64?) async throws {
        let place = if let sessionId { await sessions?.connectionPlace(of: sessionId) } else { await place(of: scope) }
        let process = try await start(in: place)
        defer { process.stop() }
        guard let connection = try await process.connections().first(where: { $0.name == name }) else {
            throw ConnectionError(message: localized("Claude Code kent de koppeling \(Connection.displayName(name)) niet meer."))
        }
        var confirmation = Confirmation.withoutBrowser
        // Without the browser when it is not needed: a connector the claude.ai account already allows only has to
        // connect once in Claude Code.
        if connection.status != .connected, !(await Self.reconnects(name, in: process)) {
            let answer = try await process.request(["subtype": "mcp_authenticate", "serverName": .string(name)])
            if let text = answer["authUrl"]?.string {
                guard let url = Self.loginPage(text) else {
                    throw ConnectionError(message: localized("De loginpagina van deze koppeling is geen webadres; Kestrel opent hem niet."))
                }
                confirmation = .loggedIn
                logins[name] = .inBrowser(url)
                openURL?(url)
            }
            // The CLI gets the answer of the browser itself; for a claude.ai connector it has to connect again to
            // see that the account allows it now.
            try await waitUntilConnected(name, in: process, byReconnecting: answer["callbackExpected"]?.bool != true)
        }
        if let index = all.firstIndex(where: { $0.name == name }),
           let now = try? await process.connections().first(where: { $0.name == name }) {
            // It keeps its place until the next `refresh`: a row that jumps away looks as if nothing happened.
            all[index] = now
        }
        confirmations[name] = confirmation
        await sessions?.connectionReady(name)
    }

    private func waitUntilConnected(_ name: String, in process: ConnectionProcess, byReconnecting: Bool) async throws {
        let deadline = ContinuousClock.now + configuration.loginTimeout
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: configuration.pollInterval)
            if byReconnecting {
                if await Self.reconnects(name, in: process) { return }
            } else if try await process.connections().contains(where: { $0.name == name && $0.status == .connected }) {
                return
            }
        }
        throw ConnectionError(message: localized("Er is niet op tijd ingelogd."))
    }

    private static func reconnects(_ name: String, in process: ConnectionProcess) async -> Bool {
        (try? await process.request(["subtype": "mcp_reconnect", "serverName": .string(name)])) != nil
    }

    /// The address comes from the server: only a web page goes to the browser, not a file or another app's scheme.
    nonisolated static func loginPage(_ text: String) -> URL? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), let host = url.host?.lowercased() else { return nil }
        let isLocal = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        return scheme == "https" || (scheme == "http" && isLocal) ? url : nil
    }

    /// *Uitloggen*: Claude Code forgets the login. Agents that run keep what they have until their process stops.
    public func logOut(_ name: String) async {
        do {
            let process = try await start(in: place(of: scope))
            defer { process.stop() }
            try await process.request(["subtype": "mcp_clear_auth", "serverName": .string(name)])
            all = Self.sorted(try await process.connections())
            confirmations[name] = nil
            problem = nil
        } catch {
            problem = error.localizedDescription
        }
    }

    // MARK: Adding and removing

    /// *Toevoegen*: Claude Code itself keeps the server, as with `claude mcp add` in a terminal. Returns when it does; the
    /// list and the agents that run follow within seconds, the other agents have it when they start.
    public func add(_ draft: ServerDraft, for scope: ServerScope) async throws {
        guard let config = draft.config else { throw ConnectionError(message: localized("De gegevens van de server kloppen nog niet.")) }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        // The user may just have installed the program, or given their shell the key.
        await sessions?.shell.read().value
        // Over stdin: other programs on this Mac can see the arguments of a process, and the server can have a key.
        try await tell(["mcp", "add-json", "--scope", Self.name(of: scope), name, "-"], input: config.compactText, in: scope) { answer in
            answer.contains("already exists") ? localized("Er is al een server \(name). Kies een andere naam, of verwijder die eerst.") : nil
        }
        // A server for one repo is only in the list of that repo.
        if case .repo = scope { choose(scope) }
        added.insert(name)
        Task { await refresh() }
        Task { await sessions?.serverAdded(name, repoId: Self.repoId(of: scope)) }
    }

    /// *Verwijderen…*: Claude Code forgets the server, and its login. An agent that has it keeps it until its turn is over.
    public func remove(_ connection: Connection) async {
        guard connection.canRemove, let claudeScope = connection.scope else { return }
        let from = claudeScope == "user" ? .everywhere : scope
        do {
            try await tell(["mcp", "remove", "--scope", claudeScope, connection.name], in: from)
            sessions?.serverRemoved(connection.name, repoId: Self.repoId(of: from))
            all.removeAll { $0.name == connection.name }
            await refresh()
        } catch {
            problem = error.localizedDescription
        }
    }

    private static func name(of scope: ServerScope) -> String { scope == .everywhere ? "user" : "local" }

    private static func repoId(of scope: ServerScope) -> Int64? {
        if case .repo(let id) = scope { return id }
        return nil
    }

    /// Runs one command of Claude Code; throws what it says when that fails. `reason`: a better text for an answer.
    private func tell(_ arguments: [String], input: String? = nil, in scope: ServerScope, reason: (String) -> String? = { _ in nil }) async throws {
        let claude = try findClaude()
        var cwd = folder
        if let id = Self.repoId(of: scope) {
            guard let repo = try sessions?.database.repo(id: id) else { throw ConnectionError(message: localized("Kestrel kent deze repo niet meer.")) }
            cwd = repo.url
        } else {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        let environment = (await sessions?.shell.current() ?? ProcessEnvironment.base()).merging(configuration.extraEnvironment) { $1 }
        let result = try await ProcessRunner().run(claude, arguments, cwd: cwd, environment: environment, input: input, timeout: .seconds(30))
        let answer = (result.stderr + "\n" + result.stdout).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
        // It can also end well and still say that it could not write its settings.
        guard !result.succeeded || answer?.contains(/not (have been )?saved/) == true else { return }
        throw ConnectionError(message: answer.flatMap(reason)
            ?? answer.map { localized("Dat lukte niet. Claude Code meldt: \($0)") } ?? localized("Claude Code gaf geen antwoord."))
    }

    private func findClaude() throws -> URL {
        guard let claude = claude() else {
            throw ConnectionError(message: localized("Claude Code is niet gevonden. Installeer het met Homebrew of stel het pad in bij Instellingen."))
        }
        return claude
    }

    /// `place`: nil for the user's own connections.
    private func start(in place: ConnectionPlace?) async throws -> ConnectionProcess {
        let claude = try findClaude()
        if place == nil { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let process = ConnectionProcess(
            claude: claude, place: place ?? ConnectionPlace(folder: folder, trusted: true, localSettings: true), shell: await sessions?.shell.current() ?? ProcessEnvironment.base(),
            environment: configuration.extraEnvironment, leftoverGrace: configuration.leftoverGrace)
        do {
            try await process.start()
        } catch {
            process.stop()
            throw error
        }
        return process
    }
}
