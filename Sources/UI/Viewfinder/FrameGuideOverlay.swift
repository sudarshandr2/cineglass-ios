import SwiftUI

/// Live viewfinder composition overlay: delicate rounded corner brackets (four curved L-arcs
/// inset at the active frame corners, dual-stroked dark + translucent white), optional rule of
/// thirds grid, rangefinder brightline crop when the focal length exceeds optical reach, and the
/// animated open-center crosshair focus reticle.
///
/// Purely an overlay above the preview layer — it never processes pixels, never draws heavy top or
/// bottom curtains, and never intercepts touches (`allowsHitTesting(false)`).
struct FrameGuideOverlay: View {
    let containerSize: CGSize
    let selectedGuide: FrameGuideMode
    let lensNativeGuide: String
    let digitalCropFactor: Double
    let showsRuleOfThirds: Bool
    let reticle: FocusReticleState?
    /// Explicit active frame rect (container coordinates). Landscape passes the centered,
    /// aspect-correct rendered frame bounds here so brackets, thirds and rangefinder crop align
    /// strictly to the real Landscape frame instead of a portrait-shaped rectangle.
    var frameRectOverride: CGRect? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let frameRect = frameRectOverride ?? FrameGuideGeometry.frameRect(
            in: containerSize,
            mode: selectedGuide,
            lensNativeGuide: lensNativeGuide
        )
        let showsCrop = FrameGuideGeometry.hasRangefinderCrop(for: digitalCropFactor)
        let cropRect = FrameGuideGeometry.rangefinderCropRect(in: frameRect, digitalCropFactor: digitalCropFactor)
        let guideAnimation: Animation = reduceMotion
            ? .easeOut(duration: 0.16)
            : .spring(duration: 0.36, bounce: 0.08)
        let bracketRect = insetBracketRect(for: frameRect)

        ZStack(alignment: .topLeading) {
            if frameRect.width > 0, frameRect.height > 0 {
                if showsRuleOfThirds {
                    RuleOfThirdsShape()
                        .stroke(ThemeTokens.obsidian.opacity(0.38), lineWidth: 2)
                        .frame(width: frameRect.width, height: frameRect.height)
                        .position(x: frameRect.midX, y: frameRect.midY)
                        .transition(.opacity)

                    RuleOfThirdsShape()
                        .stroke(ThemeTokens.opticalWhite.opacity(0.36), lineWidth: 0.75)
                        .frame(width: frameRect.width, height: frameRect.height)
                        .position(x: frameRect.midX, y: frameRect.midY)
                        .transition(.opacity)
                }

                if bracketRect.width > 24, bracketRect.height > 24 {
                    CurvedCornerBracketsShape(cornerLength: 24, cornerRadius: 10)
                        .stroke(
                            ThemeTokens.obsidian.opacity(0.45),
                            style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round)
                        )
                        .frame(width: bracketRect.width, height: bracketRect.height)
                        .position(x: bracketRect.midX, y: bracketRect.midY)

                    CurvedCornerBracketsShape(cornerLength: 24, cornerRadius: 10)
                        .stroke(
                            ThemeTokens.opticalWhite.opacity(0.86),
                            style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
                        )
                        .frame(width: bracketRect.width, height: bracketRect.height)
                        .position(x: bracketRect.midX, y: bracketRect.midY)
                        .shadow(color: Color.black.opacity(0.35), radius: 2, y: 1)
                }

                if showsCrop {
                    RangefinderCropOverlay(
                        frameRect: frameRect,
                        cropRect: cropRect,
                        cropFactor: digitalCropFactor
                    )
                    .transition(.opacity)
                }
            }

            if let reticle {
                FocusReticleView(
                    state: reticle,
                    readoutOffset: readoutOffset(for: reticle.location, in: containerSize)
                )
                .position(
                    x: clampedX(reticle.location.x, in: containerSize),
                    y: clampedY(reticle.location.y, in: containerSize)
                )
                .id(reticle.token)
                .transition(.opacity)
            }
        }
        .frame(width: containerSize.width, height: containerSize.height, alignment: .topLeading)
        .animation(guideAnimation, value: selectedGuide)
        .animation(
            reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.28, bounce: 0.0),
            value: showsRuleOfThirds
        )
        .animation(.easeOut(duration: 0.18), value: showsCrop)
        .animation(.easeOut(duration: 0.30), value: reticle?.token)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Brackets sit a fixed breath inside the active frame so they never touch the screen edge.
    private func insetBracketRect(for frameRect: CGRect) -> CGRect {
        guard frameRect.width > 0, frameRect.height > 0 else { return .zero }
        let inset = min(12, min(frameRect.width, frameRect.height) * 0.06)
        return frameRect.insetBy(dx: inset, dy: inset)
    }

    /// Keeps the reticle fully visible if the tap lands at the very edge of the frame.
    private func clampedX(_ x: CGFloat, in size: CGSize) -> CGFloat {
        let inset = min(44, size.width / 2)
        return min(max(x, inset), max(inset, size.width - inset))
    }

    private func clampedY(_ y: CGFloat, in size: CGSize) -> CGFloat {
        let inset = min(44, size.height / 2)
        return min(max(y, inset), max(inset, size.height - inset))
    }

    /// Places the distance readout below the reticle, flipping above in the lower part of the
    /// screen and clamping horizontally so it never leaves the display.
    private func readoutOffset(for location: CGPoint, in size: CGSize) -> CGSize {
        let halfChipWidth: CGFloat = 44
        let chipY = min(halfChipWidth, size.width / 2)
        let clampedChipX = min(max(location.x, chipY), max(chipY, size.width - chipY))
        let below = location.y <= size.height * 0.62
        let verticalOffset: CGFloat = below ? 44 : -44
        return CGSize(width: clampedChipX - location.x, height: verticalOffset)
    }
}
