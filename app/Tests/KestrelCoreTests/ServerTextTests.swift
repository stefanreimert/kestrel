import Foundation
import Testing
@testable import KestrelCore

/// What the maker of an MCP server gives, read into a form (Besluiten, *Koppelingen toevoegen en verwijderen*).
@Suite struct ServerTextTests {
    func one(_ text: String) throws -> ServerDraft {
        let drafts = try ServerText.read(text, home: "/Users/me")
        #expect(drafts.count == 1)
        return try #require(drafts.first)
    }

    func problem(_ text: String) -> String? {
        do {
            _ = try ServerText.read(text)
            return nil
        } catch {
            return error.message
        }
    }

    // MARK: Words

    @Test func splitsLikeAShellWithoutOne() throws {
        #expect(try ShellWords.split(#"npx  -y "a b" 'c "d"' e\ f """#) == ["npx", "-y", "a b", #"c "d""#, "e f", ""])
        #expect(try ShellWords.split(#"a "b\"c\d" 'e\f' g"h"i"#) == ["a", #"b"c\d"#, #"e\f"#, "ghi"])
        #expect(try ShellWords.split("a \\\n  --b # the rest\nc") == ["a", "--b", "c"])
        #expect(try ShellWords.split("~ ~/x a~ '~/x' x/~", home: "/Users/me") == ["/Users/me", "/Users/me/x", "a~", "~/x", "x/~"])
        #expect(try ShellWords.split("“a b” ‘c’ —d") == ["a b", "c", "--d"])
        // Claude Code fills these in when the server starts, so the key is written down nowhere.
        #expect(try ShellWords.split(#"$KEY "x=$KEY" ${KEY} ${KEY:-a} '$KEY' $ $1"#)
                == ["${KEY}", "x=${KEY}", "${KEY}", "${KEY:-a}", "$KEY", "$", "$1"])
        #expect(throws: ShellWords.Problem.openQuote) { try ShellWords.split("a 'b") }
        for line in ["a $(pwd)", #"a "$(pwd)""#, "a `pwd`"] {
            #expect(throws: ShellWords.Problem.runsACommand) { try ShellWords.split(line) }
        }
        #expect(try ShellWords.split("a '$(pwd)'") == ["a", "$(pwd)"])
    }

    @Test(arguments: [["npx", "-y", "@playwright/mcp@latest"], ["a b", "it's", "", "$(rm)", "~/x", "#x"], ["${KEY}", "x=${KEY}"], ["\\", "\""]])
    func joinedWordsReadBackTheSame(_ words: [String]) throws {
        #expect(try ShellWords.split(ShellWords.join(words)) == words)
    }

    // MARK: A line of the CLI

    @Test func readsALineForAProgram() throws {
        for line in [
            "claude mcp add playwright npx @playwright/mcp@latest", "claude mcp add playwright -- npx @playwright/mcp@latest",
            "$ claude mcp add --transport stdio playwright -- npx @playwright/mcp@latest",
            "# Playwright\nclaude mcp add playwright \\\n  -- npx @playwright/mcp@latest",
            "/opt/homebrew/bin/claude mcp add playwright --scope local npx @playwright/mcp@latest",
            "npx @anthropic-ai/claude-code mcp add playwright -- npx @playwright/mcp@latest",
        ] {
            let draft = try one(line)
            #expect(draft.name == "playwright" && draft.kind == .program && draft.isComplete && !draft.isForEverywhere, "\(line)")
            #expect(draft.config == ["type": "stdio", "command": "npx", "args": ["@playwright/mcp@latest"]], "\(line)")
        }
    }

    @Test func readsVariablesWhereverTheyStand() throws {
        for line in [
            "claude mcp add --env A_KEY=x=1 --env B=2 --transport stdio air -- npx -y air-server",
            "claude mcp add --env A_KEY=x=1 B=2 air -- npx -y air-server",
            "claude mcp add air -e A_KEY=x=1 -e B=2 -- npx -y air-server",
            "claude mcp add air --env=A_KEY=x=1 --env=B=2 npx -y air-server",
        ] {
            let draft = try one(line)
            #expect(draft.name == "air", "\(line)")
            #expect(draft.config == ["type": "stdio", "command": "npx", "args": ["-y", "air-server"], "env": ["A_KEY": "x=1", "B": "2"]], "\(line)")
        }
    }

    @Test func readsALineForAWebServer() throws {
        let draft = try one("""
            claude mcp add --transport http --scope user my-api https://api.example.com/mcp \\
              --header "Authorization: Bearer abc:d" --header "X-Team: a b"
            """)
        #expect(draft.name == "my-api" && draft.kind == .web && draft.isForEverywhere)
        #expect(draft.config == ["type": "http", "url": "https://api.example.com/mcp",
                                 "headers": ["Authorization": "Bearer abc:d", "X-Team": "a b"]])
        #expect(try one("claude mcp add --transport sse old https://example.com/sse").config?["type"] == "sse")
        // Without the transport the CLI would take the address for a program.
        #expect(try one("claude mcp add new https://example.com/mcp").config == ["type": "http", "url": "https://example.com/mcp"])
        #expect(try one("claude mcp add --transport http --client-id abc --callback-port 8080 x https://example.com/mcp").config?["oauth"]
                == ["clientId": "abc", "callbackPort": 8080])
    }

    @Test func readsALineWithJSON() throws {
        let draft = try one(#"claude mcp add-json weather '{"type":"http","url":"https://example.com/mcp","headers":{"A":"b"},"timeout":60000}'"#)
        #expect(draft.name == "weather")
        #expect(draft.config == ["type": "http", "url": "https://example.com/mcp", "headers": ["A": "b"], "timeout": 60000])
    }

    @Test func readsMoreThanOneLine() throws {
        let drafts = try ServerText.read("cd ~/x\nclaude mcp add a -- npx a\n\nclaude mcp add b -- npx b\n")
        #expect(drafts.map(\.name) == ["a", "b"])
    }

    // MARK: JSON

    @Test func readsJSONForOtherPrograms() throws {
        let server = #"{"command":"npx","args":["-y","files mcp"],"env":{"KEY":"x","PORT":3},"disabled":false,"autoApprove":[]}"#
        let config: JSONValue = ["type": "stdio", "command": "npx", "args": ["-y", "files mcp"], "env": ["KEY": "x", "PORT": "3"]]
        for text in [#"{"mcpServers":{"files":\#(server)}}"#, #"{"servers":{"files":\#(server)},"inputs":[]}"#, #"{"mcp":{"servers":{"files":\#(server)}}}"#,
                     #""files": \#(server),"#, "{\n  // Local\n  \"files\": \(server),\n}"] {
            let draft = try one(text)
            #expect(draft.name == "files" && draft.config == config, "\(text)")
        }
        let several = try ServerText.read(#"{"mcpServers":{"b":{"url":"https://b.example.com"},"a b":{"command":"a"},"c":{"x":1}}}"#)
        #expect(several.map(\.name) == ["a-b", "b"])
    }

    @Test func givesAWebServerItsType() throws {
        for (config, type) in [(#"{"url":"https://example.com/mcp"}"#, "http"), (#"{"type":"streamable-http","url":"https://example.com/mcp"}"#, "http"),
                               (#"{"type":"sse","url":"https://example.com/mcp"}"#, "sse"), (#"{"serverUrl":"https://example.com/mcp"}"#, "http"),
                               (#"{"url":"wss://example.com/mcp"}"#, "ws")] {
            #expect(try one(#"{"mcpServers":{"a":\#(config)}}"#).config?["type"]?.string == type, "\(config)")
        }
    }

    // MARK: An address or a command

    @Test func readsAnAddressOrACommand() throws {
        let draft = try one(" https://mcp.notion.com/mcp?a=1&b=2\n")
        #expect(draft.name == "notion" && draft.config == ["type": "http", "url": "https://mcp.notion.com/mcp?a=1&b=2"])
        let program = try one("npx -y @modelcontextprotocol/server-filesystem ~/Documents")
        #expect(program.name == "filesystem")
        #expect(program.config?["args"] == ["-y", "@modelcontextprotocol/server-filesystem", "/Users/me/Documents"])
    }

    @Test func suggestsAName() {
        for (address, name) in [("https://mcp.linear.app/mcp", "linear"), ("https://api.githubcopilot.com/mcp/", "githubcopilot"),
                                ("https://app.corridor.dev/api/mcp", "corridor"), ("http://localhost:3000/mcp", "localhost"),
                                ("http://192.168.1.5/mcp", "192-168-1-5"), ("https://tools.example.co.uk", "example"), ("x", "")] {
            #expect(ServerDraft.suggestedName(address: address) == name, "\(address)")
        }
        for (line, name) in [("npx @playwright/mcp@latest", "playwright"), ("npx -y airtable-mcp-server", "airtable"), ("uvx mcp-server-git", "git"),
                             ("docker run -i --rm ghcr.io/github/github-mcp-server", "github"), ("node ./build/weather.js", "weather"),
                             ("docker run -i mcp/time:1.0", "time"), ("/usr/local/bin/thing", "thing"), ("npx mcp-server", "")] {
            #expect(ServerDraft.suggestedName(words: line.split(separator: " ").map(String.init)) == name, "\(line)")
        }
    }

    @Test func saysWhatItCannotRead() {
        #expect(problem("hallo wereld")?.contains("herkent hier geen server") == true)
        #expect(problem("")?.contains("herkent hier geen server") == true)
        #expect(problem("claude mcp add x -- npx y \"$(pwd)\"")?.contains("$( )") == true)
        #expect(problem("claude mcp add x -- npx 'y")?.contains("aanhalingsteken") == true)
        #expect(problem("claude mcp add --client-id a --client-secret x https://example.com")?.contains("client secret") == true)
        #expect(problem("claude mcp add --web x https://example.com")?.contains("claude.ai") == true)
        #expect(problem("claude mcp add")?.contains("geen server") == true)
        #expect(problem("{\"mcpServers\":{")?.contains("JSON klopt niet") == true)
        #expect(problem("{\"mcpServers\":{}}")?.contains("geen MCP-server") == true)
    }

    // MARK: Filling in

    @Test func checksWhatIsFilledIn() {
        var draft = ServerDraft()
        #expect(!draft.isComplete && draft.config == nil && draft.addressProblem != nil && draft.commandProblem == nil)
        draft.name = " tickets "
        draft.address = " https://example.com/mcp\n"
        draft.headers = [.init(), .init(name: "Authorization ", value: " Bearer x\n")]
        #expect(draft.isComplete && draft.config == ["type": "http", "url": "https://example.com/mcp", "headers": ["Authorization": "Bearer x"]])
        for name in ["", "a b", "a.b", "-x", "é", "Workspace", "kestrel"] {
            draft.name = name
            #expect(draft.nameProblem != nil && draft.config == nil, "\(name)")
        }
        draft.name = "tickets"
        for address in ["example.com", "file:///x", "https://", "javascript:x"] {
            draft.address = address
            #expect(draft.addressProblem != nil, "\(address)")
        }
        draft.address = "http://example.com/mcp"
        #expect(draft.isComplete && draft.isUnprotected)
        draft.address = "http://localhost:3000/mcp"
        #expect(draft.isComplete && !draft.isUnprotected)
        draft.headers = [.init(value: "x")]
        #expect(draft.pairsProblem != nil)
        draft.headers = [.init(name: "a b", value: "x")]
        #expect(draft.pairsProblem != nil)
        // The headers do not count for a program.
        draft.kind = .program
        draft.command = "npx 'a b'"
        draft.variables = [.init(name: "A_KEY", value: "x y")]
        #expect(draft.isComplete && draft.config == ["type": "stdio", "command": "npx", "args": ["a b"], "env": ["A_KEY": "x y"]])
        draft.variables = [.init(name: "1A", value: "x")]
        #expect(!draft.isComplete)
        draft.command = "'"
        #expect(draft.commandProblem != nil)
    }

    @Test func knowsAnExampleFromAKey() {
        for value in ["YOUR_API_KEY", "Bearer your-token", "<token>", "xxxx", "Bearer <your token>", "...", "${input:key}", "my-your-key"] {
            #expect(ServerDraft.Pair(name: "a", value: value).isExample, "\(value)")
        }
        for value in ["", "sk-123", "Bearer abc", "${KEY}", "yourself", "a<b"] {
            #expect(!ServerDraft.Pair(name: "a", value: value).isExample, "\(value)")
        }
    }
}
