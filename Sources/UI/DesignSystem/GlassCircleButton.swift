import SwiftUI

/// Circular floating refractive-glass icon button used across the viewfinder HUD (44 pt top bar
/// buttons, 48 pt thumb-deck buttons, 44 pt landscape rail buttons).
///
/// The visual circle matches the layout frame exactly, so the hit target is never smaller than
/// 44 × 44 pt. Active states get the glowing amber ring; `showsAmberDot` adds a tiny amber status
/// dot (Depth Pro 2 not installed) without relying on color alone (the VoiceOver value carries it).
struct GlassCircleButton<Icon: View>: View {
    let label: String
    var value: String = ""
    var hint: String = ""
    var diameter: CGFloat = 48
    var isActive: Bool = false
    var showsAmberDot: Bool = false
    var isEnabled: Bool = true
    var tone: CineGlassSurface.Tone = .control
    private let icon: Icon
    private let action: () -> Void

    init(
        label: String,
        value: String = "",
        hint: String = "",
        diameter: CGFloat = 48,
        isActive: Bool = false,
        showsAmberDot: Bool = false,
        isEnabled: Bool = true,
        tone: CineGlassSurface.Tone = .control,
        action: @escaping () -> Void,
        @ViewBuilder icon: () -> Icon
    ) {
        self.label = label
        self.value = value
        self.hint = hint
        self.diameter = diameter
        self.isActive = isActive
        self.showsAmberDot = showsAmberDot
        self.isEnabled = isEnabled
        self.tone = tone
        self.action = action
        self.icon = icon()
    }

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .topTrailing) {
                icon
                    .foregroundStyle(isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
                    .frame(width: diameter, height: diameter)
                if showsAmberDot {
                    Circle()
                        .fill(ThemeTokens.tungstenAmber)
                        .frame(width: 9, height: 9)
                        .overlay {
                            Circle().strokeBorder(ThemeTokens.obsidian.opacity(0.85), lineWidth: 1.5)
                        }
                        .offset(x: -5, y: 5)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: diameter, height: diameter)
            .cineGlassPill(isActive: isActive, tone: tone)
            .contentShape(Circle())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityLabel(label)
        .accessibilityValue(value)
        .accessibilityHint(hint)
    }
}
