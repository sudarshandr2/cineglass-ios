import SwiftUI

/// Live viewfinder composition overlay: razor-thin corner framing ticks ONLY when a non-native
/// aspect crop is active, optional rule-of-thirds grid, rangefinder brightline crop for digital
/// crop factors, and the crisp hairline `signalAmber` tap-to-focus reticle.
///
/// Purely an overlay above the preview layer — it never processes pixels, draws zero decorative
/// borders, and never intercepts touches (`allowsHitTesting(false)`).
struct FrameGuideOverlay: View {
    let containerSize: CGSize
    let selectedGuide: FrameGuideMode
    let lensNativeGuide: String
    let digitalCropFactor: Double
    let showsRuleOfThirds: Bool
    let reticle: FocusReticleState?
    /// `true` when a non-native aspect crop (4:3 / 3:2 / 16:9 / 1.85:1 / 2.39:1 / 1:1) is active.
    var isNonNativeAspect: Bool = false
    /// Explicit active frame rect (container coordinates). Landscape passes the centered,
    /// aspect-correct rendered frame bounds here so ticks, thirds and rangefinder crop align
    /// strictly to the real Landscape frame.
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

        ZStack(alignment: .topLeading) {
            if frameRect.width > 0, frameRect.height > 0 {
                if showsRuleOfThirds {
                    RuleOfThirdsShape()
                        .stroke(ThemeTokens.opticalCanvas.opacity(0.35), lineWidth: 2)
                        .frame(width: frameRect.width, height: frameRect.height)
                        .position(x: frameRect.midX, y: frameRect.midY)
                        .transition(.opacity)

                    RuleOfThirdsShape()
                        .stroke(ThemeTokens.boneWhite.opacity(0.32), lineWidth: 0.75)
                        .frame(width: frameRect.width, height: frameRect.height)
                        .position(x: frameRect.midX, y: frameRect.midY)
                        .transition(.opacity)
                }

                if isNonNativeAspect {
                    cornerTicks(for: frameRect)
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
        .animation(
            reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.28, bounce: 0.0),
            value: showsRuleOfThirds
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: showsCrop)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isNonNativeAspect)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.30), value: reticle?.token)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// Razor-thin L corner ticks inset a breath inside the cropped frame (dual-stroked for
    /// legibility over bright sky and dark scenes alike).
    private func cornerTicks(for frameRect: CGRect) -> some View {
        let inset = min(10, min(frameRect.width, frameRect.height) * 0.08)
        let rect = frameRect.insetBy(dx: inset, dy: inset)
        return ZStack {
            CornerBracketsShape(cornerLength: 14)
                .stroke(
                    ThemeTokens.opticalCanvas.opacity(0.55),
                    style: StrokeStyle(lineWidth: 2.5, lineCap: .square, lineJoin: .miter)
                )
            CornerBracketsShape(cornerLength: 14)
                .stroke(
                    ThemeTokens.boneWhite.opacity(0.9),
                    style: StrokeStyle(lineWidth: 1, lineCap: .square, lineJoin: .miter)
                )
        }
        .frame(width: max(rect.width, 0), height: max(rect.height, 0))
        .position(x: rect.midX, y: rect.midY)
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
        let halfChipWidth: CGFloat = 40
        let chipY = min(halfChipWidth, size.width / 2)
        let clampedChipX = min(max(location.x, chipY), max(chipY, size.width - chipY))
        let below = location.y <= size.height * 0.62
        let verticalOffset: CGFloat = below ? 40 : -40
        return CGSize(width: clampedChipX - location.x, height: verticalOffset)
    }
}
