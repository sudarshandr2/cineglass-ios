import SwiftUI

/// Thin flat `signalAmber` indeterminate progress ring wrapping the machined shutter while a
/// capture or render is in flight. Rotates continuously; under Reduce Motion it keeps the same
/// timing as a gentle opacity pulse instead of spinning. Zero glow.
struct CaptureProgressRing: View {
    var diameter: CGFloat = ThemeTokens.Layout.shutterTouchSize - 2

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAnimating = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.30)
            .stroke(
                ThemeTokens.signalAmber,
                style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
            )
            .frame(width: diameter, height: diameter)
            .rotationEffect(.degrees(reduceMotion ? 0 : (isAnimating ? 360 : 0)))
            .opacity(reduceMotion ? (isAnimating ? 1 : 0.35) : 1)
            .animation(
                reduceMotion
                    ? Animation.easeInOut(duration: 0.55).repeatForever(autoreverses: true)
                    : Animation.linear(duration: 0.9).repeatForever(autoreverses: false),
                value: isAnimating
            )
            .onAppear {
                isAnimating = true
            }
            .accessibilityHidden(true)
    }
}
