import Foundation
import Observation

/// A slash command as the CLI names it in its answer to `initialize` (NOTES, "Slash-commando's opvragen met
/// `initialize`").
public struct SlashCommand: Codable, Equatable, Sendable, Identifiable {
    /// Where it comes from, in the order of the list.
    public enum Origin: Int, Codable, Sendable, Comparable {
        /// The repo's own skills and commands.
        case repo
        /// The user's own and those of plugins; also every source Kestrel does not know.
        case user
        /// What the CLI brings itself: terminal commands and built-in skills alike.
        case builtin
        /// Skills of claude.ai.
        case synced

        public static func < (a: Origin, b: Origin) -> Bool { a.rawValue < b.rawValue }
    }

    /// Without `/`.
    public var name: String
    /// The short text the CLI has for its menu, else its description; one line.
    public var description: String
    /// What to type after the name, as the CLI words it.
    public var argumentHint: String?
    public var aliases: [String]
    public var origin: Origin

    public var id: String { name }

    public init(name: String, description: String = "", argumentHint: String? = nil, aliases: [String] = [],
                origin: Origin = .user) {
        self.name = name
        self.description = description
        self.argumentHint = argumentHint
        self.aliases = aliases
        self.origin = origin
    }

    /// The commands in the answer to `initialize`; nil when it names none (an older CLI). Entries without a name are
    /// skipped.
    public static func list(from response: JSONValue?) -> [SlashCommand]? {
        guard let commands = response?["commands"]?.array else { return nil }
        return commands.compactMap { json in
            guard let name = json["name"]?.string, !name.isEmpty else { return nil }
            let origin: Origin
            if json["builtin"]?.bool == true {
                origin = .builtin
            } else {
                switch json["source"]?.string {
                case "project": origin = .repo
                case "synced": origin = .synced
                default: origin = .user
                }
            }
            let hint = json["argumentHint"]?.string.map(oneLine) ?? ""
            // The CLI ends a description with where the command is from (" (project)"); the list has a tag for that.
            var description = json["menuDescription"]?.string ?? json["description"]?.string ?? ""
            if let ending = json["descriptionEnding"]?.string, !ending.isEmpty, description.hasSuffix(ending) {
                description.removeLast(ending.count)
            }
            return SlashCommand(
                name: name, description: oneLine(description), argumentHint: hint.isEmpty ? nil : hint,
                aliases: (json["aliases"]?.array ?? []).compactMap(\.string), origin: origin)
        }
    }

    /// A description can be a page of text: the list shows one line of it, and the cache keeps no more.
    private static func oneLine(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > 300 ? String(line.prefix(300)) + "…" : line
    }
}

/// The list behind a `/` in the message field of an agent (Besluiten, *Skills in het berichtveld*).
public enum SlashCommands {
    /// Built-in commands that go in the list without being a skill: they do something useful in an agent of Kestrel.
    /// `/code-review` and `/simplify` are skills, and stand here for the time before the CLI named its skills.
    static let builtinPicks: Set<String> = ["code-review", "simplify", "security-review", "compact", "context", "init"]

    /// What the list offers: everything that is not the CLI's own, and of its own only the skills (`init.skills`) and
    /// Kestrel's picks. The rest (`/model`, `/color`, `/clear`) is for the terminal or has its own button in Kestrel;
    /// it still works when typed. First the repo's, then the user's, the built-in ones and those of claude.ai.
    public static func offered(_ commands: [SlashCommand], skills: [String]) -> [SlashCommand] {
        let skills = Set(skills)
        let shown = commands.filter { command in
            guard command.origin == .builtin else { return true }
            return builtinPicks.contains(command.name) || skills.contains(command.name)
                || command.aliases.contains(where: skills.contains)
        }
        // A stable sort: within one origin the order of the CLI stays.
        return shown.enumerated().sorted { a, b in
            a.element.origin != b.element.origin ? a.element.origin < b.element.origin : a.offset < b.offset
        }.map(\.element)
    }

    /// What is typed after a `/` at the very start of the field, while it can still be the name of a command; nil for
    /// anything else, such as a path (`/Users/…`) or a command with its arguments.
    public static func query(in draft: String) -> String? {
        guard draft.hasPrefix("/") else { return nil }
        let rest = draft.dropFirst()
        guard rest.allSatisfy({ $0.isLetter || $0.isNumber || "-_:.".contains($0) }) else { return nil }
        return String(rest)
    }

