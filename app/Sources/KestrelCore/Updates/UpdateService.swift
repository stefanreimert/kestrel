import Foundation

public struct UpdateError: Error, LocalizedError, CustomStringConvertible, Sendable {
    public var message: String
    /// The last lines of the build log, when a build failed.
    public var logTail: [String]

    public init(_ message: String, logTail: [String] = []) {
        self.message = message
        self.logTail = logTail
    }

    public var description: String { message }
    public var errorDescription: String? { message }
}

/// The running app as installed: version, commit and where it was built from.
public struct InstalledApp: Equatable, Sendable {
    public var version: AppVersion
    /// Short commit hash from `KestrelCommit` in Info.plist.
    public var commit: String?
    public var builtAt: Date?
    public var appURL: URL
    public var bundleIdentifier: String?
    /// The checkout it was built from (`KestrelSource` in Info.plist).
    public var sourcePath: String?

    public init(
        version: AppVersion, commit: String?, builtAt: Date?, appURL: URL, bundleIdentifier: String?, sourcePath: String?
    ) {
        self.version = version
        self.commit = commit
        self.builtAt = builtAt
        self.appURL = appURL
        self.bundleIdentifier = bundleIdentifier
        self.sourcePath = sourcePath
    }

    /// Nil for a bare binary (`swift run`): there is no bundle to replace.
    public init?(bundle: Bundle) {
        guard bundle.bundleURL.pathExtension == "app" else { return nil }
        self.init(appURL: bundle.bundleURL)
    }

