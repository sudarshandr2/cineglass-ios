import SwiftUI

/// Full-width capsule action button with Tungsten Amber / hairline / Safety Coral emphasis,
/// shared by the Darkroom tabs and the Model Installer sheet. 48 pt tall (≥ 44 pt HIG target).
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
                }
                Text(title)
                    .font(ThemeTokens.monoDigits(.footnote, weight: .bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .foregroundStyle(labelColor)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(backgroundColor, in: Capsule())
            .overlay {
                Capsule().strokeBorder(borderColor, lineWidth: 1)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .disabled(!isEnabled)
        .accessibilityLabel(title)
    }

    private var labelColor: Color {
        guard isEnabled else { return ThemeTokens.secondaryInk }
        switch emphasis {
        case .primary: return ThemeTokens.obsidian
        case .secondary: return ThemeTokens.tungstenAmber
        case .destructive: return ThemeTokens.danger
        }
    }

    private var backgroundColor: Color {
        guard isEnabled else { return ThemeTokens.opticalWhite.opacity(0.06) }
        switch emphasis {
        case .primary: return ThemeTokens.tungstenAmber
        case .secondary: return ThemeTokens.tungstenAmber.opacity(0.14)
        case .destructive: return ThemeTokens.danger.opacity(0.14)
        }
    }

    private var borderColor: Color {
        guard isEnabled else { return ThemeTokens.hairline }
        switch emphasis {
        case .primary: return ThemeTokens.tungstenAmber
        case .secondary: return ThemeTokens.tungstenAmber.opacity(0.80)
        case .destructive: return ThemeTokens.danger.opacity(0.70)
        }
    }
}
