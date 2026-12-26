import SwiftUI

/// One lens cell inside the horizontal Lens Barrel strip (`LensBarrelIcon` + focal length +
/// disambiguated short model name + max `f/` stop). The active lens sits under the stationary
/// Tungsten Amber highlight; tapping a non-active lens auto-zooms hardware and loads its optical
/// profile, tapping the already-active lens opens the Lens & Aperture sheet.
struct FocalStopButton: View {
    let lens: LensProfile
    let isActive: Bool
    let width: CGFloat
    let height: CGFloat
    let onTap: () -> Void

    private var style: LensBarrelStyle {
        LensBarrelStyle.style(for: lens)
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                LensBarrelIcon(style: style, size: CGSize(width: 26, height: 16))
                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 3) {
                        Text(style.focalLabel)
                            .font(ThemeTokens.monoDigits(.caption2, weight: isActive ? .bold : .semibold))
                        Text(style.maxApertureLabel)
                            .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                            .opacity(0.84)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.62)
                    Text(style.shortName)
                        .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                        .foregroundStyle(isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.84))
                        .lineLimit(1)
                        .minimumScaleFactor(0.58)
                }
                Spacer(minLength: 0)
            }
            .foregroundStyle(isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
            .padding(.horizontal, 5)
            .frame(width: width, height: max(height, ThemeTokens.Layout.minTouchTarget))
            .contentShape(Rectangle())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(style.focalLabel), \(lens.displayName), open stop \(style.maxApertureLabel)")
        .accessibilityValue(
            isActive
                ? "Active. Tap again for lens and aperture options."
                : "Tap to auto-zoom and load this lens."
        )
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}
