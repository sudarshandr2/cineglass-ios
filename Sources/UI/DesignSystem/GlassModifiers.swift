import SwiftUI

/// Reusable CineGlass surface treatment for the functional layer (PLAN.md §7).
///
/// Built with the iOS 26 SDK (`#if compiler(>=6.2)` + `@available(iOS 26.0, *)`) it adopts native
/// Liquid Glass via `.glassEffect(.regular.interactive(), in:)`; on Xcode 16 / iOS 18 it renders a
/// crisp dark-vibrancy `.ultraThinMaterial` surface with a 1 pt `white.opacity(0.14)` hairline and
/// a Tungsten Amber border when `isActive`.
struct CineGlassSurface: ViewModifier {
    /// Shape outline of the glass surface.
    enum Outline: Equatable {
        case capsule
        case rounded(cornerRadius: CGFloat)

        var anyShape: AnyShape {
            switch self {
            case .capsule:
                AnyShape(Capsule())
            case .rounded(let cornerRadius):
                AnyShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        }
    }

    /// How much darkening the surface needs for ≥ 4.5:1 legibility over a bright live feed.
    enum Tone: Equatable {
        /// Control seated on a HUD scrim (top bar, lens dial, pills, action bar).
        case control
        /// Floating surface directly over live preview content (scrubber popover, toast).
        case floating
    }

    var outline: Outline = .capsule
    var tone: Tone = .control
    var isActive: Bool = false
    var hasShadow: Bool = false

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            liquidGlassBody(content)
        } else {
            fallbackBody(content)
        }
        #else
        fallbackBody(content)
        #endif
    }

    // MARK: - iOS 26 Liquid Glass (requires the iOS 26 SDK, i.e. Swift 6.2+ toolchain)

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var glassVariant: Glass {
        var glass = Glass.regular.interactive()
        if isActive {
            glass = glass.tint(ThemeTokens.tungstenAmber.opacity(0.22))
        } else if tone == .floating {
            // Darken floating glass so explicit white / amber HUD text keeps contrast over sky.
            glass = glass.tint(ThemeTokens.obsidian.opacity(0.42))
        } else {
            // A light Obsidian wash keeps controls dark over a scrimmed bright feed.
            glass = glass.tint(ThemeTokens.obsidian.opacity(0.26))
        }
        return glass
    }

    @available(iOS 26.0, *)
    private func liquidGlassBody(_ content: Content) -> some View {
        content
            .glassEffect(glassVariant, in: outline.anyShape)
            .overlay { strokeOverlay }
            .shadow(color: shadowColor, radius: hasShadow ? 22 : 0, y: hasShadow ? 10 : 0)
    }
    #endif

    // MARK: - iOS 18 dark-vibrancy fallback

    @ViewBuilder
    private func fallbackBody(_ content: Content) -> some View {
        switch outline {
        case .capsule:
            fallbackSurface(content, shape: Capsule())
        case .rounded(let cornerRadius):
            fallbackSurface(content, shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }

    private func fallbackSurface<S: InsettableShape>(_ content: Content, shape: S) -> some View {
        content
            .background {
                ZStack {
                    if reduceTransparency {
                        shape.fill(ThemeTokens.glassOpaque)
                    } else {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(tone == .floating ? ThemeTokens.glassFloatingTint : ThemeTokens.glassControlTint)
                        if isActive {
                            shape.fill(ThemeTokens.tungstenAmber.opacity(0.12))
                        }
                    }
                }
            }
            .overlay {
                shape.strokeBorder(strokeColor, lineWidth: strokeWidth)
            }
            .shadow(color: shadowColor, radius: hasShadow ? 22 : 0, y: hasShadow ? 10 : 0)
    }

    // MARK: - Shared chrome

    @ViewBuilder
    private var strokeOverlay: some View {
        switch outline {
        case .capsule:
            Capsule().strokeBorder(strokeColor, lineWidth: strokeWidth)
        case .rounded(let cornerRadius):
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(strokeColor, lineWidth: strokeWidth)
        }
    }

    private var strokeColor: Color {
        if isActive {
            return ThemeTokens.activeHairline
        }
        if contrast == .increased {
            return Color.white.opacity(0.45)
        }
        return ThemeTokens.hairline
    }

    private var strokeWidth: CGFloat {
        contrast == .increased ? 1.5 : 1
    }

    private var shadowColor: Color {
        hasShadow ? Color.black.opacity(0.38) : Color.black.opacity(0.16)
    }
}

extension View {
    /// Applies the CineGlass capsule glass surface to a pill or circular control.
    func cineGlassPill(isActive: Bool = false, tone: CineGlassSurface.Tone = .control) -> some View {
        modifier(CineGlassSurface(outline: .capsule, tone: tone, isActive: isActive))
    }

    /// Applies the larger rounded floating deck surface used by the scrubber popover.
    func cineGlassDeck(isActive: Bool = false) -> some View {
        modifier(
            CineGlassSurface(
                outline: .rounded(cornerRadius: ThemeTokens.Radius.deck),
                tone: .floating,
                isActive: isActive,
                hasShadow: true
            )
        )
    }

    /// Applies a custom CineGlass surface outline / tone.
    func cineGlassSurface(
        outline: CineGlassSurface.Outline = .capsule,
        tone: CineGlassSurface.Tone = .control,
        isActive: Bool = false,
        hasShadow: Bool = false
    ) -> some View {
        modifier(CineGlassSurface(outline: outline, tone: tone, isActive: isActive, hasShadow: hasShadow))
    }
}
