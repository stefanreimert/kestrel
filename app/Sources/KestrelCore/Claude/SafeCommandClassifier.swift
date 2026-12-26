import Foundation

/// Whether a request may be approved from a notification, without opening the app.
public enum CommandSafety: Sendable, Equatable {
    case safe
    /// Approve in the app only; the reason is shown on the card and in the notification.
    case unsafe(String)

    public var isSafe: Bool { self == .safe }

    public var reason: String? {
        if case .unsafe(let reason) = self { return reason }
        return nil
    }
}

/// Decides what may be approved from a notification (Besluiten, *Geen keuzes voor toestemming*).
///
/// Deleting, pushing, installing and network access are never safe, and neither is anything it does not
/// recognise: a command is safe only when every part of it is on the list below. Shell constructs it cannot
/// check (command substitution, subshells, here-documents, background jobs) make the whole command unsafe.
/// Neither is an option that makes a harmless program run another one or write a file (`git -c`, `sort -o`), nor
/// reading the contents of files outside the worktree. Tests, builds and linters run the code of the repo itself.
public enum SafeCommandClassifier {
    public static var deletes: String { localized("Verwijdert bestanden") }
    public static var installs: String { localized("Installeert software") }
    public static var network: String { localized("Gebruikt het netwerk") }
    public static var changesGitHub: String { localized("Verandert iets op GitHub") }
    public static var pushes: String { localized("Pusht naar een remote") }
    public static var discards: String { localized("Kan wijzigingen weggooien") }
    public static var admin: String { localized("Vraagt beheerdersrechten") }
    public static var outside: String { localized("Schrijft buiten de worktree") }
    public static var readsOutside: String { localized("Leest buiten de worktree") }
    public static var unchecked: String { localized("Commando dat niet te controleren is") }
    public static var unknown: String { localized("Niet als veilig herkend") }
    public static var conversation: String { localized("Vraag of plan van Claude") }

    public static func classify(_ request: PermissionRequest, worktree: String) -> CommandSafety {
        switch request.toolName {
        case "Bash":
            if request.gitHubWriting != nil { return .unsafe(changesGitHub) }
            return classify(command: request.command ?? "", worktree: worktree)
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            guard let path = request.filePath else { return .unsafe(unknown) }
            return isInside(path, worktree: worktree) ? .safe : .unsafe(outside)
        case "WebFetch", "WebSearch":
            return .unsafe(network)
        case "AskUserQuestion", "ExitPlanMode", "EnterPlanMode":
            return .unsafe(conversation)
        default:
            return .unsafe(unknown)
        }
    }

    public static func classify(command: String, worktree: String) -> CommandSafety {
        guard let tokens = tokenize(command) else { return .unsafe(unchecked) }
        let verdicts = simpleCommands(tokens).map { classify(simple: $0, worktree: worktree) }
        guard !verdicts.isEmpty else { return .unsafe(unknown) }
        // The most serious reason wins, so "rm" is reported over an unknown command next to it.
        let reasons = verdicts.compactMap(\.reason)
        for reason in [deletes, pushes, installs, network, admin, discards, outside, readsOutside, unchecked] where reasons.contains(reason) {
            return .unsafe(reason)
        }
        return reasons.first.map { .unsafe($0) } ?? .safe
    }

    /// The commands of a line, without the `&&`, `||`, `;` and `|` between them.
    static func simpleCommands(_ tokens: [Token]) -> [[Token]] {
        tokens.split { token in
            if case .op(let op) = token { return ["&&", "||", ";", "|"].contains(op) }
            return false
        }.map(Array.init)
    }

    // MARK: One simple command

