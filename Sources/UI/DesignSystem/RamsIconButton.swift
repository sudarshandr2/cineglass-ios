import SwiftUI

/// 44 × 44 pt matte icon key used across the Rams viewfinder chrome (Flash, Settings, depth).
///
/// `tactileKey` fill on a 12 pt radius, `boneWhite` glyph, optional `signalAmber` status dot or
/// active border, and a `graphite` glyph when dimmed/off. The visual key always matches the hit
/// target, so every control is at least 44 × 44 pt.
struct RamsIconButton<Icon: View>: View {
    let label: String
    var value: String = ""
    var hint: String = ""
    var size: CGFloat = ThemeTokens.Layout.minTouchTarget
    var cornerRadius: CGFloat = ThemeTokens.Radius.key
    var isActive: Bool = false
    var isDimmed: Bool = false
    var showsAmberDot: Bool = false
    var showsActiveBorder: Bool = true
    var isEnabled: Bool = true
    private let action: () -> Void
    private let icon: Icon

    init(
        label: String,
        value: String = "",
        hint: String = "",
        size: CGFloat = ThemeTokens.Layout.minTouchTarget,
        cornerRadius: CGFloat = ThemeTokens.Radius.key,
        isActive: Bool = false,
        isDimmed: Bool = false,
        showsAmberDot: Bool = false,
        showsActiveBorder: Bool = true,
        isEnabled: Bool = true,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) {
        self.label = label
        self.value = value
        self.hint = hint
        self.size = size
        self.cornerRadius = cornerRadius
        self.isActive = isActive
        self.isDimmed = isDimmed
        self.showsAmberDot = showsAmberDot
        self.showsActiveBorder = showsActiveBorder
        self.isEnabled = isEnabled
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                icon
                    .foregroundStyle(iconColor)
                    .frame(width: size, height: size)
                if showsAmberDot {
                    Circle()
                        .fill(ThemeTokens.signalAmber)
                        .frame(width: 6, height: 6)
                        .padding(6)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: size, height: size)
            .ramsTile(
                cornerRadius: cornerRadius,
                isActive: isActive && showsActiveBorder
            )
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityHint(hint)
    }

    private var iconColor: Color {
        if isActive { return ThemeTokens.signalAmber }
        if isDimmed { return ThemeTokens.graphite }
        return ThemeTokens.boneWhite
    }
}
