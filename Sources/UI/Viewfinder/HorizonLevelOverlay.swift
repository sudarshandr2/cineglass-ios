import SwiftUI

/// Isolates 30 Hz `HorizonLevelMonitor.reading` observation to this small wrapper so the parent
/// viewfinder body (and `LiveMetalViewfinderView.updateUIView`) does not re-evaluate per motion
/// sample while LEVEL is enabled.
struct HorizonLevelOverlayHost: View {
    let monitor: HorizonLevelMonitor

    var body: some View {
        let reading = monitor.reading
        if reading.isVisible {
            HorizonLevelOverlay(reading: reading)
        }
    }
}

/// Dieter Rams optical horizon spirit level overlay (Stage 12A).
///
/// Tap-through (`allowsHitTesting(false)`), zero text clutter, zero background pill: a fixed split
/// `boneWhite` 55% hairline with two short fixed reference ticks on `opticalCanvas`, plus a
/// rotating inner bar that aligns with gravity. Snaps to `signalAmber` when dead-level and fades
/// out automatically past `65°` pitch.
struct HorizonLevelOverlay: View {
    let reading: HorizonLevelReading

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let referenceHalfWidth: CGFloat = 68
    private let referenceGapHalf: CGFloat = 10
    private let tickHalfHeight: CGFloat = 3.5
    private let innerBarWidth: CGFloat = 112

    var body: some View {
        ZStack {
            HorizonReferenceShape(
                halfWidth: referenceHalfWidth,
                gapHalf: referenceGapHalf,
                tickHalfHeight: tickHalfHeight
            )
            .stroke(ThemeTokens.boneWhite.opacity(0.55), lineWidth: 1)

            Capsule()
                .fill(reading.isLevel ? ThemeTokens.signalAmber : ThemeTokens.boneWhite)
                .frame(width: innerBarWidth, height: 1)
                .rotationEffect(.degrees(-reading.relativeTiltDegrees))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .opacity(reading.opacity)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: reading.relativeTiltDegrees)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: reading.isLevel)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: reading.opacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Fixed split hairline with two short vertical reference ticks at the center gap.
private struct HorizonReferenceShape: Shape {
    let halfWidth: CGFloat
    let gapHalf: CGFloat
    let tickHalfHeight: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let center = CGPoint(x: rect.midX, y: rect.midY)
        path.move(to: CGPoint(x: center.x - halfWidth, y: center.y))
        path.addLine(to: CGPoint(x: center.x - gapHalf, y: center.y))
        path.move(to: CGPoint(x: center.x + gapHalf, y: center.y))
        path.addLine(to: CGPoint(x: center.x + halfWidth, y: center.y))
        path.move(to: CGPoint(x: center.x - gapHalf, y: center.y - tickHalfHeight))
        path.addLine(to: CGPoint(x: center.x - gapHalf, y: center.y + tickHalfHeight))
        path.move(to: CGPoint(x: center.x + gapHalf, y: center.y - tickHalfHeight))
        path.addLine(to: CGPoint(x: center.x + gapHalf, y: center.y + tickHalfHeight))
        return path
    }
}