    static func classify(simple tokens: [Token], worktree: String) -> CommandSafety {
        var words: [String] = []
        var index = 0
        while index < tokens.count {
            switch tokens[index] {
            case .word(let word):
                words.append(word)
            case .op(let op):
                index += 1
                guard index < tokens.count, case .word(let target) = tokens[index] else { return .unsafe(unchecked) }
                if op == "<" {
                    guard !isOutsideRead(target, worktree: worktree) else { return .unsafe(readsOutside) }
                    break
                }
                if op.hasSuffix("&") || op == ">&" {
                    // Duplicating a descriptor (2>&1) writes nothing.
                    guard Int(target) != nil || target == "-" else { return .unsafe(unchecked) }
                    break
                }
                guard target == "/dev/null" || isInside(target, worktree: worktree) else { return .unsafe(outside) }
            }
            index += 1
        }
        // Leading `NAME=value` assignments: many variables (PATH, GIT_EXTERNAL_DIFF, NODE_OPTIONS) make a command run
        // something else, so only known ones pass. Without a command they would last for what follows.
        var assigns = false
        while let first = words.first, first.range(of: #"^[A-Za-z_][A-Za-z0-9_]*\+?="#, options: .regularExpression) != nil {
            guard let name = first.split(separator: "=").first, harmlessVariables.contains(String(name)) else { return .unsafe(unknown) }
            assigns = true
            words.removeFirst()
        }
        guard let first = words.first else { return assigns ? .unsafe(unknown) : .safe }
        // `./ls` is not `ls`: with a path, only programs from the system's own folders count by their name.
        let name = first.split(separator: "/").last.map(String.init) ?? first
        if first.contains("/"), !removing.contains(name), !systemFolders.contains(String(first.dropLast(name.count))) {
            return .unsafe(unknown)
        }
        let args = Array(words.dropFirst())
        return classify(name: name, args: args, worktree: worktree)
    }

    private static let harmlessVariables: Set<String> = [
        "CI", "NO_COLOR", "FORCE_COLOR", "CLICOLOR", "TERM", "TZ", "LANG", "LC_ALL", "LC_CTYPE", "NODE_ENV", "COLUMNS",
    ]
    private static let systemFolders: Set<String> = ["/bin/", "/usr/bin/", "/usr/local/bin/", "/opt/homebrew/bin/"]
    /// Shows no file contents: names, sizes, or only its arguments.
    private static let readOnly: Set<String> = [
        "ls", "echo", "pwd", "which", "type", "whereis", "date", "stat", "du", "df", "tr", "basename", "dirname",
        "realpath", "readlink", "true", "false", "test", "[", "sleep", "seq",
    ]
    /// Shows the contents of the files it gets.
    private static let readers: Set<String> = [
        "cat", "head", "tail", "wc", "diff", "cmp", "cut", "nl", "column", "comm", "md5", "shasum", "otool",
    ]
    /// Readers whose first argument is a pattern or filter instead of a file.
    private static let searchers: Set<String> = ["grep", "egrep", "fgrep", "rg", "ag", "jq"]
    private static let removing: Set<String> = ["rm", "rmdir", "unlink", "shred", "srm", "trash"]
    private static let installing: Set<String> = [
        "brew", "pip", "pip3", "pipx", "gem", "apt", "apt-get", "port", "mas", "softwareupdate", "installer",
        "npx", "bunx", "pnpx", "uvx", "corepack",
    ]
    private static let networking: Set<String> = [
        "curl", "wget", "ssh", "scp", "sftp", "rsync", "nc", "ncat", "netcat", "telnet", "ftp", "ping", "dig",
        "nslookup", "host", "http", "https", "gh", "aws", "gcloud", "az", "docker", "kubectl", "open",
    ]
    private static let elevated: Set<String> = ["sudo", "su", "doas"]
    /// Linters, formatters and type checkers that only read or rewrite files in the project.
    private static let checkers: Set<String> = [
        "tsc", "eslint", "prettier", "vitest", "jest", "mypy", "ruff", "black", "flake8", "pytest", "swiftlint",
        "swiftformat",
    ]
    private static let scriptNames = ["test", "lint", "build", "typecheck", "type-check", "check", "format", "fmt", "tsc"]

