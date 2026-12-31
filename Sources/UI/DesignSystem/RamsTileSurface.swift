import SwiftUI

/// Matte Rams tactile surface: a `tactileKey` fill on a 12 pt continuous radius with an optional
/// 1.5 pt `signalAmber` active border (selected mechanical setting) or a quiet `white 7%` hairline
/// where two matte keys need separation. Zero glossy highlights, zero glowing outlines.
struct RamsTileSurface: ViewModifier {
    var cornerRadius: CGFloat = ThemeTokens.Radius.key
    var fill: Color = ThemeTokens.tactileKey
    var isActive: Bool = false
    var showsHairline: Bool = true
    var activeLineWidth: CGFloat = 1.5

    func body(content: Content) -> some View {
        content
            .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                if isActive {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(ThemeTokens.signalAmber, lineWidth: activeLineWidth)
                        .allowsHitTesting(false)
                } else if showsHairline {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(ThemeTokens.tactileHairline, lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
    }
}

extension View {
    /// Applies the canonical matte Rams tile treatment.
    func ramsTile(
        cornerRadius: CGFloat = ThemeTokens.Radius.key,
        fill: Color = ThemeTokens.tactileKey,
        isActive: Bool = false,
        showsHairline: Bool = true,
        activeLineWidth: CGFloat = 1.5
    ) -> some View {
        modifier(
            RamsTileSurface(
                cornerRadius: cornerRadius,
                fill: fill,
                isActive: isActive,
                showsHairline: showsHairline,
                activeLineWidth: activeLineWidth
            )
        )
    }
}
