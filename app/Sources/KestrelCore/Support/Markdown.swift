import Foundation

/// Blocks of Claude's markdown, for a small native rendering (no markdown package; inline styling is done by
/// `AttributedString(markdown:)` in the view). Tolerant: what is not recognised stays a paragraph, and no text is
/// ever left out.
public enum MarkdownBlock: Sendable, Equatable {
    case paragraph(String)
    case heading(level: Int, text: String)
    case code(language: String?, text: String)
    case list([MarkdownListItem])
    case table(MarkdownTable)
    case quote([MarkdownBlock])
    case rule

    public static func parse(_ text: String) -> [MarkdownBlock] {
        parse(text, depth: 0)
    }

    /// `depth`: how many quotes this text is in.
    fileprivate static func parse(_ text: String, depth: Int) -> [MarkdownBlock] {
        var parser = MarkdownParser(depth: depth)
        for raw in text.components(separatedBy: "\n") {
            parser.add(raw.hasSuffix("\r") ? String(raw.dropLast()) : raw)
        }
        return parser.finish()
    }
}

/// The texts that a block shows, in reading order: what a search looks through. The views count them the same way.
extension MarkdownBlock {
    public var textCount: Int {
        switch self {
        case .paragraph, .heading, .code: 1
        case .list(let items): items.count
        case .table(let table): table.header.count * (table.rows.count + 1)
        case .quote(let blocks): blocks.reduce(0) { $0 + $1.textCount }
        case .rule: 0
        }
    }

    public var shownTexts: [String] {
        switch self {
        case .paragraph(let text), .heading(_, let text): [Self.shown(text)]
        case .code(_, let text): [text]
        case .list(let items): items.map { Self.shown($0.text) }
        case .table(let table): ([table.header] + table.rows).joined().map(Self.shown)
        case .quote(let blocks): blocks.flatMap(\.shownTexts)
        case .rule: []
        }
    }

    /// The number of the first text of each block, when the first block starts at `start`.
    public static func firstTexts(of blocks: [MarkdownBlock], from start: Int = 0) -> [Int] {
        var next = start
        return blocks.map { block in
            defer { next += block.textCount }
            return next
        }
    }

    /// Inline markdown: "**bold**" becomes "bold" with an attribute.
    public static func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    private static func shown(_ text: String) -> String {
        String(inline(text).characters)
    }
}

/// A markdown file, read once: its blocks, and where the texts of each block start.
public struct MarkdownFile: Sendable, Equatable {
    public let blocks: [MarkdownBlock]
    public let firstTexts: [Int]

    public init(_ text: String) {
        blocks = MarkdownBlock.parse(text)
        firstTexts = MarkdownBlock.firstTexts(of: blocks)
    }

    public var shownTexts: [String] { blocks.flatMap(\.shownTexts) }

    /// The block that shows a text.
    public func block(ofText text: Int) -> Int? {
        // A rule shows no text and starts where the next block does.
        firstTexts.lastIndex { $0 <= text }
    }
}

/// One item of a list. A nested list is not a block of its own: its items follow with a higher `level`.
public struct MarkdownListItem: Sendable, Equatable {
    public enum Marker: Sendable, Equatable {
        case bullet
        /// As Claude wrote it, with its "." or ")": a list that a code block interrupts goes on with its own number.
        case number(String)
        /// "- [ ]" and "- [x]".
        case task(done: Bool)

        func isSameKind(as other: Marker) -> Bool {
            switch (self, other) {
            case (.bullet, .bullet), (.number, .number), (.task, .task): true
            default: false
            }
        }
    }

    public var level: Int
    public var marker: Marker
    public var text: String

    public init(level: Int = 0, marker: Marker = .bullet, text: String) {
        self.level = level
        self.marker = marker
        self.text = text
    }
}

/// A table. Every row has as many cells as there are columns.
public struct MarkdownTable: Sendable, Equatable {
    public enum Alignment: Sendable, Equatable {
        case leading, center, trailing
    }

    public var alignments: [Alignment]
    public var header: [String]
    public var rows: [[String]]

    /// Short rows, also the header, get empty cells. A row with more cells than the header adds columns, so nothing
    /// Claude wrote disappears.
    public init(alignments: [Alignment], header: [String], rows: [[String]]) {
        let columns = ([alignments.count, header.count] + rows.map(\.count)).max() ?? 0
        func filled(_ cells: [String]) -> [String] {
            cells + Array(repeating: "", count: columns - cells.count)
        }
        self.alignments = alignments + Array(repeating: .leading, count: columns - alignments.count)
        self.header = filled(header)
        self.rows = rows.map(filled)
    }

