import SwiftUI

/// Crisp hairline `signalAmber` tap-to-focus reticle: an open-center crosshair that springs in at
/// the tapped point, settles slightly on focus lock, and fades out with the reticle state. When
/// Live Depth is active a compact `0.6 m` tabular readout sits below (or above) the reticle;
/// without Live Depth there is no readout at all.
struct FocusReticleView: View {
    let state: FocusReticleState
    let readoutOffset: CGSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSettled = false

    var body: some View {
        ZStack {
            ZStack {
                OpenCenterCrosshairShape(armLength: 22, centerGap: 5)
                    .stroke(
                        ThemeTokens.opticalCanvas.opacity(0.55),
                        style: StrokeStyle(lineWidth: 3, lineCap: .round)
                    )
                OpenCenterCrosshairShape(armLength: 22, centerGap: 5)
                    .stroke(
                        ThemeTokens.signalAmber,
                        style: StrokeStyle(lineWidth: 1.25, lineCap: .round)
                    )
            }
            .frame(width: 52, height: 52)
            .scaleEffect(settledScale)
            .opacity(isSettled ? 1 : 0)

            if state.distanceMeters != nil {
                FocusReticleReadoutChip(
                    distanceMeters: state.distanceMeters,
                    isLocked: state.isLocked
                )
                .offset(x: readoutOffset.width, y: readoutOffset.height)
                .opacity(isSettled ? 1 : 0)
            }
        }
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.18)
                : .spring(duration: 0.34, bounce: 0.16),
            value: isSettled
        )
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.18)
                : .spring(duration: 0.30, bounce: 0.10),
            value: state.isLocked
        )
        .onAppear {
            isSettled = true
        }
    }

    private var settledScale: CGFloat {
        if !isSettled {
            return reduceMotion ? 1 : 1.2
        }
        return state.isLocked && !reduceMotion ? 0.92 : 1
    }
}
