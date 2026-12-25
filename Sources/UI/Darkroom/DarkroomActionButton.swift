import SwiftUI

/// Full-width capsule action button shared by the Darkroom panels and the Model Installer sheet.
///
/// * `.primary` — glowing Tungsten Amber gradient CTA with Obsidian text (9.8:1).
/// * `.secondary` — refractive glass capsule with Tungsten Amber label / rim.
/// * `.destructive` — crimson-tinted glass capsule with Optical White text (crimson rim).
///
/// 48 pt tall (≥ 44 pt HIG target); dims and disables cleanly.
struct DarkroomActionButton: View {
    enum Emphasis {
        case primary
        case secondary
        case destructive
    }

    let title: String
    var systemImage: String?
    var emphasis: Emphasis = .secondary
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.footnote.weight(.semibold))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(labelColor)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(backgroundStyle, in: Capsule())
            .overlay {
                Capsule().strokeBorder(borderColor, lineWidth: 1)
            }
            .shadow(color: glowColor, radius: emphasis == .primary && isEnabled ? 10 : 0, y: emphasis == .primary && isEnabled ? 4 : 0)
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(title)
    }

    private var labelColor: Color {
        guard isEnabled else { return ThemeTokens.opticalWhite.opacity(0.55) }
        switch emphasis {
        case .primary: return ThemeTokens.obsidian
        case .secondary: return ThemeTokens.tungstenAmber
        case .destructive: return ThemeTokens.opticalWhite
        }
    }

    private var backgroundStyle: AnyShapeStyle {
        guard isEnabled else {
            return AnyShapeStyle(Color.white.opacity(0.07))
        }
        switch emphasis {
        case .primary:
            return AnyShapeStyle(
                LinearGradient(
                    colors: [ThemeTokens.tungstenAmber, Color(red: 0.92, green: 0.60, blue: 0.11)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        case .secondary:
            return AnyShapeStyle(ThemeTokens.tungstenAmber.opacity(0.15))
        case .destructive:
            return AnyShapeStyle(ThemeTokens.cinemaCrimson.opacity(0.28))
        }
    }

    private var borderColor: Color {
        guard isEnabled else { return Color.white.opacity(0.14) }
        switch emphasis {
        case .primary: return Color.white.opacity(0.34)
        case .secondary: return ThemeTokens.tungstenAmber.opacity(0.80)
        case .destructive: return ThemeTokens.cinemaCrimson.opacity(0.78)
        }
    }

    private var glowColor: Color {
        emphasis == .primary && isEnabled ? ThemeTokens.tungstenAmber.opacity(0.32) : .clear
    }
}