    private static func classify(name: String, args: [String], worktree: String) -> CommandSafety {
        if removing.contains(name) { return .unsafe(deletes) }
        if installing.contains(name) { return .unsafe(installs) }
        if networking.contains(name) { return .unsafe(network) }
        if elevated.contains(name) { return .unsafe(admin) }
        if readOnly.contains(name) { return .safe }
        if readers.contains(name) || checkers.contains(name) { return reading(args, worktree: worktree) }
        if searchers.contains(name) {
            // `rg --pre`, `rg --hostname-bin` and `ag --pager` run a program.
            if hasOption(args, long: ["--pre", "--hostname-bin", "--pager"]) { return .unsafe(unchecked) }
            return reading(withoutPattern(args), worktree: worktree)
        }

        switch name {
        case "printf":
            // `printf -v PATH …` sets a variable.
            return args.first?.hasPrefix("-") == true ? .unsafe(unchecked) : .safe
        case "sort":
            if hasOption(args, short: "o", long: ["--output", "--compress-program"]) { return .unsafe(unchecked) }
            // A lone `/` is the separator of `-t /`; as a file it would be a folder, which sort cannot read.
            return reading(args.filter { $0 != "/" }, worktree: worktree)
        case "tree":
            return hasOption(args, short: "oR", long: ["--output"]) ? .unsafe(unchecked) : .safe
        case "uniq":
            // A second file is the output.
            if args.filter({ !$0.hasPrefix("-") }).count > 1 { return .unsafe(unchecked) }
            return reading(args, worktree: worktree)
        case "lipo":
            let reads = args.contains { ["-info", "-archs", "-detailed_info"].contains($0) }
            guard reads, !args.contains("-output"), !args.contains("-o") else { return .unsafe(unchecked) }
            return reading(args, worktree: worktree)
        case "plutil":
            guard ["-p", "-lint"].contains(args.first ?? ""), !args.contains("-o") else { return .unsafe(unchecked) }
            return reading(args, worktree: worktree)
        case "file":
            // `-C` writes a compiled list of file types.
            return hasOption(args, short: "C", long: ["--compile"]) ? .unsafe(unchecked) : reading(args, worktree: worktree)
        case "mkdir", "touch", "cd":
            let paths = args.filter { !$0.hasPrefix("-") }
            // `cd` by itself goes to the home folder, and `cd -` to where it was.
            if name == "cd", paths.isEmpty { return .unsafe(outside) }
            return paths.allSatisfy { isInside($0, worktree: worktree) } ? .safe : .unsafe(outside)
        case "find":
            if args.contains("-delete") { return .unsafe(deletes) }
            let running: Set<String> = ["-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls"]
            return args.contains(where: running.contains) ? .unsafe(unknown) : .safe
        case "sed":
            return sed(args, worktree: worktree)
        case "git":
            return git(args, worktree: worktree)
        case "swift":
            return ["build", "test"].contains(args.first ?? "") ? reading(args, worktree: worktree) : (args.first == "package" ? .unsafe(network) : .unsafe(unknown))
        case "npm", "pnpm", "yarn", "bun":
            let verdict = packageManager(name, args)
            return verdict.isSafe ? reading(args, worktree: worktree) : verdict
        case "python", "python3":
            guard args.count >= 2, args[0] == "-m", ["pytest", "unittest", "mypy", "ruff", "black"].contains(args[1]) else {
                return .unsafe(unknown)
            }
            return reading(args, worktree: worktree)
        case "go":
            if ["get", "install"].contains(args.first ?? "") { return .unsafe(installs) }
            return ["test", "vet", "build", "fmt"].contains(args.first ?? "") ? reading(args, worktree: worktree) : .unsafe(unknown)
        case "cargo":
            if args.first == "install" { return .unsafe(installs) }
            return ["test", "check", "build", "clippy", "fmt"].contains(args.first ?? "") ? reading(args, worktree: worktree) : .unsafe(unknown)
        default:
            return .unsafe(unknown)
        }
    }

