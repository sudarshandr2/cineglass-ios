import Foundation
import SwiftUI

/// CineGlass visual language tokens (PLAN.md §7 + Stage 8 refractive glass redesign).
///
/// Matte Obsidian canvas, Optical White typography, Tungsten Amber for active manual overrides
/// and status accents, the signature Crimson cinema shutter, and SF Mono tabular digits for every
/// live optical / exposure numeral.
///
/// **Glass contrast budget (worst case: pure-white live camera feed).** The iOS 18 fallback draws
/// `.ultraThinMaterial` (dark scheme ≈ 0.55 sRGB over pure white) plus a black tint: `50 %` for
/// control pills ⇒ ≈ 0.275 sRGB (relative luminance ≈ 0.062) ⇒ Optical White ≈ 8.7:1, Tungsten
/// Amber ≈ 4.6:1, Secondary Ink ≈ 2.9:1 (secondary ink is never used for functional labels on
/// live glass). Floating panels use `62 %` ⇒ ≈ 0.21 sRGB ⇒ Amber ≈ 6.0:1, Optical White ≈ 10.6:1.
/// Reduce Transparency switches to opaque `#141418` (Amber 9.2:1, Optical White 18.0:1).
enum ThemeTokens {
    // MARK: - Core palette

    /// Matte Obsidian (#09090B) — the darkroom canvas.
    static let obsidian = Color(red: 9.0 / 255.0, green: 9.0 / 255.0, blue: 11.0 / 255.0)

    /// Elevated Obsidian (#121216) — solid cards and sheet surfaces.
    static let obsidianElevated = Color(red: 18.0 / 255.0, green: 18.0 / 255.0, blue: 22.0 / 255.0)

    /// Optical White (#F5F5F7) — primary typography. 18.3:1 on Obsidian.
    static let opticalWhite = Color(red: 245.0 / 255.0, green: 245.0 / 255.0, blue: 247.0 / 255.0)

    /// Secondary Ink (#A6A6AC) — captions on solid Obsidian surfaces. 8.2:1 on Obsidian.
    static let secondaryInk = Color(red: 166.0 / 255.0, green: 166.0 / 255.0, blue: 172.0 / 255.0)

    /// Tungsten Amber (#F5A623) — active manual overrides and status accents. 9.8:1 on Obsidian,
    /// 9.8:1 for Obsidian text on an Amber fill.
    static let tungstenAmber = Color(red: 245.0 / 255.0, green: 166.0 / 255.0, blue: 35.0 / 255.0)

    /// Safety Coral (#FF736B) — destructive / error accents. 7.0:1 on Obsidian.
    static let danger = Color(red: 255.0 / 255.0, green: 115.0 / 255.0, blue: 107.0 / 255.0)

    /// Confirmation Mint (#7BD88F) — success accents. 10.6:1 on Obsidian.
    static let success = Color(red: 123.0 / 255.0, green: 216.0 / 255.0, blue: 143.0 / 255.0)

    // MARK: - Crimson cinema shutter

    /// Signature crimson cinema shutter accent (#EF3329).
    static let cinemaCrimson = Color(red: 239.0 / 255.0, green: 51.0 / 255.0, blue: 41.0 / 255.0)
    /// Top specular rim of the glossy crimson shutter core (#F0372C).
    static let shutterCrimsonTop = Color(red: 240.0 / 255.0, green: 55.0 / 255.0, blue: 44.0 / 255.0)
    /// Bottom shade of the glossy crimson shutter core (#C91F18).
    static let shutterCrimsonBottom = Color(red: 201.0 / 255.0, green: 31.0 / 255.0, blue: 24.0 / 255.0)
    /// Machined silver-white bevel of the shutter outer ring.
    static let shutterBevelTop = Color(red: 1.0, green: 1.0, blue: 1.0)
    static let shutterBevelBottom = Color(red: 205.0 / 255.0, green: 208.0 / 255.0, blue: 214.0 / 255.0)

    // MARK: - Refractive glass layer

    /// 1 pt hairline stroke for solid cards (`white.opacity(0.14)`).
    static let hairline = Color.white.opacity(0.14)

    /// Active amber hairline stroke for manually overridden controls.
    static let activeHairline = tungstenAmber.opacity(0.9)

    /// Translucent fill for inactive chips on solid sheets.
    static let subtleFill = obsidian.opacity(0.58)

    /// Solid surface used when Reduce Transparency is enabled (control pills).
    static let glassOpaque = Color(red: 20.0 / 255.0, green: 20.0 / 255.0, blue: 24.0 / 255.0)

