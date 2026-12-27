import Foundation

/// Which commands only read, for the project chat (Besluiten, *Projectchat*).
///
/// The CLI also asks about harmless commands: `cd <repo> && git log`, `git -C <other repo> status`, `awk`, or a line with a
/// comment above it (NOTES, *Projectchat: alleen lezen*). A command passes when Kestrel recognises every part of it. The chat
/// works in the user's own checkout, so unlike in `SafeCommandClassifier` nothing may write there: no test, build or `touch`.
/// What the user forbids Claude to read, the CLI refuses before it asks.
///
/// A program may say which version it is when it does that by itself (NOTES, *Projectchat: versies*): `node --version`, but
/// not `pnpm --version`, which first fetches and starts the pnpm that the repo names.
enum CodeReading {
    typealias Token = SafeCommandClassifier.Token

    static func reads(_ command: String, folders: [String]) -> Bool {
        guard let tokens = SafeCommandClassifier.tokenize(command, skipsComments: true, allowsVariables: false) else { return false }
        let commands = SafeCommandClassifier.simpleCommands(tokens)
        return !commands.isEmpty && commands.allSatisfy { reads($0, folders: folders) }
    }

    /// Print only their arguments, or something about the Mac that is no secret.
    private static let printing: Set<String> = [
        "echo", "printf", "tr", "date", "seq", "sleep", "basename", "dirname", "which", "type", "true", "false", "pwd",
    ]
    /// Read files; `SafeCommandClassifier` looks at their options.
    private static let readers: Set<String> = [
        "ls", "cat", "head", "tail", "wc", "file", "diff", "cmp", "cut", "nl", "column", "comm", "md5", "shasum", "stat", "du", "df", "realpath",
        "readlink", "test", "[", "sort", "uniq", "tree", "find", "sed", "grep", "egrep", "fgrep", "rg", "jq",
    ]
    /// Those whose first argument is a pattern or a script.
    private static let searchers: Set<String> = ["grep", "egrep", "fgrep", "rg", "jq", "sed"]
    private static let harmlessSettings: Set<String> = ["LC_ALL=C", "LANG=C", "NO_COLOR=1", "PAGER=cat", "GIT_PAGER=cat"]
    /// Programs that say which version they are without starting or fetching what the repo names, writing outside the
    /// temporary folder or reaching another machine, each with the arguments that ask it. Measured, not assumed (NOTES):
    /// a program is added only after that. `git` and `docker` have more forms, below.
    static let versions: [String: Set<[String]>] = [
        "node": [["--version"], ["-v"]],
        "npm": [["--version"], ["-v"]],
        "python3": [["--version"], ["-V"]],
        "ruby": [["--version"], ["-v"]],
        "swift": [["--version"]],
        "xcodebuild": [["-version"]],
        "docker": [["--version"], ["-v"]],
    ]
    /// "docker, git, node, …, xcodebuild (-version)", for Claude.
    static var versionList: String {
        let names = versions.map { name, forms in
            forms.contains(["--version"]) ? name : "\(name) (\(forms.flatMap { $0 }.sorted().joined(separator: " ")))"
        }
        return (names + ["git"]).sorted().joined(separator: ", ")
    }

    /// One command of a line, without the `&&`, `;` or `|` next to it.
    static func reads(_ simple: [Token], folders: [String]) -> Bool {
        guard let (all, inputs) = parts(simple), inputs.allSatisfy({ isInside($0, folders: folders) }) else { return false }
        let words = Array(all.drop { harmlessSettings.contains($0) })
        guard let name = words.first else { return false }
        let args = Array(words.dropFirst())
        switch name {
        case "git": return git(args, folders: folders)
        case "awk": return awk(args, folders: folders)
        // Without a folder it goes to the home folder.
        case "cd": return args.count == 1 && !args[0].hasPrefix("-") && isInside(args[0], folders: folders)
        case "jq" where args.contains(where: readsEnvironment): return false
        // Only by its name: `./node` is a file of the repo.
        case _ where versions[name]?.contains(args) == true: return true
        case "docker": return docker(args)
        case _ where printing.contains(name): return isSafe(words, folders: folders)
        case _ where readers.contains(name):
            // A lone `/` is a separator there (`cut -d /`); as a file it would be a folder.
            let given = ["cut", "sort"].contains(name) ? args.filter { $0 != "/" } : args
            let paths = searchers.contains(name) ? SafeCommandClassifier.withoutPattern(given) : given
            return paths.allSatisfy { staysInside($0, folders: folders) } && isSafe([name] + given, folders: folders)
        default: return false
        }
    }

