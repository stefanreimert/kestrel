import Foundation

/// Which `gh` commands only read, for the project chat (Besluiten, *Projectchat leest GitHub en koppelingen*).
///
/// A command passes only when Kestrel recognises every part of it: at least one reading `gh` command, and next to it
/// nothing but what `CodeReading` knows. `gh api` stays out: one option makes it change something.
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

    /// What may be set for one `gh`, as Claude often does so that the output does not go to a pager.
    static let harmlessSettings: Set<String> = [
        "GH_PAGER=cat", "GH_PAGER=", "PAGER=cat", "PAGER=", "NO_COLOR=1", "CLICOLOR=0", "GH_PROMPT_DISABLED=1", "GH_NO_UPDATE_NOTIFIER=1",
    ]

    /// Whether `gh` stands in a command that `reads` does not recognise, so Claude can hear how it does work. Also in
    /// quotes, as in `sh -c "gh pr merge 7"`: the project chat asks the user about other commands, and not about this.
    static func isAbout(_ command: String) -> Bool { command.contains(/(^|[\s;&|(\/'"`])gh(\s|['"`;&|)]|$)/) }

    /// "gh issue list|status|view, gh label list, …", for Claude.
    static var list: String {
        commands.sorted { $0.key < $1.key }.map { "gh \($0.key) \($0.value.sorted().joined(separator: "|"))" }.joined(separator: ", ")
    }

    static func reads(_ command: String, folders: [String]) -> Bool {
        guard let tokens = SafeCommandClassifier.tokenize(command, skipsComments: true, allowsVariables: false) else { return false }
        var readsGitHub = false
        for simple in SafeCommandClassifier.simpleCommands(tokens) {
            guard let (all, inputs) = CodeReading.parts(simple) else { return false }
            let words = Array(all.drop { harmlessSettings.contains($0) })
            if words.first == "gh" {
                guard inputs.isEmpty, isReading(Array(words.dropFirst())) else { return false }
                readsGitHub = true
            } else {
                guard CodeReading.reads(simple, folders: folders) else { return false }
            }
        }
        return readsGitHub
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
