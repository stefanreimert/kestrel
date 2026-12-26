import AppKit
import SwiftUI
import KestrelCore
import UniformTypeIdentifiers

/// An image that was pasted or dragged into a prompt field, before it is prepared for Claude.
enum PromptImageInput: Sendable {
    case data(Data)
    case file(URL)

    func prepare() throws -> PromptImage {
        switch self {
        case .data(let data): try PromptImage.prepare(data)
        case .file(let url): try PromptImage.prepare(contentsOf: url)
        }
    }
}

/// The help text of every prompt field that takes images (SPEC, Besluiten "Afbeeldingen en bestanden in een opdracht").
@MainActor let promptAttachmentHelp: LocalizedStringKey = "Plak of sleep een afbeelding; andere bestanden worden een pad. Claude kan geen video bekijken."

/// Puts a message you took back (*Intrekken*) in the field: its text before what you typed since, its images before
/// the ones you added.
@MainActor
func restore(_ message: UserMessage, into draft: Binding<String>, images: Binding<[PromptImage]>) {
    draft.wrappedValue = [message.text, draft.wrappedValue].filter { !$0.isEmpty }.joined(separator: "\n\n")
    images.wrappedValue = message.images + images.wrappedValue
}

/// Adds images to a message: prepared off the main thread, at most `PromptImage.maxPerMessage`. Returns the first
/// problem to show, if any.
@MainActor
func attachImages(_ inputs: [PromptImageInput], to images: Binding<[PromptImage]>) async -> String? {
    let results = await Task.detached(priority: .userInitiated) {
        inputs.map { input in Result { try input.prepare() } }
    }.value
    var problem: String?
    for result in results {
        switch result {
        case .success(let image):
            guard images.wrappedValue.count < PromptImage.maxPerMessage else {
                return PromptImageError.tooMany.localizedDescription
            }
            images.wrappedValue.append(image)
        case .failure(let error):
            problem = problem ?? error.localizedDescription
        }
    }
    return problem
}

// MARK: - Thumbnails

/// A thumbnail of an image; a click shows it large. With `onRemove` it gets an ✕ to take it out of a message.
struct PromptImageThumbnail: View {
    var image: PromptImage
    /// How high it is, and how wide unless `keepsShape`.
    var size: CGFloat
    /// As wide as the image is, within reason, so a screenshot shows whole.
    var keepsShape = false
    var onRemove: (() -> Void)?

    @State private var thumbnail: NSImage?
    @State private var showsLarge = false

    var body: some View {
        Group {
            if let thumbnail {
                Image(nsImage: thumbnail).resizable().scaledToFill()
            } else {
                Color.secondary.opacity(0.12)
            }
        }
        .frame(width: width, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
        .contentShape(Rectangle())
        .onTapGesture { showsLarge = true }
        .popover(isPresented: $showsLarge) { LargeImage(image: image) }
        .overlay(alignment: .topTrailing) {
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, Color.black.opacity(0.6))
                        .font(.system(size: 15))
                }
                .buttonStyle(.plain)
                .padding(2)
                .help("Weghalen")
                .accessibilityLabel("Afbeelding weghalen")
            }
        }
        .help(details)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Afbeelding")
        .task(id: image.id) {
            let image = image
            let pixels = Int(max(width, size) * 2)
            let box = await Task.detached(priority: .utility) { ImageBox(image.thumbnail(maxPixelSize: pixels)) }.value
            if let cgImage = box.image {
                thumbnail = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
            }
        }
    }

    private var width: CGFloat {
        guard keepsShape, image.pixelHeight > 0 else { return size }
        return min(max(size * CGFloat(image.pixelWidth) / CGFloat(image.pixelHeight), size * 0.6), size * 2.4)
    }

    private var details: String {
        let format = image.fileExtension.uppercased()
        guard image.pixelWidth > 0 else { return format }
        return "\(image.pixelWidth) × \(image.pixelHeight) · \(format)"
    }
}

/// A `CGImage` handed from a background task to the main actor; it is immutable.
private struct ImageBox: @unchecked Sendable {
    var image: CGImage?
    init(_ image: CGImage?) { self.image = image }
}

private struct LargeImage: View {
    var image: PromptImage

    private static let most = CGSize(width: 1000, height: 720)

    var body: some View {
        if let nsImage = NSImage(data: image.data) {
            ScrollView(size.height > Self.most.height ? .vertical : []) {
                Image(nsImage: nsImage).resizable().frame(width: size.width, height: size.height)
            }
            .frame(width: size.width, height: min(size.height, Self.most.height))
            .padding(8)
        } else {
            Text("Deze afbeelding kan niet getoond worden.").foregroundStyle(.secondary).padding()
        }
    }

