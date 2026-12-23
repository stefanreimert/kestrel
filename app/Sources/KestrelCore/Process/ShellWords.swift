import Foundation

/// Reads a command line as a shell would split it, without a shell: nothing in it runs. For a line the user pastes, e.g.
/// from the manual of an MCP server.
enum ShellWords {
    enum Problem: Error, Equatable {
        /// A quote that does not end.
        case openQuote
        /// `$(…)` or `` `…` ``: only a shell can know what stands there.
        case runsACommand
    }

    /// The words of `line`. `~` at the start of a word becomes `home`. A variable stays one, as `${NAME}`: Claude Code
    /// fills it in when it starts the server, so a key from the shell is not written down anywhere.
    static func split(_ line: String, home: String = NSHomeDirectory()) throws(Problem) -> [String] {
        let characters = Array(straightened(line))
        var words: [String] = []
        var word: String?
        var quote: Character?
        var index = 0
        func peek(_ offset: Int = 1) -> Character? {
            index + offset < characters.count ? characters[index + offset] : nil
        }
        while index < characters.count {
            let character = characters[index]
            defer { index += 1 }
            if quote == "'" {
                if character == "'" { quote = nil } else { word?.append(character) }
                continue
            }
            switch character {
            case "\\":
                guard let next = peek() else { continue }
                index += 1
                // At the end of a line it only says that the command goes on.
                if next.isNewline { continue }
                let isPlain = quote == "\"" && !"\"\\$`".contains(next)
                word = (word ?? "") + (isPlain ? "\\" : "") + String(next)
            case "`":
                throw .runsACommand
            case "$":
                if peek() == "(" { throw .runsACommand }
                let rest = String(characters[(index + 1)...])
                if let match = rest.prefixMatch(of: /\{[A-Za-z_][^}]*\}|[A-Za-z_][A-Za-z0-9_]*/) {
                    word = (word ?? "") + (match.0.hasPrefix("{") ? "$\(match.0)" : "${\(match.0)}")
                    index += match.0.count
                } else {
                    word = (word ?? "") + "$"
                }
            case "\"":
                quote = quote == nil ? "\"" : nil
                word = word ?? ""
            case _ where quote != nil:
                word?.append(character)
            case "'":
                quote = "'"
                word = word ?? ""
            case _ where character.isWhitespace:
                if let word { words.append(word) }
                word = nil
            case "#" where word == nil:
                while index + 1 < characters.count, !characters[index + 1].isNewline { index += 1 }
            case "~" where word == nil && (peek() == nil || peek() == "/" || peek()?.isWhitespace == true):
                word = home
            default:
                word = (word ?? "") + String(character)
            }
        }
        if quote != nil { throw .openQuote }
        return words + [word].compactMap { $0 }
    }

    /// The line that `split` reads back as these words.
    static func join(_ words: [String]) -> String {
        words.map { word in
            let isPlain = !word.isEmpty && word.allSatisfy { ($0.isASCII && ($0.isLetter || $0.isNumber)) || "_@%+=:,./-".contains($0) }
            if isPlain { return word }
            // A variable reads best without quotes, and is one to `split` too.
            if word.wholeMatch(of: /\$\{[A-Za-z_][A-Za-z0-9_]*\}/) != nil { return word }
            return "'" + word.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
        }.joined(separator: " ")
    }

    /// Text from a web page or a chat can have typographic quotes, and one dash for `--`.
    static func straightened(_ text: String) -> String {
        var text = text
        for (curly, straight) in [("“", "\""), ("”", "\""), ("„", "\""), ("‘", "'"), ("’", "'"), (" —", " --"), ("\u{a0}", " ")] {
            text = text.replacingOccurrences(of: curly, with: straight)
        }
        return text
    }
}
