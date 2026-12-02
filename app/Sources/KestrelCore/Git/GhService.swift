import Foundation

/// A repository as `gh repo list` reports it.
public struct GitHubRepo: Codable, Hashable, Sendable, Identifiable {
    public var nameWithOwner: String
    public var description: String?
    public var isPrivate: Bool
    public var updatedAt: Date?

    public var id: String { nameWithOwner }
    public var name: String { nameWithOwner.split(separator: "/").last.map(String.init) ?? nameWithOwner }
}

public struct GhError: Error, LocalizedError, CustomStringConvertible, Sendable {
    public var message: String
    public var description: String { message }
    public var errorDescription: String? { message }
}

/// Thin wrapper around the GitHub CLI.
public struct GhService: Sendable {
    public let gh: URL
    public var runner = ProcessRunner()

    public init(gh: URL) {
        self.gh = gh
    }

    static func environment() -> [String: String] {
        var env = GitService.environment()
        env["GH_PROMPT_DISABLED"] = "1"
        env["GH_NO_UPDATE_NOTIFIER"] = "1"
        env["NO_COLOR"] = "1"
        return env
    }

    public func isLoggedIn() async -> Bool {
        let result = try? await runner.run(gh, ["auth", "status", "--hostname", "github.com"], environment: Self.environment(), timeout: .seconds(30))
        return result?.succeeded ?? false
    }

    /// Repositories of the logged-in user, most recently updated first.
    public func listRepos(limit: Int = 200) async throws -> [GitHubRepo] {
        let result = try await runner.run(
            gh, ["repo", "list", "--limit", String(limit), "--json", "nameWithOwner,description,isPrivate,updatedAt"],
            environment: Self.environment(), timeout: .seconds(60))
        guard result.succeeded else {
            throw GhError(message: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return try Self.decodeRepos(Data(result.stdout.utf8))
    }

    /// Clones `nameWithOwner` into `destination` (which must not exist yet).
    public func clone(_ nameWithOwner: String, to destination: URL) async throws {
        let result = try await runner.run(
            gh, ["repo", "clone", nameWithOwner, destination.path],
            environment: Self.environment(), timeout: .seconds(900))
        guard result.succeeded else {
            throw GhError(message: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    static func decodeRepos(_ data: Data) throws -> [GitHubRepo] {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([GitHubRepo].self, from: data)
            .sorted { ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast) }
    }
}
