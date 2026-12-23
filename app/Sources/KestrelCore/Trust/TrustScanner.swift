import CryptoKit
import Foundation

/// What a repository brings along that Claude Code would load or run in a `-p` session.
public struct TrustReport: Sendable, Equatable {
    public struct Hook: Sendable, Equatable, Hashable {
        public var event: String
        public var matcher: String?
        /// The command, URL or hook type.
        public var action: String
        public var source: String
    }

    public struct Helper: Sendable, Equatable, Hashable {
        public var key: String
        public var command: String
        public var source: String
    }

    public struct MCPServer: Sendable, Equatable, Hashable {
        public enum Kind: Sendable, Equatable, Hashable {
            case command(String)
            case url(String)
            case other
        }

        public var name: String
        public var kind: Kind
    }

    /// Instruction files such as `CLAUDE.md`, relative to the repo root.
    public var instructionFiles: [String] = []
    public var hooks: [Hook] = []
    /// Names only: values may be secrets.
    public var envKeys: [String] = []
    public var helpers: [Helper] = []
    public var allowRules: [String] = []
    public var mcpServers: [MCPServer] = []
    public var plugins: [String] = []
    public var agents: [String] = []
    public var skills: [String] = []
    public var commands: [String] = []
    /// Settings files that exist but could not be read as JSON.
    public var unreadableFiles: [String] = []
    /// Hash over the repo's own Claude files (not the user's local ones).
    public var fingerprint: String = ""

    /// True when sessions would run code from the repo: hooks, helpers, MCP servers, plugins or env vars.
    public var runsCode: Bool {
        !hooks.isEmpty || !helpers.isEmpty || !mcpServers.isEmpty || !plugins.isEmpty || !envKeys.isEmpty
    }

    public var isEmpty: Bool {
        instructionFiles.isEmpty && !runsCode && allowRules.isEmpty && agents.isEmpty && skills.isEmpty
            && commands.isEmpty && unreadableFiles.isEmpty
    }

    /// Short summary, e.g. "2 hooks · 1 MCP-server".
    public var summary: String {
        var parts: [String] = []
        if !hooks.isEmpty { parts.append(hooks.count == 1 ? localized("1 hook") : localized("\(hooks.count) hooks")) }
        if !mcpServers.isEmpty {
            parts.append(mcpServers.count == 1 ? localized("1 MCP-server") : localized("\(mcpServers.count) MCP-servers"))
        }
        if !helpers.isEmpty { parts.append(helpers.count == 1 ? localized("1 hulpcommando") : localized("\(helpers.count) hulpcommando's")) }
        if !plugins.isEmpty { parts.append(plugins.count == 1 ? localized("1 plugin") : localized("\(plugins.count) plugins")) }
        if !envKeys.isEmpty {
            parts.append(envKeys.count == 1 ? localized("1 omgevingsvariabele") : localized("\(envKeys.count) omgevingsvariabelen"))
        }
        if parts.isEmpty { return instructionFiles.isEmpty ? localized("Brengt niets mee") : localized("Alleen instructies") }
        return parts.joined(separator: " · ")
    }
}

public enum TrustState: Sendable, Equatable {
    case trusted
    case notTrusted
    /// The repo is trusted, but the user never approved this version of what it brings along.
    case changedSinceTrust
}

/// Reads a checkout's Claude configuration without running anything.
public struct TrustScanner: Sendable {
    public init() {}

    static var settingsFiles: [(path: String, label: String)] {
        [
            (".claude/settings.json", ".claude/settings.json"),
            (".claude/settings.local.json", localized(".claude/settings.local.json (lokaal)")),
        ]
    }
    static let helperKeys = ["apiKeyHelper", "awsAuthRefresh", "awsCredentialExport", "gcpAuthRefresh", "otelHeadersHelper"]
    static let maxHashedFileSize = 5 * 1024 * 1024
    static let maxFingerprintFiles = 2000

