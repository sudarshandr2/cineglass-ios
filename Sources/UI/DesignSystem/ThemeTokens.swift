import SwiftUI

/// CineGlass visual language tokens (PLAN.md §7).
///
/// Matte Obsidian canvas, Optical White typography, Tungsten Amber for active manual overrides
/// and status accents, and SF Mono tabular digits for every live optical / exposure numeral.
/// Contrast figures below are WCAG 2.x ratios computed from the sRGB hex values, with the scrims
/// composited over a worst-case pure-white (#FFFFFF) live camera feed.
enum ThemeTokens {
    // MARK: - Core palette

    /// Matte Obsidian (#09090B) — the darkroom canvas.
    static let obsidian = Color(red: 9.0 / 255.0, green: 9.0 / 255.0, blue: 11.0 / 255.0)

    /// Elevated Obsidian (#121216) — solid cards and sheet surfaces.
    static let obsidianElevated = Color(red: 18.0 / 255.0, green: 18.0 / 255.0, blue: 22.0 / 255.0)

    /// Optical White (#F5F5F7) — primary typography. 18.3:1 on Obsidian.
    static let opticalWhite = Color(red: 245.0 / 255.0, green: 245.0 / 255.0, blue: 247.0 / 255.0)

    /// Secondary Ink (#A6A6AC) — captions and secondary labels. 8.2:1 on Obsidian;
    /// ≥ 5.4:1 even over a pure-white feed behind the top scrim; ≥ 6.0:1 behind the bottom scrim.
    static let secondaryInk = Color(red: 166.0 / 255.0, green: 166.0 / 255.0, blue: 172.0 / 255.0)

    /// Tungsten Amber (#F5A623) — active manual overrides and status accents. 9.8:1 on Obsidian,
    /// and 9.8:1 for Obsidian text on an Amber fill.
    static let tungstenAmber = Color(red: 245.0 / 255.0, green: 166.0 / 255.0, blue: 35.0 / 255.0)

    /// Safety Coral (#FF736B) — destructive / error accents. 7.0:1 on Obsidian and 6.2:1 on
    /// Elevated Obsidian (≥ 4.5:1 for footnote text).
    static let danger = Color(red: 255.0 / 255.0, green: 115.0 / 255.0, blue: 107.0 / 255.0)

    /// Confirmation Mint (#7BD88F) — success accents. 10.6:1 on Obsidian, 9.4:1 on Elevated Obsidian.
    static let success = Color(red: 123.0 / 255.0, green: 216.0 / 255.0, blue: 143.0 / 255.0)

    // MARK: - Surfaces & hairlines

    /// 1 pt hairline stroke for glass surfaces (`white.opacity(0.14)`).
    static let hairline = Color.white.opacity(0.14)

    /// Active hairline stroke for manually overridden controls.
    static let activeHairline = tungstenAmber.opacity(0.9)

    /// Translucent cinema letterboxing outside the active aspect guide.
    static let matteScrim = obsidian.opacity(0.52)

    /// Dark-vibrancy tint over `.ultraThinMaterial` for controls seated on a HUD scrim.
    /// Worst case over a pure-white feed + scrim: ≥ 6.8:1 Amber, ≥ 12.7:1 Optical White.
    static let glassControlTint = obsidian.opacity(0.62)

    /// Darker tint for floating surfaces (popover deck, toast) that sit directly over the live
    /// preview: guarantees ≥ 4.5:1 Secondary Ink / ≥ 5.5:1 Amber even over pure white.
    static let glassFloatingTint = obsidian.opacity(0.80)

    /// Solid surface used when Reduce Transparency is enabled.
    static let glassOpaque = Color(red: 20.0 / 255.0, green: 20.0 / 255.0, blue: 24.0 / 255.0)

    /// Subtle fill for capability badges and inactive chips.
    static let subtleFill = obsidian.opacity(0.58)

    // MARK: - Viewfinder scrims (over a worst-case pure-white feed)

    /// Top HUD scrim (260 pt tall): ≥ 0.86 Obsidian through 215 pt from the top edge — enough for
    /// the stacked accessibility top bar — keeping Optical White ≥ 12.9:1, Tungsten Amber ≥ 6.9:1
    /// and Secondary Ink ≥ 5.8:1 over a pure-white feed. Fully transparent before the preview
    /// centre so the live image stays clean.
    static let topScrim = LinearGradient(
        stops: [
            .init(color: obsidian.opacity(0.97), location: 0.00),
            .init(color: obsidian.opacity(0.94), location: 0.36),
            .init(color: obsidian.opacity(0.90), location: 0.62),
            .init(color: obsidian.opacity(0.86), location: 0.83),
            .init(color: obsidian.opacity(0.62), location: 0.91),
            .init(color: obsidian.opacity(0.30), location: 0.96),
            .init(color: obsidian.opacity(0.00), location: 1.00)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    /// Bottom thumb-deck scrim (360 pt tall, anchored to the bottom edge): reaches 0.875 Obsidian
    /// at the deck's top edge on a 393 × 852 screen (0.895 on iPhone SE) and stays ≥ 0.88 below,
    /// keeping Optical White ≥ 13.5:1, Tungsten Amber ≥ 7.2:1 and Secondary Ink ≥ 6.1:1 over a
    /// pure-white feed while leaving the preview centre completely clear.
    static let bottomScrim = LinearGradient(
        stops: [
            .init(color: obsidian.opacity(0.00), location: 0.000),
            .init(color: obsidian.opacity(0.30), location: 0.080),
            .init(color: obsidian.opacity(0.72), location: 0.170),
            .init(color: obsidian.opacity(0.875), location: 0.233),
            .init(color: obsidian.opacity(0.93), location: 0.500),
            .init(color: obsidian.opacity(0.96), location: 0.800),
            .init(color: obsidian.opacity(0.97), location: 1.000)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    // MARK: - Scales

    /// 4 pt spacing scale.
    enum Spacing {
        static let xxs: CGFloat = 2
        static let xs: CGFloat = 4
        static let sm: CGFloat = 8
        static let md: CGFloat = 12
        static let lg: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
    }

    /// Continuous corner radii.
    enum Radius {
        static let tag: CGFloat = 5
        static let chip: CGFloat = 8
        static let tile: CGFloat = 14
        static let thumbnail: CGFloat = 12
        static let card: CGFloat = 16
        static let deck: CGFloat = 28
    }

    /// Layout metrics shared across the viewfinder.
    enum Layout {
        /// Apple HIG minimum touch target (44 × 44 pt).
        static let minTouchTarget: CGFloat = 44
        static let topScrimHeight: CGFloat = 260
        static let bottomScrimHeight: CGFloat = 360
        /// Precision mechanical shutter outer ring.
        static let shutterOuterDiameter: CGFloat = 72
        static let shutterInnerDiameter: CGFloat = 54
        /// Full hit region of the shutter button (outer ring + progress ring clearance).
        static let shutterTouchSize: CGFloat = 84
        /// Optical corner-bracket square of the focus reticle.
        static let reticleSize: CGFloat = 64
        /// Spacing between adjacent lens stations on the barrel dial.
        static let dialStationSpacing: CGFloat = 84
        static let dialMinHeight: CGFloat = 86
        /// Scrubber ruler geometry.
        static let rulerTickHeight: CGFloat = 22
        static let scrubberFillWidthThreshold: Int = 20
    }

    // MARK: - Typography

    /// SF Mono with tabular digits for live optical and exposure readouts.
    static func monoDigits(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        .system(style, design: .monospaced, weight: weight).monospacedDigit()
    }
}
