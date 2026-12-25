import SwiftUI

/// Shared top floating glass bar for both orientations: Settings / Depth Pro 2 gear, flash mode,
/// live histogram pill, prominent Film Stock pill with the golden 35 mm canister, and the
/// Aspect / Lens pill. Every control is positioned from `ViewfinderLayoutMetrics` so the row is
/// strictly bounded to the 16 pt content region.
struct ViewfinderTopBar: View {
    let layout: ViewfinderLayoutMetrics
    let appState: AppState
    let isDepthModelReady: Bool
    let onOpenSettings: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            GlassCircleButton(
                label: "Settings and Depth Pro 2 model",
                value: isDepthModelReady ? "Depth Pro 2 installed" : "Depth Pro 2 not installed, fallback active",
                hint: "Opens the Depth Pro 2 model installer.",
                diameter: layout.settingsButton.width,
                showsAmberDot: !isDepthModelReady,
                action: onOpenSettings
            ) {
                Image(systemName: "gearshape")
                    .font(.system(size: layout.settingsButton.width * 0.38, weight: .semibold))
            }
            .viewfinderPlacement(layout.settingsButton)

            GlassCircleButton(
                label: "Flash",
                value: appState.flashMode.accessibilityLabel,
                hint: "Cycles flash off, auto, and on.",
                diameter: layout.flashButton.width,
                isActive: appState.flashMode.isActive,
                action: { appState.cycleFlashMode() }
            ) {
                Image(systemName: appState.flashMode.symbolName)
                    .font(.system(size: layout.flashButton.width * 0.38, weight: .semibold))
                    .contentTransition(.symbolEffect(.replace))
            }
            .viewfinderPlacement(layout.flashButton)

            if layout.histogramPill.width > 0 {
                LiveHistogramPill(
                    bins: appState.liveHistogramBins,
                    isCompact: layout.histogramPill.width < 44
                )
                .viewfinderPlacement(layout.histogramPill)
            }

            filmStockPill
                .viewfinderPlacement(layout.filmStockPill)

            aspectPill
                .viewfinderPlacement(layout.aspectPill)
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
    }

    // MARK: - Film stock pill

    private var filmStockPill: some View {
        Button {
            appState.togglePanel(.filmStockPicker)
        } label: {
            HStack(spacing: 5) {
                FilmCanisterIcon(size: min(19, max(15, layout.filmStockPill.height * 0.42)))
                Text(appState.selectedFilmStock.pillLabel)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.88))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cineGlassPill(isActive: appState.activePanel == .filmStockPicker, tone: .control)
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Film stock")
        .accessibilityValue(appState.selectedFilmStock.displayName)
        .accessibilityHint("Opens the film stock selector.")
    }

    // MARK: - Aspect / lens pill

    private var aspectPill: some View {
        Button {
            appState.cycleFrameGuide()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "aspectratio")
                    .font(.system(size: 10, weight: .bold))
                    .accessibilityHidden(true)
                Text(aspectCaption)
                    .font(layout.orientation == .landscape
                        ? .footnote.weight(.semibold)
                        : .caption.weight(.semibold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.66)
            }
            .foregroundStyle(isAspectHighlighted ? ThemeTokens.tungstenAmber : ThemeTokens.opticalWhite)
            .padding(.horizontal, 7)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cineGlassPill(isActive: isAspectHighlighted, tone: .control)
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Aspect frame guide and lens")
        .accessibilityValue(aspectAccessibilityValue)
        .accessibilityHint("Cycles native, 4 by 3, 3 by 2, 1.85 to 1, and 2.39 to 1.")
    }

    private var isAspectHighlighted: Bool {
        appState.controlState.isApertureManual || appState.selectedFrameGuide != .lensNative
    }

    private var aspectCaption: String {
        let ratio = appState.resolvedFrameGuideCaption
        if layout.orientation == .landscape {
            let lensName = appState.selectedLens?.engravingLabel ?? "No lens"
            return "\(ratio) | \(lensName)"
        }
        let lensToken: String
        if appState.controlState.isApertureManual {
            lensToken = ParameterScale.formatAperture(appState.controlState.aperture)
        } else {
            lensToken = appState.selectedLens?.dialName ?? "—"
        }
        return "\(ratio) · \(lensToken)"
    }

    private var aspectAccessibilityValue: String {
        let guide = appState.selectedFrameGuide.accessibilityName(
            lensNativeGuide: appState.selectedLens?.aspectRatioGuide ?? "3:2"
        )
        let lensName = appState.selectedLens?.engravingLabel ?? "No lens"
        let aperture = ParameterScale.formatAperture(appState.controlState.aperture)
        return "\(guide), \(lensName), \(aperture)"
    }
}
