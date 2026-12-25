import SwiftUI

/// Tactile horizontal precision ruler scrubber for `ManualScrubberPopover`.
///
/// Tick marks scroll 1:1 under a fixed Tungsten Amber index line while the finger is down. Short
/// scales (aperture, shutter, ISO, film stock) spread across the full ruler width; long scales
/// (focal, white balance) scroll as a compact 12 pt-per-detent strip. Release projects momentum
/// and spring-snaps from the current presentation position; re-grabbing mid-snap reads the live
/// ruler position so the strip continues from where it is on screen. Fully adjustable with VoiceOver.
struct PrecisionRulerScrubber: View {
    let scale: ParameterScale
    let stepIndex: Int
    let title: String
    let hint: String
    let onStepChange: (Int) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var rulerWidth: CGFloat = 0
    @State private var liveTicksMinX: CGFloat = 0
    @State private var hasMeasuredTicks = false
    @State private var dragStartStep: CGFloat?
    @State private var dragTranslation: CGFloat = 0

    private let rulerHeight: CGFloat = 34
    private let compactSpacing: CGFloat = 12

    var body: some View {
        let usableWidth = max(rulerWidth, 0)
        let fillsWidth = scale.count > 1 && scale.count <= ThemeTokens.Layout.scrubberFillWidthThreshold
        let spacing = fillsWidth ? usableWidth / CGFloat(max(scale.count - 1, 1)) : compactSpacing
        let baseOffset = fillsWidth ? usableWidth / 2 : 0
        let originX = fillsWidth ? 0 : usableWidth / 2
        let stripWidth = fillsWidth ? usableWidth : usableWidth + CGFloat(max(scale.count - 1, 0)) * spacing
        let offsetX = baseOffset - displayedStep(spacing: spacing) * spacing

        VStack(spacing: 6) {
            ZStack(alignment: .topLeading) {
                RulerTicksShape(marks: tickMarks(originX: originX, spacing: spacing, usableWidth: usableWidth))
                    .stroke(ThemeTokens.opticalWhite.opacity(0.62), lineWidth: 1)
                    .frame(
                        width: max(stripWidth, 1),
                        height: ThemeTokens.Layout.rulerTickHeight,
                        alignment: .bottomLeading
                    )
                    .offset(x: offsetX, y: rulerHeight - ThemeTokens.Layout.rulerTickHeight)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named("scrubberRuler")).minX
                    } action: { minX in
                        liveTicksMinX = minX
                        hasMeasuredTicks = true
                    }

                Capsule()
                    .fill(ThemeTokens.tungstenAmber)
                    .frame(width: 2.5, height: rulerHeight)
                    .offset(x: usableWidth / 2 - 1.25)
                    .shadow(color: ThemeTokens.tungstenAmber.opacity(0.45), radius: 3)
            }
            .frame(width: usableWidth, height: rulerHeight)
            .coordinateSpace(.named("scrubberRuler"))
            .clipped()

            HStack {
                Text(scale.firstLabel)
                Spacer(minLength: 8)
                Text(scale.lastLabel)
            }
            .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
            .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.86))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity)
        .frame(minHeight: 58, alignment: .top)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            rulerWidth = newWidth
        }
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    handleDragChanged(value, spacing: spacing, baseOffset: baseOffset)
                }
                .onEnded { value in
                    handleDragEnded(value, spacing: spacing)
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(scale.label(at: stepIndex))
        .accessibilityHint(hint)
        .accessibilityAdjustableAction { direction in
            adjustStep(direction)
        }
    }

    // MARK: - Geometry

    private func displayedStep(spacing: CGFloat) -> CGFloat {
        guard spacing > 0, let dragStartStep else { return CGFloat(stepIndex) }
        return rubberBand(dragStartStep - dragTranslation / spacing)
    }

    private func rubberBand(_ raw: CGFloat) -> CGFloat {
        let upper = CGFloat(scale.lastIndex)
        if raw < 0 {
            let overshoot = -raw
            return -(overshoot * 0.5) / (1 + 0.5 * overshoot)
        }
        if raw > upper {
            let overshoot = raw - upper
            return upper + (overshoot * 0.5) / (1 + 0.5 * overshoot)
        }
        return raw
    }

    private func tickMarks(originX: CGFloat, spacing: CGFloat, usableWidth: CGFloat) -> [RulerTicksShape.Mark] {
        guard usableWidth > 0, spacing > 0, scale.count > 0 else { return [] }
        let majorStride = max(scale.majorStride, 1)
        let midStride = max(scale.midStride, 1)
        return (0..<scale.count).map { index in
            let height: CGFloat
            if index % majorStride == 0 {
                height = ThemeTokens.Layout.rulerTickHeight
            } else if index % midStride == 0 {
                height = 14
            } else {
                height = 7
            }
            return RulerTicksShape.Mark(x: originX + CGFloat(index) * spacing, height: height)
        }
    }

    // MARK: - Scrubbing

    private func handleDragChanged(_ value: DragGesture.Value, spacing: CGFloat, baseOffset: CGFloat) {
        guard spacing > 0, scale.count > 0 else { return }
        if dragStartStep == nil {
            // Capture the ruler's live presentation position so re-grabbing mid-snap is seamless.
            if hasMeasuredTicks {
                dragStartStep = (baseOffset - liveTicksMinX) / spacing
            } else {
                dragStartStep = CGFloat(stepIndex)
            }
            dragTranslation = 0
            return
        }
        dragTranslation = value.translation.width
        guard let start = dragStartStep else { return }
        let raw = start - value.translation.width / spacing
        let snapped = scale.clampedIndex(Int(raw.rounded()))
        if snapped != stepIndex {
            onStepChange(snapped)
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value, spacing: CGFloat) {
        guard spacing > 0, scale.count > 0, let start = dragStartStep else {
            dragStartStep = nil
            dragTranslation = 0
            return
        }
        let projected = start - value.predictedEndTranslation.width / spacing
        let target = scale.clampedIndex(Int(projected.rounded()))
        withAnimation(reduceMotion ? .easeOut(duration: 0.18) : .spring(duration: 0.36, bounce: 0.14)) {
            dragStartStep = nil
            dragTranslation = 0
            if target != stepIndex {
                onStepChange(target)
            }
        }
    }

    private func adjustStep(_ direction: AccessibilityAdjustmentDirection) {
        switch direction {
        case .increment:
            let target = scale.clampedIndex(stepIndex + 1)
            if target != stepIndex {
                onStepChange(target)
            }
        case .decrement:
            let target = scale.clampedIndex(stepIndex - 1)
            if target != stepIndex {
                onStepChange(target)
            }
        @unknown default:
            break
        }
    }
}
