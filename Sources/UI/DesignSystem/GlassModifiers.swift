import SwiftUI

/// Refractive dark Liquid Glass surface for the functional layer (PLAN.md §7, Stage 8).
///
/// * **iOS 26+ SDK** (`#if compiler(>=6.2)` + `@available(iOS 26.0, *)`): native
///   `.glassEffect(.regular.interactive(), in: shape)` with a subtle Obsidian tint, a crisp
///   directional specular rim stroke, and a soft ambient shadow.
/// * **iOS 18 / Xcode 16 fallback**: translucent `.ultraThinMaterial` darkened with black tint,
///   top inner sheen, 1 pt specular `LinearGradient` rim (white 0.45 top-leading → 0.12 mid →
///   0.30 bottom-trailing), and a soft ambient shadow (`black 0.35, radius 10`).
/// * **Reduce Transparency**: opaque Obsidian fill. **Increase Contrast**: darker fill + 1.5 pt
///   white rim. **Active override**: glowing Tungsten Amber ring.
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
        /// Control pill seated directly over the live preview (top bar, focal capsule, buttons).
        case control
        /// Floating panel / popover / deck directly over preview content.
        case floating
        /// Solid-canvas card (Darkroom dock, Model sheet cards) where content sits on Obsidian.
        case canvas
    }

    var outline: Outline = .capsule
    var tone: Tone = .control
    var isActive: Bool = false
    var hasShadow: Bool = true

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *), !reduceTransparency {
            liquidGlassBody(content)
        } else {
            fallbackBody(content)
        }
        #else
        fallbackBody(content)
        #endif
    }

    // MARK: - iOS 26+ native Liquid Glass (requires the iOS 26 SDK, i.e. Swift 6.2+ toolchain)

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var glassVariant: Glass {
        var glass = Glass.regular.interactive()
        if isActive {
            glass = glass.tint(ThemeTokens.tungstenAmber.opacity(0.22))
        } else if contrast == .increased {
            glass = glass.tint(ThemeTokens.obsidian.opacity(0.56))
        } else if tone == .floating {
            glass = glass.tint(ThemeTokens.obsidian.opacity(0.46))
        } else if tone == .canvas {
            glass = glass.tint(ThemeTokens.obsidian.opacity(0.24))
        } else {
            glass = glass.tint(ThemeTokens.obsidian.opacity(0.36))
        }
        return glass
    }

    @available(iOS 26.0, *)
    private func liquidGlassBody(_ content: Content) -> some View {
        content
            .glassEffect(glassVariant, in: outline.anyShape)
            .overlay {
                if isActive {
                    rimStroke(style: AnyShapeStyle(ThemeTokens.tungstenAmber), lineWidth: 1.5)
                        .shadow(color: ThemeTokens.tungstenAmber.opacity(0.45), radius: 5)
                } else {
                    rimStroke(style: specularRimStyle, lineWidth: contrast == .increased ? 1.5 : 1)
                }
            }
            .shadow(color: shadowColor, radius: hasShadow ? 14 : 0, x: 0, y: hasShadow ? 6 : 0)
    }
    #endif

    /// Inset-stroked rim for the type-erased outline (`AnyShape` itself is not `InsettableShape`).
    @ViewBuilder
    private func rimStroke<S: ShapeStyle>(style: S, lineWidth: CGFloat) -> some View {
        switch outline {
        case .capsule:
            Capsule().strokeBorder(style, lineWidth: lineWidth)
        case .rounded(let cornerRadius):
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(style, lineWidth: lineWidth)
        }
    }

    // MARK: - iOS 18+.ultraThinMaterial refractive fallback (also Reduce Transparency)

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
                        shape.fill(tone == .control ? ThemeTokens.glassOpaque : ThemeTokens.glassOpaqueElevated)
                    } else {
                        shape.fill(.ultraThinMaterial)
                        shape.fill(fillTint)
                        shape.fill(ThemeTokens.glassInnerSheen)
                    }
                    if isActive {
                        // Subtle amber wash; kept low so amber glyphs on active pills stay >= 3:1.
                        shape.fill(ThemeTokens.tungstenAmber.opacity(0.06))
                    }
                }
                .compositingGroup()
                .shadow(color: shadowColor, radius: hasShadow ? 10 : 0, x: 0, y: hasShadow ? 5 : 0)
            }
            .overlay {
                if isActive {
                    shape.strokeBorder(ThemeTokens.tungstenAmber, lineWidth: contrast == .increased ? 2 : 1.5)
                        .shadow(color: ThemeTokens.tungstenAmber.opacity(0.45), radius: 5)
                } else {
                    shape.strokeBorder(specularRimStyle, lineWidth: contrast == .increased ? 1.5 : 1)
                }
            }
    }

    // MARK: - Shared chrome

    private var fillTint: Color {
        if contrast == .increased {
            return ThemeTokens.glassTintIncreasedContrast
        }
        switch tone {
        case .control: return ThemeTokens.glassTintControl
        case .floating: return ThemeTokens.glassTintFloating
        case .canvas: return ThemeTokens.glassTintIncreasedContrast.opacity(0.35)
        }
    }

    private var specularRimStyle: AnyShapeStyle {
        if contrast == .increased {
            return AnyShapeStyle(Color.white.opacity(0.72))
        }
        return AnyShapeStyle(ThemeTokens.specularRim)
    }

    private var shadowColor: Color {
        hasShadow ? Color.black.opacity(0.35) : Color.clear
    }
}

extension View {
    /// Refractive glass capsule for a pill or circular control.
    func cineGlassPill(
        isActive: Bool = false,
        tone: CineGlassSurface.Tone = .control,
        hasShadow: Bool = true
    ) -> some View {
        modifier(CineGlassSurface(outline: .capsule, tone: tone, isActive: isActive, hasShadow: hasShadow))
    }

    /// Rounded floating deck surface used by scrubbers, popovers, and drawers.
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

    /// Rounded refractive glass card (Darkroom dock panels, Model Installer cards, metrics).
    func cineGlassCard(
        cornerRadius: CGFloat = ThemeTokens.Radius.glassCard,
        tone: CineGlassSurface.Tone = .canvas,
        isActive: Bool = false,
        hasShadow: Bool = true
    ) -> some View {
        modifier(
            CineGlassSurface(
                outline: .rounded(cornerRadius: cornerRadius),
                tone: tone,
                isActive: isActive,
                hasShadow: hasShadow
            )
        )
    }

    /// Custom CineGlass surface outline / tone.
    func cineGlassSurface(
        outline: CineGlassSurface.Outline = .capsule,
        tone: CineGlassSurface.Tone = .control,
        isActive: Bool = false,
        hasShadow: Bool = true
    ) -> some View {
        modifier(CineGlassSurface(outline: outline, tone: tone, isActive: isActive, hasShadow: hasShadow))
    }
}
