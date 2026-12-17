import SwiftUI
import KestrelCore

/// A rounded panel with the system's control background, as used for the sections in the designs.
struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .separatorColor)))
    }
}

/// A page beside the tree (Toezicht, Gebruik, a project): its parts in one column, or in two side by side once the
/// window is wide enough for both (`PageColumns`), so a wide window does not leave its right half empty. Narrow, the
/// second part follows the first, as one column.
struct AdaptivePage<Primary: View, Secondary: View>: View {
    /// The widest a column gets.
    var single: CGFloat
    /// The narrowest the first and the second part can be.
    var minimums: (primary: CGFloat, secondary: CGFloat)
    var spacing: CGFloat = 22
    @ViewBuilder var primary: Primary
    @ViewBuilder var secondary: Secondary

    private static var padding: CGFloat { 24 }
    private static var gap: CGFloat { 28 }

    var body: some View {
        GeometryReader { proxy in
            let columns = PageColumns.fit(width: proxy.size.width - 2 * Self.padding, single: single,
                                          primaryMinimum: minimums.primary, secondaryMinimum: minimums.secondary,
                                          gap: Self.gap)
            // One layout that changes, not two views: what you typed in a field stays when the window crosses the width.
            let layout = columns.isSplit
                ? AnyLayout(HStackLayout(alignment: .top, spacing: Self.gap))
                : AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
            ScrollView {
                layout {
                    VStack(alignment: .leading, spacing: spacing) { primary }
                        .frame(width: columns.isSplit ? columns.primary : nil, alignment: .leading)
                        .frame(maxWidth: columns.isSplit ? nil : .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: spacing) { secondary }
                        .frame(width: columns.secondary.map { CGFloat($0) }, alignment: .leading)
                        .frame(maxWidth: columns.isSplit ? nil : .infinity, alignment: .leading)
                }
                .frame(maxWidth: columns.isSplit ? nil : single, alignment: .leading)
                .padding(Self.padding)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// The "…" of a bordered *Meer* menu beside buttons. With only the symbol the menu is lower than the buttons; a
/// hidden letter gives it the height of a text button of the same control size.
struct MoreMenuLabel: View {
    var body: some View {
        ZStack {
            Text(verbatim: "M").hidden()
            Image(systemName: "ellipsis")
        }
    }
}

/// Small uppercase-ish heading for the right-hand panels.
struct PanelHeading: View {
    var title: LocalizedStringKey

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
    }
}

struct KeyValueRow: View {
    var label: LocalizedStringKey
    var value: String
    var monospaced = false

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(value)
                .font(monospaced ? .system(.callout, design: .monospaced) : .callout)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.callout)
    }
}

/// A label above a form control, as in the designs.
struct FieldLabel<Content: View>: View {
    var title: LocalizedStringKey
    var caption: LocalizedStringKey?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.callout.weight(.medium))
            content
            if let caption {
                Text(caption).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Monospaced, selectable log text that follows new output.
struct LogView: View {
    var text: String
    var placeholder: LocalizedStringKey = "Nog geen uitvoer."

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                (text.isEmpty ? Text(placeholder) : Text(verbatim: text))
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(text.isEmpty ? .secondary : .primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                Color.clear.frame(height: 1).id("end")
            }
            .onChange(of: text) { proxy.scrollTo("end", anchor: .bottom) }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
        }
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color(nsColor: .separatorColor)))
    }
}

/// A coloured strip with an icon, for setup results and trust warnings.
struct Banner<Actions: View>: View {
    enum Style { case success, warning, failure, progress, info }

    var style: Style
    var text: Text
    @ViewBuilder var actions: Actions

    init(style: Style, text: LocalizedStringKey, @ViewBuilder actions: () -> Actions) {
        self.style = style
        self.text = Text(text)
        self.actions = actions()
    }

    /// For text that is already localized, such as an error from Core.
    @_disfavoredOverload
    init(style: Style, text: String, @ViewBuilder actions: () -> Actions) {
        self.style = style
        self.text = Text(verbatim: text)
        self.actions = actions()
    }

    var body: some View {
        HStack(spacing: 10) {
            icon
            // No fixedSize: at the zero width SwiftUI asks for when it computes the window's minimum size, a
            // fixed-height text reports one letter per line, and the whole window turns blank.
            text.font(.callout).layoutPriority(1)
            Spacer(minLength: 8)
            actions
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(tint.opacity(0.35)))
    }

    private var tint: Color {
        switch style {
        case .success: .signalGreen
        case .warning: .signalOrange
        case .failure: .signalRed
        case .progress, .info: .accentColor
        }
    }

    @ViewBuilder private var icon: some View {
        switch style {
        case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.signalGreen)
        case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.signalOrange)
        case .failure: Image(systemName: "xmark.octagon.fill").foregroundStyle(.signalRed)
        case .progress: ProgressView().controlSize(.small)
        case .info: Image(systemName: "info.circle.fill").foregroundStyle(Color.accentColor)
        }
    }
}

extension Banner where Actions == EmptyView {
    init(style: Style, text: LocalizedStringKey) {
        self.init(style: style, text: text) { EmptyView() }
    }

