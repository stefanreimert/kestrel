import SwiftUI
import KestrelCore

/// Claude's markdown: paragraphs with inline styling, headings, lists, tables, quotes and code blocks.
struct MarkdownText: View {
    var text: String

    var body: some View {
        MarkdownBlocks(blocks: MarkdownBlock.parse(text))
            .textSelection(.enabled)
    }

    /// Inline markdown, with `code` in colour as the CLI shows it, and with `files` the names of files as links.
    static func inline(_ text: String, files: FileLinks? = nil) -> AttributedString {
        var string = MarkdownBlock.inline(text)
        let code = string.runs.filter { $0.inlinePresentationIntent?.contains(.code) == true }.map(\.range)
        for range in code { string[range].foregroundColor = Color.signalPurple }
        files?.link(&string, prose: true)
        return string
    }
}

/// A markdown file, with a scroll view of its own. Lazy, because a file can be long.
struct MarkdownDocument: View {
    var file: MarkdownFile
    var search: TextSearch

    /// The blocks that are laid out: on screen, or close to it.
    private final class LaidOut {
        var blocks: Set<Int> = []
    }

    @State private var laidOut = LaidOut()
    @State private var target: TextSearch.Hit?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(file.blocks.enumerated()), id: \.offset) { index, block in
                        MarkdownBlocks(blocks: [block], firstText: file.firstTexts[index])
                            .scrollsToHit($target, axis: .vertical, proxy: proxy)
                            .onAppear { laidOut.blocks.insert(index) }
                            .onDisappear { laidOut.blocks.remove(index) }
                    }
                }
                .textSelection(.enabled)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .environment(\.textSearch, search)
            .onChange(of: search.current) { _, hit in
                target = hit
                // Far away the block is not laid out, and the hit has no place yet: first the block.
                if let hit, let block = file.block(ofText: hit.text), !laidOut.blocks.contains(block) {
                    proxy.scrollTo(block)
                }
            }
        }
    }
}

private struct MarkdownBlocks: View {
    var blocks: [MarkdownBlock]
    /// The number of the first text in here, for the hits of a search (`MarkdownBlock.shownTexts`).
    var firstText = 0

    @Environment(\.fileLinks) private var files

    var body: some View {
        let firstTexts = MarkdownBlock.firstTexts(of: blocks, from: firstText)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                switch block {
                case .paragraph(let paragraph):
                    SearchedText(string: MarkdownText.inline(paragraph, files: files), number: firstTexts[index])
                        .fixedSize(horizontal: false, vertical: true)
                case .heading(let level, let heading):
                    SearchedText(string: MarkdownText.inline(heading, files: files), number: firstTexts[index])
                        .font(level <= 2 ? .title3.weight(.semibold) : .headline)
                        .padding(.top, 4)
                case .code(_, let code):
                    CodeBox(text: code, number: firstTexts[index])
                case .list(let items):
                    MarkdownList(items: items, firstText: firstTexts[index])
                case .table(let table):
                    MarkdownTableView(table: table, firstText: firstTexts[index])
                case .quote(let quoted):
                    MarkdownBlocks(blocks: quoted, firstText: firstTexts[index])
                        .foregroundStyle(.secondary)
                        .padding(.leading, 12)
                        .overlay(alignment: .leading) {
                            Capsule().fill(Color(nsColor: .separatorColor)).frame(width: 3)
                        }
                case .rule:
                    Divider()
                }
            }
        }
    }
}

/// A list: the text of an item that wraps stays beside its mark.
private struct MarkdownList: View {
    var items: [MarkdownListItem]
    var firstText: Int

    @Environment(\.fileLinks) private var files

    var body: some View {
        let digits = items.map { number($0).count }.max() ?? 0
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    mark(item, digits: digits)
                    SearchedText(string: MarkdownText.inline(item.text, files: files), number: firstText + index)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, CGFloat(item.level) * 20)
            }
        }
    }

    @ViewBuilder private func mark(_ item: MarkdownListItem, digits: Int) -> some View {
        switch item.marker {
        case .bullet:
            Text(verbatim: item.level == 0 ? "•" : "◦").foregroundStyle(.secondary)
        case .number:
            // Figure spaces, so "9." ends where "10." does.
            let number = number(item)
            Text(verbatim: String(repeating: "\u{2007}", count: digits - number.count) + number)
                .monospacedDigit()
                .foregroundStyle(.secondary)
        case .task(let done):
            Image(systemName: done ? "checkmark.square.fill" : "square")
                .foregroundStyle(done ? Color.signalGreen : Color.secondary)
                .accessibilityLabel(done ? Text("Klaar") : Text("Nog te doen"))
        }
    }

    private func number(_ item: MarkdownListItem) -> String {
        if case .number(let number) = item.marker { return number }
        return ""
    }
}

