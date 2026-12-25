import SwiftUI

/// Shared header for floating glass panels (Film Stock picker, Lens & Aperture, Optics drawer,
/// Film Lab popover): amber uppercase title, optional secondary line, and a 44 pt Close button.
struct GlassPanelHeader: View {
    let title: String
    var subtitle: String?
    var trailingText: String?
    let onClose: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: ThemeTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title.uppercased())
                    .font(ThemeTokens.monoDigits(.caption, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.86))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            if let trailingText, !trailingText.isEmpty {
                Text(trailingText)
                    .font(ThemeTokens.monoDigits(.caption2, weight: .bold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(ThemeTokens.opticalWhite)
                    .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
                    .background(ThemeTokens.opticalWhite.opacity(0.10), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel("Close \(title) panel")
        }
    }
}
