import SwiftUI

/// Tactile press feedback for CineGlass buttons: a fast weighted spring press-down, asymmetric
/// exit (snappy release), and a Reduce Motion fallback that keeps opacity feedback only.
struct CineGlassPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> PressBody {
        PressBody(configuration: configuration)
    }

    struct PressBody: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            configuration.label
                .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
                .opacity(configuration.isPressed ? 0.86 : 1)
                .animation(
                    reduceMotion
                        ? .easeOut(duration: 0.12)
                        : .spring(duration: 0.22, bounce: 0.16),
                    value: configuration.isPressed
                )
        }
    }
}