    /// Never larger than the image is. A very tall one, such as a whole web page, scrolls: shown whole it is a thin strip.
    private var size: CGSize {
        let width = CGFloat(max(image.pixelWidth, 1)), height = CGFloat(max(image.pixelHeight, 1))
        let scale = min(1, Self.most.width / width, height > width * 3 ? 1 : Self.most.height / height)
        return CGSize(width: width * scale, height: height * scale)
    }
}

/// The images of a message that is being written, each with an ✕.
struct AttachmentStrip: View {
    @Binding var images: [PromptImage]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(images) { image in
                    PromptImageThumbnail(image: image, size: 48) {
                        images.removeAll { $0.id == image.id }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }
}

// MARK: - Text view

/// A plain-text field for prompts that takes images by ⌘V or dragging, and turns other dragged files into their
/// quoted path in the text, like the Claude Code terminal (NOTES). SwiftUI's text fields cannot do either.
struct PromptTextView: NSViewRepresentable {
    @Binding var text: String
    /// Whether pasted or dragged images are taken (`onImages`); without, an image file becomes a path too.
    var acceptsImages: Bool
    /// ↩ calls `onSubmit` and ⌥↩ or ⇧↩ makes a new line, like the follow-up field; otherwise ↩ makes a new line.
    var submitsOnReturn = false
    /// Grows with the text up to this many lines; nil takes the height it is given.
    var maxLines: Int?
    /// At least this many lines high, also when empty.
    var minLines = 1
    var focusOnAppear = false
    var onImages: ([PromptImageInput]) -> Void = { _ in }
    var onSubmit: () -> Void = {}
    /// A list above the field (the `/` list) gets these keys first; true when it used the key, so the field does not.
    var onListKey: ((PromptListKey) -> Bool)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        let textView = PromptNSTextView(frame: .zero)
        textView.isRichText = false
        textView.importsGraphics = false
        // A prompt holds code, paths and commands: no curly quotes, long dashes or corrected words, like the terminal.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.allowsUndo = true
        textView.drawsBackground = false
        textView.font = Self.font
        textView.textColor = .textColor
        textView.textContainerInset = .zero
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.string = text
        textView.delegate = context.coordinator
        textView.focusOnAppear = focusOnAppear
        scrollView.documentView = textView
        configure(textView, context: context)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? PromptNSTextView else { return }
        if textView.string != text, !textView.hasMarkedText() {
            textView.string = text
            // Text that did not come from typing (a chosen command, a message you took back): go on after it.
            textView.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        }
        configure(textView, context: context)
    }

    private func configure(_ textView: PromptNSTextView, context: Context) {
        textView.acceptsImages = acceptsImages
        textView.onImages = { context.coordinator.parent.onImages($0) }
        let enabled = context.environment.isEnabled
        if textView.isEditable != enabled { textView.isEditable = enabled }
        textView.textColor = enabled ? .textColor : .disabledControlTextColor
    }

    /// The height for the text at the proposed width, between `minLines` and `maxLines`.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let maxLines else { return nil }
        let width = proposal.width ?? max(nsView.frame.width, 240)
        let padding = ((nsView.documentView as? NSTextView)?.textContainer?.lineFragmentPadding ?? 5) * 2
        var string = text.isEmpty ? " " : text
        if string.hasSuffix("\n") { string += " " }
        let bounds = NSAttributedString(string: string, attributes: [.font: Self.font]).boundingRect(
            with: NSSize(width: max(1, width - padding), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading])
        let line = Self.lineHeight
        let height = min(max(ceil(bounds.height), line * CGFloat(minLines)), line * CGFloat(max(maxLines, minLines)))
        return CGSize(width: width, height: height + 1)
    }

    static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    static var lineHeight: CGFloat { ceil(NSLayoutManager().defaultLineHeight(for: font)) }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PromptTextView

        init(_ parent: PromptTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            let shift = NSApp.currentEvent?.modifierFlags.contains(.shift) == true
            if !shift, let key = PromptListKey(selector), parent.onListKey?(key) == true { return true }
            guard parent.submitsOnReturn, selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            if shift {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else {
                parent.onSubmit()
            }
            return true
        }
    }
}

/// A key that a list above a prompt field can take over from the field.
enum PromptListKey {
    case up, down
    /// ↩: choose, unless the field should send.
    case accept
    /// ⇥: fill in the chosen row.
    case complete
    /// esc.
    case cancel

    init?(_ selector: Selector) {
        switch selector {
        case #selector(NSResponder.moveUp(_:)): self = .up
        case #selector(NSResponder.moveDown(_:)): self = .down
        case #selector(NSResponder.insertNewline(_:)): self = .accept
        case #selector(NSResponder.insertTab(_:)): self = .complete
        case #selector(NSResponder.cancelOperation(_:)): self = .cancel
        default: return nil
        }
    }
}

