import SwiftUI

/// Header of `ManualScrubberPopover`: parameter title, AUTO / MANUAL / STOCK status tag, large
/// live readout in SF Mono tabular digits, and a 44 pt Close button.
struct ScrubberPopoverHeader: View {
    let title: String
    let readout: String
    let statusText: String
    let isActive: Bool
    let onClose: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .top, spacing: ThemeTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title.uppercased())
                        .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                        .foregroundStyle(ThemeTokens.secondaryInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text(statusText)
                        .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                        .foregroundStyle(isActive ? ThemeTokens.obsidian : ThemeTokens.opticalWhite)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.12),
                            in: Capsule()
                        )
                        .fixedSize()
                }

                Text(readout)
                    .font(ThemeTokens.monoDigits(.title2, weight: .bold))
                    .foregroundStyle(isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    .animation(
                        reduceMotion ? nil : Animation.snappy(duration: 0.18),
                        value: readout
                    )
            }
            .accessibilityHidden(true)

            Spacer(minLength: ThemeTokens.Spacing.xs)

            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
                    .background(ThemeTokens.opticalWhite.opacity(0.08), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Close parameter editor")
        }
    }
}
