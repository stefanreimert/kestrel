import AppKit
import SwiftUI
import KestrelCore

/// A file to show read-only: from the trust step's "Bekijk", or a name you clicked in a conversation or a terminal.
struct FilePreview: Identifiable {
    var url: URL
    var title: String
    /// The line the name gave ("src/a.swift:12").
    var line: Int?
    /// The worktree, when you clicked the name of the file: markdown is laid out and there is a button to the editor.
    /// Nil in the trust step, which shows a file exactly as it is, comments and all.
    var folder: String?

    var id: String { "\(url.path):\(line ?? 0)" }

    /// Whether it is shown as laid-out markdown. A line number counts in the text as it is.
    var isLaidOut: Bool {
        folder != nil && line == nil && ["md", "markdown"].contains(url.pathExtension.lowercased())
    }
}

/// Shows one file read-only.
struct FilePreviewSheet: View {
    var preview: FilePreview

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var contents: FileContents?
    /// Markdown that is laid out; nil for a file that is shown as it is.
    @State private var markdown: MarkdownFile?
    /// What the file shows, to search in.
    @State private var texts: [String] = []
    @State private var query = ""
    @State private var search = TextSearch()
    /// The last hit you were at.
    @State private var place: TextSearch.Hit?
    @FocusState private var searching: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(preview.title).font(.headline).lineLimit(1).truncationMode(.middle)
                    Text(verbatim: Format.path(preview.url.path) + (preview.line.map { ":\($0)" } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 0)
                if case .text(let text, _) = contents, !text.isEmpty {
                    FileSearchField(query: $query, search: $search, focused: $searching)
                }
            }
            file
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .textBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
            HStack {
                if case .text(_, isCut: true) = contents {
                    Text("Alleen het begin van dit lange bestand.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if preview.folder != nil {
                    if case .text = contents {
                        Button("Openen in editor") {
                            model.openInEditor(preview.url)
                            dismiss()
                        }
                    } else if contents != nil {
                        Button("Toon in Finder") { NSWorkspace.shared.activateFileViewerSelecting([preview.url]) }
                    }
                }
                // While you search, return goes to the next hit.
                Button("Sluiten") { dismiss() }.keyboardShortcut(query.isEmpty ? .defaultAction : nil)
            }
        }
        .padding(20)
        .frame(width: 760, height: 600)
        // Escape closes it too, after the search: a button listens to one key, and "Sluiten" has return.
        .background {
            Button { if query.isEmpty { dismiss() } else { query = "" } } label: { EmptyView() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        // With the cursor in the text, a sheet closes on escape by itself, before that button gets it.
        .interactiveDismissDisabled(!query.isEmpty)
        .task(id: preview.id) {
            let (url, isLaidOut) = (preview.url, preview.isLaidOut)
            query = ""
            texts = []
            (contents, markdown) = await Task.detached {
                let contents = FileContents.read(url)
                guard isLaidOut, case .text(let text, _) = contents else { return (contents, nil) }
                return (contents, MarkdownFile(text))
            }.value
            if let markdown {
                texts = await Task.detached { markdown.shownTexts }.value
            } else if case .text(let text, _) = contents {
                texts = [text]
            }
        }
        .onChange(of: query) { find() }
        .onChange(of: texts) { find() }
    }

    /// While you type, you stay at the hit where you are; a new search starts at the top, or at the line you clicked.
    private func find() {
        place = query.isEmpty ? nil : search.current ?? place
        search = TextSearch(query, in: texts, from: place ?? lineStart)
    }

    private var lineStart: TextSearch.Hit? {
        guard let line = preview.line, let text = texts.first else { return nil }
        return PlainFileText.range(ofLine: line, in: text as NSString).map { TextSearch.Hit(text: 0, range: $0) }
    }

    @ViewBuilder private var file: some View {
        switch contents {
        case nil:
            ProgressView()
        case .text("", _)?:
            Text("Leeg bestand.").foregroundStyle(.secondary)
        case .text(let text, _)?:
            if let folder = preview.folder, let markdown {
                // A link in a document counts from the document; a click shows that file here instead.
                MarkdownDocument(file: markdown, search: search)
                    .opensFiles(in: folder, beside: preview.url)
            } else {
                PlainFileText(text: text, line: preview.line, search: search)
            }
        case .binary?:
            Text("Dit bestand is geen tekst.").foregroundStyle(.secondary)
        case .unreadable?:
            Text("Kon \(preview.title) niet lezen.").foregroundStyle(.secondary)
        }
    }
}

/// The text of a file in an `NSTextView`: quick with long files, one selection over all lines, and it can scroll to a
/// line or a hit.
private struct PlainFileText: NSViewRepresentable {
    var text: String
    var line: Int?
    var search: TextSearch

