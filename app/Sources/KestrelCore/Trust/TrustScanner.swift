import CryptoKit
import Foundation

/// What a repository brings along that Claude Code would load or run in a `-p` session.
public struct TrustReport: Sendable, Equatable {
    public struct Hook: Sendable, Equatable, Hashable {
        public var event: String
        public var matcher: String?
        /// The command, URL or hook type.
        public var action: String
        /// The `label` of the settings file it is in.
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

    /// A settings file whose content counts for a session in the folder.
    public struct SettingsFile: Sendable, Equatable, Hashable {
        public enum Place: Sendable, Equatable, Hashable {
            /// `.claude/settings.json`.
            case repo
            /// The user's own `.claude/settings.local.json`.
            case local
            /// The one in the main checkout: Claude Code reads it in every worktree too.
            case mainCheckout
        }

        public var place: Place
        public var url: URL

        public var path: String { place == .repo ? ".claude/settings.json" : TrustScanner.localSettingsPath }
        public var label: String {
            switch place {
            case .repo: path
            case .local: localized(".claude/settings.local.json (lokaal)")
            case .mainCheckout: localized(".claude/settings.local.json (lokaal, in de hoofdmap)")
            }
        }
    }

    /// Instruction files such as `CLAUDE.md`, relative to the repo root.
    public var instructionFiles: [String] = []
    public var settingsFiles: [SettingsFile] = []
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
    /// Files of which Kestrel cannot tell what Claude Code runs from them: no valid JSON, or a key that is in it twice.
    public var unreadableFiles: [String] = []
    /// Hash over what the repo brings along that needs trust: not its instruction files, nor the user's local ones.
    public var fingerprint: String = ""
    /// What the user's local settings run, one hash per file that runs anything (`TrustScanner.localFingerprints`).
    public var localFingerprints: [String] = []

    /// True when sessions would run code from the repo: hooks, helpers, MCP servers, plugins or env vars. Also when
    /// Kestrel cannot tell.
    public var runsCode: Bool {
        !hooks.isEmpty || !helpers.isEmpty || !mcpServers.isEmpty || !plugins.isEmpty || !envKeys.isEmpty
            || !unreadableFiles.isEmpty
    }

    public var isEmpty: Bool { instructionFiles.isEmpty && !needsTrust }

