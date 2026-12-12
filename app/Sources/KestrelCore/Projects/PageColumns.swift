import Foundation

/// How a page beside the tree (Toezicht, Gebruik, a project) uses its width: one column, or two side by side once
/// the window is wide enough for both, so a wide window does not leave its right half empty.
public struct PageColumns: Equatable, Sendable {
    /// The width of the one column, or of the left one.
    public var primary: Double
    /// The width of the right column; nil with one column.
    public var secondary: Double?

    public var isSplit: Bool { secondary != nil }

    public init(primary: Double, secondary: Double? = nil) {
        self.primary = primary
        self.secondary = secondary
    }

    /// - Parameters:
    ///   - width: what the page has, without its padding.
    ///   - single: the widest a column gets, so lines stay readable.
    ///   - primaryMinimum, secondaryMinimum: the narrowest each column can be. Both must fit, with the gap, to split.
    public static func fit(width: Double, single: Double, primaryMinimum: Double, secondaryMinimum: Double,
                           gap: Double = 28) -> PageColumns {
        guard width >= primaryMinimum + secondaryMinimum + gap else {
            return PageColumns(primary: max(0, min(width, single)))
        }
        // The room goes to the columns in proportion to what each needs; what one cannot use goes to the other.
        let room = width - gap
        let share = primaryMinimum / (primaryMinimum + secondaryMinimum)
        let secondary = min(single, room - min(single, room * share))
        let primary = min(single, room - secondary)
        return PageColumns(primary: primary, secondary: secondary)
    }
}