    /// The widths of the columns in `width`: as wide as their text when that fits. Otherwise the narrow columns keep
    /// their width and the wide ones share what is left, but none gets narrower than `minimum`, so the table can be
    /// wider than `width`.
    public static func columnWidths(natural: [Double], minimum: Double, width: Double) -> [Double] {
        var left = width
        var sharing = natural.count
        for column in natural.sorted() {
            let share = left / Double(sharing)
            // Half a point of rounding is not a reason to wrap.
            guard column > share + 0.5 else {
                left -= column
                sharing -= 1
                continue
            }
            return natural.map { min($0, max(minimum, share)) }
        }
        return natural
    }

    /// The line under the header, "|---|:-:|--:|"; nil when the line is something else.
    static func delimiter(_ line: String) -> [Alignment]? {
        guard line.contains("|"), line.contains("-"), line.allSatisfy({ "|:- \t".contains($0) }) else { return nil }
        var alignments: [Alignment] = []
        for cell in cells(line) {
            let dashes = cell.drop { $0 == ":" }.prefix { $0 == "-" }
            guard !dashes.isEmpty, cell.wholeMatch(of: /:?-+:?/) != nil else { return nil }
            switch (cell.hasPrefix(":"), cell.hasSuffix(":")) {
            case (true, true): alignments.append(.center)
            case (false, true): alignments.append(.trailing)
            default: alignments.append(.leading)
            }
        }
        return alignments
    }

