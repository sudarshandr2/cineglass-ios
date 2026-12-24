import SwiftUI

/// Active lens engraving (`HC 80mm F2.8`) with its format micro-tag (`MF` / `FF`).
struct LensEngravingView: View {
    let lens: LensProfile?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(lens?.engravingLabel ?? "NO LENS")
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.opticalWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.72)

            if let lens {
                Text(lens.formatTag)
                    .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .overlay {
                        RoundedRectangle(cornerRadius: ThemeTokens.Radius.tag, style: .continuous)
                            .strokeBorder(ThemeTokens.opticalWhite.opacity(0.38), lineWidth: 1)
                    }
                    .fixedSize()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        guard let lens else { return "No lens selected" }
        return "Active lens, \(lens.displayName), \(lens.formatDisplayName)"
    }
}