/// The text view behind `PromptTextView`: decides what a paste or drop is (NOTES, "Afbeeldingen en bestanden in een
/// bericht"). Files come first: images are attached, anything else becomes its quoted path. Then text, then image data
/// such as a screenshot on the clipboard; when the source offers both, its own order decides.
final class PromptNSTextView: NSTextView {
    var acceptsImages = true
    var focusOnAppear = false
    var onImages: (([PromptImageInput]) -> Void)?

    static let imageTypes: [NSPasteboard.PasteboardType] = [
        .png, .tiff,
        NSPasteboard.PasteboardType(UTType.jpeg.identifier),
        NSPasteboard.PasteboardType(UTType.heic.identifier),
        NSPasteboard.PasteboardType(UTType.gif.identifier),
        NSPasteboard.PasteboardType(UTType.webP.identifier),
    ]

    private var extraTypes: [NSPasteboard.PasteboardType] {
        [.fileURL] + (acceptsImages ? Self.imageTypes : [])
    }

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        let base = super.readablePasteboardTypes
        return extraTypes.filter { !base.contains($0) } + base
    }

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        let base = super.acceptableDragTypes
        return extraTypes.filter { !base.contains($0) } + base
    }

    override func preferredPasteboardType(
        from availableTypes: [NSPasteboard.PasteboardType], restrictedToTypesFrom allowedTypes: [NSPasteboard.PasteboardType]?
    ) -> NSPasteboard.PasteboardType? {
        if availableTypes.contains(.fileURL) { return .fileURL }
        let text = super.preferredPasteboardType(from: availableTypes, restrictedToTypesFrom: allowedTypes)
        guard acceptsImages, let image = availableTypes.first(where: Self.imageTypes.contains) else { return text }
        guard let text, let textIndex = availableTypes.firstIndex(of: text),
              let imageIndex = availableTypes.firstIndex(of: image) else { return image }
        // Image types the plain-text view reads by itself (TIFF, PNG) would insert nothing.
        if text == image || Self.imageTypes.contains(text) { return image }
        return imageIndex < textIndex ? image : text
    }

    override func readSelection(from pboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if type == .fileURL {
            let urls = pboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
            guard !urls.isEmpty else { return super.readSelection(from: pboard, type: type) }
            let images = acceptsImages ? urls.filter(PromptImage.isImageFile) : []
            let others = urls.filter { !images.contains($0) }
            if !others.isEmpty {
                insertText(PromptPaths.quoted(others) + " ", replacementRange: selectedRange())
            }
            if !images.isEmpty { onImages?(images.map { .file($0) }) }
            return true
        }
        if acceptsImages, Self.imageTypes.contains(type), let data = pboard.data(forType: type) {
            onImages?([.data(data)])
            return true
        }
        return super.readSelection(from: pboard, type: type)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard focusOnAppear, let window else { return }
        focusOnAppear = false
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === window else { return }
            window.makeFirstResponder(self)
        }
    }
}

// MARK: - Fields

/// A multi-line prompt with a border, for a new session. With `images`, it takes images (SPEC, Besluiten
/// "Afbeeldingen en bestanden in een opdracht"); dragged files that are not images become their path.
struct PromptEditor: View {
    @Binding var text: String
    var images: Binding<[PromptImage]>?
    var placeholder: LocalizedStringKey = ""
    /// Height of the text area; images and problems come on top of it.
    var height: ClosedRange<CGFloat> = 64...140
    var focusOnAppear = false

    @State private var problem: String?

    init(
        text: Binding<String>, images: Binding<[PromptImage]>? = nil, placeholder: LocalizedStringKey = "",
        height: ClosedRange<CGFloat> = 64...140, focusOnAppear: Bool = false
    ) {
        _text = text
        self.images = images
        self.placeholder = placeholder
        self.height = height
        self.focusOnAppear = focusOnAppear
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            VStack(alignment: .leading, spacing: 6) {
                if let images, !images.wrappedValue.isEmpty {
                    AttachmentStrip(images: images)
                        .padding(.horizontal, 6)
                        .padding(.top, 6)
                }
                PromptTextView(text: $text, acceptsImages: images != nil, focusOnAppear: focusOnAppear, onImages: attach)
                    .frame(minHeight: height.lowerBound, maxHeight: height.upperBound)
                    .padding(6)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text(placeholder)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .allowsHitTesting(false)
                        }
                    }
            }
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
            .help(images == nil ? Text(verbatim: "") : Text(promptAttachmentHelp))
            if let problem {
                AttachmentProblem(text: problem)
            }
        }
        .onChange(of: text) { problem = nil }
    }

    private func attach(_ inputs: [PromptImageInput]) {
        guard let images else { return }
        Task { problem = await attachImages(inputs, to: images) }
    }
}

/// Why an image was not added.
struct AttachmentProblem: View {
    var text: String

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.caption)
            .foregroundStyle(.signalOrange)
            .fixedSize(horizontal: false, vertical: true)
    }
}
