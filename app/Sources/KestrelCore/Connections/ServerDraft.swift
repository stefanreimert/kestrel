import Foundation

/// An MCP server as the user adds it to Claude Code from Kestrel (Besluiten, *Koppelingen toevoegen en verwijderen*):
/// filled in by hand, or read from what its maker gives (`ServerText`). It can hold keys: it goes to Claude Code over
/// stdin, and in no log and no database.
public struct ServerDraft: Sendable, Equatable {
    public enum Kind: Sendable, CaseIterable {
        /// A server elsewhere, by its address.
        case web
        /// A program on this Mac.
        case program
    }

    /// A header or an environment variable.
    public struct Pair: Sendable, Equatable, Identifiable {
        public let id = UUID()
        public var name: String
        public var value: String

        public init(name: String = "", value: String = "") {
            self.name = name
            self.value = value
        }

        public static func == (a: Pair, b: Pair) -> Bool { a.name == b.name && a.value == b.value }

        var isEmpty: Bool { name.trimmed.isEmpty && value.trimmed.isEmpty }

        /// The maker's example is still there: "YOUR_API_KEY", "<token>".
        public var isExample: Bool {
            value.trimmed.wholeMatch(of: /(?i)(bearer\s+|token\s+|basic\s+)?(<.*>|\$\{input:.*\}|.*\byour[-_ ].*|x{3,}|\.{3}|…)/) != nil
        }
    }

    public var name = ""
    public var kind = Kind.web
    public var address = ""
    public var headers: [Pair] = []
    /// The program with its arguments, on one line as in a terminal.
    public var command = ""
    public var variables: [Pair] = []
    /// How to talk to a web server: `http`, which also finds out about `sse` by itself, unless its maker says otherwise.
    var transport = "http"
    /// The other settings that came with it and that Claude Code knows, such as `timeout`.
    public internal(set) var rest: [String: JSONValue] = [:]
    /// The maker's line is for all projects (`--scope user`).
    public internal(set) var isForEverywhere = false

    public init() {}

    // MARK: Checking

    /// Names Claude Code keeps for itself, and that of Kestrel's own tools.
    static let reserved = ["workspace", "claude-in-chrome", "computer-use", AgentHost.serverName]

    public var nameProblem: String? {
        let name = name.trimmed
        guard name.wholeMatch(of: /[A-Za-z0-9_][A-Za-z0-9_-]*/) != nil else {
            return localized("Een naam heeft alleen letters, cijfers, - en _.")
        }
        guard !Self.reserved.contains(name.lowercased()) else { return localized("Die naam is bezet. Kies een andere.") }
        return nil
    }

    public var addressProblem: String? {
        guard kind == .web else { return nil }
        guard let url = URL(string: address.trimmed), let scheme = url.scheme?.lowercased(), url.host()?.isEmpty == false,
              ["https", "http", "wss", "ws"].contains(scheme) else {
            return localized("Vul een volledig webadres in, met https:// ervoor.")
        }
        return nil
    }

    /// Others on the network could read along, and take a key.
    public var isUnprotected: Bool {
        guard kind == .web, addressProblem == nil, let url = URL(string: address.trimmed) else { return false }
        return ["http", "ws"].contains(url.scheme?.lowercased() ?? "") && !["localhost", "127.0.0.1", "[::1]", "::1"].contains(url.host() ?? "")
    }

    public var commandProblem: String? {
        guard kind == .program else { return nil }
        do {
            return try ShellWords.split(command).isEmpty ? localized("Vul het commando in dat de server start.") : nil
        } catch {
            return Self.text(error)
        }
    }

