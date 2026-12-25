import SwiftUI

/// Always-centered horizontal lens wheel shared by Portrait and Landscape viewfinders.
///
/// Lists every loaded lens profile widest-first (all 26 catalog lenses) inside a refractive-glass
/// pill with a stationary Tungsten Amber center indicator. Tapping a stop auto-zooms hardware and
/// loads its optical profile; the wheel always scrolls the active lens directly under the center
/// indicator (`ScrollViewReader` + symmetric half-cell side insets).
struct FocalLengthCapsule: View {
    let appState: AppState
    let height: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let cellWidth: CGFloat = 52

    private var stops: [LensProfile] { appState.focalOrderedLenses }

    var body: some View {
        Group {
            if stops.isEmpty {
                Text("NO LENS PROFILES")
                    .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.88))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                wheel
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .cineGlassPill(tone: .control)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Lens focal wheel")
    }

    // MARK: - Centered wheel

    private var wheel: some View {
        GeometryReader { proxy in
            // Symmetric half-cell insets let both the widest and longest lenses scroll exactly
            // under the stationary center indicator.
            let sideInset = max((proxy.size.width - cellWidth) / 2, 0)
            let haloDiameter = max(36, min(40, height - 6))
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: sideInset, height: 1)
                            .id("wheel-leading")
                        ForEach(stops) { lens in
                            FocalStopButton(
                                lens: lens,
                                isActive: lens.id == appState.selectedLens?.id,
                                diameter: haloDiameter,
                                width: cellWidth,
                                onTap: { appState.tapFocalStop(lens) }
                            )
                            .id(lens.id)
                        }
                        Color.clear
                            .frame(width: sideInset, height: 1)
                            .id("wheel-trailing")
                    }
                    .frame(height: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .overlay(alignment: .center) {
                    Circle()
                        .strokeBorder(ThemeTokens.tungstenAmber.opacity(0.95), lineWidth: 1.5)
                        .frame(width: haloDiameter, height: haloDiameter)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .onAppear {
                    scrollToActive(reader, animated: false)
                }
                .onChange(of: appState.selectedLens?.id) { _, _ in
                    scrollToActive(reader, animated: true)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func scrollToActive(_ reader: ScrollViewProxy, animated: Bool) {
        guard let activeID = appState.selectedLens?.id,
              stops.contains(where: { $0.id == activeID }) else {
            return
        }
        if animated {
            withAnimation(
                reduceMotion ? .easeOut(duration: 0.16) : .spring(duration: 0.32, bounce: 0.08)
            ) {
                reader.scrollTo(activeID, anchor: .center)
            }
        } else {
            reader.scrollTo(activeID, anchor: .center)
        }
    }
}

/// Portrait deck entry point (retained name): renders the same always-centered lens wheel.
struct HardwareFocalStopsStrip: View {
    let appState: AppState
    let height: CGFloat

    var body: some View {
        FocalLengthCapsule(appState: appState, height: height)
    }
}