    public func scan(_ root: URL) -> TrustReport {
        var report = TrustReport()
        // First: when a file changes while this reads, the report never carries the fingerprint of something it does
        // not show, so approving it is refused.
        report.fingerprint = fingerprint(root)
        let fm = FileManager.default

        for candidate in ["CLAUDE.md", ".claude/CLAUDE.md", "CLAUDE.local.md"] where fm.fileExists(atPath: root.appendingPathComponent(candidate).path) {
            report.instructionFiles.append(candidate)
        }
        report.instructionFiles += files(in: root.appendingPathComponent(".claude/rules"), root: root, suffix: ".md")

        for (path, label) in Self.settingsFiles {
            let url = root.appendingPathComponent(path)
            guard fm.fileExists(atPath: url.path) else { continue }
            guard let object = readJSONObject(url) else {
                report.unreadableFiles.append(path)
                continue
            }
            readSettings(object, source: label, into: &report)
        }

        let mcpFile = root.appendingPathComponent(".mcp.json")
        if fm.fileExists(atPath: mcpFile.path) {
            if let object = readJSONObject(mcpFile) {
                let servers = object["mcpServers"] as? [String: Any] ?? [:]
                for name in servers.keys.sorted() {
                    let entry = servers[name] as? [String: Any] ?? [:]
                    let kind: TrustReport.MCPServer.Kind
                    if let command = entry["command"] as? String {
                        kind = .command(([command] + (entry["args"] as? [String] ?? [])).joined(separator: " "))
                    } else if let url = entry["url"] as? String {
                        kind = .url(url)
                    } else {
                        kind = .other
                    }
                    report.mcpServers.append(.init(name: name, kind: kind))
                }
            } else {
                report.unreadableFiles.append(".mcp.json")
            }
        }

        report.agents = files(in: root.appendingPathComponent(".claude/agents"), root: root, suffix: ".md")
            .map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "") }
        report.commands = files(in: root.appendingPathComponent(".claude/commands"), root: root, suffix: ".md")
            .map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "") }
        report.skills = files(in: root.appendingPathComponent(".claude/skills"), root: root, suffix: "SKILL.md")
            .map { (($0 as NSString).deletingLastPathComponent as NSString).lastPathComponent }
        return report
    }

    /// Whether the user approved what `folder` brings along, there or in another folder of the repo.
    public func trustState(of repo: Repo, at folder: URL) -> TrustState {
        guard repo.isTrusted else { return .notTrusted }
        guard repo.trustFingerprint != nil || !repo.approvedFingerprints.isEmpty else { return .trusted }
        return repo.hasApproved(fingerprint(folder)) ? .trusted : .changedSinceTrust
    }

    // MARK: Settings

    private func readSettings(_ object: [String: Any], source: String, into report: inout TrustReport) {
        if let hooks = object["hooks"] as? [String: Any] {
            for event in hooks.keys.sorted() {
                for group in hooks[event] as? [[String: Any]] ?? [] {
                    let matcher = (group["matcher"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    for hook in group["hooks"] as? [[String: Any]] ?? [] {
                        let type = hook["type"] as? String ?? "command"
                        let action = (hook["command"] as? String) ?? (hook["url"] as? String) ?? type
                        report.hooks.append(.init(event: event, matcher: matcher, action: action, source: source))
                    }
                }
            }
        }
        if let env = object["env"] as? [String: Any] {
            report.envKeys += env.keys.sorted()
        }
        for key in Self.helperKeys {
            if let command = object[key] as? String {
                report.helpers.append(.init(key: key, command: command, source: source))
            }
        }
        if let statusLine = object["statusLine"] as? [String: Any], let command = statusLine["command"] as? String {
            report.helpers.append(.init(key: "statusLine", command: command, source: source))
        }
        if let permissions = object["permissions"] as? [String: Any] {
            report.allowRules += permissions["allow"] as? [String] ?? []
        }
        if let plugins = object["enabledPlugins"] as? [String: Any] {
            report.plugins += plugins.keys.sorted()
        }
        if let markets = object["extraKnownMarketplaces"] as? [String: Any] {
            report.plugins += markets.keys.sorted().map { "marketplace: \($0)" }
        }
    }

    private func readJSONObject(_ url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [String: Any]
        else { return nil }
        return object
    }

    /// Relative paths of files under `dir` that end with `suffix`, sorted.
    private func files(in dir: URL, root: URL, suffix: String) -> [String] {
        guard let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey]) else { return [] }
        var result: [String] = []
        for case let url as URL in enumerator {
            guard url.lastPathComponent.hasSuffix(suffix),
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            result.append(relativePath(url, root: root))
        }
        return result.sorted()
    }

    // MARK: Fingerprint

    /// SHA-256 over the repo's own Claude files: `CLAUDE.md`, `.mcp.json` and everything in `.claude/` except the
    /// user's local files (`settings.local.json`, `*.local.*`) and Claude Code's `.claude/worktrees/`.
    public func fingerprint(_ root: URL) -> String {
        var entries: [(String, String)] = []
        let fm = FileManager.default
        for name in ["CLAUDE.md", ".mcp.json"] {
            let url = root.appendingPathComponent(name)
            if fm.fileExists(atPath: url.path) { entries.append((name, digest(of: url))) }
        }
        let claudeDir = root.appendingPathComponent(".claude", isDirectory: true)
        if let enumerator = fm.enumerator(at: claudeDir, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey]) {
            for case let url as URL in enumerator {
                let rel = relativePath(url, root: root)
                if rel == ".claude/worktrees" || rel.hasPrefix(".claude/worktrees/") {
                    enumerator.skipDescendants()
                    continue
                }
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
                let name = url.lastPathComponent
                if name == "settings.local.json" || name.contains(".local.") || name == ".DS_Store" { continue }
                entries.append((rel, digest(of: url)))
                if entries.count >= Self.maxFingerprintFiles { break }
            }
        }
        entries.sort { $0.0 < $1.0 }
        var hasher = SHA256()
        for (path, hash) in entries {
            hasher.update(data: Data(path.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(hash.utf8))
            hasher.update(data: Data([0x0A]))
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func digest(of url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > Self.maxHashedFileSize { return "size:\(size)" }
        guard let data = try? Data(contentsOf: url) else { return "unreadable" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func relativePath(_ url: URL, root: URL) -> String {
        let full = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path
        if full.hasPrefix(base + "/") { return String(full.dropFirst(base.count + 1)) }
        return full
    }
}