    public var pairsProblem: String? {
        for pair in (kind == .web ? headers : variables) where !pair.isEmpty {
            let name = pair.name.trimmed
            if name.isEmpty { return localized("Bij ‘\(pair.value.trimmed.prefix(20))’ staat nog geen naam.") }
            let isGood = kind == .web ? name.wholeMatch(of: /[A-Za-z0-9!#$%&'*+.^_`|~-]+/) != nil
                : name.wholeMatch(of: /[A-Za-z_][A-Za-z0-9_]*/) != nil
            if !isGood { return localized("‘\(name)’ kan geen naam zijn.") }
            if pair.value.trimmed.contains(where: \.isNewline) { return localized("‘\(name)’ mag maar één regel zijn.") }
        }
        return nil
    }

    public var isComplete: Bool {
        nameProblem == nil && addressProblem == nil && commandProblem == nil && pairsProblem == nil
    }

    static func text(_ problem: ShellWords.Problem) -> String {
        switch problem {
        case .openQuote: localized("Er staat een aanhalingsteken te veel of te weinig in.")
        case .runsACommand: localized("Er staat een commando in tussen $( ) of ` `. Dat voert Kestrel niet uit: vul zelf in wat er moet staan.")
        }
    }

    // MARK: For Claude Code

    /// The server as Claude Code keeps it, for `claude mcp add-json`; nil when something is not right.
    var config: JSONValue? {
        guard isComplete, let words = try? ShellWords.split(command) else { return nil }
        var object = rest
        // A key that is pasted often has a space or a newline after it, which Claude Code would keep.
        func pairs(_ list: [Pair]) -> JSONValue? {
            let filled = list.filter { !$0.isEmpty }
            return filled.isEmpty ? nil
                : .object(Dictionary(filled.map { ($0.name.trimmed, .string($0.value.trimmed)) }, uniquingKeysWith: { $1 }))
        }
        switch kind {
        case .web:
            object["type"] = .string(transport)
            object["url"] = .string(address.trimmed)
            object["headers"] = pairs(headers)
        case .program:
            object["type"] = "stdio"
            object["command"] = .string(words[0])
            object["args"] = .array(words.dropFirst().map { .string($0) })
            object["env"] = pairs(variables)
        }
        return .object(object)
    }

    /// A name from the address: "notion" for `mcp.notion.com`.
    static func suggestedName(address: String) -> String {
        guard let host = URL(string: address)?.host()?.lowercased() else { return "" }
        let parts = host.split(separator: ".").map(String.init)
        guard parts.count > 1, Int(parts.last ?? "") == nil else { return valid(host) }
        let generic: Set<String> = ["www", "mcp", "api", "app", "server", "remote"]
        let own = parts.dropLast().filter { !generic.contains($0) }
        return valid(own.last { $0.count > 3 } ?? own.last ?? parts[0])
    }

    /// A name from the package: "playwright" for `npx -y @playwright/mcp@latest`.
    static func suggestedName(words: [String]) -> String {
        let candidates = words.dropFirst().filter { !$0.hasPrefix("-") && !["run", "exec", "tool", "dlx", "x"].contains($0) }
        guard let package = candidates.first(where: { $0.dropFirst().contains("/") }) ?? candidates.first ?? words.first else { return "" }
        var parts = package.split(separator: "/").map { part -> String in
            // Without the version, `@latest` or `:1.2`, and without the ending of a file.
            let name = part.hasPrefix("@") ? part.dropFirst() : part[..<(part.firstIndex { $0 == "@" || $0 == ":" } ?? part.endIndex)]
            return (String(name) as NSString).deletingPathExtension
        }.filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        while let last = parts.popLast() {
            let own = last.split(whereSeparator: { $0 == "-" || $0 == "_" }).filter { !["mcp", "server"].contains($0.lowercased()) }
            if !own.isEmpty { return valid(own.joined(separator: "-")) }
        }
        return ""
    }

    /// `text` with only what a name may have.
    static func valid(_ text: String) -> String {
        let name = String(text.map { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") ? $0 : "-" })
        return name.split(separator: "-").joined(separator: "-")
    }
}

extension String {
    fileprivate var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
