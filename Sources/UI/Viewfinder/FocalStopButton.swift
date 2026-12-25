import SwiftUI

/// One calibrated focal stop inside the focal capsule (`28`, `31`, `43`, `51`, `85`, `93`).
/// The active stop sits inside the glowing warm-amber circle halo; the full cell width × 44 pt
/// is the hit target. Tapping a non-active stop auto-zooms hardware and loads its optical profile;
/// tapping the already-active stop opens the Lens & Aperture sheet.
struct FocalStopButton: View {
    let lens: LensProfile
    let isActive: Bool
    let diameter: CGFloat
    let width: CGFloat
    let onTap: () -> Void

    private var focalText: String {
        ParameterScale.formatFocalShort(lens.equivalentFocalLength35mm)
    }

    var body: some View {
        Button(action: onTap) {
            ZStack {
                if isActive {
                    Circle()
                        .fill(Color.black.opacity(0.30))
                        .frame(width: diameter, height: diameter)
                        .amberActiveRing(lineWidth: 1.5)
                }
                Text(focalText)
                    .font(ThemeTokens.monoDigits(.footnote, weight: isActive ? .bold : .medium))
                    .foregroundStyle(isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
            }
            .frame(width: width, height: ThemeTokens.Layout.minTouchTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("\(focalText) millimeter, \(lens.engravingLabel)")
        .accessibilityValue(
            isActive
                ? "Active, \(ParameterScale.formatAperture(lens.defaultAperture)). Tap again for lens and aperture options."
                : "Tap to auto-zoom and load this lens."
        )
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }
}
