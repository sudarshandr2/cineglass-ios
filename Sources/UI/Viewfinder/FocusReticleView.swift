import SwiftUI

/// Minimal tap-to-focus reticle: a thin-stroke open-center crosshair (`+` with a clean center gap)
/// that springs in to the tapped point, turns Tungsten Amber on focus lock, and carries a tiny
/// translucent distance readout. Every stroke is dual-layered (Obsidian under-stroke + white /
/// amber over-stroke) so it stays legible over bright sky and dark scenes alike.
struct FocusReticleView: View {
    let state: FocusReticleState
    let readoutOffset: CGSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSettled = false

    private var reticleColor: Color {
        state.isLocked ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite
    }

    var body: some View {
        ZStack {
            ZStack {
                OpenCenterCrosshairShape(armLength: 24, centerGap: 6)
                    .stroke(ThemeTokens.obsidian.opacity(0.60), style: StrokeStyle(lineWidth: 4, lineCap: .round))
                OpenCenterCrosshairShape(armLength: 24, centerGap: 6)
                    .stroke(reticleColor, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                    .shadow(color: Color.black.opacity(0.35), radius: 2)
            }
            .frame(width: 56, height: 56)
            .scaleEffect(settledScale)
            .opacity(isSettled ? 1 : 0)

            FocusReticleReadoutChip(
                distanceMeters: state.distanceMeters,
                ev100: state.ev100,
                isLocked: state.isLocked
            )
            .offset(x: readoutOffset.width, y: readoutOffset.height)
            .opacity(isSettled ? 1 : 0)
        }
        .animation(
            reduceMotion
                ? .easeOut(duration: 0.18)
                : .spring(duration: 0.34, bounce: 0.18),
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
            return reduceMotion ? 1 : 1.26
        }
        return state.isLocked && !reduceMotion ? 0.88 : 1
    }
}