    final class Coordinator {
        /// The search that is marked in the text.
        var search = TextSearch()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView(usingTextLayoutManager: false)
        textView.isEditable = false
        textView.isRichText = false
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 6, height: 8)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        let scrollView = NSScrollView()
        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        if textView.string != text { show(in: textView) }
        guard context.coordinator.search != search else { return }
        mark(from: context.coordinator.search, in: textView)
        context.coordinator.search = search
    }

    private func show(in textView: NSTextView) {
        textView.string = text
        textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        textView.textColor = .labelColor
        guard let line, let range = Self.range(ofLine: line, in: text as NSString) else { return }
        textView.textStorage?.addAttribute(.backgroundColor, value: HitColor.other, range: range)
        // The sheet has its size only after this.
        DispatchQueue.main.async { Self.scroll(to: range, in: textView) }
    }

    /// Temporary attributes: the text and its layout stay as they are.
    private func mark(from old: TextSearch, in textView: NSTextView) {
        guard let layout = textView.layoutManager else { return }
        if old.hits == search.hits {
            // On to another hit: only two change.
            if let hit = old.current { mark(hit, isCurrent: false, in: layout) }
        } else {
            let all = NSRange(location: 0, length: (textView.string as NSString).length)
            layout.removeTemporaryAttribute(.backgroundColor, forCharacterRange: all)
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: all)
            for hit in search.hits { mark(hit, isCurrent: false, in: layout) }
        }
        guard let hit = search.current else { return }
        mark(hit, isCurrent: true, in: layout)
        if !Self.isVisible(hit.range, in: textView) { Self.scroll(to: hit.range, in: textView) }
    }

    private func mark(_ hit: TextSearch.Hit, isCurrent: Bool, in layout: NSLayoutManager) {
        layout.addTemporaryAttribute(.backgroundColor, value: isCurrent ? HitColor.current : HitColor.other, forCharacterRange: hit.range)
        if isCurrent {
            layout.addTemporaryAttribute(.foregroundColor, value: NSColor.black, forCharacterRange: hit.range)
        } else {
            layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: hit.range)
        }
    }

    private static func scroll(to range: NSRange, in textView: NSTextView) {
        guard let layout = textView.layoutManager, let scrollView = textView.enclosingScrollView else { return }
        // Also what comes after it: the view is as tall as what is laid out, and scrolls no further.
        layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(textView.string.utf16.count, NSMaxRange(range) + 20_000)))
        guard let top = place(of: range, in: textView)?.minY else { return }
        textView.scroll(NSPoint(x: 0, y: max(0, top - scrollView.contentView.bounds.height / 3)))
    }

    private static func isVisible(_ range: NSRange, in textView: NSTextView) -> Bool {
        place(of: range, in: textView).map(textView.visibleRect.contains) ?? false
    }

    private static func place(of range: NSRange, in textView: NSTextView) -> NSRect? {
        guard let layout = textView.layoutManager, let container = textView.textContainer else { return nil }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return layout.boundingRect(forGlyphRange: glyphs, in: container)
            .offsetBy(dx: textView.textContainerOrigin.x, dy: textView.textContainerOrigin.y)
    }

    static func range(ofLine line: Int, in text: NSString) -> NSRange? {
        var start = 0
        for _ in 1..<max(1, line) {
            start = NSMaxRange(text.lineRange(for: NSRange(location: start, length: 0)))
            guard start < text.length else { return nil }
        }
        return text.lineRange(for: NSRange(location: start, length: 0))
    }
}