    private static func git(_ args: [String], worktree: String) -> CommandSafety {
        var rest = args[...]
        // Options before the subcommand: `-C <path>`, `-c key=value`, `--no-pager`.
        while let first = rest.first, first.hasPrefix("-") {
            rest = rest.dropFirst()
            if first == "-C" {
                guard let path = rest.first, isInside(path, worktree: worktree) else { return .unsafe(outside) }
                rest = rest.dropFirst()
            } else if !["--no-pager", "-P", "--no-optional-locks", "--version"].contains(first) {
                // `-c core.fsmonitor=…`, `--exec-path` and the like make git run another program.
                return .unsafe(unchecked)
            }
        }
        guard let sub = rest.first else { return .safe }
        let options = Array(rest.dropFirst())
        switch sub {
        case "commit":
            // The message is free text; only a message from a file reads one.
            for (index, option) in options.enumerated() where ["-F", "--file", "-t", "--template"].contains(option) {
                if index + 1 < options.count, isOutsideRead(options[index + 1], worktree: worktree) { return .unsafe(readsOutside) }
            }
            let attached = options.filter { $0.hasPrefix("--file=") || $0.hasPrefix("--template=") || $0.hasPrefix("-F") }
            return reading(attached, worktree: worktree)
        case "grep":
            // `-O` opens the files in a program.
            if hasOption(options, short: "O", long: ["--open-files-in-pager"]) { return .unsafe(unchecked) }
            return reading(withoutPattern(options), worktree: worktree)
        case "status", "diff", "log", "show", "add", "rev-parse", "ls-files", "blame", "describe", "shortlog", "show-ref",
             "merge-base", "rev-list", "cat-file":
            if hasOption(options, long: ["--output"]) { return .unsafe(unchecked) }
            // `git diff` also compares files outside the repo.
            return reading(options, worktree: worktree)
        case "branch":
            let destructive: Set<String> = ["-d", "-D", "--delete", "-m", "-M", "--move", "-f", "--force", "-c", "-C"]
            return options.contains(where: destructive.contains) ? .unsafe(discards) : .safe
        case "switch":
            return options.contains { ["-f", "--force", "--discard-changes"].contains($0) } ? .unsafe(discards) : .safe
        case "checkout":
            return options.first == "-b" ? .safe : .unsafe(discards)
        case "stash":
            return ["list", "show"].contains(options.first ?? "") ? .safe : .unsafe(discards)
        case "restore", "reset", "clean", "rm", "rebase", "worktree", "gc", "prune", "filter-branch":
            return .unsafe(sub == "rm" || sub == "clean" ? deletes : discards)
        case "push":
            return .unsafe(pushes)
        case "pull", "fetch", "clone", "remote", "submodule", "ls-remote", "send-email":
            return .unsafe(network)
        default:
            return .unsafe(unknown)
        }
    }

    private static func packageManager(_ name: String, _ args: [String]) -> CommandSafety {
        guard let sub = args.first else { return name == "yarn" ? .unsafe(installs) : .unsafe(unknown) }
        let installing: Set<String> = [
            "install", "i", "ci", "add", "remove", "rm", "uninstall", "un", "update", "up", "upgrade", "link",
            "dlx", "exec", "x", "create", "init", "publish",
        ]
        if installing.contains(sub) { return sub == "publish" ? .unsafe(network) : .unsafe(installs) }
        if sub == "test" || sub == "t" { return .safe }
        // `npm run test:e2e`, and `yarn lint` without `run`.
        let script = sub == "run" || sub == "run-script" ? (args.dropFirst().first ?? "") : (name == "npm" ? "" : sub)
        let known = scriptNames.contains { script == $0 || script.hasPrefix($0 + ":") || script.hasPrefix($0 + "-") }
        return known ? .safe : .unsafe(unknown)
    }

    /// Only printing or deleting lines and plain substitutions: a sed script can also write files (`w`, `s/a/b/w x`) and,
    /// with GNU sed, run commands (`e`).
    private static func sed(_ args: [String], worktree: String) -> CommandSafety {
        var scripts: [String] = []
        var files: [String] = []
        var index = 0
        while index < args.count {
            let arg = args[index]
            if arg == "-e" {
                index += 1
                guard index < args.count else { return .unsafe(unknown) }
                scripts.append(args[index])
            } else if arg.hasPrefix("-") {
                guard ["-n", "-E", "-r", "-u", "-nE", "-En", "-nr"].contains(arg) else { return .unsafe(unknown) }
            } else {
                files.append(arg)
            }
            index += 1
        }
        if scripts.isEmpty, !files.isEmpty { scripts.append(files.removeFirst()) }
        let address = #"(\d+|\$)?(,(\d+|\$))?"#
        let harmless = [
            "^\(address)[pdq=](; *\(address)[pdq=])*;?$",
            #"^/[^/\n]*/(,/[^/\n]*/)?[pd]$"#,
            "^\(address)" + #"s([/|#,])((?!\4).)*\4((?!\4).)*\4[gpI0-9]*$"#,
        ]
        guard scripts.allSatisfy({ script in
            harmless.contains { script.range(of: $0, options: .regularExpression) != nil }
        }) else { return .unsafe(unknown) }
        return reading(files, worktree: worktree)
    }