    /// Reads a `.app` bundle on disk; nil when it has no readable Kestrel version.
    public init?(appURL: URL) {
        let plist = appURL.appendingPathComponent("Contents/Info.plist")
        guard let data = try? Data(contentsOf: plist),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let version = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)
        else { return nil }
        let commit = (info["KestrelCommit"] as? String).flatMap { $0.isEmpty || $0 == "unknown" ? nil : $0 }
        let source = (info["KestrelSource"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let built = (try? plist.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        self.init(
            version: version, commit: commit, builtAt: built, appURL: appURL,
            bundleIdentifier: info["CFBundleIdentifier"] as? String, sourcePath: source)
    }
}

/// A newer version in the source repository.
public struct AvailableUpdate: Equatable, Sendable {
    public var version: AppVersion
    public var channel: UpdateChannel
    /// What it is called: the tag (`v0.4.0`) or the branch (`main`).
    public var ref: String
    /// The full commit hash that gets built.
    public var commit: String
    /// Commits since the installed build, when that commit is known in the source.
    public var commitCount: Int?
    /// CHANGELOG sections the installed version does not have yet, newest first.
    public var changes: [ChangelogSection]
    public var webURL: URL?

    public init(
        version: AppVersion, channel: UpdateChannel, ref: String, commit: String, commitCount: Int?,
        changes: [ChangelogSection], webURL: URL?
    ) {
        self.version = version
        self.channel = channel
        self.ref = ref
        self.commit = commit
        self.commitCount = commitCount
        self.changes = changes
        self.webURL = webURL
    }

    public var shortCommit: String { String(commit.prefix(7)) }

    /// "tag v0.4.0 · 6 commits" or "main 1a2b3c4 · 2 commits".
    public var label: String {
        var text = channel == .releases ? "tag \(ref)" : "\(ref) \(shortCommit)"
        if let commitCount { text += " · " + (commitCount == 1 ? localized("1 commit") : localized("\(commitCount) commits")) }
        return text
    }
}

/// The outcome of one check.
public struct UpdateCheck: Equatable, Sendable {
    public var checkedAt: Date
    public var available: AvailableUpdate?
    /// The fetch failed (offline, no access); the check then used what was fetched before.
    public var fetchError: String?

    public init(checkedAt: Date, available: AvailableUpdate?, fetchError: String?) {
        self.checkedAt = checkedAt
        self.available = available
        self.fetchError = fetchError
    }
}

/// A saved earlier version in the `previous` folder.
public struct PreviousApp: Equatable, Sendable, Identifiable {
    public var app: InstalledApp
    public var savedAt: Date?
    public var id: String { app.appURL.path }
}

/// Checks the source repository for a newer Kestrel and builds it (SPEC, "Hoe de app zichzelf bijwerkt").
public struct UpdateService: Sendable {
    public let git: GitService
    public var runner = ProcessRunner()
    public var buildTimeout: Duration = .seconds(30 * 60)

    public init(git: GitService) {
        self.git = git
    }

    // MARK: Checking

    /// Fetches tags and `main`, then looks for a version newer than `installed` on `channel`. A failed fetch does
    /// not fail the check: it uses what was fetched before and reports the error.
    public func check(
        source: URL, channel: UpdateChannel, installed: InstalledApp, fetch: Bool = true, now: Date = Date()
    ) async throws -> UpdateCheck {
        _ = try await git.repoRoot(of: source)
        var fetchError: String?
        if fetch {
            do {
                try await git.fetchTags(source)
            } catch {
                fetchError = (error as? GitError)?.message ?? error.localizedDescription
            }
        }
        let available: AvailableUpdate? = switch channel {
        case .releases: try await latestRelease(source: source, installed: installed)
        case .latest: try await latestMain(source: source, installed: installed)
        }
        return UpdateCheck(checkedAt: now, available: available, fetchError: fetchError)
    }

    func latestRelease(source: URL, installed: InstalledApp) async throws -> AvailableUpdate? {
        let tagged = try await git.tags(matching: "v*", in: source).compactMap { tag in AppVersion(tag).map { ($0, tag) } }
        guard let (version, tag) = tagged.max(by: { $0.0 < $1.0 }), version > installed.version,
              let commit = try await git.commit(tag, in: source)
        else { return nil }
        let sections = try await git.show("CHANGELOG.md", at: commit, in: source).map(Changelog.parse) ?? []
        return AvailableUpdate(
            version: version, channel: .releases, ref: tag, commit: commit,
            commitCount: try await commitsSinceInstalled(installed, to: commit, in: source),
            changes: Changelog.changes(in: sections, after: installed.version, upTo: version, includeUnreleased: false),
            webURL: try await webURL(source, path: "releases/tag/\(tag)"))
    }

    func latestMain(source: URL, installed: InstalledApp) async throws -> AvailableUpdate? {
        let branch = "main"
        let ref = try await git.refExists("origin/\(branch)", in: source) ? "origin/\(branch)" : branch
        guard let commit = try await git.commit(ref, in: source) else { return nil }
        let version = try await git.show("VERSION", at: commit, in: source).flatMap(AppVersion.init) ?? installed.version
        if let short = installed.commit, let installedCommit = try await git.commit(short, in: source) {
            // Nothing on main that the installed build does not have (it may even be ahead, built from a branch).
            if try await git.isAncestor(commit, of: installedCommit, in: source) { return nil }
        } else if version <= installed.version {
            // The installed commit is unknown here: only offer main when it says it is newer.
            return nil
        }
        let sections = try await git.show("CHANGELOG.md", at: commit, in: source).map(Changelog.parse) ?? []
        return AvailableUpdate(
            version: version, channel: .latest, ref: branch, commit: commit,
            commitCount: try await commitsSinceInstalled(installed, to: commit, in: source),
            changes: Changelog.changes(in: sections, after: installed.version, upTo: nil, includeUnreleased: true),
            webURL: try await webURL(source, path: "commits/\(branch)"))
    }

    private func commitsSinceInstalled(_ installed: InstalledApp, to commit: String, in source: URL) async throws -> Int? {
        guard let short = installed.commit, let from = try await git.commit(short, in: source) else { return nil }
        return try await git.commitCount(from: from, to: commit, in: source)
    }

    /// The GitHub page of `source`'s origin, for the links in *Over Kestrel*; nil when origin isn't on GitHub.
    public func repositoryURL(_ source: URL) async -> URL? {
        guard let remote = try? await git.remoteURL(source) else { return nil }
        return Self.githubURL(remote: remote)
    }

    private func webURL(_ source: URL, path: String) async throws -> URL? {
        guard let remote = try await git.remoteURL(source), let base = Self.githubURL(remote: remote) else { return nil }
        return URL(string: base.absoluteString + "/" + path)
    }

    /// `https://github.com/owner/repo` for the usual GitHub remote forms; nil for anything else.
    public static func githubURL(remote: String) -> URL? {
        var path: Substring
        if remote.hasPrefix("git@github.com:") {
            path = remote.dropFirst("git@github.com:".count)
        } else if let url = URL(string: remote), url.host == "github.com" || url.host == "www.github.com" {
            path = Substring(url.path.drop(while: { $0 == "/" }))
        } else {
            return nil
        }
        if path.hasSuffix(".git") { path = path.dropLast(4) }
        if path.hasSuffix("/") { path = path.dropLast() }
        let parts = path.split(separator: "/")
        guard parts.count == 2 else { return nil }
        return URL(string: "https://github.com/\(parts[0])/\(parts[1])")
    }

    // MARK: Building

    /// Builds `update` next to the running app, in a clone of the source with its own `.build` (so later updates
    /// build incrementally). The user's checkout and its branches are not touched. Produces
    /// `<output>/Kestrel.app`; a failure leaves the running app as it is and throws with the end of the log.
    public func build(
        _ update: AvailableUpdate, source: URL, buildDirectory: URL, output: URL, bundleIdentifier: String?,
        log: URL, onLine: (@Sendable (String) -> Void)? = nil
    ) async throws -> InstalledApp {
        let fm = FileManager.default
        try fm.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
        let writer = try LineLog(url: log)
        defer { writer.close() }
        let record: @Sendable (String) -> Void = { line in
            writer.append(line)
            onLine?(line)
        }

        record("→ " + localized("Bron \(source.path), versie \(update.version.description) (\(update.shortCommit))"))
        try await prepareClone(source: source, at: buildDirectory, commit: update.commit, record: record)

        let script = buildDirectory.appendingPathComponent("scripts/bundle.sh")
        guard fm.fileExists(atPath: script.path) else {
            throw UpdateError(localized("Deze versie heeft geen scripts/bundle.sh."), logTail: writer.tail)
        }
        try? fm.removeItem(at: output)
        try fm.createDirectory(at: output, withIntermediateDirectories: true)

        var environment = ProcessEnvironment.base()
        environment["KESTREL_SOURCE"] = source.path
        if let bundleIdentifier { environment["KESTREL_BUNDLE_ID"] = bundleIdentifier }
        let result = try await runner.run(
            URL(fileURLWithPath: "/bin/bash"), [script.path, "release", output.path],
            cwd: buildDirectory, environment: environment, timeout: buildTimeout,
            onLine: { _, line in record(line) })
        guard result.succeeded else {
            let reason = result.timedOut ? localized("Het bouwen duurde te lang en is gestopt.") : localized("Het bouwen is mislukt.")
            record("✗ \(reason)")
            throw UpdateError(reason, logTail: writer.tail)
        }
        let app = output.appendingPathComponent("Kestrel.app")
        guard let built = InstalledApp(appURL: app) else {
            throw UpdateError(localized("Het bouwen gaf geen bruikbare Kestrel.app."), logTail: writer.tail)
        }
        record("✓ " + localized("Kestrel \(built.version.description) gebouwd: \(app.path)"))
        return built
    }

    /// A clone of `source` at `commit`, created once and then reused.
    private func prepareClone(source: URL, at dir: URL, commit: String, record: @Sendable (String) -> Void) async throws {
        let fm = FileManager.default
        let isClone = fm.fileExists(atPath: dir.appendingPathComponent(".git").path)
        if !isClone {
            try? fm.removeItem(at: dir)
            try fm.createDirectory(at: dir.deletingLastPathComponent(), withIntermediateDirectories: true)
            record("→ " + localized("Kloon maken in \(dir.path)"))
            try await git.checked(["clone", "--quiet", "--no-checkout", source.path, dir.path], in: dir.deletingLastPathComponent(), timeout: .seconds(300))
        } else {
            try await git.checked(["remote", "set-url", "origin", source.path], in: dir)
        }
        // The source's own branches, its remote-tracking branches (origin/main) and its tags.
        try await git.checked([
            "fetch", "--quiet", "--force", "--tags", "origin",
            "+refs/heads/*:refs/remotes/origin/*", "+refs/remotes/origin/*:refs/remotes/upstream/*",
        ], in: dir, timeout: .seconds(300))
        try await git.checked(["checkout", "--quiet", "--force", "--detach", commit], in: dir)
        // Leftovers from an earlier build, but not ignored files: `.build` stays for an incremental build.
        try await git.checked(["clean", "-ffdq"], in: dir)
    }

    // MARK: Previous versions

    /// Where the version being replaced is kept; the same place `scripts/install.sh` uses.
    public static func previousDirectory(for appURL: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL {
        let parent = appURL.deletingLastPathComponent().standardizedFileURL.path
        if parent == "/Applications" {
            return home.appendingPathComponent("Library/Application Support/Kestrel/previous", isDirectory: true)
        }
        return URL(fileURLWithPath: parent, isDirectory: true).appendingPathComponent("previous", isDirectory: true)
    }

    /// The saved versions in `directory`, most recently saved first.
    public static func previousApps(in directory: URL) -> [PreviousApp] {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: directory.path) else { return [] }
        return names.filter { $0.hasSuffix(".app") }.compactMap { name -> PreviousApp? in
            let url = directory.appendingPathComponent(name, isDirectory: true)
            guard let app = InstalledApp(appURL: url) else { return nil }
            let saved = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            return PreviousApp(app: app, savedAt: saved)
        }
        .sorted { ($0.savedAt ?? .distantPast) > ($1.savedAt ?? .distantPast) }
    }
}

/// Appends lines to a log file and keeps the last ones in memory.
final class LineLog: @unchecked Sendable {
    private let lock = NSLock()
    private let handle: FileHandle
    private var lines: [String] = []
    private let keep = 40

    init(url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
    }

    func append(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        handle.write(Data((line + "\n").utf8))
        lines.append(line)
        if lines.count > keep { lines.removeFirst(lines.count - keep) }
    }

    var tail: [String] {
        lock.lock()
        defer { lock.unlock() }
        return lines
    }

    func close() {
        lock.lock()
        defer { lock.unlock() }
        try? handle.close()
    }
}
