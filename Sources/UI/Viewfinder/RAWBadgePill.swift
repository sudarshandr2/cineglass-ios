import SwiftUI

/// Compact `RAW` badge pill. Filled Tungsten Amber when ProRAW / Bayer RAW capture is enabled
/// (Obsidian text, 9.8:1); refractive glass with Optical White text when HEIF-only or when the
/// camera has no RAW support. Tapping toggles RAW ↔ HEIF.
struct RAWBadgePill: View {
    let isRAWEnabled: Bool
    let isRAWAvailable: Bool
    let onTap: () -> Void

    private var isActive: Bool { isRAWEnabled && isRAWAvailable }

    var body: some View {
        Button(action: onTap) {
            if isActive {
                pillLabel
                    .background(ThemeTokens.tungstenAmber, in: Capsule())
                    .overlay {
                        Capsule()
                            .strokeBorder(ThemeTokens.tungstenAmber, lineWidth: 1.5)
                            .shadow(color: ThemeTokens.tungstenAmber.opacity(0.45), radius: 5)
                    }
                    .contentShape(Capsule())
            } else {
                pillLabel
                    .cineGlassPill(tone: .control)
                    .contentShape(Capsule())
            }
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("RAW capture")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Toggles RAW plus HEIF capture or HEIF only.")
    }

    private var pillLabel: some View {
        Text("RAW")
            .font(ThemeTokens.monoDigits(.footnote, weight: .heavy))
            .tracking(0.4)
            .foregroundStyle(isActive ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var accessibilityValue: String {
        if isRAWEnabled {
            return isRAWAvailable ? "On, RAW plus HEIF" : "On, RAW unavailable on this camera, HEIF only"
        }
        return "Off, HEIF only"
    }
}
