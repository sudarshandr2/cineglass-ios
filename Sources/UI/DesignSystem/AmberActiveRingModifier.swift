import SwiftUI

/// Glowing Tungsten Amber halo for the active focal stop and active manual overrides: a 1.5 pt
/// `#F5A623` stroke with a soft radial amber bloom (`#F5A623.opacity(0.45)`). Under
/// Differentiate Without Color a crisp white dashed inner ring is added so the active state never
/// relies on hue alone.
struct AmberActiveRingModifier: ViewModifier {
    var outline: CineGlassSurface.Outline = .capsule
    var lineWidth: CGFloat = 1.5

    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiateWithoutColor

    func body(content: Content) -> some View {
        content
            .overlay {
                ringStroke(color: ThemeTokens.tungstenAmber.opacity(0.38), lineWidth: lineWidth + 3.5)
                    .blur(radius: 5)
                    .allowsHitTesting(false)
            }
            .overlay {
                ringStroke(color: ThemeTokens.tungstenAmber, lineWidth: lineWidth)
                    .shadow(color: ThemeTokens.tungstenAmber.opacity(0.45), radius: 5)
                    .allowsHitTesting(false)
            }
            .overlay {
                if differentiateWithoutColor {
                    dashedRing
                        .allowsHitTesting(false)
                }
            }
    }

    @ViewBuilder
    private func ringStroke(color: Color, lineWidth: CGFloat) -> some View {
        switch outline {
        case .capsule:
            Capsule().strokeBorder(color, lineWidth: lineWidth)
        case .rounded(let cornerRadius):
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(color, lineWidth: lineWidth)
        }
    }

    @ViewBuilder
    private var dashedRing: some View {
        let style = StrokeStyle(lineWidth: 1, lineCap: .round, dash: [4, 3])
        switch outline {
        case .capsule:
            Capsule().strokeBorder(Color.white.opacity(0.92), style: style).padding(3.5)
        case .rounded(let cornerRadius):
            RoundedRectangle(cornerRadius: max(cornerRadius - 3.5, 0), style: .continuous)
                .strokeBorder(Color.white.opacity(0.92), style: style)
                .padding(3.5)
        }
    }
}

extension View {
    /// Wraps the view in the glowing Tungsten Amber active ring.
    func amberActiveRing(
        outline: CineGlassSurface.Outline = .capsule,
        lineWidth: CGFloat = 1.5
    ) -> some View {
        modifier(AmberActiveRingModifier(outline: outline, lineWidth: lineWidth))
    }
}
