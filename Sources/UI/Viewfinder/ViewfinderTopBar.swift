import SwiftUI

/// Top instrument deck for the Stage 9A.2 viewfinder.
///
/// * **Portrait (sleek 84 pt deck starting 8 pt below the status bar / Dynamic Island):**
///   - Row A (46 pt): Settings/Model gear (amber dot when Depth Pro 2 isn't installed), Flash
///     toggle, compact Film Stock canister pill, Aspect Ratio pill.
///   - Row B (30 pt ultra-compact matte-glass micro-pill strip): consolidated Mode + Resolution
///     picker (`FILM · 12MP` / `NORMAL · 12MP`) and a compact horizontal live-histogram sparkline.
/// * **Landscape:** the single glass row (settings, flash, format picker, histogram, film stock,
///   aspect + lens).
struct ViewfinderTopBar: View {
    let layout: ViewfinderLayoutMetrics
    let appState: AppState
    let isDepthModelReady: Bool
    let onOpenSettings: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            settingsButton
                .viewfinderPlacement(layout.settingsButton)

            flashButton
                .viewfinderPlacement(layout.flashButton)

            filmStockPill
                .viewfinderPlacement(layout.filmStockPill)

            aspectPill
                .viewfinderPlacement(layout.aspectPill)

            FormatPickerPill(
                appState: appState,
                isCompact: layout.orientation == .portrait
            )
            .viewfinderPlacement(layout.formatPickerPill)

            if layout.histogramPill.width > 0 {
                LiveHistogramPill(
                    bins: appState.liveHistogramBins,
                    isCompact: layout.histogramPill.width < 44
                )
                .viewfinderPlacement(layout.histogramPill)
            }
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
    }

    // MARK: - Row A circular controls

    private var settingsButton: some View {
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
    }

    private var flashButton: some View {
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
    }

    // MARK: - Film stock pill

    private var filmStockPill: some View {
        let style = FilmCanisterStyle.style(for: appState.selectedFilmStockProfile)
        return Button {
            appState.toggleFilmStrip()
        } label: {
            HStack(spacing: 5) {
                FilmCanisterIcon(
                    style: style,
                    size: min(20, max(16, layout.filmStockPill.height * 0.44)),
                    mode: .compact
                )
                Text(appState.selectedFilmStockPillLabel)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(ThemeTokens.tungstenAmber)
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                Spacer(minLength: 0)
                Image(systemName: appState.isFilmStripPresented ? "chevron.up" : "chevron.down")
                    .font(.system(size: 9, weight: .heavy))
                    .foregroundStyle(ThemeTokens.opticalWhite.opacity(0.88))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 9)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .cineGlassPill(isActive: appState.isFilmStripPresented, tone: .control)
            .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel("Film stock")
        .accessibilityValue(appState.selectedFilmStockDisplayName)
        .accessibilityHint("Toggles the horizontal film canister swipe strip.")
    }

    // MARK: - Aspect ratio pill

    private var aspectPill: some View {
        Button {
            appState.cycleAspectRatio()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "aspectratio")
                    .font(.system(size: 10, weight: .bold))
                    .accessibilityHidden(true)
                Text(aspectCaption)
                    .font(layout.orientation == .landscape
                        ? .footnote.weight(.semibold)
                        : .footnote.weight(.bold))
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
        .accessibilityLabel("Aspect ratio and working crop")
        .accessibilityValue(aspectAccessibilityValue)
        .accessibilityHint("Cycles native, 4 by 3, 3 by 2, 16 by 9, 1.85 to 1, 2.39 to 1, and 1 to 1.")
    }

    private var isAspectHighlighted: Bool {
        appState.selectedAspectRatio != .native
    }

    private var aspectCaption: String {
        let ratio: String = {
            if appState.selectedAspectRatio == .native {
                return appState.selectedLens?.aspectRatioGuide ?? "3:2"
            }
            return appState.selectedAspectRatio.label
        }()
        if layout.orientation == .landscape {
            let lensName = appState.selectedLens?.engravingLabel ?? "No lens"
            return "\(ratio) | \(lensName)"
        }
        return ratio
    }

    private var aspectAccessibilityValue: String {
        let option = appState.selectedAspectRatio
        let guide: String = {
            if option == .native {
                let native = appState.selectedLens?.aspectRatioGuide ?? "3:2"
                return "Lens native, \(native)"
            }
            return option.accessibilityName
        }()
        let lensName = appState.selectedLens?.engravingLabel ?? "No lens"
        let aperture = ParameterScale.formatAperture(appState.controlState.aperture)
        return "\(guide), \(lensName), \(aperture)"
    }
}