    // MARK: Options

    /// Whether one of these options is used: a letter also in a cluster (`-uo`), a long option also shortened
    /// (`--outp=x`), as getopt and git accept it.
    static func hasOption(_ args: [String], short: String = "", long: [String]) -> Bool {
        args.contains { arg in
            if arg.hasPrefix("--") {
                let name = arg.split(separator: "=", omittingEmptySubsequences: false)[0]
                return name.count > 2 && long.contains { $0.hasPrefix(name) }
            }
            return arg.hasPrefix("-") && arg.contains(where: short.contains)
        }
    }

    /// The arguments without the pattern of `grep` or the filter of `jq`, which can look like a path. With `-e` or
    /// `-f` in play every argument stays, because the first one may be a file.
    static func withoutPattern(_ args: [String]) -> [String] {
        let end = args.firstIndex(of: "--") ?? args.count
        let options = args[..<end].filter { $0.hasPrefix("-") }
        let given = options.contains { option in
            option.hasPrefix("--") ? option.hasPrefix("--re") || option.hasPrefix("--f") : option.contains { "ef".contains($0) }
        }
        guard !given else { return args }
        var rest = args
        if let first = args[..<end].firstIndex(where: { !$0.hasPrefix("-") }) {
            rest.remove(at: first)
        } else if end + 1 < args.count {
            rest.remove(at: end + 1)
        }
        return rest
    }

    // MARK: Paths

    private static func reading(_ args: [String], worktree: String) -> CommandSafety {
        args.contains { isOutsideRead($0, worktree: worktree) } ? .unsafe(readsOutside) : .safe
    }

    /// An argument that may name a file outside the worktree, also as the value of an option (`--file=/x`, `-f/x`).
    /// Temporary folders are fine: Claude Code keeps its own output there.
    private static func isOutsideRead(_ arg: String, worktree: String) -> Bool {
        var values = [arg]
        if arg.hasPrefix("-") {
            values = arg.count > 3 && !arg.hasPrefix("--") ? [String(arg.dropFirst(2))] : []
            if let equals = arg.firstIndex(of: "=") { values.append(String(arg[arg.index(after: equals)...])) }
        }
        return values.contains { value in
            guard !value.isEmpty, value != "/dev/null", !isInside(value, worktree: worktree) else { return false }
            return !["/tmp", "/private/tmp"].contains { isInside(value, worktree: $0) }
        }
    }

    /// A path that stays inside the worktree: relative without `..`, or absolute under the worktree.
    /// Variables and `~` count as outside, because they are not known here.
    public static func isInside(_ path: String, worktree: String) -> Bool {
        guard !path.isEmpty, !path.contains("$"), !path.hasPrefix("~") else { return false }
        let components = path.split(separator: "/", omittingEmptySubsequences: true)
        guard !components.contains("..") else { return false }
        guard path.hasPrefix("/") else { return true }
        let roots = [worktree, URL(fileURLWithPath: worktree).resolvingSymlinksInPath().path].map {
            $0.hasSuffix("/") ? String($0.dropLast()) : $0
        }
        let standardized = URL(fileURLWithPath: path).standardized.path
        return roots.contains { !$0.isEmpty && (standardized == $0 || standardized.hasPrefix($0 + "/")) }
    }

    // MARK: Tokens

    enum Token: Equatable {
        case word(String)
        case op(String)
    }

