import SwiftUI

/// Matte Rams instrument tile used for the LENS and FILM tiles in both Portrait and Landscape:
/// micro label (`graphite`), optional 3-segment color-key accent bar, tabular value
/// (`boneWhite`, SF Mono), a subtle `signalAmber` dot when the mechanical setting is active, and
/// an optional `signalAmber` border while its drawer is presented. Zero loud strokes, zero glass.
struct InstrumentTile: View {
    let title: String
    let value: String
    /// Up to three `#RRGGBB` signature key colors (FILM tile); empty hides the accent bar.
    var colorKeyHexes: [String] = []
    /// Subtle `signalAmber` dot — selected lens/stock is active.
    var isActive: Bool = false
    /// `signalAmber` 1.5 pt border — this tile's drawer is currently presented.
    var isPresented: Bool = false
    let accessibilityLabel: String
    let accessibilityValue: String
    let accessibilityHint: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: ThemeTokens.Spacing.xs) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(.caption2, design: .default, weight: .semibold))
                        .tracking(0.8)
                        .foregroundStyle(ThemeTokens.graphite)
                        .lineLimit(1)
                    if !colorKeyHexes.isEmpty {
                        colorKeyBar
                    }
                    Spacer(minLength: 4)
                    Circle()
                        .fill(ThemeTokens.signalAmber)
                        .frame(width: 6, height: 6)
                        .opacity(isActive ? 1 : 0)
                        .accessibilityHidden(true)
                }
                Text(value)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.66)
            }
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .ramsTile(cornerRadius: ThemeTokens.Radius.key, isActive: isPresented)
            .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .accessibilityHint(accessibilityHint)
        .accessibilityAddTraits(isPresented ? [.isSelected] : [])
    }

    private var colorKeyBar: some View {
        HStack(spacing: 2) {
            ForEach(Array(colorKeyHexes.prefix(3).enumerated()), id: \.offset) { _, hex in
                Capsule()
                    .fill(ThemeTokens.hex(hex))
                    .frame(width: 8, height: 3)
            }
        }
        .accessibilityHidden(true)
    }
}
