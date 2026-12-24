import SwiftUI

/// Live viewfinder frame guides: translucent cinema letterboxing outside the active aspect,
/// hairline frame + optical corner brackets, optional rule-of-thirds grid, rangefinder brightline
/// crop when the focal length exceeds optical reach, and the animated tap-to-focus reticle.
///
/// Purely an overlay above the preview layer — it never processes pixels and never intercepts
/// touches (`allowsHitTesting(false)`).
struct FrameGuideOverlay: View {
    let containerSize: CGSize
    let selectedGuide: FrameGuideMode
    let lensNativeGuide: String
    let digitalCropFactor: Double
    let showsRuleOfThirds: Bool
    let reticle: FocusReticleState?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let frameRect = FrameGuideGeometry.frameRect(
            in: containerSize,
            mode: selectedGuide,
            lensNativeGuide: lensNativeGuide
        )
        let showsCrop = FrameGuideGeometry.hasRangefinderCrop(for: digitalCropFactor)
        let cropRect = FrameGuideGeometry.rangefinderCropRect(in: frameRect, digitalCropFactor: digitalCropFactor)
        let guideAnimation: Animation = reduceMotion
            ? .easeOut(duration: 0.16)
            : .spring(duration: 0.36, bounce: 0.10)

        ZStack(alignment: .topLeading) {
            if frameRect.width > 0, frameRect.height > 0 {
                FrameMatteShape(
                    outerRect: CGRect(origin: .zero, size: containerSize),
                    cutoutRect: frameRect
                )
                .fill(ThemeTokens.matteScrim, style: FillStyle(eoFill: true))

                // Dual-stroke hairlines: a dark under-stroke keeps guides ≥ 3:1 over a bright sky,
                // with the crisp Optical White hairline riding on top.
                Path { path in
                    path.addRect(frameRect)
                }
                .stroke(ThemeTokens.obsidian.opacity(0.55), lineWidth: 3)

                Path { path in
                    path.addRect(frameRect)
                }
                .stroke(ThemeTokens.opticalWhite.opacity(0.55), lineWidth: 1)

                CornerBracketsShape(cornerLength: 12)
                    .stroke(
                        ThemeTokens.obsidian.opacity(0.60),
                        style: StrokeStyle(lineWidth: 4, lineCap: .square, lineJoin: .miter)
                    )
                    .frame(width: frameRect.width, height: frameRect.height)
                    .position(x: frameRect.midX, y: frameRect.midY)

                CornerBracketsShape(cornerLength: 12)
                    .stroke(
                        ThemeTokens.opticalWhite.opacity(0.88),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .square, lineJoin: .miter)
                    )
                    .frame(width: frameRect.width, height: frameRect.height)
                    .position(x: frameRect.midX, y: frameRect.midY)

                if showsRuleOfThirds {
                    RuleOfThirdsShape()
                        .stroke(ThemeTokens.obsidian.opacity(0.45), lineWidth: 2.25)
                        .frame(width: frameRect.width, height: frameRect.height)
                        .position(x: frameRect.midX, y: frameRect.midY)
                        .transition(.opacity)

                    RuleOfThirdsShape()
                        .stroke(ThemeTokens.opticalWhite.opacity(0.42), lineWidth: 0.75)
                        .frame(width: frameRect.width, height: frameRect.height)
                        .position(x: frameRect.midX, y: frameRect.midY)
                        .transition(.opacity)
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
        .animation(reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.28, bounce: 0.0), value: showsRuleOfThirds)
        .animation(.easeOut(duration: 0.18), value: showsCrop)
        .animation(.easeOut(duration: 0.22), value: reticle?.token)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Keeps the reticle brackets fully visible if the tap lands at the very edge of the frame.
    private func clampedX(_ x: CGFloat, in size: CGSize) -> CGFloat {
        let inset = min(ThemeTokens.Layout.reticleSize / 2, size.width / 2)
        return min(max(x, inset), max(inset, size.width - inset))
    }

    private func clampedY(_ y: CGFloat, in size: CGSize) -> CGFloat {
        let inset = min(ThemeTokens.Layout.reticleSize / 2, size.height / 2)
        return min(max(y, inset), max(inset, size.height - inset))
    }

    /// Places the distance / EV chip below the brackets, flipping above in the lower part of the
    /// screen and clamping horizontally so it never leaves the display.
    private func readoutOffset(for location: CGPoint, in size: CGSize) -> CGSize {
        let halfChipWidth: CGFloat = 136
        let chipY = min(halfChipWidth, size.width / 2)
        let clampedChipX = min(max(location.x, chipY), max(chipY, size.width - chipY))
        let below = location.y <= size.height * 0.62
        let verticalOffset: CGFloat = below ? 58 : -58
        return CGSize(width: clampedChipX - location.x, height: verticalOffset)
    }
}
