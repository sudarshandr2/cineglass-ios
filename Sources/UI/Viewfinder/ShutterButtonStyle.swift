import SwiftUI

/// Weighted press-down spring for the mechanical shutter button. Reports press-down so the
/// caller can fire the `.shutterPress` haptic on the same frame the ring compresses.
struct ShutterButtonStyle: ButtonStyle {
    let isCapturing: Bool
    let onPressDown: () -> Void

    func makeBody(configuration: Configuration) -> PressBody {
        PressBody(configuration: configuration, isCapturing: isCapturing, onPressDown: onPressDown)
    }

    struct PressBody: View {
        let configuration: ButtonStyleConfiguration
        let isCapturing: Bool
        let onPressDown: () -> Void

        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed ? (reduceMotion ? 1 : 0.92) : 1)
                .opacity(configuration.isPressed ? 0.92 : 1)
                .animation(
                    reduceMotion
                        ? Animation.easeOut(duration: 0.12)
                        : Animation.spring(duration: 0.22, bounce: 0.16),
                    value: configuration.isPressed
                )
                .onChange(of: configuration.isPressed) { _, isPressed in
                    if isPressed && !isCapturing {
                        onPressDown()
                    }
                }
        }
    }
}
