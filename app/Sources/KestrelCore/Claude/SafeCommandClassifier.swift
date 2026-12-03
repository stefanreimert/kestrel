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

/// Decides what may be approved from a notification (SPEC, Besluiten: "Goedkeuren vanuit een melding").
///
/// Deleting, pushing, installing and network access are never safe, and neither is anything it does not
/// recognise: a command is safe only when every part of it is on the list below. Shell constructs it cannot
/// check (command substitution, subshells, here-documents, background jobs) make the whole command unsafe.
public enum SafeCommandClassifier {
    public static var deletes: String { localized("Verwijdert bestanden") }
    public static var installs: String { localized("Installeert software") }
    public static var network: String { localized("Gebruikt het netwerk") }
    public static var pushes: String { localized("Pusht naar een remote") }
    public static var discards: String { localized("Kan wijzigingen weggooien") }
    public static var admin: String { localized("Vraagt beheerdersrechten") }
    public static var outside: String { localized("Schrijft buiten de worktree") }
    public static var unchecked: String { localized("Commando dat niet te controleren is") }
    public static var unknown: String { localized("Niet als veilig herkend") }
    public static var conversation: String { localized("Vraag of plan van Claude") }

    public static func classify(_ request: PermissionRequest, worktree: String) -> CommandSafety {
        switch request.toolName {
        case "Bash":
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
        var current: [Token] = []
        var verdicts: [CommandSafety] = []
        for token in tokens + [.op(";")] {
            if case .op(let op) = token, ["&&", "||", ";", "|"].contains(op) {
                if !current.isEmpty { verdicts.append(classify(simple: current, worktree: worktree)) }
                current = []
            } else {
                current.append(token)
            }
        }
        guard !verdicts.isEmpty else { return .unsafe(unknown) }
        // The most serious reason wins, so "rm" is reported over an unknown command next to it.
        let reasons = verdicts.compactMap(\.reason)
        for reason in [deletes, pushes, installs, network, admin, discards, outside, unchecked] where reasons.contains(reason) {
            return .unsafe(reason)
        }
        return reasons.first.map { .unsafe($0) } ?? .safe
    }

    // MARK: One simple command

    private static func classify(simple tokens: [Token], worktree: String) -> CommandSafety {
        var words: [String] = []
        var index = 0
        while index < tokens.count {
            switch tokens[index] {
            case .word(let word):
                words.append(word)
            case .op(let op):
                index += 1
                guard index < tokens.count, case .word(let target) = tokens[index] else { return .unsafe(unchecked) }
                if op == "<" { break }
                if op.hasSuffix("&") || op == ">&" {
                    // Duplicating a descriptor (2>&1) writes nothing.
                    guard Int(target) != nil || target == "-" else { return .unsafe(unchecked) }
                    break
                }
                guard target == "/dev/null" || isInside(target, worktree: worktree) else { return .unsafe(outside) }
            }
            index += 1
        }
        // Leading `NAME=value` assignments only set the environment of the command.
        while let first = words.first, first.range(of: #"^[A-Za-z_][A-Za-z0-9_]*="#, options: .regularExpression) != nil {
            words.removeFirst()
        }
        guard let first = words.first else { return .safe }
        let name = first.split(separator: "/").last.map(String.init) ?? first
        let args = Array(words.dropFirst())
        return classify(name: name, args: args, worktree: worktree)
    }

    private static let readOnly: Set<String> = [
        "ls", "cat", "head", "tail", "wc", "grep", "egrep", "fgrep", "rg", "ag", "echo", "printf", "pwd", "which",
        "type", "whereis", "date", "file", "stat", "du", "df", "diff", "cmp", "sort", "uniq", "cut", "tr", "jq",
        "basename", "dirname", "realpath", "readlink", "true", "false", "test", "[", "sleep", "tree", "nl",
        "column", "comm", "seq", "md5", "shasum", "otool", "lipo", "plutil",
    ]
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
        if readOnly.contains(name) || checkers.contains(name) { return .safe }

        switch name {
        case "mkdir", "touch", "cd":
            let paths = args.filter { !$0.hasPrefix("-") }
            return paths.allSatisfy { isInside($0, worktree: worktree) } ? .safe : .unsafe(outside)
        case "find":
            if args.contains("-delete") { return .unsafe(deletes) }
            let running: Set<String> = ["-exec", "-execdir", "-ok", "-okdir", "-fprint", "-fprint0", "-fprintf", "-fls"]
            return args.contains(where: running.contains) ? .unsafe(unknown) : .safe
        case "sed":
            return args.contains { $0.hasPrefix("-i") || $0 == "--in-place" } ? .unsafe(unknown) : .safe
        case "git":
            return git(args, worktree: worktree)
        case "swift":
            return ["build", "test"].contains(args.first ?? "") ? .safe : (args.first == "package" ? .unsafe(network) : .unsafe(unknown))
        case "npm", "pnpm", "yarn", "bun":
            return packageManager(name, args)
        case "python", "python3":
            guard args.count >= 2, args[0] == "-m", ["pytest", "unittest", "mypy", "ruff", "black"].contains(args[1]) else {
                return .unsafe(unknown)
            }
            return .safe
        case "go":
            if ["get", "install"].contains(args.first ?? "") { return .unsafe(installs) }
            return ["test", "vet", "build", "fmt"].contains(args.first ?? "") ? .safe : .unsafe(unknown)
        case "cargo":
            if args.first == "install" { return .unsafe(installs) }
            return ["test", "check", "build", "clippy", "fmt"].contains(args.first ?? "") ? .safe : .unsafe(unknown)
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
            } else if first == "-c" {
                rest = rest.dropFirst()
            }
        }
        guard let sub = rest.first else { return .safe }
        let options = Array(rest.dropFirst())
        switch sub {
        case "status", "diff", "log", "show", "add", "commit", "rev-parse", "ls-files", "blame", "describe", "grep",
             "shortlog", "show-ref", "merge-base", "rev-list", "cat-file":
            return .safe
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

    // MARK: Paths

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
    static func tokenize(_ text: String) -> [Token]? {
        var tokens: [Token] = []
        var word = ""
        var inWord = false
        let chars = Array(text)
        var i = 0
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
                    word.append(chars[j])
                    j += 1
                }
                guard closed else { return nil }
                inWord = true
                i = j
            case "`", "(", ")", "{", "}":
                return nil
            case "$":
                if next == "(" { return nil }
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