    /// Solid elevated surface for floating panels when Reduce Transparency is enabled.
    static let glassOpaqueElevated = Color(red: 26.0 / 255.0, green: 26.0 / 255.0, blue: 31.0 / 255.0)

    /// Darkening tint layered over `.ultraThinMaterial` for control pills (see contrast budget).
    static let glassTintControl = Color.black.opacity(0.50)

    /// Darkening tint for floating panels, popovers, and glass decks directly over the preview.
    static let glassTintFloating = Color.black.opacity(0.62)

    /// Stronger opaque fill under Increase Contrast.
    static let glassTintIncreasedContrast = Color.black.opacity(0.72)

    /// Top inner sheen that gives every glass capsule its refractive lip.
    static let glassInnerSheen = LinearGradient(
        stops: [
            .init(color: Color.white.opacity(0.16), location: 0.0),
            .init(color: Color.white.opacity(0.03), location: 0.42),
            .init(color: Color.clear, location: 0.62)
        ],
        startPoint: .top,
        endPoint: .bottom
    )

    /// Directional 1 pt specular rim border: bright top-leading, recessed middle, lit bottom-trailing.
    static let specularRim = LinearGradient(
        stops: [
            .init(color: Color.white.opacity(0.45), location: 0.0),
            .init(color: Color.white.opacity(0.12), location: 0.50),
            .init(color: Color.white.opacity(0.30), location: 1.0)
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    // MARK: - Photographic scrim (frame guides only)

    /// Very light dimming outside a cropped aspect frame; never used as a top/bottom curtain.
    static let matteScrim = obsidian.opacity(0.28)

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
        static let thumbnail: CGFloat = 12
        static let tile: CGFloat = 14
        static let card: CGFloat = 16
        static let glassCard: CGFloat = 22
        static let sheet: CGFloat = 26
        static let deck: CGFloat = 28
    }

    /// Layout metrics shared across the viewfinder and darkroom chrome.
    enum Layout {
        /// Apple HIG minimum touch target (44 × 44 pt).
        static let minTouchTarget: CGFloat = 44
        /// Strict horizontal safe padding for floating chrome.
        static let screenPadding: CGFloat = 16
        /// Circular glass action button in the bottom thumb deck.
        static let glassButton: CGFloat = 48
        /// Precision mechanical shutter outer ring (72 pt) and glossy crimson core (54 pt).
        static let shutterOuterDiameter: CGFloat = 72
        static let shutterCoreDiameter: CGFloat = 54
        /// Full hit region of the shutter button (outer ring + progress ring clearance).
        static let shutterTouchSize: CGFloat = 80
        /// Optical reticle bounding box.
        static let reticleSize: CGFloat = 64
        /// Scrubber ruler geometry.
        static let rulerTickHeight: CGFloat = 22
        static let scrubberFillWidthThreshold: Int = 20
    }

    // MARK: - Typography

    /// SF Mono with tabular digits for live optical and exposure readouts.
    static func monoDigits(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        .system(style, design: .monospaced, weight: weight).monospacedDigit()
    }

    // MARK: - Deterministic vector palette helpers

    /// Parses `#RRGGBB` and shifts brightness by `brightness` in `-1...1` (positive lightens toward
    /// white, negative darkens toward black). Malformed hex falls back to Tungsten Amber.
    static func hex(_ hex: String, brightness: Double = 0) -> Color {
        let trimmed = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard trimmed.count == 6, let value = UInt64(trimmed, radix: 16) else {
            return tungstenAmber
        }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        let shift = min(max(brightness, -1), 1)
        let adjust: (Double) -> Double = { channel in
            if shift >= 0 {
                return min(1, channel + (1 - channel) * shift)
            }
            return max(0, channel * (1 + shift))
        }
        return Color(red: adjust(red), green: adjust(green), blue: adjust(blue))
    }

    /// WCAG contrast-flip test for `#RRGGBB` strings: `true` when Obsidian ink gives the higher
    /// contrast against the colour (relative luminance above the ≈0.179 crossover), `false` when
    /// Optical White ink is more legible. Used by the procedural vector icons.
    static func hexIsLight(_ hex: String) -> Bool {
        let trimmed = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard trimmed.count == 6, let value = UInt64(trimmed, radix: 16) else { return false }
        let red = Double((value >> 16) & 0xFF) / 255.0
        let green = Double((value >> 8) & 0xFF) / 255.0
        let blue = Double(value & 0xFF) / 255.0
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue > 0.179
    }
}
