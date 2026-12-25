import SwiftUI

/// Thin Tungsten Amber indeterminate progress ring wrapping the crimson shutter while a capture
/// or render is in flight. Rotates continuously; under Reduce Motion it keeps the same timing as
/// a gentle opacity pulse instead of spinning.
struct CaptureProgressRing: View {
    var diameter: CGFloat = ThemeTokens.Layout.shutterTouchSize - 2

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isAnimating = false

    var body: some View {
        Circle()
            .trim(from: 0, to: 0.30)
            .stroke(
                AngularGradient(
                    colors: [
                        ThemeTokens.tungstenAmber.opacity(0.30),
                        ThemeTokens.tungstenAmber,
                        ThemeTokens.tungstenAmber.opacity(0.95)
                    ],
                    center: .center
                ),
                style: StrokeStyle(lineWidth: 3, lineCap: .round)
            )
            .frame(width: diameter, height: diameter)
            .rotationEffect(.degrees(reduceMotion ? 0 : (isAnimating ? 360 : 0)))
            .opacity(reduceMotion ? (isAnimating ? 1 : 0.35) : 1)
            .shadow(color: ThemeTokens.tungstenAmber.opacity(0.45), radius: 4)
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