// MARK: - File names in a conversation

/// Where the file names in a conversation are looked up (Besluiten, *Klikbare bestanden*).
struct FileLinks: Equatable {
    var finder: FileFinder
    /// Not used itself: when a turn starts or ends the texts look again, for files Claude made in the meantime.
    var turnActive: Bool

    /// Makes the names of files that are there into links. Inline code may be a name as a whole, also with a space.
    func link(_ string: inout AttributedString, prose: Bool) {
        var found: [(range: Range<AttributedString.Index>, url: URL?)] = []
        for run in string.runs {
            let text = String(string[run.range].characters)
            if let url = run.link {
                // "[plan](docs/plan.md)": a link without a scheme is a path; one to nothing is just text.
                guard url.scheme == nil || url.isFileURL else { continue }
                let name = url.isFileURL ? url.absoluteString : url.relativeString.removingPercentEncoding ?? url.relativeString
                found.append((run.range, finder.file(name)?.address))
                continue
            }
            let isCode = run.inlinePresentationIntent?.contains(.code) == true
            if isCode, let file = finder.file(text) {
                found.append((run.range, file.address))
                continue
            }
            for match in finder.matches(in: text, prose: prose && !isCode) {
                let characters = string.characters
                let start = characters.index(run.range.lowerBound, offsetBy: text.distance(from: text.startIndex, to: match.range.lowerBound))
                let end = characters.index(start, offsetBy: text.distance(from: match.range.lowerBound, to: match.range.upperBound))
                found.append((start..<end, match.link.address))
            }
        }
        for (range, url) in found {
            string[range].link = url
            string[range].foregroundColor = url == nil ? nil : .accentColor
        }
    }
}

private struct FileLinksKey: EnvironmentKey {
    static let defaultValue: FileLinks? = nil
}

extension EnvironmentValues {
    /// Nil: file names are plain text.
    var fileLinks: FileLinks? {
        get { self[FileLinksKey.self] }
        set { self[FileLinksKey.self] = newValue }
    }
}

extension View {
    /// Names of files in `folder`, or first in the folder of `document`, become links in the texts below, and a click
    /// shows the file.
    func opensFiles(in folder: String, beside document: URL? = nil, turnActive: Bool = false) -> some View {
        modifier(OpensFiles(folder: folder, document: document, turnActive: turnActive))
    }
}

private struct OpensFiles: ViewModifier {
    var folder: String
    var document: URL?
    var turnActive: Bool

    @Environment(AppModel.self) private var model

    private var fileLinks: FileLinks? {
        let folders = [document?.deletingLastPathComponent().path, folder].compactMap { $0 }
        return folder.isEmpty ? nil : FileLinks(finder: FileFinder(folders: folders), turnActive: turnActive)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.fileLinks, fileLinks)
            .environment(\.openURL, OpenURLAction { url in
                guard let file = FileLink(address: url) else { return .systemAction }
                model.showFile(file, folder: folder)
                return .handled
            })
    }
}

/// Plain text with its file names as links.
struct FileLinkedText: View {
    var text: String
    /// A sentence, not output: see `FileFinder.matches(in:prose:)`.
    var prose = false

    @Environment(\.fileLinks) private var fileLinks

    var body: some View {
        Text(linked)
    }

    private var linked: AttributedString {
        var string = AttributedString(text)
        fileLinks?.link(&string, prose: prose)
        return string
    }
}
