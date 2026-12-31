import SwiftUI

/// Machined camera shutter: 72 pt hit target with a crisp 3 pt `boneWhite` outer ring, matte
/// `boneWhite` release disc, tactile press scale, and an optional refined 1.5 pt `signalAmber`
/// inner accent ring in Film mode. Normal mode is pure monochrome. NEVER a red video-record circle.
struct MachinedShutterButton: View {
    let isFilmMode: Bool
    let isCapturing: Bool
    let onPressDown: () -> Void
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var touchSize: CGFloat { ThemeTokens.Layout.shutterTouchSize }
    private var ringDiameter: CGFloat { ThemeTokens.Layout.shutterOuterDiameter }
    private var coreDiameter: CGFloat { ThemeTokens.Layout.shutterCoreDiameter }

    var body: some View {
        Button(action: action) {
            ZStack {
                if isCapturing {
                    CaptureProgressRing(diameter: touchSize - 2)
                        .transition(.opacity)
                }
                outerRing
                if isFilmMode {
                    Circle()
                        .strokeBorder(ThemeTokens.signalAmber, lineWidth: 1.5)
                        .frame(width: coreDiameter + 8, height: coreDiameter + 8)
                        .accessibilityHidden(true)
                }
                releaseDisc
            }
            .frame(width: touchSize, height: touchSize)
            .contentShape(Circle())
            .opacity(isCapturing ? 0.96 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isCapturing)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.20), value: isFilmMode)
        }
        .buttonStyle(MachinedShutterButtonStyle(isCapturing: isCapturing, onPressDown: onPressDown))
        .disabled(isCapturing)
        .accessibilityLabel(isCapturing ? "Rendering capture" : "Capture photo")
        .accessibilityValue(isFilmMode ? "Film mode" : "Normal mode")
        .accessibilityHint(isCapturing ? "Please wait for the capture to finish." : "Captures the current frame.")
    }

    private var outerRing: some View {
        Circle()
            .strokeBorder(ThemeTokens.boneWhite, lineWidth: 3)
            .frame(width: ringDiameter, height: ringDiameter)
            .accessibilityHidden(true)
    }

    private var releaseDisc: some View {
        Circle()
            .fill(ThemeTokens.boneWhite)
            .frame(width: coreDiameter, height: coreDiameter)
            .scaleEffect(isCapturing && !reduceMotion ? 0.88 : 1)
            .accessibilityHidden(true)
    }
}
