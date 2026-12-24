import SwiftUI

/// Compact metric tile for a captured file channel (DNG, HEIF, DEPTH) in the Capture Inspector.
struct InspectorFileTile: View {
    let title: String
    let systemImage: String
    let value: String
    let isAvailable: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isAvailable ? ThemeTokens.tungstenAmber : ThemeTokens.secondaryInk)
                Text(title)
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.secondaryInk)
            }
            Text(value)
                .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                .foregroundStyle(isAvailable ? ThemeTokens.opticalWhite : ThemeTokens.secondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(ThemeTokens.obsidianElevated, in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: ThemeTokens.Radius.tile, style: .continuous)
                .strokeBorder(ThemeTokens.hairline, lineWidth: 1)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(isAvailable ? value : "not captured")")
    }
}
