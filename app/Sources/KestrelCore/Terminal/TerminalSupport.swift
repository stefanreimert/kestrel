import Foundation

/// What a terminal tab of a worktree starts with ("Omgeving").
public enum TerminalEnvironment {
    /// The user's login shell, or zsh.
    public static func shell(from environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        if let shell = environment["SHELL"], shell.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: shell) {
            return shell
        }
        return "/bin/zsh"
    }

    /// The variables a terminal of `worktree` gets: the small base set of every child process, a terminal type, and
    /// `PORT`, `WORKTREE` and `REPO_ROOT`. The shell runs as a login shell, so the user's own profile adds the rest.
    public static func make(
        worktree: Worktree, repo: Repo?, base: [String: String] = ProcessEnvironment.base()
    ) -> [String: String] {
        var env = base
        env["TERM"] = "xterm-256color"
        env["COLORTERM"] = "truecolor"
        env["TERM_PROGRAM"] = "Kestrel"
        env["WORKTREE"] = worktree.path
        if let repo { env["REPO_ROOT"] = repo.path }
        if let port = worktree.port { env["PORT"] = String(port) }
        return env
    }

    /// `KEY=value` lines for the environment the user sees, in a fixed order.
    public static func shown(_ env: [String: String]) -> [(key: String, value: String)] {
        ["PORT", "REPO_ROOT", "WORKTREE"].compactMap { key in env[key].map { (key, $0) } }
    }
}

/// Sharing terminal output with Claude (*Laatste 50 regels naar Claude sturen*).
public enum TerminalShare {
    /// The last `count` lines with text, without trailing spaces and the empty lines at the end.
    public static func lastLines(of text: String, count: Int = 50) -> [String] {
        var lines = text.components(separatedBy: "\n").map { line in
            var copy = line
            while copy.last?.isWhitespace == true { copy.removeLast() }
            return copy
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
        return Array(lines.suffix(count))
    }

    /// The message to Claude, or nil when there is nothing to send.
    /// `inCheckout`: for the project chat, about the repo's own folder.
    public static func message(title: String, text: String, count: Int = 50, inCheckout: Bool = false) -> String? {
        let lines = lastLines(of: text, count: count)
        guard lines.contains(where: { !$0.isEmpty }) else { return nil }
        let fence = lines.contains { $0.hasPrefix("```") } ? "````" : "```"
        let intro = inCheckout
            ? localized("Output van ‘\(title)’ van Project draaien, in mijn eigen map (laatste \(lines.count) regels):")
            : localized("Output van de terminal ‘\(title)’ in deze worktree (laatste \(lines.count) regels):")
        return """
        \(intro)

        \(fence)
        \(lines.joined(separator: "\n"))
        \(fence)
        """
    }
}
