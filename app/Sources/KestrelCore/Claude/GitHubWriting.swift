import Foundation

/// A `gh` command with which the project chat changes something on GitHub (Besluiten, *Projectchat schrijft op GitHub*).
///
/// It asks the user, so the card has to show all it does. That is why only one command at a time is recognised, with
/// options Kestrel knows and words that a shell cannot turn into something else: no variable (it could put a key from the
/// environment in an issue), no file, no second command. What removes something, merges, or starts a release or a workflow
/// stays out, as does `gh api`.
public struct GitHubWriting: Sendable, Equatable {
    public enum Action: String, CaseIterable, Sendable {
        case createIssue = "issue create"
        case editIssue = "issue edit"
        case commentOnIssue = "issue comment"
        case closeIssue = "issue close"
        case reopenIssue = "issue reopen"
        case pinIssue = "issue pin"
        case unpinIssue = "issue unpin"
        case commentOnPull = "pr comment"
        case editPull = "pr edit"
        case reviewPull = "pr review"
        case closePull = "pr close"
        case reopenPull = "pr reopen"
        case readyPull = "pr ready"
        case createLabel = "label create"
        case editLabel = "label edit"
        case rerun = "run rerun"
        case cancelRun = "run cancel"
    }

    public var action: Action
    /// The repo the command names, as `owner/name` in lower case; nil for the one of the checkout.
    public var repo: String?

    /// "gh issue close|comment|create, …", for Claude.
    static var list: String {
        Dictionary(grouping: Action.allCases) { $0.rawValue.prefix { $0 != " " } }.sorted { $0.key < $1.key }.map { group, actions in
            "gh \(group) " + actions.map { $0.rawValue.dropFirst(group.count + 1) }.sorted().joined(separator: "|")
        }.joined(separator: ", ")
    }

    /// The rule for *Altijd toestaan*: this action, in the repo of the checkout or in the one the command names. Nil for a
    /// review, which can approve a pull request.
    var rule: String? {
        guard action != .reviewPull else { return nil }
        return "Bash(gh \(action.rawValue)\(repo.map { " --repo \($0)" } ?? "") *)"
    }

    /// Reads such a rule back.
    init?(rule: String) {
        guard rule.hasPrefix("Bash(gh "), rule.hasSuffix(" *)") else { return nil }
        let words = rule.dropFirst(8).dropLast(3).split(separator: " ").map(String.init)
        guard words.count == 2 || (words.count == 4 && words[2] == "--repo"),
              let action = Action(rawValue: words.prefix(2).joined(separator: " ")) else { return nil }
        self.action = action
        repo = words.count == 4 ? words[3] : nil
    }

    /// Nil when it is not one `gh` command that writes, or when Kestrel does not know every part of it.
    public init?(_ command: String) {
        guard let (all, input) = LiteralCommand.read(command) else { return nil }
        let words = Array(all.drop { GitHubReading.harmlessSettings.contains($0) })
        guard words.count >= 3, words[0] == "gh",
              let action = Action(rawValue: "\(words[1]) \(words[2] == "new" ? "create" : words[2])"),
              let (values, arguments) = Self.parse(Array(words.dropFirst(3)), options: action.options) else { return nil }
        self.action = action

        // Only the text that is on the card: `--body-file` with a name would send a file of this Mac.
        let files = values.filter { $0.name == "body-file" }
        guard files.allSatisfy({ $0.value == "-" }), files.isEmpty == (input == nil) else { return nil }
        // A relation can be with an issue elsewhere; the rule is for one repo.
        guard !values.contains(where: { Self.relations.contains($0.name) && $0.value.contains("/") }) else { return nil }

        var repos: Set<String> = []
        for value in values where value.name == "repo" {
            guard let repo = Self.repo(value.value) else { return nil }
            repos.insert(repo)
        }
        guard action.arguments.contains(arguments.count) else { return nil }
        for argument in arguments where action.takesAddress && argument.contains("://") {
            guard let repo = Self.repo(ofAddress: argument) else { return nil }
            repos.insert(repo)
        }
        guard repos.count <= 1 else { return nil }
        repo = repos.first
    }

    // MARK: Options

    private static let relations: Set<String> = [
        "parent", "blocked-by", "blocking", "add-blocked-by", "add-blocking", "add-sub-issue", "remove-blocked-by", "remove-blocking",
        "remove-sub-issue", "duplicate-of",
    ]

    /// Splits what comes after the action like `gh` does; nil for an option that is not in `options`.
    private static func parse(_ words: [String], options: [Option]) -> (values: [(name: String, value: String)], arguments: [String])? {
        var values: [(name: String, value: String)] = []
        var arguments: [String] = []
        var index = 0
        while index < words.count {
            let word = words[index]
            index += 1
            guard word.hasPrefix("-"), word != "-" else {
                arguments.append(word)
                continue
            }
            let isLong = word.hasPrefix("--")
            let name = isLong ? String(word.dropFirst(2).prefix { $0 != "=" }) : String(word.dropFirst().prefix(1))
            guard let option = options.first(where: { isLong ? $0.name == name : $0.short == name }) else { return nil }
            var given = isLong ? String(word.dropFirst(2 + name.count)) : String(word.dropFirst(2))
            guard option.takesValue else {
                // `-ab` and `--undo=false` are more than Kestrel needs to understand.
                guard given.isEmpty else { return nil }
                values.append((option.name, ""))
                continue
            }
            if given.isEmpty {
                guard index < words.count else { return nil }
                given = words[index]
                index += 1
            } else if given.hasPrefix("=") {
                given.removeFirst()
            }
            values.append((option.name, given))
        }
        return (values, arguments)
    }

