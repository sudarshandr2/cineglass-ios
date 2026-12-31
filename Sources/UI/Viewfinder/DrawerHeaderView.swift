import SwiftUI

/// Matte drawer header shared by the Lens & Aperture and Film Strip drawers: micro uppercase
/// title (`graphite`), optional SF Mono readout (`boneWhite`), optional trailing text key (e.g.
/// `Film Studio`), and a 44 × 44 pt close key. Zero prose paragraphs, zero glass.
struct DrawerHeaderView: View {
    let title: String
    var readout: String? = nil
    var trailingTitle: String? = nil
    var trailingAccessibilityLabel: String? = nil
    var onTrailing: (() -> Void)? = nil
    let closeLabel: String
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: ThemeTokens.Spacing.sm) {
            Text(title)
                .font(.system(.caption, design: .default, weight: .semibold))
                .tracking(1.0)
                .foregroundStyle(ThemeTokens.graphite)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .accessibilityAddTraits(.isHeader)
            if let readout {
                Text(readout)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .contentTransition(.numericText())
            }
            Spacer(minLength: ThemeTokens.Spacing.sm)
            if let trailingTitle, let onTrailing {
                Button(action: onTrailing) {
                    Text(trailingTitle)
                        .font(.system(.caption, design: .default, weight: .semibold))
                        .foregroundStyle(ThemeTokens.boneWhite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, ThemeTokens.Spacing.md)
                        .frame(minWidth: ThemeTokens.Layout.minTouchTarget, minHeight: ThemeTokens.Layout.minTouchTarget)
                        .ramsTile(cornerRadius: ThemeTokens.Radius.key)
                        .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
                }
                .buttonStyle(CineGlassPressStyle())
                .accessibilityLabel(trailingAccessibilityLabel ?? trailingTitle)
            }
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .frame(width: ThemeTokens.Layout.minTouchTarget, height: ThemeTokens.Layout.minTouchTarget)
                    .ramsTile(cornerRadius: ThemeTokens.Radius.key)
                    .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
            }
            .buttonStyle(CineGlassPressStyle())
            .accessibilityLabel(closeLabel)
        }
        .frame(minHeight: ThemeTokens.Layout.minTouchTarget)
    }
}
