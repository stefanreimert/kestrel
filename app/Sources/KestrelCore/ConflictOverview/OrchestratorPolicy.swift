import Foundation

/// What the orchestrator may run without asking: it only reads (SPEC, "Conflictoverzicht": grenzen; NOTES, "Orchestrator:
/// alleen lezen").
///
/// The CLI already lets read-only commands through by itself, but asks for `git -C <other folder> diff`. Kestrel
/// answers those: one plain `git` command, optionally with `-C <folder>` inside the repo or its worktree folder, with
/// a subcommand that only reads and no option that writes a file or runs a program. Everything else is refused.
public enum OrchestratorPolicy {
    /// Subcommands that only read the repository.
    static let readOnlyGit: Set<String> = [
        "diff", "log", "show", "rev-parse", "merge-base", "ls-files", "rev-list", "blame", "shortlog", "cat-file",
        "ls-tree", "describe", "name-rev", "diff-tree", "show-ref", "for-each-ref",
    ]

    /// Options that write a file or start another program.
    static let forbiddenPrefixes = ["--output", "--ext-diff", "--textconv", "--exec", "--open-files-in-pager", "-O", "--config"]

    /// Whether `command` is a read-only git command in one of `folders`.
    public static func allowsBash(_ command: String, folders: [URL]) -> Bool {
        guard let words = words(command), words.first == "git" else { return false }
        var rest = Array(words.dropFirst())
        // Global options before the subcommand: only -C <folder> and --no-pager.
        while let first = rest.first, first.hasPrefix("-") {
            switch first {
            case "-C":
                guard rest.count > 1, inside(rest[1], folders) else { return false }
                rest.removeFirst(2)
            case "--no-pager":
                rest.removeFirst()
            default:
                return false
            }
        }
        guard let subcommand = rest.first, readOnlyGit.contains(subcommand) else { return false }
        for argument in rest.dropFirst() {
            if argument == "-c" || forbiddenPrefixes.contains(where: { argument.hasPrefix($0) }) { return false }
        }
        return true
    }

    /// Splits a command into words with simple quoting; nil when it has shell syntax (pipes, redirects, `;`,
    /// substitutions, variables, globbing outside quotes, line breaks).
    static func words(_ command: String) -> [String]? {
        var words: [String] = []
        var current = ""
        var inWord = false
        var quote: Character?
        for ch in command {
            if let open = quote {
                if ch == open {
                    quote = nil
                } else {
                    if open == "\"" && (ch == "$" || ch == "`" || ch == "\\") { return nil }
                    current.append(ch)
                }
                continue
            }
            switch ch {
            case "'", "\"":
                quote = ch
                inWord = true
            case " ", "\t":
                if inWord { words.append(current) }
                current = ""
                inWord = false
            case ";", "&", "|", "<", ">", "$", "`", "\\", "(", ")", "{", "}", "*", "?", "[", "]", "!", "\n", "\r", "#":
                return nil
            default:
                current.append(ch)
                inWord = true
            }
        }
        guard quote == nil else { return nil }
        if inWord { words.append(current) }
        return words
    }

    static func inside(_ path: String, _ folders: [URL]) -> Bool {
        let expanded = (path as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { return false }
        let target = URL(fileURLWithPath: expanded).standardizedFileURL.path
        guard !target.split(separator: "/").contains("..") else { return false }
        return folders.contains { folder in
            let root = folder.standardizedFileURL.path
            return target == root || target.hasPrefix(root.hasSuffix("/") ? root : root + "/")
        }
    }
}