/// A table as wide as its text. Text that does not fit wraps in its cell; with too many columns for that the table
/// scrolls sideways.
private struct MarkdownTableView: View {
    var table: MarkdownTable
    var firstText: Int

    @Environment(\.fileLinks) private var files

    var body: some View {
        ViewThatFits(in: .horizontal) {
            grid(scrolls: false)
            HitScrollView { grid(scrolls: true) }
        }
    }

    private func grid(scrolls: Bool) -> some View {
        MarkdownTableLayout(alignments: table.alignments, scrolls: scrolls) {
            // The order the layout counts on: the band behind the header, a line above every row, the cells.
            Rectangle().fill(Color.secondary.opacity(0.12))
            ForEach(table.rows.indices, id: \.self) { _ in
                Rectangle().fill(Color(nsColor: .separatorColor))
            }
            cells(table.header, firstText: firstText).fontWeight(.semibold)
            ForEach(Array(table.rows.enumerated()), id: \.offset) { index, row in
                cells(row, firstText: firstText + (index + 1) * table.header.count)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
    }

    private func cells(_ row: [String], firstText: Int) -> some View {
        ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
            SearchedText(string: MarkdownText.inline(cell, files: files), number: firstText + column)
                .multilineTextAlignment(textAlignment(column))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
        }
    }

    private func textAlignment(_ column: Int) -> TextAlignment {
        switch table.alignments[column] {
        case .leading: .leading
        case .center: .center
        case .trailing: .trailing
        }
    }
}

/// Lays out a table's cells. `Grid` wraps a wide column while there is room left, and in a lazy stack it reports less
/// height than it draws.
private struct MarkdownTableLayout: Layout {
    var alignments: [MarkdownTable.Alignment]
    /// In a horizontal scroll view: the columns are as wide as their text, up to `widest`.
    var scrolls: Bool

    private static let narrowest = 90.0
    private static let widest = 280.0

    struct Cache {
        /// Per column its widest cell without wrapping.
        var natural: [Double]
        var measured: Measured?
    }

    struct Measured {
        var width: Double
        var columns: [Double]
        var rows: [Double]

        var size: CGSize { CGSize(width: columns.reduce(0, +), height: rows.reduce(0, +)) }
    }

    /// With the header. The band, a line above every other row and the cells make rows + rows × columns subviews.
    private func rowCount(_ subviews: Subviews) -> Int {
        subviews.count / (alignments.count + 1)
    }

    private func cell(_ row: Int, _ column: Int, rows: Int) -> Int {
        rows + row * alignments.count + column
    }

    func makeCache(subviews: Subviews) -> Cache {
        let rows = rowCount(subviews)
        return Cache(natural: alignments.indices.map { column in
            (0..<rows).map { Double(subviews[cell($0, column, rows: rows)].sizeThatFits(.unspecified).width.rounded(.up)) }.max() ?? 0
        })
    }

    private func measure(_ width: Double, _ subviews: Subviews, _ cache: inout Cache) -> Measured {
        if let measured = cache.measured, measured.width == width { return measured }
        let rows = rowCount(subviews)
        let columns = MarkdownTable.columnWidths(natural: cache.natural, minimum: Self.narrowest, width: width)
        let heights = (0..<rows).map { row in
            alignments.indices.map { column in
                Double(subviews[cell(row, column, rows: rows)]
                    .sizeThatFits(ProposedViewSize(width: columns[column], height: nil)).height.rounded(.up))
            }.max() ?? 0
        }
        let measured = Measured(width: width, columns: columns, rows: heights)
        cache.measured = measured
        return measured
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        if scrolls {
            return measure(cache.natural.map { min($0, Self.widest) }.reduce(0, +), subviews, &cache).size
        }
        // Without a width `ViewThatFits` asks whether the table fits: it does when its narrowest form does.
        return measure(proposal.width.map(Double.init) ?? 0, subviews, &cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let measured = measure(bounds.width, subviews, &cache)
        let rows = measured.rows.count
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: measured.rows[0]))
        var y = bounds.minY
        for row in 0..<rows {
            if row > 0 {
                subviews[row].place(at: CGPoint(x: bounds.minX, y: y), proposal: ProposedViewSize(width: bounds.width, height: 1))
            }
            var x = bounds.minX
            for column in alignments.indices {
                let width = measured.columns[column]
                let (anchor, offset): (UnitPoint, Double) = switch alignments[column] {
                case .leading: (.topLeading, 0)
                case .center: (.top, width / 2)
                case .trailing: (.topTrailing, width)
                }
                subviews[cell(row, column, rows: rows)].place(
                    at: CGPoint(x: x + offset, y: y), anchor: anchor,
                    proposal: ProposedViewSize(width: width, height: measured.rows[row]))
                x += width
            }
            y += measured.rows[row]
        }
    }
}
