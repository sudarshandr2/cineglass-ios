import SwiftUI

/// 48 × 48 pt quick action for the right side of the action bar: "Reset All to Auto" (Tungsten
/// Amber icon, shown whenever any manual override is active) or the rule-of-thirds grid toggle.
struct QuickActionButton: View {
    let systemImage: String
    let label: String
    let isHighlighted: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(isHighlighted ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                .frame(width: 48, height: 48)
                .cineGlassPill(isActive: isHighlighted)
                .contentShape(Circle())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(label)
    }
}
