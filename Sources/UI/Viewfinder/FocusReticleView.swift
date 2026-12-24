import SwiftUI

/// Animated tap-to-focus reticle: optical corner brackets that spring-contract into place,
/// turn Tungsten Amber when focus locks, and carry a live distance / EV micro-readout chip.
///
/// Brackets and center dot use a dual stroke (dark Obsidian under-stroke + white / amber
/// over-stroke) so the reticle stays legible over a bright white sky as well as a dark scene.
struct FocusReticleView: View {
    let state: FocusReticleState
    let readoutOffset: CGSize

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSettled = false

    private var bracketColor: Color {
        state.isLocked ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite
    }

    var body: some View {
        ZStack {
            ZStack {
                CornerBracketsShape(cornerLength: 16)
                    .stroke(
                        ThemeTokens.obsidian.opacity(0.62),
                        style: StrokeStyle(lineWidth: 4.5, lineCap: .square, lineJoin: .miter)
                    )
                CornerBracketsShape(cornerLength: 16)
                    .stroke(
                        bracketColor,
                        style: StrokeStyle(lineWidth: 2, lineCap: .square, lineJoin: .miter)
                    )
            }
            .frame(width: ThemeTokens.Layout.reticleSize, height: ThemeTokens.Layout.reticleSize)
            .scaleEffect(isSettled ? 1 : (reduceMotion ? 1 : 1.28))
            .opacity(isSettled ? 1 : 0)

            ZStack {
                Circle()
                    .fill(ThemeTokens.obsidian.opacity(0.62))
                    .frame(width: 9, height: 9)
                Circle()
                    .fill(bracketColor)
                    .frame(width: 5, height: 5)
            }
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
                : .spring(duration: 0.34, bounce: 0.20),
            value: isSettled
        )
        .animation(.easeOut(duration: 0.16), value: state.isLocked)
        .onAppear {
            isSettled = true
        }
    }
}
