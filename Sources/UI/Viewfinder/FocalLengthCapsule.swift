import SwiftUI

/// Floating refractive-glass capsule holding all six calibrated lens focal stops
/// (`28`, `31`, `43`, `51`, `85`, `93` 35 mm-equivalent) in ascending order. Fits the measured
/// width from `ViewfinderLayoutMetrics` (six ≥ 44 pt hit cells), centered by default.
struct FocalLengthCapsule: View {
    let appState: AppState
    let height: CGFloat

    private var stops: [LensProfile] { appState.focalOrderedLenses }

    var body: some View {
        Group {
            if stops.isEmpty {
                Text("NO LENS PROFILES")
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.88))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                GeometryReader { proxy in
                    let inset: CGFloat = 4
                    let cellWidth = max(
                        ThemeTokens.Layout.minTouchTarget,
                        (proxy.size.width - inset * 2) / CGFloat(stops.count)
                    )
                    let haloDiameter = max(36, min(40, height - 6))
                    HStack(spacing: 0) {
                        ForEach(stops) { lens in
                            FocalStopButton(
                                lens: lens,
                                isActive: lens.id == appState.selectedLens?.id,
                                diameter: haloDiameter,
                                width: cellWidth,
                                onTap: { appState.tapFocalStop(lens) }
                            )
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .cineGlassPill(tone: .control)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Focal length")
    }
}
