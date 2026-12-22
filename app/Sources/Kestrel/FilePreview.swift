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
}

/// Shows one file read-only.
struct FilePreviewSheet: View {
    var preview: FilePreview

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var contents: FileContents?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(preview.title).font(.headline).lineLimit(1).truncationMode(.middle)
            Text(verbatim: Format.path(preview.url.path) + (preview.line.map { ":\($0)" } ?? ""))
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
                .textSelection(.enabled)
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
                Button("Sluiten") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 760, height: 600)
        // Escape closes it too: a button listens to one key, and "Sluiten" has return.
        .background {
            Button { dismiss() } label: { EmptyView() }
                .keyboardShortcut(.cancelAction)
                .opacity(0)
                .accessibilityHidden(true)
        }
        .task(id: preview.id) {
            let url = preview.url
            contents = await Task.detached { FileContents.read(url) }.value
        }
    }

    @ViewBuilder private var file: some View {
        switch contents {
        case nil:
            ProgressView()
        case .text("", _)?:
            Text("Leeg bestand.").foregroundStyle(.secondary)
        case .text(let text, _)?:
            // A line number counts in the text as it is.
            if let folder = preview.folder, preview.line == nil, ["md", "markdown"].contains(preview.url.pathExtension.lowercased()) {
                // A link in a document counts from the document; a click shows that file here instead.
                MarkdownDocument(text: text)
                    .opensFiles(in: folder, beside: preview.url)
            } else {
                PlainFileText(text: text, line: preview.line)
            }
        case .binary?:
            Text("Dit bestand is geen tekst.").foregroundStyle(.secondary)
        case .unreadable?:
            Text("Kon \(preview.title) niet lezen.").foregroundStyle(.secondary)
        }
    }
}

/// The text of a file in an `NSTextView`: quick with long files, one selection over all lines, ⌘F, and it can scroll to
/// a line.
private struct PlainFileText: NSViewRepresentable {
    var text: String
    var line: Int?

    func makeNSView(context: Context) -> NSScrollView {
        let textView = NSTextView(usingTextLayoutManager: false)
        textView.isEditable = false
        textView.isRichText = false
        textView.usesFindBar = true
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
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
        textView.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        textView.textColor = .labelColor
        guard let line, let range = Self.range(ofLine: line, in: text as NSString) else { return }
        textView.textStorage?.addAttribute(
            .backgroundColor, value: NSColor.findHighlightColor.withAlphaComponent(0.35), range: range)
        // The sheet has its size only after this.
        DispatchQueue.main.async {
            guard let layout = textView.layoutManager, let container = textView.textContainer else { return }
            // Also what comes after the line: the view is as tall as what is laid out, and scrolls no further.
            layout.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(textView.string.utf16.count, NSMaxRange(range) + 20_000)))
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let top = layout.boundingRect(forGlyphRange: glyphs, in: container).minY
            textView.scroll(NSPoint(x: 0, y: max(0, top - scrollView.contentView.bounds.height / 3)))
        }
    }

    private static func range(ofLine line: Int, in text: NSString) -> NSRange? {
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
