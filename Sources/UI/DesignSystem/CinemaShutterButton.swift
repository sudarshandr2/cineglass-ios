import SwiftUI

/// Signature crimson cinema shutter: 72 pt machined silver-white bevel outer ring (2.5 pt), thin
/// dark inset gap, glossy crimson core (`#F0372C → #C91F18` radial gradient with a top specular
/// sheen), a weighted press-down spring (`scale 0.92`, `.shutterPress` haptic via `onPressDown`),
/// and an animated Tungsten Amber capture/render progress ring wrapping the perimeter.
struct CinemaShutterButton: View {
    let isCapturing: Bool
    let onPressDown: () -> Void
    let action: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visualDiameter: CGFloat { ThemeTokens.Layout.shutterOuterDiameter }
    private var coreDiameter: CGFloat { ThemeTokens.Layout.shutterCoreDiameter }

    var body: some View {
        Button(action: action) {
            ZStack {
                if isCapturing {
                    CaptureProgressRing(diameter: ThemeTokens.Layout.shutterTouchSize - 2)
                        .transition(.opacity)
                }
                outerBevel
                insetGap
                crimsonCore
            }
            .frame(width: ThemeTokens.Layout.shutterTouchSize, height: ThemeTokens.Layout.shutterTouchSize)
            .contentShape(Circle())
            .opacity(isCapturing ? 0.96 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: isCapturing)
        }
        .buttonStyle(CinemaShutterButtonStyle(isCapturing: isCapturing, onPressDown: onPressDown))
        .disabled(isCapturing)
        .accessibilityLabel(isCapturing ? "Rendering capture" : "Capture photo")
        .accessibilityHint(
            isCapturing
                ? "Please wait for the capture and render to finish."
                : "Captures a RAW DNG, HEIF preview, and depth data when supported."
        )
    }

    // MARK: - Layers

    private var outerBevel: some View {
        Circle()
            .strokeBorder(
                LinearGradient(
                    colors: [
                        ThemeTokens.shutterBevelTop,
                        ThemeTokens.shutterBevelBottom,
                        ThemeTokens.shutterBevelTop.opacity(0.92)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 2.5
            )
            .frame(width: visualDiameter, height: visualDiameter)
            .shadow(color: Color.black.opacity(0.42), radius: 7, x: 0, y: 3)
            .accessibilityHidden(true)
    }

    private var insetGap: some View {
        Circle()
            .fill(Color.black.opacity(0.62))
            .frame(width: visualDiameter - 6, height: visualDiameter - 6)
            .accessibilityHidden(true)
    }

    private var crimsonCore: some View {
        ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        gradient: Gradient(stops: [
                            .init(color: ThemeTokens.shutterCrimsonTop, location: 0.0),
                            .init(color: ThemeTokens.shutterCrimsonTop.opacity(0.96), location: 0.56),
                            .init(color: ThemeTokens.shutterCrimsonBottom, location: 1.0)
                        ]),
                        center: UnitPoint(x: 0.38, y: 0.28),
                        startRadius: 2,
                        endRadius: coreDiameter * 0.72
                    )
                )
            // Top specular sheen.
            Ellipse()
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.42), Color.white.opacity(0.0)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(width: coreDiameter * 0.62, height: coreDiameter * 0.30)
                .offset(y: -coreDiameter * 0.22)
                .blur(radius: 2.5)
            Circle()
                .strokeBorder(Color.white.opacity(0.20), lineWidth: 0.75)
        }
        .frame(width: coreDiameter, height: coreDiameter)
        .clipShape(Circle())
        .scaleEffect(isCapturing && !reduceMotion ? 0.86 : 1)
        .accessibilityHidden(true)
    }
}
