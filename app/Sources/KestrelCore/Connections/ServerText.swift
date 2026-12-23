import Foundation

/// Reads what the maker of an MCP server gives to add it: a line `claude mcp add …`, JSON with `mcpServers` as for other
/// programs, a web address, or the command that starts it. Nothing in it runs; you see what it says before it is added.
public enum ServerText {
    public struct Problem: Error, LocalizedError, Equatable {
        public var message: String
        public var errorDescription: String? { message }
    }

    /// The servers in `text`, at least one.
    public static func read(_ text: String, home: String = NSHomeDirectory()) throws(Problem) -> [ServerDraft] {
        let text = ShellWords.straightened(text).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.first == "{" || text.first == "\"" || text.hasPrefix("//") { return try json(text) }
        if !text.contains(where: \.isWhitespace), let url = URL(string: text), url.host() != nil,
           ["https", "http", "wss", "ws"].contains(url.scheme?.lowercased() ?? "") {
            return [web(name: "", address: text, transport: nil)]
        }
        // Without the prompt a manual shows before a command; a line that goes on belongs to the one before it.
        let lines = text.replacing(/\\[ \t]*\n/, with: " ").split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces).replacing(#/^[$%>] /#, with: "") }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
        do {
            let commands = try lines.map { try ShellWords.split($0, home: home) }
            let adding = commands.filter { subcommand($0) != nil }
            if !adding.isEmpty { return try adding.map { try claude($0) } }
            if commands.count == 1, let first = commands[0].first, isLauncher(first) { return [program(name: "", words: commands[0])] }
        } catch let problem as ShellWords.Problem {
            throw Problem(message: ServerDraft.text(problem))
        } catch let problem as Problem {
            throw problem
        } catch {
            throw Problem(message: error.localizedDescription)
        }
        throw Problem(message: localized("Kestrel herkent hier geen server in. Plak een regel met claude mcp add, JSON of een webadres, of vul het hieronder zelf in."))
    }

    // MARK: A command

    /// Programs that start most servers; another word could be anything.
    private static func isLauncher(_ word: String) -> Bool {
        ["npx", "bunx", "pnpm", "uvx", "uv", "node", "bun", "deno", "python", "python3", "docker", "go", "java"].contains(word)
            || word.hasPrefix("/")
    }

    /// Where `add` or `add-json` stands in a line `claude mcp add …`; nil for another command.
    private static func subcommand(_ words: [String]) -> Int? {
        words.indices.first { index in
            index >= 2 && ["add", "add-json"].contains(words[index]) && words[index - 1] == "mcp"
                && ["claude", "claude-code"].contains((words[index - 2] as NSString).lastPathComponent)
        }
    }

