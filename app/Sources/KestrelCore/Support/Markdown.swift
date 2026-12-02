import Foundation

/// Blocks of Claude's markdown, for a small native rendering (no markdown package; inline styling is done by
/// `AttributedString(markdown:)` in the view).
public enum MarkdownBlock: Sendable, Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case code(language: String?, text: String)
    case rule

    public static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var code: [String]?
        var language: String?

        func flush() {
            let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .newlines)
            if !joined.isEmpty { blocks.append(.paragraph(joined)) }
            paragraph = []
        }

        for raw in text.components(separatedBy: "\n") {
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if var open = code {
                if trimmed.hasPrefix("```") {
                    blocks.append(.code(language: language, text: open.joined(separator: "\n")))
                    code = nil
                } else {
                    open.append(line)
                    code = open
                }
                continue
            }
            if trimmed.hasPrefix("```") {
                flush()
                let lang = trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces)
                language = lang.isEmpty ? nil : lang
                code = []
            } else if trimmed.isEmpty {
                flush()
            } else if let heading = heading(trimmed) {
                flush()
                blocks.append(heading)
            } else if trimmed == "---" || trimmed == "***" || trimmed == "___" {
                flush()
                blocks.append(.rule)
            } else {
                paragraph.append(listItem(line))
            }
        }
        if let open = code {
            // An unclosed fence (still streaming): show what is there.
            blocks.append(.code(language: language, text: open.joined(separator: "\n")))
        }
        flush()
        return blocks
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return .heading(level: hashes, text: line.dropFirst(hashes + 1).trimmingCharacters(in: .whitespaces))
    }

    /// "- item" and "* item" become "• item", keeping the indentation.
    private static func listItem(_ line: String) -> String {
        let indent = line.prefix { $0 == " " }
        let rest = line.dropFirst(indent.count)
        if rest.hasPrefix("- ") || rest.hasPrefix("* ") {
            return indent + "• " + rest.dropFirst(2)
        }
        return line
    }
}

public enum BranchName {
    /// A branch name from the first words of a prompt: "Voeg Apple Pay toe" → "feat/voeg-apple-pay-toe".
    public static func suggest(from prompt: String, prefix: String = "feat/", maxLength: Int = 32) -> String {
        let folded = prompt.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "nl_NL"))
            .lowercased()
        var words: [String] = []
        var length = 0
        for word in folded.split(whereSeparator: { !($0.isASCII && ($0.isLetter || $0.isNumber)) }) {
            let next = length + word.count + (words.isEmpty ? 0 : 1)
            guard next <= maxLength else { break }
            words.append(String(word))
            length = next
            if words.count == 5 { break }
        }
        return words.isEmpty ? "" : prefix + words.joined(separator: "-")
    }
}