    /// `owner/name` on github.com, however it is written.
    private static func repo(_ text: String) -> String? {
        let name = text.lowercased().replacing(/^github\.com\//, with: "")
        return name.wholeMatch(of: /[a-z0-9._-]+\/[a-z0-9._-]+/) == nil ? nil : name
    }

    private static func repo(ofAddress address: String) -> String? {
        address.lowercased().wholeMatch(of: /https:\/\/github\.com\/([a-z0-9._-]+\/[a-z0-9._-]+)\/(issues|pull|actions\/runs)\/[0-9]+/)
            .map { String($0.1) }
    }

    struct Option: Sendable {
        var short: String?
        var name: String
        var takesValue: Bool

        /// `t:title=` is `-t` or `--title` with a value, `undo` is `--undo` without one.
        init(_ text: String) {
            let parts = text.split(separator: ":")
            short = parts.count == 2 ? String(parts[0]) : nil
            takesValue = text.hasSuffix("=")
            name = parts.last!.filter { $0 != "=" }
        }
    }
}

extension GitHubWriting.Action {
    /// The options of `gh` 2.103 that a card can show. Left out: a browser or an editor (`--web`, `--editor`), a file of this
    /// Mac (`--attach`, `--recover`), what works on the user's own last comment, and `--delete-branch`.
    var options: [GitHubWriting.Option] {
        let text = ["b:body=", "F:body-file="]
        let named: [String] =
            switch self {
            case .createIssue:
                text + ["t:title=", "a:assignee=", "l:label=", "m:milestone=", "p:project=", "type=", "parent=", "blocked-by=", "blocking="]
            case .editIssue:
                text + [
                    "t:title=", "m:milestone=", "remove-milestone", "add-assignee=", "remove-assignee=", "add-label=", "remove-label=",
                    "add-project=", "remove-project=", "type=", "remove-type", "parent=", "remove-parent", "add-blocked-by=", "remove-blocked-by=",
                    "add-blocking=", "remove-blocking=", "add-sub-issue=", "remove-sub-issue=",
                ]
            case .editPull:
                text + [
                    "t:title=", "B:base=", "m:milestone=", "remove-milestone", "add-assignee=", "remove-assignee=", "add-label=", "remove-label=",
                    "add-project=", "remove-project=", "add-reviewer=", "remove-reviewer=",
                ]
            case .commentOnIssue, .commentOnPull: text
            case .reviewPull: text + ["a:approve", "c:comment", "r:request-changes"]
            case .closeIssue: ["c:comment=", "r:reason=", "duplicate-of="]
            case .reopenIssue, .closePull, .reopenPull: ["c:comment="]
            case .pinIssue, .unpinIssue: []
            case .readyPull: ["undo"]
            case .createLabel: ["c:color=", "d:description=", "f:force"]
            case .editLabel: ["c:color=", "d:description=", "n:name="]
            case .rerun: ["d:debug", "failed", "j:job="]
            case .cancelRun: ["force"]
            }
        return (named + ["R:repo="]).map(GitHubWriting.Option.init)
    }

    /// How many issues, pull requests, runs or names may follow.
    var arguments: ClosedRange<Int> {
        switch self {
        case .createIssue: 0...0
        case .editIssue: 1...50
        case .commentOnPull, .editPull, .reviewPull, .readyPull, .rerun: 0...1
        default: 1...1
        }
    }

    /// Whether what follows can be a web address, which says the repo too.
    var takesAddress: Bool { self != .createLabel && self != .editLabel }

    /// After "Claude" or the title of a session.
    public var wantsTo: String {
        switch self {
        case .createIssue: localized("wil een issue aanmaken op GitHub")
        case .editIssue: localized("wil een issue wijzigen op GitHub")
        case .commentOnIssue: localized("wil een reactie plaatsen bij een issue op GitHub")
        case .closeIssue: localized("wil een issue sluiten op GitHub")
        case .reopenIssue: localized("wil een issue heropenen op GitHub")
        case .pinIssue: localized("wil een issue vastzetten op GitHub")
        case .unpinIssue: localized("wil een issue losmaken op GitHub")
        case .commentOnPull: localized("wil een reactie plaatsen bij een pull request op GitHub")
        case .editPull: localized("wil een pull request wijzigen op GitHub")
        case .reviewPull: localized("wil een pull request beoordelen op GitHub")
        case .closePull: localized("wil een pull request sluiten op GitHub")
        case .reopenPull: localized("wil een pull request heropenen op GitHub")
        case .readyPull: localized("wil een pull request klaar of concept maken op GitHub")
        case .createLabel: localized("wil een label aanmaken op GitHub")
        case .editLabel: localized("wil een label wijzigen op GitHub")
        case .rerun: localized("wil CI opnieuw starten op GitHub")
        case .cancelRun: localized("wil CI afbreken op GitHub")
        }
    }
}