    /// The commands for what is typed: first the one that is named so (or has that alias), then those whose name
    /// starts with it, then those with an alias or a part after `:` that does, then those that contain it. Each group
    /// in the order of the list.
    public static func matches(_ query: String, in commands: [SlashCommand]) -> [SlashCommand] {
        let query = query.lowercased()
        guard !query.isEmpty else { return commands }
        return commands.enumerated().compactMap { index, command -> (rank: Int, index: Int, command: SlashCommand)? in
            let name = command.name.lowercased()
            let names = [name] + command.aliases.map { $0.lowercased() }
            let rank: Int
            if names.contains(query) {
                rank = 0
            } else if name.hasPrefix(query) {
                rank = 1
            } else if names.contains(where: { $0.hasPrefix(query) || part(of: $0).hasPrefix(query) }) {
                rank = 2
            } else if names.contains(where: { $0.contains(query) }) {
                rank = 3
            } else {
                return nil
            }
            return (rank, index, command)
        }
        .sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.index < $1.index }
        .map(\.command)
    }

    /// `deploy` of `tools:deploy`: the name of a plugin's skill without the plugin.
    private static func part(of name: String) -> Substring {
        name.split(separator: ":").last ?? Substring(name)
    }

    /// The text of the field after choosing a command: its name and a space, ready for arguments.
    public static func completion(_ command: SlashCommand) -> String {
        "/" + command.name + " "
    }

    /// The name stands there in full already (or an alias of it).
    public static func isTyped(_ command: SlashCommand, as query: String) -> Bool {
        ([command.name] + command.aliases).contains { $0.caseInsensitiveCompare(query) == .orderedSame }
    }

    /// The hint to show behind the text: the field holds a command and a space, and nothing after it yet.
    public static func argumentHint(for draft: String, in commands: [SlashCommand]) -> String? {
        guard draft.hasPrefix("/"), draft.last == " ", !draft.contains(where: \.isNewline) else { return nil }
        let name = draft.dropFirst().trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.contains(" ") else { return nil }
        return commands.first { isTyped($0, as: name) }?.argumentHint
    }
}

/// The commands of each repo as the CLI last named them, so the list is there before a process runs: after a restart
/// of Kestrel, and for an agent at rest. Kept in a file that may be thrown away. A repo that is not trusted has its
/// own list: the CLI leaves the repo's skills out there.
@MainActor @Observable
public final class SlashCommandStore {
    struct Entry: Codable, Equatable {
        var commands: [SlashCommand] = []
        /// `init.skills`: tells the built-in skills from the terminal commands.
        var skills: [String] = []
    }

    private struct Contents: Codable {
        var version = 1
        var repos: [String: Entry] = [:]
    }

    private var entries: [String: Entry] = [:]
    @ObservationIgnored private let file: URL?

    /// `file`: where the lists are kept; nil keeps them in memory only.
    public init(file: URL? = nil) {
        self.file = file
        guard let file, let data = try? Data(contentsOf: file),
              let contents = try? JSONDecoder().decode(Contents.self, from: data), contents.version == 1 else { return }
        entries = contents.repos
    }

    /// The list for an agent in this repo; empty while the CLI has not named its commands there.
    public func offered(repoId: Int64, trusted: Bool) -> [SlashCommand] {
        guard let entry = entries[Self.key(repoId, trusted)] else { return [] }
        return SlashCommands.offered(entry.commands, skills: entry.skills)
    }

    /// Whether the CLI knows a command by this name or alias there, also one the list leaves out (`/model`): typed in
    /// full, ↩ sends it.
    public func isCommand(_ name: String, repoId: Int64, trusted: Bool) -> Bool {
        entries[Self.key(repoId, trusted)]?.commands.contains { SlashCommands.isTyped($0, as: name) } ?? false
    }

    func setCommands(_ commands: [SlashCommand], repoId: Int64, trusted: Bool) {
        update(repoId, trusted) { $0.commands = commands }
    }

    func setSkills(_ skills: [String], repoId: Int64, trusted: Bool) {
        update(repoId, trusted) { $0.skills = skills }
    }

    private func update(_ repoId: Int64, _ trusted: Bool, _ change: (inout Entry) -> Void) {
        let key = Self.key(repoId, trusted)
        var entry = entries[key] ?? Entry()
        change(&entry)
        guard entry != entries[key] else { return }
        entries[key] = entry
        save()
    }

    private static func key(_ repoId: Int64, _ trusted: Bool) -> String {
        "\(repoId)-\(trusted ? "trusted" : "limited")"
    }

    /// It is a cache: when writing fails, the list is simply asked again at the next start.
    private func save() {
        guard let file else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(Contents(repos: entries)) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
