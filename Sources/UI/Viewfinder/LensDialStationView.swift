import SwiftUI

/// Engraved station on the `LensBarrelDial`: 35mm-equivalent focal marking with `mm` unit and
/// the compact lens name. Emphasis (0...1) follows the station's distance from the fixed center
/// index so scale and opacity track the finger 1:1 while dragging.
struct LensDialStationView: View {
    let lens: LensProfile
    let emphasis: CGFloat
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var focalText: String {
        lens.equivalentFocalLength35mm.formatted(.number.precision(.fractionLength(0)).grouping(.never))
    }

    var body: some View {
        VStack(spacing: 1) {
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(focalText)
                    .font(ThemeTokens.monoDigits(.title3, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.72)
                Text("mm")
                    .font(ThemeTokens.monoDigits(.caption, weight: .medium))
                    .lineLimit(1)
            }
            Text(lens.dialName)
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .foregroundStyle(isActive ? ThemeTokens.opticalWhite : ThemeTokens.secondaryInk)
        .opacity(0.5 + 0.5 * emphasis)
        .scaleEffect(reduceMotion ? 1 : 0.86 + 0.14 * emphasis)
        .frame(maxWidth: .infinity)
        .animation(.easeOut(duration: 0.16), value: isActive)
        .accessibilityHidden(true)
    }
}
