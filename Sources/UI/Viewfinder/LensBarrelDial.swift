import SwiftUI

/// One-handed horizontal tactile lens barrel dial (PLAN.md §7).
///
/// Shows all six calibrated lenses with engraved focal markings and finely spaced mechanical
/// ruler ticks. A fixed Tungsten Amber index line marks the selection. The strip tracks the
/// finger 1:1 with rubber-banding at the ends, clicks `.lensDetent` haptics as stations cross the
/// index, projects release momentum to the resting station, and spring-snaps from the current
/// presentation position (interruptible mid-flight). Tapping a station spins it to the index.
struct LensBarrelDial: View {
    let appState: AppState

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragStartCenter: CGFloat?
    @State private var dragTranslation: CGFloat = 0
    @State private var lastTickStation: Int?
    @State private var liveStripMidX: CGFloat = 0
    @State private var viewportWidth: CGFloat = 0

    private let spacing: CGFloat = ThemeTokens.Layout.dialStationSpacing

    private var lenses: [LensProfile] { appState.lenses }

    private var lastIndex: Int { max(lenses.count - 1, 0) }

    private var selectedIndex: Int {
        guard let id = appState.selectedLens?.id,
              let index = lenses.firstIndex(where: { $0.id == id }) else {
            return 0
        }
        return index
    }

    /// Continuous station position currently sitting under the amber index line.
    private var centerFloat: CGFloat {
        if let dragStartCenter {
            return rubberBand(dragStartCenter - dragTranslation / spacing)
        }
        return CGFloat(selectedIndex)
    }

    private var stripOffset: CGFloat {
        (CGFloat(lastIndex) / 2 - centerFloat) * spacing
    }

    private var activeStation: Int {
        clampedStation(Int(centerFloat.rounded()))
    }

