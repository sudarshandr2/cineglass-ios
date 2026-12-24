import SwiftUI

/// Thin Tungsten Amber indeterminate progress ring shown around the shutter while a capture is
/// in flight. Rotates continuously; under Reduce Motion it keeps the same timing as a gentle
/// opacity pulse instead of spinning.
struct CaptureProgressRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAnimating = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.28)
            .stroke(ThemeTokens.tungstenAmber, style: StrokeStyle(lineWidth: 3, lineCap: .round))
            .frame(width: 80, height: 80)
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