    /// Something of it is off without trust. Instructions are not: they always load.
    public var needsTrust: Bool {
        runsCode || !allowRules.isEmpty || !agents.isEmpty || !skills.isEmpty || !commands.isEmpty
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
        if !unreadableFiles.isEmpty {
            parts.append(unreadableFiles.count == 1
                ? localized("1 onleesbaar bestand") : localized("\(unreadableFiles.count) onleesbare bestanden"))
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

    static let helperKeys = ["apiKeyHelper", "awsAuthRefresh", "awsCredentialExport", "gcpAuthRefresh", "otelHeadersHelper"]
    static let maxHashedFileSize = 5 * 1024 * 1024
    static let maxFingerprintFiles = 2000
    /// How much symlinks may add to a scan: one can point to a folder as big as the disk.
    static let maxLinkedItems = 2000

    public func scan(_ root: URL) -> TrustReport {
        var report = TrustReport()
        // First: when a file changes while this reads, the report never carries the fingerprint of something it does
        // not show, so approving it is refused.
        report.fingerprint = fingerprint(root)
        report.localFingerprints = localFingerprints(root)
        let fm = FileManager.default

        for candidate in ["CLAUDE.md", ".claude/CLAUDE.md", "CLAUDE.local.md"] where fm.fileExists(atPath: root.appendingPathComponent(candidate).path) {
            report.instructionFiles.append(candidate)
        }
        report.instructionFiles += files(in: ".claude/rules", root: root, suffix: ".md")

        report.settingsFiles = settingsFiles(root)
        for file in report.settingsFiles {
            guard let object = readJSONObject(file.url) else {
                report.unreadableFiles.append(file.label)
                continue
            }
            readSettings(object, source: file.label, into: &report)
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

        report.agents = files(in: ".claude/agents", root: root, suffix: ".md")
            .map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "") }
        report.commands = files(in: ".claude/commands", root: root, suffix: ".md")
            .map { ($0 as NSString).lastPathComponent.replacingOccurrences(of: ".md", with: "") }
        report.skills = files(in: ".claude/skills", root: root, suffix: "SKILL.md")
            .map { (($0 as NSString).deletingLastPathComponent as NSString).lastPathComponent }
        return report
    }

    /// Whether the user approved what `folder` brings along, there or in another folder of the repo.
    public func trustState(of repo: Repo, at folder: URL) -> TrustState {
        guard repo.isTrusted else { return .notTrusted }
        guard repo.trustFingerprint != nil || !repo.approvedFingerprints.isEmpty else { return .trusted }
        return repo.hasApproved(fingerprint(folder), local: localFingerprints(folder)) ? .trusted : .changedSinceTrust
    }

    // MARK: Without trust

    static let localSettingsPath = ".claude/settings.local.json"

    /// Whether the local settings count for a process in a repo that is not trusted: only when they are the user's own.
    /// What Claude Code keeps for one repo, such as an MCP server the user added there, comes only together with that
    /// file (NOTES, *MCP-servers zoals in de terminal*).
    enum LocalSettings: Equatable, Sendable {
        /// There is no such file, so nothing in it comes from the repo.
        case none
        /// It may come from the repo, or it runs something the user did not approve.
        case notTheirs
        /// The user's own, unless git has the file in this folder: then the repo brings it along.
        case unlessInGit(URL)
    }

    func localSettings(of repo: Repo, at folder: URL) -> LocalSettings {
        func kind(_ path: String, in folder: URL) -> FileAttributeType? {
            (try? FileManager.default.attributesOfItem(atPath: folder.appendingPathComponent(path).path))?[.type] as? FileAttributeType
        }
        let main = mainCheckout(of: folder)
        // Behind a link the file has another name too, which a check of this one misses.
        guard ![folder, main].compactMap({ $0 }).contains(where: { kind(".claude", in: $0) == .typeSymbolicLink }) else { return .notTheirs }
        // Claude Code keeps it in the main checkout: in a worktree the branch or an agent put it there.
        if main != nil, kind(Self.localSettingsPath, in: folder) != nil { return .notTheirs }
        guard let file = kind(Self.localSettingsPath, in: main ?? folder) else { return .none }
        guard file == .typeRegular, localFingerprints(folder).allSatisfy(repo.approvedFingerprints.contains) else { return .notTheirs }
        return .unlessInGit(main ?? folder)
    }

    /// Whether the user added a server to this repo alone. Only then does a session without trust need the local settings,
    /// as Claude Code gives those servers only together with that file, and with the hooks an agent could write in it
    /// through a script (NOTES, *MCP-servers zoals in de terminal*). The file is Claude Code's own: unreadable is no.
    func hasOwnServers(home: URL, folder: URL) -> Bool {
        let place = (mainCheckout(of: folder) ?? folder).resolvingSymlinksInPath().path
        guard let projects = readJSONObject(home.appendingPathComponent(".claude.json"))?["projects"] as? [String: Any] else { return false }
        return projects.contains { path, project in
            guard let servers = (project as? [String: Any])?["mcpServers"] as? [String: Any], !servers.isEmpty else { return false }
            return URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath().path == place
        }
    }

    /// What the repo's own settings forbid, or want Claude Code to ask: that only limits, so it counts without trust too.
    /// With `localSettings` Claude also cannot edit that file, as Claude Code would run the hooks in it.
    func limits(in folder: URL, localSettings: Bool) -> (deny: [String], ask: [String]) {
        let permissions = readJSONObject(folder.appendingPathComponent(".claude/settings.json"))?["permissions"] as? [String: Any]
        func rules(_ key: String) -> [String] {
            (permissions?[key] as? [Any] ?? []).compactMap { $0 as? String }.filter { $0.count <= 500 }.prefix(200)
                .map { Self.anchored($0, to: folder) }
        }
        let own = localSettings ? [folder, mainCheckout(of: folder)].compactMap { $0 } : []
        return (rules("deny") + own.map { Self.anchored("Edit(/\(Self.localSettingsPath))", to: $0) }, rules("ask"))
    }

    /// The settings files whose permission rules count for a session in `folder`. Without trust the local settings only
    /// limit: a script that an agent runs there can write in them that it may do something.
    func ruleFiles(home: URL, folder: URL, trusted: Bool) -> (allow: [URL], ask: [URL]) {
        let own = home.appendingPathComponent(".claude/settings.json")
        let main = mainCheckout(of: folder).map { [$0.appendingPathComponent(Self.localSettingsPath)] } ?? []
        let local = [folder.appendingPathComponent(Self.localSettingsPath)] + main
        guard trusted else { return ([own], [own] + local) }
        let all = [own, folder.appendingPathComponent(".claude/settings.json")] + local
        return (all, all)
    }

    private static let fileTools: Set<String> = ["Read", "Edit", "Write", "MultiEdit", "NotebookEdit", "Glob", "Grep"]

    /// A path with one `/` in front counts from the folder of the settings it is in. Kestrel's own settings have none, so
    /// there it goes along as a full path, with `//` (NOTES, *MCP-servers zoals in de terminal*).
    static func anchored(_ rule: String, to folder: URL) -> String {
        guard let open = rule.firstIndex(of: "("), fileTools.contains(String(rule[..<open])) else { return rule }
        let path = rule[rule.index(after: open)...]
        guard path.hasPrefix("/"), !path.hasPrefix("//") else { return rule }
        let root = folder.path.map { "\\*?[]".contains($0) ? "\\\($0)" : String($0) }.joined()
        return "\(rule[...open])/\(root)\(path)"
    }

    // MARK: Settings

    /// The settings files that exist and count for a session in `root` (NOTES, "Lokale instellingen").
    private func settingsFiles(_ root: URL) -> [TrustReport.SettingsFile] {
        var files: [TrustReport.SettingsFile] = [
            .init(place: .repo, url: root.appendingPathComponent(".claude/settings.json")),
            .init(place: .local, url: root.appendingPathComponent(Self.localSettingsPath)),
        ]
        if let main = mainCheckout(of: root) {
            files.append(.init(place: .mainCheckout, url: main.appendingPathComponent(Self.localSettingsPath)))
        }
        return files.filter { FileManager.default.fileExists(atPath: $0.url.path) }
    }

    /// The main checkout of a git worktree, read from its `.git` file; nil for a folder that is one itself.
    func mainCheckout(of root: URL) -> URL? {
        guard let link = try? String(contentsOf: root.appendingPathComponent(".git"), encoding: .utf8),
              link.hasPrefix("gitdir:") else { return nil }
        func folder(_ text: some StringProtocol, from base: URL) -> URL {
            let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if path.hasPrefix("/") { return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL }
            return base.appendingPathComponent(path, isDirectory: true).standardizedFileURL
        }
        let gitDir = folder(link.dropFirst("gitdir:".count), from: root)
        guard let common = try? String(contentsOf: gitDir.appendingPathComponent("commondir"), encoding: .utf8) else { return nil }
        let commonDir = folder(common, from: gitDir)
        // A bare repo has no checkout next to its worktrees.
        return commonDir.lastPathComponent == ".git" ? commonDir.deletingLastPathComponent() : nil
    }

    /// The names of the agents Claude Code finds by itself for a session in `folder` (NOTES, "Vaste hulpagents"): the
    /// user's own in `~/.claude/agents` and, with trust, the repo's in `.claude/agents`: the worktree's, or the main
    /// checkout's when the worktree has no such folder.
    func agentNames(home: URL, folder: URL, trusted: Bool) -> Set<String> {
        let path = ".claude/agents"
        var folders = [home.appendingPathComponent(path, isDirectory: true)]
        if trusted {
            let own = folder.appendingPathComponent(path, isDirectory: true)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: own.path, isDirectory: &isDirectory), isDirectory.boolValue {
                folders.append(own)
            } else if let main = mainCheckout(of: folder) {
                folders.append(main.appendingPathComponent(path, isDirectory: true))
            }
        }
        var names: Set<String> = []
        for folder in folders {
            walk(folder, as: path) { file, url in
                if file.hasSuffix(".md"), let name = Self.agentName(in: url) { names.insert(name) }
                return true
            }
        }
        return names
    }