    /// Splits a command line like a shell would, as far as needed here; nil for what cannot be checked.
    ///
    /// `skipsComments`: leaves out what a shell does not run after a `#`. Without it such a command is not recognised.
    /// `allowsVariables`: false when what the command prints matters too, because a variable can hold a key.
    static func tokenize(_ text: String, skipsComments: Bool = false, allowsVariables: Bool = true) -> [Token]? {
        // A shell reads code points. `\r\n`, or a quote with an accent on it, is one `Character` here, so the end of the line
        // or the quote in it would go unseen. An accent on a letter or digit, as in a decomposed file name, does no harm.
        guard text.allSatisfy({ character in
            let scalars = character.unicodeScalars
            guard scalars.count > 1, let first = scalars.first, first.isASCII else { return true }
            return Character(first).isLetter || Character(first).isNumber
        }) else { return nil }
        var tokens: [Token] = []
        var word = ""
        var inWord = false
        let chars = Array(text)
        var i = 0
        /// Whether the `$` at `index` is one that a shell fills in; in `"foo$"` it is just a character.
        func isVariable(at index: Int) -> Bool {
            guard !allowsVariables, index + 1 < chars.count else { return false }
            return chars[index + 1].isLetter || chars[index + 1].isNumber || "_{*@#?!$-[".contains(chars[index + 1])
        }
        func endWord() {
            if inWord { tokens.append(.word(word)) }
            word = ""
            inWord = false
        }
        while i < chars.count {
            let c = chars[i]
            let next: Character? = i + 1 < chars.count ? chars[i + 1] : nil
            switch c {
            case " ", "\t":
                endWord()
            case "\n":
                endWord()
                tokens.append(.op(";"))
            case "#" where skipsComments && !inWord:
                while i + 1 < chars.count, chars[i + 1] != "\n" { i += 1 }
            case "\\":
                guard let next else { return nil }
                if next != "\n" {
                    word.append(next)
                    inWord = true
                }
                i += 1
            case "'":
                guard let close = chars[(i + 1)...].firstIndex(of: "'") else { return nil }
                word += String(chars[(i + 1)..<close])
                inWord = true
                i = close
            case "\"":
                var j = i + 1
                var closed = false
                while j < chars.count {
                    if chars[j] == "\\", j + 1 < chars.count {
                        word.append(chars[j + 1])
                        j += 2
                        continue
                    }
                    if chars[j] == "\"" { closed = true; break }
                    if chars[j] == "`" || (chars[j] == "$" && j + 1 < chars.count && chars[j + 1] == "(") { return nil }
                    if chars[j] == "$", isVariable(at: j) { return nil }
                    word.append(chars[j])
                    j += 1
                }
                guard closed else { return nil }
                inWord = true
                i = j
            case "`", "(", ")", "{", "}":
                return nil
            case "$":
                // `$'…'` and `$"…"` hide what the word becomes (`$'\x2do'` is `-o`).
                if next == "(" || next == "'" || next == "\"" || isVariable(at: i) { return nil }
                word.append(c)
                inWord = true
            case "&":
                if next == "&" {
                    endWord()
                    tokens.append(.op("&&"))
                    i += 1
                } else if next == ">" {
                    // `&>file` and `&>>file`: stdout and stderr to a file.
                    endWord()
                    if i + 2 < chars.count, chars[i + 2] == ">" {
                        tokens.append(.op("&>>"))
                        i += 2
                    } else {
                        tokens.append(.op("&>"))
                        i += 1
                    }
                } else {
                    // A background job.
                    return nil
                }
            case "|":
                endWord()
                if next == "|" {
                    tokens.append(.op("||"))
                    i += 1
                } else {
                    tokens.append(.op("|"))
                }
            case ";":
                endWord()
                tokens.append(.op(";"))
            case "<":
                if next == "<" || next == "(" { return nil }
                endWord()
                tokens.append(.op("<"))
            case ">":
                if next == "(" { return nil }
                // `2>` and `2>>`: a descriptor number right before the arrow belongs to it.
                var op = ">"
                if inWord, !word.isEmpty, word.allSatisfy(\.isNumber) {
                    op = word + ">"
                    word = ""
                    inWord = false
                } else {
                    endWord()
                }
                if next == ">" {
                    op += ">"
                    i += 1
                } else if next == "&" {
                    op += "&"
                    i += 1
                }
                tokens.append(.op(op))
            default:
                word.append(c)
                inWord = true
            }
            i += 1
        }
        endWord()
        return tokens
    }
}