    /// The cells of a row. "\\|" is a pipe in the text, and so is one between backticks: Claude often forgets to
    /// escape it there. "<br>" becomes a line break.
    static func cells(_ line: String) -> [String] {
        var rest = Substring(line.trimmingCharacters(in: .whitespaces))
        if rest.hasPrefix("|") { rest = rest.dropFirst() }
        var cells: [String] = []
        var cell = ""
        while let character = rest.first {
            if rest.hasPrefix("\\|") {
                cell.append("|")
                rest = rest.dropFirst(2)
            } else if character == "`" {
                let ticks = rest.prefix { $0 == "`" }
                let after = rest.dropFirst(ticks.count)
                cell += ticks
                rest = after
                if let close = after.range(of: String(ticks)) {
                    cell += after[..<close.upperBound].replacingOccurrences(of: "\\|", with: "|")
                    rest = after[close.upperBound...]
                }
            } else if character == "|" {
                cells.append(cell)
                cell = ""
                rest = rest.dropFirst()
            } else {
                cell.append(character)
                rest = rest.dropFirst()
            }
        }
        // After the closing pipe there is no cell.
        if !cell.trimmingCharacters(in: .whitespaces).isEmpty || cells.isEmpty { cells.append(cell) }
        return cells.map {
            $0.replacing(/<br\s*\/?>/.ignoresCase(), with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

/// Reads markdown line by line; at most one block is open at a time.
private struct MarkdownParser {
    private struct Fence {
        var ticks: Int
        /// How far the fence is indented, e.g. in a list: the code loses that much.
        var indent: Int
        var language: String?
        var lines: [String] = []
    }

    private struct Table {
        var alignments: [MarkdownTable.Alignment]
        var header: [String]
        var rows: [[String]] = []
    }

    /// Quotes within quotes are read up to here; deeper ones stay text.
    private static let maxDepth = 5

    private let depth: Int
    private var blocks: [MarkdownBlock] = []
    private var paragraph: [String] = []
    private var fence: Fence?
    private var table: Table?
    private var quote: [String] = []
    private var items: [MarkdownListItem] = []
    /// The indentation of the open list's levels.
    private var indents: [Int] = []
    /// A blank line came after the last item: the list goes on only with an item or an indented line.
    private var blankAfterItem = false

    init(depth: Int) {
        self.depth = depth
    }

    mutating func add(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let indent = Self.indent(of: line)
        if fence != nil {
            addCode(line, trimmed: trimmed)
            return
        }
        if depth < Self.maxDepth, let content = Self.quoted(trimmed) {
            if quote.isEmpty { flush() }
            quote.append(content)
            return
        }
        if !quote.isEmpty { flush() }
        if table != nil {
            if trimmed.contains("|") {
                table?.rows.append(MarkdownTable.cells(trimmed))
                return
            }
            flush()
        }

        if let opened = Self.fence(trimmed, indent: indent) {
            flush()
            fence = opened
        } else if trimmed.isEmpty {
            if items.isEmpty { flush() } else { blankAfterItem = true }
        } else if let heading = Self.heading(trimmed) {
            flush()
            blocks.append(heading)
        } else if trimmed == "---" || trimmed == "***" || trimmed == "___" {
            flush()
            blocks.append(.rule)
        } else if let alignments = MarkdownTable.delimiter(trimmed), let header = paragraph.last, header.contains("|") {
            paragraph.removeLast()
            flush()
            table = Table(alignments: alignments, header: MarkdownTable.cells(header))
        } else if let (marker, text) = Self.listItem(trimmed) {
            // After a blank line, another kind of mark on the first level starts another list.
            let first = items.last { $0.level == 0 }
            let isOther = blankAfterItem && indent <= indents.first ?? 0 && first.map { !$0.marker.isSameKind(as: marker) } == true
            if items.isEmpty || isOther { flush() }
            items.append(MarkdownListItem(level: level(for: indent), marker: marker, text: text))
            blankAfterItem = false
        } else if !items.isEmpty, indent > 0, !trimmed.hasPrefix("|") {
            // More text of the last item.
            items[items.count - 1].text += (blankAfterItem ? "\n\n" : "\n") + trimmed
            blankAfterItem = false
        } else {
            if !items.isEmpty { flush() }
            paragraph.append(line)
        }
    }

    mutating func finish() -> [MarkdownBlock] {
        flush()
        return blocks
    }

    /// Closes the open block. An unclosed fence (still streaming) shows what is there.
    private mutating func flush() {
        if let open = fence {
            blocks.append(.code(language: open.language, text: open.lines.joined(separator: "\n")))
            fence = nil
        }
        if let open = table {
            blocks.append(.table(MarkdownTable(alignments: open.alignments, header: open.header, rows: open.rows)))
            table = nil
        }
        if !quote.isEmpty {
            blocks.append(.quote(MarkdownBlock.parse(quote.joined(separator: "\n"), depth: depth + 1)))
            quote = []
        }
        if !items.isEmpty {
            blocks.append(.list(items))
            items = []
            indents = []
            blankAfterItem = false
        }
        let joined = paragraph.joined(separator: "\n").trimmingCharacters(in: .newlines)
        if !joined.isEmpty { blocks.append(.paragraph(joined)) }
        paragraph = []
    }

    // MARK: Code

    private static func fence(_ trimmed: String, indent: Int) -> Fence? {
        let ticks = trimmed.prefix { $0 == "`" }.count
        let info = trimmed.dropFirst(ticks).trimmingCharacters(in: .whitespaces)
        // "```code```" on one line is inline code.
        guard ticks >= 3, !info.contains("`") else { return nil }
        return Fence(ticks: ticks, indent: indent, language: info.isEmpty ? nil : info)
    }

    private mutating func addCode(_ line: String, trimmed: String) {
        guard let open = fence else { return }
        if trimmed.count >= open.ticks, trimmed.allSatisfy({ $0 == "`" }) {
            flush()
        } else {
            let spaces = line.prefix { $0 == " " }.count
            fence?.lines.append(String(line.dropFirst(min(spaces, open.indent))))
        }
    }

    // MARK: Lists and quotes

    private static func indent(of line: String) -> Int {
        line.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
    }

    /// The level of an item by its indentation. Two spaces more than the item above is nested, also under "1.",
    /// where markdown wants three: Claude often writes two.
    private mutating func level(for indent: Int) -> Int {
        while indents.count > 1, let last = indents.last, indent < last { indents.removeLast() }
        guard let last = indents.last else {
            indents = [indent]
            return 0
        }
        if indent >= last + 2 { indents.append(indent) }
        return indents.count - 1
    }

    private static func listItem(_ trimmed: String) -> (MarkdownListItem.Marker, String)? {
        if let bullet = trimmed.wholeMatch(of: /[-*+•]\s+(.+)/) {
            let text = String(bullet.1)
            if let task = text.wholeMatch(of: /\[([ xX])\]\s+(.+)/) {
                return (.task(done: task.1 != " "), String(task.2))
            }
            return (.bullet, text)
        }
        if let number = trimmed.wholeMatch(of: /(\d{1,9}[.)])\s+(.+)/) {
            return (.number(String(number.1)), String(number.2))
        }
        return nil
    }

    /// The text after ">"; a line such as ">= 5" is not a quote.
    private static func quoted(_ trimmed: String) -> String? {
        guard trimmed.hasPrefix(">") else { return nil }
        let rest = trimmed.dropFirst()
        guard let next = rest.first else { return "" }
        if next == " " { return String(rest.dropFirst()) }
        return next == ">" ? String(rest) : nil
    }

    private static func heading(_ line: String) -> MarkdownBlock? {
        let hashes = line.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes), line.dropFirst(hashes).first == " " else { return nil }
        return .heading(level: hashes, text: line.dropFirst(hashes + 1).trimmingCharacters(in: .whitespaces))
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
