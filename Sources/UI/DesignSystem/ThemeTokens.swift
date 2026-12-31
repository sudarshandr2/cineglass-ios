import Foundation
import SwiftUI

/// CineGlass canonical design tokens.
///
/// **Rams industrial design system ("Less, but better")** — matte anodized surfaces, a strict 8 pt
/// grid, and ET66 semantic color discipline:
/// * **Surfaces (4 matte luminance steps — hierarchy by recess & fill, NEVER white borders):**
///   `chassis` → `recessedWell` → `tactileKey` → `opticalCanvas` (strictly behind the viewfinder
///   frame / photo). Hairline strokes are capped at `Color.white.opacity(0.07)` and only used where
///   two `tactileKey` surfaces need separation.
/// * **Semantic colors (one job per hue):**
///   - `boneWhite` — primary labels, crisp icons, shutter release.
///   - `graphite` — secondary metadata and inactive labels.
///   - `dimGraphite` — graduation ticks and subtle dividers (non-text only).
///   - `signalAmber` — ONLY the active mechanical setting: selected stock/lens, focus lock reticle,
///     active `M` state, Film mode accent, active Live Depth dot.
///   - `instrumentRed` — ONLY destructive actions / critical errors. NEVER the still shutter.
///
/// **Contrast budget (WCAG 2.x relative luminance on matte surfaces):** boneWhite on chassis
/// 17.5:1, boneWhite on tactileKey 15.0:1, graphite on tactileKey 4.9:1, graphite on recessedWell
/// 5.4:1, signalAmber on tactileKey 6.2:1, signalAmber on recessedWell 6.8:1. `dimGraphite` is
/// reserved for non-text ticks/dividers (2.6:1) and is never used for labels.
///
/// Legacy token names (`obsidian`, `opticalWhite`, `tungstenAmber`, `secondaryInk`) remain only
/// for legacy Viewfinder helpers (Film Studio, permission / unavailable states, shared icons).
/// Gallery, Photo Mode, Settings and Debug Logs use the canonical Rams tokens exclusively.
enum ThemeTokens {
    // MARK: - Rams surfaces (4 matte luminance steps)

    /// `#0A0A0B` — matte anodized camera body / chassis background.
    static let chassis = Color(red: 10.0 / 255.0, green: 10.0 / 255.0, blue: 11.0 / 255.0)

    /// `#121214` — recessed wells: control trays, tracks, segmented wells, inactive sheets.
    static let recessedWell = Color(red: 18.0 / 255.0, green: 18.0 / 255.0, blue: 20.0 / 255.0)

    /// `#1C1C1F` — pressable tactile keys, active segments, cards.
    static let tactileKey = Color(red: 28.0 / 255.0, green: 28.0 / 255.0, blue: 31.0 / 255.0)

    /// `#000000` — optical canvas strictly behind the viewfinder frame / photo.
    static let opticalCanvas = Color.black

    // MARK: - Rams semantic colors (ET66 discipline — one job per hue)

    /// `#F2F1EC` — primary labels, crisp icons, shutter release.
    static let boneWhite = Color(red: 242.0 / 255.0, green: 241.0 / 255.0, blue: 236.0 / 255.0)

    /// `#8A8A8E` — secondary metadata and inactive labels.
    static let graphite = Color(red: 138.0 / 255.0, green: 138.0 / 255.0, blue: 142.0 / 255.0)

    /// `#555559` — graduation ticks and subtle dividers (never labels).
    static let dimGraphite = Color(red: 85.0 / 255.0, green: 85.0 / 255.0, blue: 89.0 / 255.0)

    /// `#E8821E` — ONLY the active mechanical setting (selected stock/lens, focus lock reticle,
    /// active `M` state, Film mode accent, active Live Depth dot).
    static let signalAmber = Color(red: 232.0 / 255.0, green: 130.0 / 255.0, blue: 30.0 / 255.0)

    /// `#D13B2E` — ONLY destructive actions and critical errors. NEVER the still photo shutter.
    static let instrumentRed = Color(red: 209.0 / 255.0, green: 59.0 / 255.0, blue: 46.0 / 255.0)

    /// Optional hairline for separating two `tactileKey` surfaces (max `white 7%`).
    static let tactileHairline = Color.white.opacity(0.07)

    // MARK: - Legacy aliases (remaining legacy Viewfinder helpers only)

    /// Matte Obsidian (#09090B legacy) → `chassis`.
    static let obsidian = chassis

    /// Optical White (#F5F5F7 legacy) → `boneWhite`.
    static let opticalWhite = boneWhite

    /// Secondary Ink (#A6A6AC legacy) → `graphite`.
    static let secondaryInk = graphite

    /// Tungsten Amber (#F5A623 legacy) → `signalAmber`.
    static let tungstenAmber = signalAmber

    // MARK: - Scales (strict 8 pt grid: 4 / 8 / 12 / 16 / 24)

    /// Strict 8 pt spacing scale (4 / 8 / 12 / 16 / 24; 2 pt is retained only for micro inline gaps).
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
        /// Rams tactile key / tile radius (12 pt).
        static let key: CGFloat = 12
        static let thumbnail: CGFloat = 12
        static let tile: CGFloat = 14
        static let card: CGFloat = 16
        static let drawer: CGFloat = 16
        static let sheet: CGFloat = 26
        static let deck: CGFloat = 28
    }

    /// Layout metrics shared across the viewfinder and darkroom chrome.
    enum Layout {
        /// Apple HIG minimum touch target (44 × 44 pt).
        static let minTouchTarget: CGFloat = 44
        /// Strict horizontal margin (16 pt) for viewfinder chrome.
        static let screenPadding: CGFloat = 16
        /// Rounded-square last-capture thumbnail in the shutter dock.
        static let glassButton: CGFloat = 48
        /// Machined shutter: 72 pt hit target, 70 pt boneWhite ring (3 pt stroke), 46 pt matte disc.
        static let shutterTouchSize: CGFloat = 72
        static let shutterOuterDiameter: CGFloat = 70
        static let shutterCoreDiameter: CGFloat = 46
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