    private var snapAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.20) : .spring(duration: 0.42, bounce: 0.16)
    }

    var body: some View {
        ZStack(alignment: .top) {
            maskedStrip
            indexLine
        }
        .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.dialMinHeight)
        .coordinateSpace(.named("lensDial"))
        .cineGlassPill()
        .contentShape(Capsule())
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            viewportWidth = newWidth
        }
        .gesture(dragGesture)
        .simultaneousGesture(tapGesture)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Lens barrel")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Swipe up or down to change lens.")
        .accessibilityAdjustableAction { direction in
            adjustSelection(direction)
        }
    }

    // MARK: - Subviews

    private var maskedStrip: some View {
        ZStack(alignment: .top) {
            if lenses.isEmpty {
                Text("NO LENS PROFILES")
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.secondaryInk)
                    .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.dialMinHeight)
            } else {
                strip
                    .offset(x: stripOffset)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.frame(in: .named("lensDial")).midX
                    } action: { midX in
                        liveStripMidX = midX
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.00),
                    .init(color: .black, location: 0.10),
                    .init(color: .black, location: 0.90),
                    .init(color: .clear, location: 1.00)
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
        .clipped()
    }

    private var strip: some View {
        HStack(spacing: 0) {
            ForEach(Array(lenses.enumerated()), id: \.element.id) { index, lens in
                LensDialStationView(
                    lens: lens,
                    emphasis: emphasis(for: index),
                    isActive: index == activeStation
                )
                .frame(width: spacing)
            }
        }
        .padding(.top, 17)
        .padding(.bottom, 26)
        .background(alignment: .bottom) {
            RulerTicksShape(marks: dialTickMarks)
                .stroke(ThemeTokens.opticalWhite.opacity(0.55), lineWidth: 1)
                .frame(height: 15)
                .padding(.bottom, 6)
        }
    }

    private var indexLine: some View {
        Capsule()
            .fill(ThemeTokens.tungstenAmber)
            .frame(width: 2.5, height: 13)
            .shadow(color: ThemeTokens.tungstenAmber.opacity(0.45), radius: 3)
            .padding(.top, 4)
            .accessibilityHidden(true)
    }

    // MARK: - Geometry

    private func emphasis(for index: Int) -> CGFloat {
        let distance = abs(centerFloat - CGFloat(index))
        return max(0, 1 - min(distance, 1))
    }

    private func clampedStation(_ index: Int) -> Int {
        min(max(index, 0), lastIndex)
    }

    private var liveCenter: CGFloat {
        guard viewportWidth > 0, liveStripMidX > 0 else { return CGFloat(selectedIndex) }
        let raw = CGFloat(lastIndex) / 2 - (liveStripMidX - viewportWidth / 2) / spacing
        return min(max(raw, 0), CGFloat(lastIndex))
    }

    /// Apple's rubber-band curve in station units: progressive resistance past the ends.
    private func rubberBand(_ raw: CGFloat) -> CGFloat {
        let upper = CGFloat(lastIndex)
        if raw < 0 {
            return -rubberBandOvershoot(-raw)
        }
        if raw > upper {
            return upper + rubberBandOvershoot(raw - upper)
        }
        return raw
    }

    private func rubberBandOvershoot(_ overshoot: CGFloat) -> CGFloat {
        (overshoot * 0.55) / (1 + 0.55 * overshoot)
    }

    private var dialTickMarks: [RulerTicksShape.Mark] {
        guard !lenses.isEmpty, spacing > 0 else { return [] }
        let subdivisions = 12
        let subSpacing = spacing / CGFloat(subdivisions)
        let tickCount = lenses.count * subdivisions
        return (0...tickCount).map { step in
            let height: CGFloat
            if step % subdivisions == subdivisions / 2 {
                height = 15
            } else if step % (subdivisions / 2) == 0 {
                height = 9
            } else if step % (subdivisions / 4) == 0 {
                height = 7
            } else {
                height = 4.5
            }
            return RulerTicksShape.Mark(x: CGFloat(step) * subSpacing, height: height)
        }
    }

    // MARK: - Gestures

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named("lensDial"))
            .onChanged { value in
                guard !lenses.isEmpty else { return }
                if dragStartCenter == nil {
                    let captured = liveCenter
                    dragStartCenter = captured
                    lastTickStation = clampedStation(Int((captured - value.translation.width / spacing).rounded()))
                }
                dragTranslation = value.translation.width
                guard let start = dragStartCenter else { return }
                let rawCenter = start - dragTranslation / spacing
                let station = clampedStation(Int(rubberBand(rawCenter).rounded()))
                if station != lastTickStation {
                    lastTickStation = station
                    HapticsEngine.shared.play(.lensDetent)
                }
            }
            .onEnded { value in
                guard !lenses.isEmpty, let start = dragStartCenter else {
                    dragStartCenter = nil
                    dragTranslation = 0
                    lastTickStation = nil
                    return
                }
                let projected = start - value.predictedEndTranslation.width / spacing
                finishDrag(targetIndex: clampedStation(Int(projected.rounded())))
            }
    }

    private var tapGesture: some Gesture {
        SpatialTapGesture(coordinateSpace: .named("lensDial"))
            .onEnded { value in
                handleTap(at: value.location)
            }
    }

    private func handleTap(at point: CGPoint) {
        guard !lenses.isEmpty, viewportWidth > 0 else { return }
        let tappedStation = liveCenter + (point.x - viewportWidth / 2) / spacing
        let target = clampedStation(Int(tappedStation.rounded()))
        HapticsEngine.shared.play(.lensDetent)
        finishDrag(targetIndex: target)
    }

    /// Ends a drag, tap, or VoiceOver adjustment: states change immediately and the strip
    /// springs from its current presentation offset to the newly selected station.
    private func finishDrag(targetIndex: Int) {
        let clampedTarget = clampedStation(targetIndex)
        let targetLens: LensProfile? = lenses.indices.contains(clampedTarget) ? lenses[clampedTarget] : nil
        let changesSelection = clampedTarget != selectedIndex
        withAnimation(snapAnimation) {
            dragStartCenter = nil
            dragTranslation = 0
            lastTickStation = nil
            if changesSelection, let targetLens {
                appState.selectLens(targetLens)
            }
        }
    }

    // MARK: - Accessibility

    private var accessibilityValue: String {
        guard lenses.indices.contains(selectedIndex) else { return "No lenses available" }
        let lens = lenses[selectedIndex]
        let focal = lens.equivalentFocalLength35mm.formatted(.number.precision(.fractionLength(0)).grouping(.never))
        let position = selectedIndex + 1
        return "\(lens.engravingLabel), \(focal) millimeter equivalent, \(position) of \(lenses.count)"
    }

    private func adjustSelection(_ direction: AccessibilityAdjustmentDirection) {
        guard !lenses.isEmpty else { return }
        let target: Int
        switch direction {
        case .increment:
            target = clampedStation(selectedIndex + 1)
        case .decrement:
            target = clampedStation(selectedIndex - 1)
        @unknown default:
            return
        }
        guard target != selectedIndex else { return }
        HapticsEngine.shared.play(.lensDetent)
        finishDrag(targetIndex: target)
    }
}
