import Foundation

/// Which `gh` commands only read, for the project chat (Besluiten, *Projectchat leest GitHub en koppelingen*).
///
/// A command passes only when Kestrel recognises every part of it: at least one reading `gh` command, and next to it
/// nothing but filters for its output. Unlike in `SafeCommandClassifier`, nothing may write, also not in the project
/// itself, so there are no redirects to a file. `gh api` stays out: one option makes it change something.
enum GitHubReading {
    /// Per group the commands that read; `ls` is the same as `list`.
    static let commands: [String: Set<String>] = [
        "issue": ["list", "view", "status"],
        "pr": ["list", "view", "diff", "checks", "status"],
        "run": ["list", "view"],
        "workflow": ["list", "view"],
        "release": ["list", "view"],
        "label": ["list"],
        "repo": ["view"],
        "search": ["issues", "prs", "code", "commits", "repos"],
    ]

    /// What may stand next to it; `SafeCommandClassifier` looks at their options and files.
    private static let filters: Set<String> = [
        "head", "tail", "grep", "egrep", "fgrep", "rg", "jq", "sed", "sort", "uniq", "cut", "tr", "wc", "cat", "column", "echo", "cd",
    ]

    static func reads(_ command: String, worktree: String) -> Bool {
        guard let tokens = SafeCommandClassifier.tokenize(command) else { return false }
        var readsGitHub = false
        for simple in SafeCommandClassifier.simpleCommands(tokens) {
            guard let words = words(simple), let name = words.first else { return false }
            if name == "gh" {
                guard isReading(Array(words.dropFirst())) else { return false }
                readsGitHub = true
            } else {
                guard filters.contains(name), SafeCommandClassifier.classify(simple: simple, worktree: worktree).isSafe else { return false }
            }
        }
        return readsGitHub
    }

    /// The words of a command that sends its output nowhere but to Claude or `/dev/null`; nil for any other redirect.
    private static func words(_ simple: [SafeCommandClassifier.Token]) -> [String]? {
        var words: [String] = []
        var index = 0
        while index < simple.count {
            switch simple[index] {
            case .word(let word):
                words.append(word)
            case .op(let op):
                index += 1
                guard index < simple.count, case .word(let target) = simple[index] else { return nil }
                let duplicates = op.hasSuffix(">&") && (Int(target) != nil || target == "-")
                guard duplicates || (op.contains(">") && target == "/dev/null") else { return nil }
            }
            index += 1
        }
        return words
    }

    private static func isReading(_ args: [String]) -> Bool {
        guard args.count >= 2, let known = commands[args[0]], known.contains(args[1] == "ls" ? "list" : args[1]) else { return false }
        // For `gh run list`, `-w` is the workflow.
        let isRunList = args[0] == "run" && args[1] != "view"
        return !args.dropFirst(2).contains { arg in
            // `--web` opens the browser and `--watch` waits until CI is done.
            if arg.hasPrefix("--") { return ["--web", "--watch"].contains(String(arg.prefix { $0 != "=" })) }
            return !isRunList && arg.range(of: "^-[A-Za-z]*w[A-Za-z]*$", options: .regularExpression) != nil
        }
    }
}
