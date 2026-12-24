import SwiftUI

/// Precision mechanical shutter button: a 72 pt Optical White outer ring with a 54 pt inner
/// disc, weighted press-down spring, and a thin Tungsten Amber progress ring while capturing.
/// Disabled and debounced during active capture; the full hit region is 84 pt.
struct ShutterButton: View {
    let isCapturing: Bool
    let onPressDown: () -> Void
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: action) {
            ZStack {
                if isCapturing {
                    CaptureProgressRing()
                        .transition(.opacity)
                }

                Circle()
                    .strokeBorder(ThemeTokens.opticalWhite, lineWidth: 3.5)
                    .frame(
                        width: ThemeTokens.Layout.shutterOuterDiameter,
                        height: ThemeTokens.Layout.shutterOuterDiameter
                    )
                    .shadow(color: Color.black.opacity(0.35), radius: 6, y: 2)

                Circle()
                    .fill(ThemeTokens.opticalWhite)
                    .frame(
                        width: ThemeTokens.Layout.shutterInnerDiameter,
                        height: ThemeTokens.Layout.shutterInnerDiameter
                    )
                    .scaleEffect(isCapturing ? (reduceMotion ? 1 : 0.84) : 1)
                    .opacity(isCapturing ? 0.88 : 1)
                    .animation(
                        reduceMotion ? nil : Animation.spring(duration: 0.24, bounce: 0.15),
                        value: isCapturing
                    )
            }
            .frame(
                width: ThemeTokens.Layout.shutterTouchSize,
                height: ThemeTokens.Layout.shutterTouchSize
            )
            .contentShape(Circle())
            .opacity(isCapturing ? 0.94 : 1)
            .animation(reduceMotion ? nil : Animation.easeOut(duration: 0.2), value: isCapturing)
        }
        .buttonStyle(ShutterButtonStyle(isCapturing: isCapturing, onPressDown: onPressDown))
        .disabled(isCapturing)
        .accessibilityLabel(isCapturing ? "Capturing photo" : "Capture photo")
        .accessibilityHint(
            isCapturing
                ? "Please wait for the capture to finish."
                : "Captures a RAW DNG, HEIF preview, and depth data when supported."
        )
    }
}
