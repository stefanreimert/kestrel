import AppKit
import SwiftUI

/// The colours of the Kestrel design: deeper than the system colours, so they read
/// well on white. In dark mode the accents are the dark system colours (spec, Besluiten *Donkere modus*).
/// Grey stays the system grey, which is already the design's (#8E8E93, dark #98989D).
private enum Swatch {
    static let green = Color.dynamic(light: 0x1F8A3B, dark: 0x30D158)
    static let orange = Color.dynamic(light: 0xE8590C, dark: 0xFF9F0A)
    static let purple = Color.dynamic(light: 0x7A5AF8, dark: 0xB3A2FF)
    static let red = Color.dynamic(light: 0xB42318, dark: 0xFF453A)
    static let blue = Color.dynamic(light: 0x0066CC, dark: 0x0A84FF)
    /// The project colour *oranje* (the swatch in *Nieuw project*), darker than the status orange so a project
    /// never looks like something that waits for you.
    static let rust = Color.dynamic(light: 0xB23F00, dark: 0xF08A4B)
}

extension ShapeStyle where Self == Color {
    /// Busy, done, passed, lines added.
    static var signalGreen: Color { Swatch.green }
    /// Waits for you, a warning, a conflict between worktrees.
    static var signalOrange: Color { Swatch.orange }
    /// Review, a plan.
    static var signalPurple: Color { Swatch.purple }
    /// Failed, stopped, conflicts with main, lines removed.
    static var signalRed: Color { Swatch.red }
    /// PR open, planning, worktrees that touch each other.
    static var signalBlue: Color { Swatch.blue }
    static var projectRust: Color { Swatch.rust }
    /// The terminal: dark in both modes (Terminal.html).
    static var terminalBackground: Color { Color(red: 0x14 / 255, green: 0x18 / 255, blue: 0x24 / 255) }
}

extension Color {
    /// A colour with a light and a dark variant, from sRGB hex values such as `0x1F8A3B`.
    static func dynamic(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        })
    }
}

private extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
