import AppKit
import SwiftUI
import KestrelCore

/// The search field of a file: how many hits there are, and to the next (↩, ⌘G) and the previous (⇧↩, ⇧⌘G).
struct FileSearchField: View {
    @Binding var query: String
    @Binding var search: TextSearch
    var focused: FocusState<Bool>.Binding

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Zoek in bestand", text: $query)
                    .textFieldStyle(.plain)
                    .focused(focused)
                    // The field takes return and escape before the buttons of the window do.
                    .onExitCommand { if query.isEmpty { dismiss() } else { query = "" } }
                    .onSubmit {
                        guard !query.isEmpty else { return dismiss() }
                        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { search.previous() } else { search.next() }
                        focused.wrappedValue = true
                    }
                if !query.isEmpty {
                    count.font(.caption).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                }
            }
            .padding(.horizontal, 8)
            .frame(width: 240, height: 26)
            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
            ControlGroup {
                Button { search.previous() } label: { Label("Vorige", systemImage: "chevron.up") }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
                    .help("Vorige (⇧⌘G)")
                Button { search.next() } label: { Label("Volgende", systemImage: "chevron.down") }
                    .keyboardShortcut("g")
                    .help("Volgende (⌘G)")
            }
            .labelStyle(.iconOnly)
            .fixedSize()
            .disabled(search.hits.isEmpty)
        }
        .background {
            Button { focused.wrappedValue = true } label: { EmptyView() }
                .keyboardShortcut("f")
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private var count: Text {
        guard let index = search.index else { return Text("Niets gevonden") }
        return search.isCut ? Text("\(index + 1) van \(search.hits.count)+") : Text("\(index + 1) van \(search.hits.count)")
    }
}

// MARK: - Hits in a markdown file

private struct TextSearchKey: EnvironmentKey {
    static let defaultValue: TextSearch? = nil
}

extension EnvironmentValues {
    /// The search in the file around this text; nil outside a file.
    var textSearch: TextSearch? {
        get { self[TextSearchKey.self] }
        set { self[TextSearchKey.self] = newValue }
    }
}

/// Where the current hit is on screen; the text that has it says so.
private struct HitPoint: PreferenceKey {
    static let defaultValue: Anchor<CGPoint>? = nil
    static func reduce(value: inout Anchor<CGPoint>?, nextValue: () -> Anchor<CGPoint>?) {
        value = value ?? nextValue()
    }
}

/// A text of a markdown file with its hits marked. Outside a file it is just the text.
struct SearchedText: View {
    var string: AttributedString
    /// Its number in `MarkdownFile.shownTexts`.
    var number: Int

    @Environment(\.textSearch) private var search

    var body: some View {
        if let search {
            Text(marked(search))
                .anchorPreference(key: HitPoint.self, value: .unitPoint(place(search.current))) { point in
                    search.current?.text == number ? point : nil
                }
        } else {
            Text(string)
        }
    }

    private func marked(_ search: TextSearch) -> AttributedString {
        var string = string
        for hit in search.hits(in: number) {
            guard let range = Range(hit.range, in: string) else { continue }
            string[range].backgroundColor = Color(nsColor: hit == search.current ? HitColor.current : HitColor.other)
            if hit == search.current { string[range].foregroundColor = .black }
        }
        return string
    }

    /// SwiftUI does not tell where a word is in a text. By its line and column it is exact in code, and near enough in
    /// a paragraph that wraps.
    private func place(_ hit: TextSearch.Hit?) -> UnitPoint {
        guard let hit, hit.text == number else { return .center }
        let text = String(string.characters) as NSString
        let lines = text.components(separatedBy: "\n").map { ($0 as NSString).length }
        let before = text.substring(to: min(hit.range.location, text.length)).components(separatedBy: "\n")
        let column = Double((before.last ?? "").utf16.count) + Double(hit.range.length) / 2
        return UnitPoint(
            x: min(1, column / Double(max(1, lines.max() ?? 1))),
            y: (Double(before.count) - 0.5) / Double(lines.count))
    }
}

/// Scrolls a code block or a wide table sideways, also to the current hit.
struct HitScrollView<Content: View>: View {
    @ViewBuilder var content: Content

    @Environment(\.textSearch) private var search
    @State private var target: TextSearch.Hit?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                content.scrollsToHit($target, axis: .horizontal, proxy: proxy)
            }
            .onChange(of: search?.current, initial: true) { _, hit in target = hit }
        }
    }
}

extension View {
    /// Scrolls the scroll view around this one to the current hit, when that is in here and not on screen yet.
    /// `target` is the hit to go to; it becomes nil once that is done, so that you can scroll away from it.
    func scrollsToHit(_ target: Binding<TextSearch.Hit?>, axis: Axis, proxy: ScrollViewProxy) -> some View {
        modifier(ScrollsToHit(target: target, axis: axis, proxy: proxy))
    }
}

private struct ScrollsToHit: ViewModifier {
    @Binding var target: TextSearch.Hit?
    var axis: Axis
    var proxy: ScrollViewProxy

    @Namespace private var place

    func body(content: Content) -> some View {
        content.overlayPreferenceValue(HitPoint.self) { point in
            if let point {
                GeometryReader { geometry in spot(geometry[point], in: geometry) }
            }
        }
    }

    private func spot(_ point: CGPoint, in geometry: GeometryProxy) -> some View {
        let stack = axis == .vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
        // Space of its own before the place: with padding, the scroll view takes the middle of both.
        return stack {
            Color.clear.frame(width: axis == .horizontal ? max(0, point.x) : 1, height: axis == .vertical ? max(0, point.y) : 1)
            Color.clear.frame(width: 1, height: 1).id(place)
        }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: target, initial: true) {
                guard target != nil else { return }
                // After this layout: only then the scroll view knows the place.
                DispatchQueue.main.async {
                    if !isShown(point, in: geometry) { proxy.scrollTo(place, anchor: .center) }
                    target = nil
                }
            }
    }

    /// With some room around it: a hit at the very edge is not really on screen.
    private func isShown(_ point: CGPoint, in geometry: GeometryProxy) -> Bool {
        guard let screen = geometry.bounds(of: .scrollView) else { return false }
        return switch axis {
        case .vertical: point.y > screen.minY + 16 && point.y < screen.maxY - 16
        case .horizontal: point.x > screen.minX + 24 && point.x < screen.maxX - 24
        }
    }
}

/// The colours of the hits, in both kinds of file.
enum HitColor {
    static let current = NSColor.findHighlightColor
    static let other = NSColor.findHighlightColor.withAlphaComponent(0.35)
}
