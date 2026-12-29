import SwiftUI

/// Always-centered horizontal `ScrollViewReader` Lens Barrel strip shared by Portrait and Landscape
/// viewfinders (Stage 9B-Fix-1C).
///
/// Lists every loaded lens profile widest-first (all 26 catalog lenses) inside a refractive-glass
/// pill. Each cell shows the procedural `LensBarrelIcon`, the 35mm-equivalent focal length, the
/// disambiguated short model name, and the lens's max `f/` stop. A stationary Tungsten Amber
/// rounded highlight auto-centers the active lens (`ScrollViewReader` + symmetric half-cell side
/// insets). Tapping a lens auto-zooms hardware and loads its optical profile.
struct FocalLengthCapsule: View {
    let appState: AppState
    let height: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let cellWidth: CGFloat = 96

    private var stops: [LensProfile] { appState.focalOrderedLenses }

    var body: some View {
        strip
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cineGlassPill(tone: .control)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Lens barrel strip")
    }

    // MARK: - Centered strip

    private var strip: some View {
        GeometryReader { proxy in
            // Symmetric half-cell insets let both the widest and longest lenses scroll exactly
            // under the stationary center highlight.
            let sideInset = max((proxy.size.width - cellWidth) / 2, 0)
            let highlightWidth = max(cellWidth - 6, 0)
            let highlightHeight = max(min(proxy.size.height - 4, height), 36)
            ScrollViewReader { reader in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 0) {
                        Color.clear
                            .frame(width: sideInset, height: 1)
                            .id("lens-strip-leading")
                        noneLensCell
                            .id(CameraNoneSelection.id)
                        ForEach(stops) { lens in
                            FocalStopButton(
                                lens: lens,
                                isActive: lens.id == appState.selectedLens?.id,
                                width: cellWidth,
                                height: height,
                                onTap: { appState.tapFocalStop(lens) }
                            )
                            .id(lens.id)
                        }
                        Color.clear
                            .frame(width: sideInset, height: 1)
                            .id("lens-strip-trailing")
                    }
                    .frame(height: proxy.size.height)
                }
                .scrollBounceBehavior(.basedOnSize)
                .overlay(alignment: .center) {
                    RoundedRectangle(cornerRadius: highlightHeight * 0.42, style: .continuous)
                        .fill(Color.black.opacity(0.22))
                        .frame(width: highlightWidth, height: highlightHeight)
                        .overlay {
                            RoundedRectangle(cornerRadius: highlightHeight * 0.42, style: .continuous)
                                .strokeBorder(ThemeTokens.tungstenAmber.opacity(0.95), lineWidth: 1.5)
                        }
                        .shadow(color: ThemeTokens.tungstenAmber.opacity(0.38), radius: 5)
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

    /// Explicit `Lens: None` bypass cell — disables simulated bokeh / vignette / swirl / CA.
    private var noneLensCell: some View {
        let isActive = appState.selectedLens == nil
        return Button {
            appState.selectLensNone()
        } label: {
            VStack(spacing: 1) {
                Text(CameraNoneSelection.displayName)
                    .font(ThemeTokens.monoDigits(.caption2, weight: isActive ? .bold : .semibold))
                Text("No effect")
                    .font(ThemeTokens.monoDigits(.caption2, weight: .medium))
                    .foregroundStyle(isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite.opacity(0.84))
                    .lineLimit(1)
                    .minimumScaleFactor(0.58)
            }
            .foregroundStyle(isActive ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
            .frame(width: cellWidth, height: max(height, ThemeTokens.Layout.minTouchTarget))
            .contentShape(Rectangle())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Lens None, no lens simulation")
        .accessibilityValue(isActive ? "Active" : "Not selected")
        .accessibilityAddTraits(isActive ? [.isSelected] : [])
    }

    private func scrollToActive(_ reader: ScrollViewProxy, animated: Bool) {
        let activeID = appState.selectedLens?.id ?? CameraNoneSelection.id
        guard activeID == CameraNoneSelection.id || stops.contains(where: { $0.id == activeID }) else {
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

/// Portrait deck entry point (retained name): renders the same always-centered Lens Barrel strip.
struct HardwareFocalStopsStrip: View {
    let appState: AppState
    let height: CGFloat

    var body: some View {
        FocalLengthCapsule(appState: appState, height: height)
    }
}