    private static func claude(_ words: [String]) throws(Problem) -> ServerDraft {
        let start = subcommand(words)!
        var rest = words[(start + 1)...]
        var plain: [String] = [], variables: [ServerDraft.Pair] = [], headers: [ServerDraft.Pair] = []
        var transport: String?, scope: String?, other: [String: JSONValue] = [:]
        func value(_ inline: String?) -> String? { inline ?? rest.popFirst() }
        /// `--env` and `--header` can have more than one value after them.
        func values(_ inline: String?, _ separator: Character) -> [ServerDraft.Pair] {
            var found: [ServerDraft.Pair] = []
            var next = inline ?? rest.popFirst()
            while let text = next {
                guard let index = text.firstIndex(of: separator) else {
                    // Not a value after all: the name of the server, or its address.
                    rest.insert(text, at: rest.startIndex)
                    break
                }
                found.append(.init(name: String(text[..<index]).trimmingCharacters(in: .whitespaces),
                                   value: String(text[text.index(after: index)...]).trimmingCharacters(in: .whitespaces)))
                // A name before the separator tells a next value from the name or address of the server.
                let isNext = rest.first.map { word in
                    (separator == "=" ? word.prefixMatch(of: /[A-Za-z_][A-Za-z0-9_]*=/) : word.prefixMatch(of: #/[A-Za-z0-9-]+: /#)) != nil
                }
                next = isNext == true ? rest.popFirst() : nil
            }
            return found
        }
        while let word = rest.popFirst() {
            if word == "--" {
                plain += rest
                break
            }
            let parts = word.hasPrefix("--") ? word.split(separator: "=", maxSplits: 1).map(String.init) : [word]
            let inline = parts.count == 2 ? parts[1] : nil
            switch parts.first {
            case "-e", "--env": variables += values(inline, "=")
            case "-H", "--header": headers += values(inline, ":")
            case "-t", "--transport": transport = value(inline)
            case "-s", "--scope": scope = value(inline)
            case "--client-id": other["clientId"] = value(inline).map { .string($0) }
            case "--callback-port": other["callbackPort"] = value(inline).flatMap(Int.init).map { .number(Double($0)) }
            case "--client-secret":
                throw Problem(message: localized("Deze server vraagt om een ‘client secret’. Dat kan alleen in een terminal: voer de regel daar uit, dan staat de server hier ook."))
            case "--web":
                throw Problem(message: localized("Deze regel voegt een connector toe aan je claude.ai-account. Doe dat op claude.ai; Kestrel toont hem dan vanzelf."))
            default: plain.append(word)
            }
        }
        guard let name = plain.first else { throw Problem(message: localized("In deze regel staat geen server.")) }
        plain.removeFirst()
        var draft: ServerDraft
        if words[start] == "add-json" {
            guard let text = plain.first, let config = parse(text) else { throw Problem(message: localized("De JSON in deze regel klopt niet.")) }
            draft = try server(name: name, config)
        } else if let address = plain.first, transport.map({ $0 != "stdio" }) ?? address.contains(/^https?:\/\//.ignoresCase()) {
            draft = web(name: name, address: address, transport: transport)
            draft.headers = headers
        } else {
            draft = program(name: name, words: plain)
            draft.variables = variables
        }
        if !other.isEmpty { draft.rest["oauth"] = .object(other) }
        draft.isForEverywhere = scope == "user"
        return draft
    }

    // MARK: JSON

    /// Also with comments and a comma too many, as in a settings file.
    private static func parse(_ text: String) -> JSONValue? {
        (try? JSONSerialization.jsonObject(with: Data(text.utf8), options: .json5Allowed)).map(JSONValue.init(any:))
    }

    private static func json(_ text: String) throws(Problem) -> [ServerDraft] {
        // A piece from the middle of a file: `"name": { … }`.
        let piece = text.first == "\"" ? "{\(text)}" : text
        guard let json = parse(piece), json.object != nil else {
            throw Problem(message: localized("De JSON klopt niet. Kopieer het hele stuk, van de eerste { tot en met de laatste }."))
        }
        if isServer(json) { return [try server(name: "", json)] }
        let list = json["mcpServers"] ?? json["servers"] ?? json["mcp"]?["servers"] ?? json["mcp"]?["mcpServers"] ?? json
        let servers = (list.object ?? [:]).filter { isServer($0.value) }.sorted { $0.key < $1.key }
        guard !servers.isEmpty else { throw Problem(message: localized("In deze JSON staat geen MCP-server.")) }
        var drafts: [ServerDraft] = []
        for (name, config) in servers { drafts.append(try server(name: name, config)) }
        return drafts
    }

    private static func address(_ config: JSONValue) -> String? {
        config["url"]?.string ?? config["serverUrl"]?.string ?? config["httpUrl"]?.string
    }

    private static func isServer(_ config: JSONValue) -> Bool { config["command"]?.string != nil || address(config) != nil }

    /// What Claude Code knows besides the address or the program; it drops the rest, which is for other programs.
    private static let known: Set<String> = ["timeout", "oauth", "headersHelper", "alwaysLoad"]

    private static func server(name: String, _ config: JSONValue) throws(Problem) -> ServerDraft {
        func pairs(_ key: String) -> [ServerDraft.Pair] {
            (config[key]?.object ?? [:]).sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value.string ?? $0.value.compactText) }
        }
        var draft: ServerDraft
        if let command = config["command"]?.string {
            draft = program(name: name, words: [command] + (config["args"]?.array ?? []).map { $0.string ?? $0.compactText })
            draft.variables = pairs("env")
        } else if let address = address(config) {
            draft = web(name: name, address: address, transport: config["type"]?.string)
            draft.headers = pairs("headers")
        } else {
            throw Problem(message: localized("In deze JSON staat geen MCP-server."))
        }
        draft.rest = (config.object ?? [:]).filter { known.contains($0.key) }
        return draft
    }

    // MARK: Making one

    private static func web(name: String, address: String, transport: String?) -> ServerDraft {
        var draft = ServerDraft()
        draft.kind = .web
        draft.address = address
        draft.name = name.isEmpty ? ServerDraft.suggestedName(address: address) : ServerDraft.valid(name)
        draft.transport = switch transport?.lowercased() {
        case "sse": "sse"
        case "ws": "ws"
        case nil where address.lowercased().hasPrefix("ws"): "ws"
        default: "http"
        }
        return draft
    }

    private static func program(name: String, words: [String]) -> ServerDraft {
        var draft = ServerDraft()
        draft.kind = .program
        draft.command = ShellWords.join(words)
        draft.name = name.isEmpty ? ServerDraft.suggestedName(words: words) : ServerDraft.valid(name)
        return draft
    }
}