    /// The `name` in the front matter of an agent's file. The file's own name does not count, and without a `name`
    /// Claude Code loads no agent from it.
    static func agentName(in file: URL) -> String? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard lines.first?.trimmingCharacters(in: .whitespaces) == "---" else { return nil }
        for line in lines.dropFirst() {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line == "---" { return nil }
            guard line.hasPrefix("name:") else { continue }
            let name = line.dropFirst("name:".count).trimmingCharacters(in: .whitespaces)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
            return name.isEmpty ? nil : name
        }
        return nil
    }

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
            report.envKeys += env.keys.sorted().filter { !report.envKeys.contains($0) }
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
            report.allowRules += (permissions["allow"] as? [String] ?? []).filter { !report.allowRules.contains($0) }
        }
        if let plugins = object["enabledPlugins"] as? [String: Any] {
            report.plugins += plugins.keys.sorted().filter { !report.plugins.contains($0) }
        }
        if let markets = object["extraKnownMarketplaces"] as? [String: Any] {
            report.plugins += markets.keys.sorted().map { "marketplace: \($0)" }.filter { !report.plugins.contains($0) }
        }
    }

    private func readJSONObject(_ url: URL) -> [String: Any]? {
        (try? Data(contentsOf: url)).flatMap(jsonObject)
    }

    /// Nil also when a key is in it twice: Claude Code goes by the last one and Foundation by the first, so what the
    /// window shows would not be what runs (NOTES, "Lokale instellingen").
    private func jsonObject(_ data: Data) -> [String: Any]? {
        if data.allSatisfy({ [0x20, 0x09, 0x0A, 0x0D].contains($0) }) { return [:] }
        guard let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? [String: Any],
              Self.pairs(in: object) == Self.pairs(inText: data) else { return nil }
        return object
    }

    private static func pairs(in value: Any) -> Int {
        if let object = value as? [String: Any] { return object.values.reduce(object.count) { $0 + pairs(in: $1) } }
        if let array = value as? [Any] { return array.reduce(0) { $0 + pairs(in: $1) } }
        return 0
    }

    /// The keys valid JSON text has, repeated ones too: each is followed by the only colons outside a string.
    private static func pairs(inText data: Data) -> Int {
        var count = 0, inString = false, escaped = false
        for byte in data {
            if escaped {
                escaped = false
            } else if byte == UInt8(ascii: "\"") {
                inString.toggle()
            } else if inString {
                escaped = byte == UInt8(ascii: "\\")
            } else if byte == UInt8(ascii: ":") {
                count += 1
            }
        }
        return count
    }

    // MARK: Files

    /// Relative paths of files under the folder `path` that end with `suffix`, sorted.
    private func files(in path: String, root: URL, suffix: String) -> [String] {
        var result: [String] = []
        walk(root.appendingPathComponent(path, isDirectory: true), as: path) { rel, _ in
            if rel.hasSuffix(suffix) { result.append(rel) }
            return true
        }
        return result.sorted()
    }

    /// Visits every file under `folder`, which is at `path` in the checkout, until `visit` returns false. A symlink
    /// counts as what it points to, since Claude Code follows it (NOTES, "Lokale instellingen"). Leaves out Claude
    /// Code's `.claude/worktrees/`.
    private func walk(_ folder: URL, as path: String, visit: (_ path: String, _ file: URL) -> Bool) {
        var linkedItems = 0
        /// `parents`: the folders this one is in, as a link to one of those would never end.
        func visitAll(_ folder: URL, _ path: String, parents: Set<String>) -> Bool {
            let folder = folder.resolvingSymlinksInPath()
            guard !parents.contains(folder.path), let enumerator = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]) else { return true }
            for case let url as URL in enumerator {
                let rel = path + "/" + relativePath(url, root: folder)
                if rel == ".claude/worktrees" {
                    enumerator.skipDescendants()
                    continue
                }
                let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                let isLink = values?.isSymbolicLink == true
                if isLink || !parents.isEmpty {
                    linkedItems += 1
                    if linkedItems > Self.maxLinkedItems { return true }
                }
                if isLink {
                    let target = url.resolvingSymlinksInPath()
                    let kind = try? target.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                    if kind?.isDirectory == true {
                        if !visitAll(target, rel, parents: parents.union([folder.path])) { return false }
                    } else if kind?.isRegularFile == true, !visit(rel, target) {
                        return false
                    }
                } else if values?.isRegularFile == true, !visit(rel, url) {
                    return false
                }
            }
            return true
        }
        _ = visitAll(folder, path, parents: [])
    }

    // MARK: Fingerprint

    /// SHA-256 over what the repo brings along that needs trust: `.mcp.json` and everything in `.claude/` except the
    /// user's local files right in it (`settings.local.json`, `*.local.*`) and Claude Code's `.claude/worktrees/`. In
    /// a folder such as `.claude/agents/` the name makes no difference to Claude Code, so there every file counts.
    /// Instruction files are not in it: Claude Code loads them without trust too, so an agent that writes in
    /// `CLAUDE.md` does not make Kestrel ask again (Besluiten, *Vertrouwen opnieuw vragen*).
    /// What the local settings run has its own fingerprint: `localFingerprints`.
    public func fingerprint(_ root: URL) -> String {
        fingerprints(root).current
    }

    /// `earlier`: the fingerprint as Kestrel made it up to v0.45.0, with the instruction files in it. Both come from
    /// one look at the folder, so they are of the same version of it.
    func fingerprints(_ root: URL) -> (current: String, earlier: String) {
        var entries: [(path: String, digest: String)] = []
        for name in ["CLAUDE.md", ".mcp.json"] {
            let url = root.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: url.path) { entries.append((name, digest(of: url))) }
        }
        // The limit is on what counts now; the earlier fingerprint had it on all files, in the same order.
        var counted = entries.filter { !Self.isInstructionFile($0.path) }.count
        walk(root.appendingPathComponent(".claude", isDirectory: true), as: ".claude") { rel, url in
            let parts = rel.split(separator: "/")
            let isLocal = parts.count == 2 && parts[1].contains(".local.")
            if isLocal || parts.last == ".DS_Store" { return true }
            entries.append((rel, digest(of: url)))
            if !Self.isInstructionFile(rel) { counted += 1 }
            return counted < Self.maxFingerprintFiles
        }
        return (hash(entries.filter { !Self.isInstructionFile($0.path) }), hash(Array(entries.prefix(Self.maxFingerprintFiles))))
    }

    /// What Claude Code loads as instructions, with or without trust (NOTES, "Vertrouwen: hooks en MCP-servers van een
    /// repo"). `CLAUDE.local.md` is one too, but never was in a fingerprint.
    static func isInstructionFile(_ path: String) -> Bool {
        path == "CLAUDE.md" || path == ".claude/CLAUDE.md" || (path.hasPrefix(".claude/rules/") && path.hasSuffix(".md"))
    }

    private func hash(_ entries: [(path: String, digest: String)]) -> String {
        var hasher = SHA256()
        for (path, digest) in entries.sorted(by: { $0.path < $1.path }) {
            hasher.update(data: Data(path.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(digest.utf8))
            hasher.update(data: Data([0x0A]))
        }
        return hex(hasher.finalize())
    }

    /// What the local settings that count in `root` run: one hash per file with hooks, env vars, helpers or plugins.
    /// Apart from `fingerprint`, so what the user approved before stays approved. The rest of the file does not count:
    /// *always allow* writes its rules there (Besluiten, *Vertrouwen opnieuw vragen*).
    public func localFingerprints(_ root: URL) -> [String] {
        settingsFiles(root).filter { $0.place != .repo }.compactMap { file in
            guard let data = try? Data(contentsOf: file.url) else { return nil }
            guard let object = jsonObject(data) else { return Self.localPrefix + hex(SHA256.hash(data: data)) }
            var code = object.filter { Self.codeKeys.contains($0.key) }
            // *Disable* in `/plugin` leaves the plugin there with false.
            if let plugins = code["enabledPlugins"] as? [String: Any] {
                code["enabledPlugins"] = plugins.filter { $0.value as? Bool != false }
            }
            code = code.filter { ($0.value as? [String: Any])?.isEmpty != true && !($0.value is NSNull) }
            guard !code.isEmpty, let text = try? JSONSerialization.data(withJSONObject: code, options: .sortedKeys) else { return nil }
            return Self.localPrefix + hex(SHA256.hash(data: text))
        }
    }

    /// Keeps them apart from the fingerprints of the repo's files, which are in the same list of approved versions.
    static let localPrefix = "local:"
    static let codeKeys = Set(["hooks", "env", "statusLine", "enabledPlugins", "extraKnownMarketplaces"] + helperKeys)

    private func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }

    private func digest(of url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size > Self.maxHashedFileSize { return "size:\(size)" }
        guard let data = try? Data(contentsOf: url) else { return "unreadable" }
        return hex(SHA256.hash(data: data))
    }

    private func relativePath(_ url: URL, root: URL) -> String {
        let full = url.standardizedFileURL.path
        let base = root.standardizedFileURL.path
        if full.hasPrefix(base + "/") { return String(full.dropFirst(base.count + 1)) }
        return full
    }
}
