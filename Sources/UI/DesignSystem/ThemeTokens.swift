import SwiftUI

/// CineGlass visual language tokens (PLAN.md §7).
enum ThemeTokens {
    /// Matte Obsidian (#09090B) — the darkroom canvas.
    static let obsidian = Color(red: 9.0 / 255.0, green: 9.0 / 255.0, blue: 11.0 / 255.0)

    /// Optical White (#F5F5F7) — primary typography.
    static let opticalWhite = Color(red: 245.0 / 255.0, green: 245.0 / 255.0, blue: 247.0 / 255.0)

    /// Tungsten Amber (#F5A623) — active manual overrides and status accents.
    static let tungstenAmber = Color(red: 245.0 / 255.0, green: 166.0 / 255.0, blue: 35.0 / 255.0)

    /// SF Mono with tabular digits for live optical and exposure readouts.
    static func monoDigits(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        .system(style, design: .monospaced, weight: weight).monospacedDigit()
    }
}