    /// The words of a command, and the files it gets with `<`; nil when its output goes anywhere but to Claude or
    /// `/dev/null`.
    static func parts(_ simple: [Token]) -> (words: [String], inputs: [String])? {
        var words: [String] = []
        var inputs: [String] = []
        var index = 0
        while index < simple.count {
            switch simple[index] {
            case .word(let word):
                words.append(word)
            case .op(let op):
                index += 1
                guard index < simple.count, case .word(let target) = simple[index] else { return nil }
                if op == "<" {
                    inputs.append(target)
                } else {
                    let duplicates = op.hasSuffix(">&") && (Int(target) != nil || target == "-")
                    guard duplicates || (op.contains(">") && target == "/dev/null") else { return nil }
                }
            }
            index += 1
        }
        return (words, inputs)
    }

    // MARK: Options

    /// Whether its options are harmless too. Where the paths go is checked here, for all folders of the project, so for the
    /// classifier they become relative.
    private static func isSafe(_ words: [String], folders: [String]) -> Bool {
        let relative = words.map { word in spellings(folders).reduce(word) { $0.replacingOccurrences(of: $1, with: ".") } }
        return SafeCommandClassifier.classify(simple: relative.map(Token.word), worktree: folders.first ?? "").isSafe
    }

    /// A `jq` filter that shows the environment, which can hold keys, or loads another file. `.env` is a field.
    private static func readsEnvironment(_ arg: String) -> Bool {
        // Not `\b`: Swift sees no end of a word in `env.KEY`.
        !arg.hasSuffix(".json") && arg.contains(/(^|[^.\w])(env|import|include)(?!\w)|\$ENV/)
    }

    /// `awk` with a program that only prints: it can also run commands, write files and read others.
    private static func awk(_ args: [String], folders: [String]) -> Bool {
        var index = 0
        while index < args.count, args[index].hasPrefix("-") {
            guard args[index].hasPrefix("-F") || args[index].hasPrefix("-v") else { return false }
            index += args[index].count == 2 ? 2 : 1
        }
        guard index < args.count else { return false }
        let program = args[index].replacingOccurrences(of: "||", with: " ")
        guard !program.contains(/[|@]|\\\n|system|getline|ARGV|ARGC|ENVIRON|PROCINFO/) else { return false }
        // After a `print` it can be a redirect; before it, it compares.
        if let print = program.range(of: "print"), program[print.upperBound...].contains(">") { return false }
        return args[(index + 1)...].allSatisfy { staysInside($0, folders: folders) }
    }

    /// `docker version` and `docker info` ask the daemon what it is, and `--format` picks from the answer. An option
    /// before them can name another machine (`-H`, `--context`).
    private static func docker(_ args: [String]) -> Bool {
        guard let sub = args.first, ["version", "info"].contains(sub) else { return false }
        let options = Array(args.dropFirst())
        switch options.count {
        case 0: return true
        case 1: return options[0].hasPrefix("--format=")
        case 2: return ["--format", "-f"].contains(options[0])
        default: return false
        }
    }

    // MARK: Git

