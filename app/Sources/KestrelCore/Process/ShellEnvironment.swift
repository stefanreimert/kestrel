import Darwin
import Foundation
import Observation

/// The environment every session and its MCP servers start with: the one of the user's shell, so what works in a
/// terminal works in Kestrel (Besluiten, *Omgeving van sessies*). The values stay in memory: they can hold keys, so they
/// go in no log and no database.
@MainActor @Observable
public final class ShellEnvironment {
    public enum State: Equatable, Sendable {
        /// Not asked for: the small set of `ProcessEnvironment`.
        case unread
        case reading
        case read
        /// The shell gave no usable answer in time: what an earlier reading gave, else the small set.
        case failed
    }

    public private(set) var state = State.unread
    /// What a process starts with.
    public private(set) var variables: [String: String]

    @ObservationIgnored private let small: [String: String]
    @ObservationIgnored private let shell: LoginShell?
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var hasAnswered = false

    /// `shell`: whose environment it is; nil for a user whose shell is not there.
    public init(shell: LoginShell? = .ofUser(), small: [String: String] = ProcessEnvironment.base()) {
        self.shell = shell
        self.small = small
        variables = small
    }

    /// Kestrel does not know yet what a session should start with.
    var isFirstReading: Bool { state == .reading && !hasAnswered }

    /// What a process starts with, after the first reading.
    func current() async -> [String: String] {
        if isFirstReading { await read().value }
        return variables
    }

    /// Asks the shell again, e.g. after the user changed it; a second call waits for the one that runs.
    @discardableResult
    public func read() -> Task<Void, Never> {
        if let reading { return reading }
        state = .reading
        let task = Task {
            let found = await shell?.environment()
            if let found { variables = Self.merged(found, into: small) }
            hasAnswered = true
            state = found == nil ? .failed : .read
            reading = nil
        }
        reading = task
        return task
    }

    /// What a session gets of the shell's variables: all but what belongs to that one shell, or to Claude itself.
    nonisolated static func merged(_ found: [String: String], into small: [String: String]) -> [String: String] {
        var result = small
        for (key, value) in found where !isLeftOut(key) { result[key] = value }
        // The user's folders first, as in the terminal; Kestrel's own after them, for what the shell does not name.
        var seen: Set<String> = []
        result["PATH"] = [found["PATH"], small["PATH"]].compactMap { $0 }
            .flatMap { $0.split(separator: ":").map(String.init) }
            .filter { seen.insert($0).inserted }.joined(separator: ":")
        return result
    }

    /// `ANTHROPIC_*` and `CLAUDE*` would change the account or the settings of Claude Code: the subscription counts.
    private nonisolated static func isLeftOut(_ key: String) -> Bool {
        ["PWD", "OLDPWD", "SHLVL", "_", "TERM"].contains(key) || ProcessEnvironment.isClaudes(key)
    }
}

/// Reads what the user's login shell exports, with a fixed command.
public struct LoginShell: Sendable {
    public var executable: URL
    public var timeout: Duration

    public init(executable: URL, timeout: Duration = .seconds(10)) {
        self.executable = executable
        self.timeout = timeout
    }

    /// The shell macOS opens a terminal with; nil when it cannot be started.
    public static func ofUser(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> LoginShell? {
        let own = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) }
        let path = [environment["SHELL"], own].compactMap { $0 }.first {
            $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0)
        }
        return path.map { LoginShell(executable: URL(fileURLWithPath: $0)) }
    }

    private static let marker = "KESTREL-ENVIRONMENT-5f0c2a"
    /// Marked, because a shell's own files can print anything. `env -0` keeps a value with a newline in one piece; an
    /// older macOS does not know it (NOTES, "Login en omgeving").
    static let command = "/usr/bin/printf '%s' \(marker); /usr/bin/env -0 || /usr/bin/env; /usr/bin/printf '%s' \(marker)"

    /// As a new terminal window would have it; nil when the shell does not answer.
    func environment() async -> [String: String]? {
        var environment = ProcessEnvironment.base()
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["SHELL"] = executable.path
        environment["TERM"] = "dumb"
        // What does not stop on SIGINT gets the last second.
        let result = try? await ProcessRunner().run(
            executable, ["-l", "-i", "-c", Self.command], cwd: FileManager.default.homeDirectoryForCurrentUser,
            environment: environment, timeout: max(.zero, timeout - .seconds(1)), grace: .seconds(1))
        guard let result, !result.timedOut else { return nil }
        return Self.parse(result.stdout)
    }

    /// The variables between the markers; nil when they are not there.
    static func parse(_ output: String) -> [String: String]? {
        let parts = output.components(separatedBy: marker)
        guard parts.count >= 3 else { return nil }
        let text = parts[parts.count - 2]
        var variables: [String: String] = [:]
        if text.contains("\0") {
            for entry in text.split(separator: "\0") {
                guard let sign = entry.firstIndex(of: "="), sign != entry.startIndex else { continue }
                variables[String(entry[..<sign])] = String(entry[entry.index(after: sign)...])
            }
        } else {
            // One per line: a line without a name goes on with the value before it.
            var last: String?
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                if let match = line.wholeMatch(of: /([A-Za-z_][A-Za-z0-9_]*)=(.*)/) {
                    last = String(match.1)
                    variables[String(match.1)] = String(match.2)
                } else if let last {
                    variables[last]? += "\n" + line
                }
            }
            if let last { variables[last] = variables[last].map { $0.hasSuffix("\n") ? String($0.dropLast()) : $0 } }
        }
        return variables["PATH"] == nil ? nil : variables
    }
}
