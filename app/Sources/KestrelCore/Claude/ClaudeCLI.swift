import Foundation

/// A Claude Code version like `2.1.311`.
public struct ClaudeVersion: Sendable, Comparable, CustomStringConvertible {
    public var parts: [Int]

    /// The lowest version Kestrel was tested with (NOTES.md).
    public static let lowestTested = ClaudeVersion("2.1.311")!

    public init?(_ text: String) {
        guard let token = text.split(whereSeparator: { $0 == " " || $0 == "\n" }).first(where: { $0.first?.isNumber == true }) else {
            return nil
        }
        let numbers = token.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) }
        guard numbers.count >= 2, numbers.allSatisfy({ $0 != nil }) else { return nil }
        parts = numbers.compactMap { $0 }
    }

    public var description: String { parts.map(String.init).joined(separator: ".") }

    public static func < (a: ClaudeVersion, b: ClaudeVersion) -> Bool {
        for i in 0..<max(a.parts.count, b.parts.count) {
            let x = i < a.parts.count ? a.parts[i] : 0
            let y = i < b.parts.count ? b.parts[i] : 0
            if x != y { return x < y }
        }
        return false
    }

    public static func == (a: ClaudeVersion, b: ClaudeVersion) -> Bool { !(a < b) && !(b < a) }
}

/// What `claude auth status` reports. E-mail and organisation are deliberately not kept.
public struct ClaudeAuthStatus: Sendable, Equatable {
    public var loggedIn: Bool
    public var authMethod: String?
    public var subscriptionType: String?

    public init(loggedIn: Bool, authMethod: String? = nil, subscriptionType: String? = nil) {
        self.loggedIn = loggedIn
        self.authMethod = authMethod
        self.subscriptionType = subscriptionType
    }

    public static func parse(_ text: String) -> ClaudeAuthStatus? {
        guard let json = JSONValue.parse(text), let loggedIn = json["loggedIn"]?.bool else { return nil }
        return ClaudeAuthStatus(loggedIn: loggedIn, authMethod: json["authMethod"]?.string,
                                subscriptionType: json["subscriptionType"]?.string)
    }

    /// "Pro", "Max", … for display.
    public var subscriptionName: String? {
        subscriptionType.map { $0.prefix(1).uppercased() + $0.dropFirst() }
    }
}

/// Finding and checking the user's `claude`.
public struct ClaudeCLI: Sendable {
    public var executable: URL
    public var runner = ProcessRunner()

    public init(executable: URL) {
        self.executable = executable
    }

    /// The configured path when set, else Homebrew's.
    public static func locate(override: String?) -> URL? {
        ToolLocator.standard.locate("claude", override: override)
    }

    public func version() async throws -> ClaudeVersion? {
        let result = try await runner.run(executable, ["--version"], environment: ProcessEnvironment.base(), timeout: .seconds(30))
        return ClaudeVersion(result.stdout)
    }

    public func authStatus() async throws -> ClaudeAuthStatus? {
        let result = try await runner.run(executable, ["auth", "status"], environment: ProcessEnvironment.base(), timeout: .seconds(30))
        return ClaudeAuthStatus.parse(result.stdout)
    }

    public struct TestRun: Sendable, Equatable {
        public var succeeded: Bool
        public var model: String?
        public var duration: TimeInterval
        public var message: String

        public init(succeeded: Bool, model: String?, duration: TimeInterval, message: String) {
            self.succeeded = succeeded
            self.model = model
            self.duration = duration
            self.message = message
        }
    }

    /// A short prompt with haiku in an empty temporary folder, to show that sessions work.
    public func testSession() async throws -> TestRun {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kestrel-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let start = Date()
        let args = ["-p", "--output-format", "stream-json", "--verbose", "--model", "haiku",
                    "--setting-sources", "user", "--strict-mcp-config", localized("Antwoord alleen met: ok")]
        let result = try await runner.run(executable, args, cwd: folder, environment: ProcessEnvironment.base(), timeout: .seconds(90))
        var model: String?
        var outcome: ResultInfo?
        for line in result.stdout.split(separator: "\n") {
            switch StreamEvent.decode(String(line)).event {
            case .systemInit(let info): model = info.model
            case .result(let info): outcome = info
            default: break
            }
        }
        let duration = Date().timeIntervalSince(start)
        if let outcome, !outcome.isError {
            return TestRun(succeeded: true, model: model, duration: duration, message: outcome.resultText ?? "")
        }
        let reason = outcome?.resultText ?? result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return TestRun(succeeded: false, model: model, duration: duration,
                       message: reason.isEmpty ? localized("Geen antwoord (exit \(result.exitCode)).") : reason)
    }
}