    private static let gitReaders: Set<String> = [
        "status", "diff", "log", "show", "rev-parse", "ls-files", "ls-tree", "blame", "describe", "shortlog", "show-ref", "for-each-ref",
        "merge-base", "rev-list", "cat-file", "grep", "name-rev", "diff-tree", "diff-index", "diff-files", "cherry", "range-diff", "whatchanged",
        "count-objects", "check-ignore",
    ]
    private static let listing: Set<String> = ["-l", "--list", "--merged", "--no-merged", "--contains", "--no-contains", "--points-at"]
    private static let listOptions: Set<String> = [
        "-a", "-r", "-v", "-vv", "-av", "-avv", "-n", "-i", "--all", "--remotes", "--verbose", "--show-current", "--sort", "--format", "--color",
        "--no-color", "--column", "--no-column", "--ignore-case", "--abbrev",
    ]

    private static func git(_ args: [String], folders: [String]) -> Bool {
        if args == ["--version"] || args == ["version"] { return true }
        var rest = args[...]
        while let first = rest.first, first.hasPrefix("-") {
            rest = rest.dropFirst()
            if first == "-C" {
                guard let path = rest.first, isInside(path, folders: folders) else { return false }
                rest = rest.dropFirst()
            } else if !["--no-pager", "-P", "--no-optional-locks"].contains(first) {
                // `-c core.fsmonitor=…`, `--exec-path` and the like make git run another program.
                return false
            }
        }
        guard let sub = rest.first else { return false }
        let options = Array(rest.dropFirst())
        guard (sub == "grep" ? SafeCommandClassifier.withoutPattern(options) : options).allSatisfy({ staysInside($0, folders: folders) }) else { return false }
        let names = options.filter { !$0.hasPrefix("-") }
        switch sub {
        case _ where gitReaders.contains(sub):
            // `git grep -O` opens what it finds in a program.
            return !SafeCommandClassifier.hasOption(options, long: ["--output"])
                && !(sub == "grep" && SafeCommandClassifier.hasOption(options, short: "O", long: ["--open-files-in-pager"]))
        case "branch", "tag":
            // With only a name it makes one.
            let given = Set(options.filter { $0.hasPrefix("-") }.map { String($0.prefix { $0 != "=" }) })
            return given.isSubset(of: listing.union(listOptions)) && (names.isEmpty || !given.isDisjoint(with: listing))
        case "remote": return options.isEmpty || options == ["-v"] || (options.count == 2 && options[0] == "get-url")
        case "stash": return ["list", "show"].contains(options.first)
        case "worktree": return options.first == "list"
        case "reflog": return options.first.map { $0 == "show" || $0.hasPrefix("-") } ?? true
        // One setting that holds no key; `http.extraHeader` can.
        case "config": return options.count == 2 && ["--get", "get"].contains(options[0]) && options[1].contains(/^(remote|branch|core|init|user)\./)
        case "symbolic-ref": return names.count == 1 && options.allSatisfy { !$0.hasPrefix("-") || ["--short", "-q", "--quiet"].contains($0) }
        default: return false
        }
    }

    // MARK: Paths

    /// An argument that names nothing outside the project, also as the value of an option (`--file=/x`, `-f/x`).
    private static func staysInside(_ arg: String, folders: [String]) -> Bool {
        guard arg.hasPrefix("-") else { return isInside(arg, folders: folders) }
        let value: Substring?
        if arg.hasPrefix("--") {
            value = arg.firstIndex(of: "=").map { arg[arg.index(after: $0)...] }
        } else {
            // The letters before it can be more options: `-nf/x`. A lone `/` is a separator.
            value = arg.firstIndex { "/~".contains($0) }.map { arg[$0...] }
            if value == "/" { return true }
        }
        return value.map { isInside(String($0), folders: folders) } ?? true
    }

    private static func isInside(_ path: String, folders: [String]) -> Bool {
        if path.isEmpty || path == "-" || path == "/dev/null" { return true }
        // zsh makes a path of `=name`: where that program is.
        guard !path.hasPrefix("=") else { return false }
        return folders.contains { SafeCommandClassifier.isInside(path, worktree: $0) }
    }

    /// The folders as they can stand in a command: `/tmp/x` is `/private/tmp/x`. The longest first, as one can be in another.
    private static func spellings(_ folders: [String]) -> [String] {
        Set(folders + folders.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }).filter { $0.count > 1 }.sorted { $0.count > $1.count }
    }
}
