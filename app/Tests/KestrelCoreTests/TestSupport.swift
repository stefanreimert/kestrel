import Foundation
@testable import KestrelCore

/// A temporary directory that is removed when the value is deinitialized.
final class TempDir: @unchecked Sendable {
    let url: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("kestrel-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        // Resolve /var → /private/var so paths match what git reports. (Foundation's
        // resolvingSymlinksInPath does the opposite and strips /private.)
        let real = realpath(base.path, nil)!
        url = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        free(real)
    }

    deinit {
        try? FileManager.default.removeItem(at: url)
    }

    func file(_ relative: String, _ contents: String) throws {
        let target = url.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try contents.write(to: target, atomically: true, encoding: .utf8)
    }
}

enum TestTools {
    /// How long a test waits for something that takes a moment on a normal Mac. All tests run at once and the
    /// session tests share the main actor, so on a slow CI runner it can take many times as long: up to a whole run, which
    /// took 71 seconds there in December 2026. A test that passes does not wait this long; only one that is really stuck
    /// fails later.
    static let patience: Duration = .seconds(180)

    static let git = ToolLocator.standard.locate("git")!

    static var gitService: GitService { GitService(git: git) }

    /// Runs git and fails loudly; for building test repositories.
    @discardableResult
    static func git(_ args: [String], in dir: URL) async throws -> String {
        let result = try await ProcessRunner().run(
            git, ["-C", dir.path] + args, environment: GitService.environment())
        guard result.exitCode == 0 else {
            throw TestError("git \(args.joined(separator: " ")) failed: \(result.stderr)")
        }
        return result.stdout
    }

    /// Creates `origin` (bare) and a clone `checkout` with one commit on `main`.
    static func makeRepoWithRemote(in dir: TempDir, files: [String: String] = ["README.md": "# demo\n"]) async throws -> (checkout: URL, origin: URL) {
        let origin = dir.url.appendingPathComponent("origin.git", isDirectory: true)
        let seed = dir.url.appendingPathComponent("seed", isDirectory: true)
        let checkout = dir.url.appendingPathComponent("checkout", isDirectory: true)
        try FileManager.default.createDirectory(at: seed, withIntermediateDirectories: true)
        try await git(["init", "-q", "--bare", "-b", "main", origin.path], in: dir.url)
        try await git(["init", "-q", "-b", "main"], in: seed)
        for (path, contents) in files {
            let target = seed.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: target, atomically: true, encoding: .utf8)
        }
        try await git(["add", "-A"], in: seed)
        try await git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid", "commit", "-q", "-m", "init"], in: seed)
        try await git(["remote", "add", "origin", origin.path], in: seed)
        try await git(["push", "-q", "origin", "main"], in: seed)
        try await git(["clone", "-q", origin.path, checkout.path], in: dir.url)
        return (checkout, origin)
    }
}

struct TestError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// Recorded CLI output in `app/Tests/Fixtures/`.
enum Fixtures {
    static let directory = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures", isDirectory: true)

    static let fakeClaude = directory.appendingPathComponent("fake-claude")

    static func cli(_ name: String) -> URL {
        directory.appendingPathComponent("cli/\(name)")
    }

    static func lines(_ name: String) throws -> [String] {
        try String(contentsOf: cli(name), encoding: .utf8).split(separator: "\n").map(String.init)
    }

    static var allStreamFixtures: [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("cli").path)) ?? []
        return names.filter {
            $0.hasSuffix(".jsonl") && !$0.hasSuffix(".bridge.jsonl") && !$0.hasSuffix(".stdin.jsonl") && !$0.hasPrefix("transcript-")
        }.sorted()
    }
}
