import Foundation

/// Reads one shell command of which nothing is left for the shell to fill in.
///
/// Stricter than `SafeCommandClassifier.tokenize`, which lets `"$NAME"` pass because it judges what a command does and not
/// what it says, and than `ShellWords`, which reads a line that no shell gets. Here the words go to someone else, so what
/// the user reads has to be what is sent.
enum LiteralCommand {
    /// The words, and the text of a `<<'EOF'` behind them. Nil when a shell could make something else of it (a variable, a
    /// pattern, `$(…)`), or when there is more than one command, a redirect or a background job. `2>&1` changes nothing.
    static func read(_ command: String) -> (words: [String], input: String?)? {
        // A shell reads code points: `\r\n` is one `Character` in Swift, and so is a quote with an accent on it.
        let text = Array(command.unicodeScalars)
        var words: [String] = []
        var word: String.UnicodeScalarView?
        var index = 0

        func endWord() {
            if let done = word { words.append(String(done)) }
            word = nil
        }
        func add(_ scalars: some Sequence<Unicode.Scalar>) {
            var longer = word ?? .init()
            longer.append(contentsOf: scalars)
            word = longer
        }
        /// To the end of the line, or of the text.
        func skipLine() {
            while index < text.count, text[index] != "\n" { index += 1 }
        }
        /// Blank lines and comments; true at the end of the text.
        func skipToNextCommand() -> Bool {
            while index < text.count {
                if text[index] == "#" { skipLine() } else if isBlank(text[index]) || text[index] == "\n" { index += 1 } else { return false }
            }
            return true
        }

        guard !skipToNextCommand() else { return nil }
        while index < text.count, text[index] != "\n" {
            let scalar = text[index]
            switch scalar {
            case _ where isBlank(scalar):
                endWord()
                index += 1
            case "'":
                guard let close = text[(index + 1)...].firstIndex(of: "'") else { return nil }
                add(text[(index + 1)..<close])
                index = close + 1
            case "\"":
                guard let (inside, next) = doubleQuoted(text, from: index + 1) else { return nil }
                add(inside)
                index = next
            case "\\":
                guard index + 1 < text.count else { return nil }
                if text[index + 1] != "\n" { add([text[index + 1]]) }
                index += 2
            case "#" where word == nil:
                skipLine()
            case "2" where word == nil && isMerge(text, at: index):
                index += 4
            case "<" where word == nil:
                guard let (input, next) = hereDocument(text, from: index) else { return nil }
                index = next
                return skipToNextCommand() ? (words, input) : nil
            // zsh makes a path of `=name`.
            case "=" where word != nil, _ where isPlain(scalar):
                add([scalar])
                index += 1
            default:
                return nil
            }
        }
        endWord()
        return skipToNextCommand() ? (words, nil) : nil
    }

    private static func isBlank(_ scalar: Unicode.Scalar) -> Bool { scalar == " " || scalar == "\t" }

    private static func isPlain(_ scalar: Unicode.Scalar) -> Bool {
        guard scalar.isASCII else { return scalar.properties.isAlphabetic }
        return "-_./:@%+,".unicodeScalars.contains(scalar) || CharacterSet.alphanumerics.contains(scalar)
    }

    /// `2>&1` with nothing right behind it.
    private static func isMerge(_ text: [Unicode.Scalar], at index: Int) -> Bool {
        guard text[index...].starts(with: "2>&1".unicodeScalars) else { return false }
        return index + 4 == text.count || isBlank(text[index + 4]) || text[index + 4] == "\n"
    }

    /// What is between double quotes, and the index after them.
    private static func doubleQuoted(_ text: [Unicode.Scalar], from start: Int) -> (inside: [Unicode.Scalar], next: Int)? {
        var inside: [Unicode.Scalar] = []
        var index = start
        while index < text.count {
            switch text[index] {
            case "\"": return (inside, index + 1)
            case "$", "`": return nil
            case "\\" where index + 1 < text.count:
                let next = text[index + 1]
                if next == "\n" {
                    // The line goes on.
                } else if "$`\"\\".unicodeScalars.contains(next) {
                    inside.append(next)
                } else {
                    inside += ["\\", next]
                }
                index += 2
            default:
                inside.append(text[index])
                index += 1
            }
        }
        return nil
    }

    /// The text of `<<'EOF'`, which a shell leaves as it is, and the index after its last line. Without the quotes a shell
    /// still fills in variables.
    private static func hereDocument(_ text: [Unicode.Scalar], from start: Int) -> (input: String, next: Int)? {
        let lineEnd = text[start...].firstIndex(of: "\n") ?? text.count
        let opening = String(String.UnicodeScalarView(text[start..<lineEnd]))
        guard let match = opening.wholeMatch(of: /<<[ \t]*(?:'([A-Za-z0-9_]+)'|"([A-Za-z0-9_]+)")[ \t]*/),
              let end = (match.1 ?? match.2).map({ Array($0.unicodeScalars) }) else { return nil }
        var index = lineEnd + 1
        while index < text.count {
            let next = text[index...].firstIndex(of: "\n") ?? text.count
            if Array(text[index..<next]) == end {
                return (String(String.UnicodeScalarView(text[(lineEnd + 1)..<index])), next)
            }
            index = next + 1
        }
        return nil
    }
}