    @_disfavoredOverload
    init(style: Style, text: String) {
        self.init(style: style, text: text) { EmptyView() }
    }
}

enum Format {
    /// "38 s", "2 min 5 s".
    static func duration(_ seconds: Double) -> String {
        let total = Int(seconds.rounded())
        if total < 60 { return "\(max(total, 0)) s" }
        let minutes = total / 60
        let rest = total % 60
        return rest == 0 ? "\(minutes) min" : "\(minutes) min \(rest) s"
    }

    /// "schoon", "3 gewijzigd · 2 ↑ · 1 ↓".
    static func status(_ status: GitStatus?) -> String {
        guard let status else { return String(localized: "onbekend") }
        var parts: [String] = []
        parts.append(status.isClean ? String(localized: "schoon") : String(localized: "\(status.changedFiles) gewijzigd"))
        if status.ahead > 0 { parts.append("\(status.ahead) ↑") }
        if status.behind > 0 { parts.append("\(status.behind) ↓") }
        return parts.joined(separator: " · ")
    }

    /// What deleting a branch costs in commits, for the confirmation of *Verwijderen…*.
    static func lostCommits(_ count: Int?) -> String {
        switch count {
        case nil: String(localized: "Commits die niet gemerged of gepusht zijn, gaan verloren.")
        case 0?: String(localized: "Er gaan geen commits verloren: ze staan ook op een andere branch of op de remote.")
        case 1?: String(localized: "1 commit staat nergens anders en gaat verloren.")
        case let count?: String(localized: "\(count) commits staan nergens anders en gaan verloren.")
        }
    }

    static func path(_ path: String) -> String {
        PathFormatting.abbreviate(path)
    }

    /// "2,1 s" (Dutch) or "2.1 s" (English).
    static func seconds(_ seconds: Double) -> String {
        seconds.formatted(.number.precision(.fractionLength(1)).locale(Localization.locale)) + " s"
    }

    /// "124k", "1,2M", "850".
    static func tokens(_ count: Int) -> String {
        switch count {
        case ..<1000: return "\(count)"
        case ..<1_000_000: return "\(Int((Double(count) / 1000).rounded()))k"
        default: return (Double(count) / 1_000_000).formatted(.number.precision(.fractionLength(1)).locale(Localization.locale)) + "M"
        }
    }

    /// "12m", "1u 5m" (Dutch) or "1h 5m" (English), "<1m" since a moment.
    static func elapsed(since date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        // Rows refresh twice a minute, so seconds would lag.
        if seconds < 60 { return "<1m" }
        let minutes = seconds / 60
        if minutes < 60 { return "\(minutes)m" }
        return String(localized: "\(minutes / 60)u \(minutes % 60)m")
    }

    static func ports(_ range: ClosedRange<Int>) -> String {
        "\(range.lowerBound)–\(range.upperBound)"
    }
}

extension Repo {
    /// "Vertrouwd · 2 hooks · 1 MCP-server" or "Niet vertrouwd".
    func trustLine(_ report: TrustReport?) -> String {
        let summary = report?.summary ?? ""
        let state = isTrusted ? String(localized: "Vertrouwd") : String(localized: "Niet vertrouwd")
        guard let report, report.runsCode else { return state }
        return "\(state) · \(summary)"
    }
}

extension SessionStatus {
    /// Status colour, as in the designs: green while busy, orange when waiting for you, purple for review.
    var tint: Color {
        switch self {
        case .queued: .gray
        case .running: .signalGreen
        case .waiting: .signalOrange
        case .review: .signalPurple
        case .idle: .signalBlue
        case .failed: .signalRed
        case .done: .secondary
        }
    }
}

/// A small coloured status label: "Bezig", "Review", …
struct StatusBadge: View {
    var status: SessionStatus

    var body: some View {
        Text(status.displayName)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(status.tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(status.tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
    }
}

/// A segmented control whose segments fit their labels. The native one makes every segment as
/// wide as the widest, which is too wide for the log filters next to the side panel.
struct CompactSegments<Value: Hashable>: View {
    var options: [Value]
    @Binding var selection: Value
    var label: (Value) -> String

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let selected = option == selection
                Button {
                    selection = option
                } label: {
                    Text(label(option))
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 5)
                                    .fill(Color(nsColor: .controlColor))
                                    .shadow(color: .black.opacity(0.15), radius: 0.5, y: 0.5)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color(nsColor: .quaternaryLabelColor).opacity(0.6), in: RoundedRectangle(cornerRadius: 7))
        .fixedSize()
    }
}

/// Lays out its children in rows and wraps to a new row when the width runs out, so buttons keep their full title.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for (index, size) in zip(row.indices, row.sizes) {
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    /// A child wider than `width` (a long file path) gets `width`, so a text wraps instead of widening the layout.
    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for (index, subview) in subviews.enumerated() {
            var size = subview.sizeThatFits(.unspecified)
            if size.width > width {
                size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            }
            if !row.indices.isEmpty && row.width + spacing + size.width > width {
                rows.append(row)
                row = Row()
            }
            row.width += (row.indices.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            row.sizes.append(size)
        }
        if !row.indices.isEmpty { rows.append(row) }
        return rows
    }
}
