import SwiftUI

/// Weighted press-down spring for the crimson cinema shutter: `scale 0.92` with a slightly
/// under-damped spring on touch-down, snappy release, `.shutterPress` haptic fired once when the
/// press begins, and a Reduce Motion fallback (opacity feedback only).
struct CinemaShutterButtonStyle: ButtonStyle {
    let isCapturing: Bool
    let onPressDown: () -> Void

    func makeBody(configuration: Configuration) -> Body {
        Body(configuration: configuration, isCapturing: isCapturing, onPressDown: onPressDown)
    }

    struct Body: View {
        let configuration: ButtonStyleConfiguration
        let isCapturing: Bool
        let onPressDown: () -> Void

        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion && !isCapturing ? 0.92 : 1)
                .opacity(configuration.isPressed ? 0.96 : 1)
                .animation(
                    reduceMotion
                        ? .easeOut(duration: 0.12)
                        : .spring(duration: 0.24, bounce: 0.16),
                    value: configuration.isPressed
                )
                .onChange(of: configuration.isPressed) { _, isPressed in
                    if isPressed {
                        onPressDown()
                    }
                }
        }
    }
}
