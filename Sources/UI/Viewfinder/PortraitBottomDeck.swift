import SwiftUI

/// Portrait bottom thumb-zone instrument deck: three crisp rows above the home indicator with
/// at least 12 pt breathing room, strictly bounded by `ViewfinderLayoutMetrics`:
///
/// 1. Scrollable physical hardware focal-stop strip (`13 · 24 · 28 · 35 · 48 · 100 · 200`)
///    with the glowing amber active ring + compact Cinema Glass pill (`Q 28` / `HC 80`).
/// 2. `RAW` badge · unified `ISO | S | EV | WB` telemetry capsule · `AF`/`MF` bracket button.
/// 3. Last-capture thumbnail · Optics drawer · 72 pt crimson cinema shutter · Grid/Reset ·
///    golden Film Reel.
struct PortraitBottomDeck: View {
    let layout: ViewfinderLayoutMetrics
    let appState: AppState
    let onOpenDarkroom: () -> Void
    let onOpenFilmStudio: () -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            HardwareFocalStopsStrip(appState: appState, height: layout.focalCapsule.height)
                .viewfinderPlacement(layout.focalCapsule)

            CinemaGlassPill(appState: appState)
                .viewfinderPlacement(layout.cinemaGlassPill)

            RAWBadgePill(
                isRAWEnabled: appState.isRAWEnabled,
                isRAWAvailable: appState.telemetry.rawAvailable,
                onTap: { appState.toggleRAW() }
            )
            .viewfinderPlacement(layout.rawBadge)

            TelemetryCapsule(appState: appState)
                .viewfinderPlacement(layout.telemetryCapsule)

            FocusModeButton(isManual: appState.controlState.focusMode == .manual) {
                appState.toggleFocusMode()
            }
            .viewfinderPlacement(layout.focusModeButton)

            CaptureThumbnailButton(
                thumbnailData: appState.lastThumbnailData,
                thumbnailToken: appState.lastCapture?.timestamp,
                summaryText: appState.lastCapture?.summaryText,
                pendingCount: appState.captureQueuePendingCount,
                progress: appState.captureQueueProgress,
                diameter: layout.thumbnailButton.width,
                action: onOpenDarkroom
            )
            .viewfinderPlacement(layout.thumbnailButton)

            opticsButton
                .viewfinderPlacement(layout.opticsButton)

            CinemaShutterButton(
                isCapturing: appState.isCapturing,
                onPressDown: { appState.shutterPressFeedback() },
                action: { appState.capture() }
            )
            .viewfinderPlacement(layout.shutterButton)

            gridResetButton
                .viewfinderPlacement(layout.gridButton)

            filmReelButton
                .viewfinderPlacement(layout.reelButton)
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
    }

    // MARK: - Controls

    private var opticsButton: some View {
        let aperture = ParameterScale.formatAperture(appState.controlState.aperture)
        let focal = ParameterScale.formatFocal(appState.controlState.targetFocalLength35mm)
        let isActive = appState.activePanel == .optics
            || appState.controlState.isApertureManual
            || appState.controlState.isFocalLengthManual
        return GlassCircleButton(
            label: "Optics quick controls",
            value: "\(aperture), \(focal), \(appState.pipelineMode.displayName)",
            hint: "Opens aperture, focal length, and pipeline mode.",
            diameter: layout.opticsButton.width,
            isActive: isActive,
            action: { appState.togglePanel(.optics) }
        ) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: layout.opticsButton.width * 0.36, weight: .semibold))
        }
    }

    private var gridResetButton: some View {
        GlassCircleButton(
            label: gridResetLabel,
            value: gridResetValue,
            hint: gridResetHint,
            diameter: layout.gridButton.width,
            isActive: appState.hasManualOverrides || appState.showsRuleOfThirds,
            action: handleGridReset
        ) {
            Image(systemName: gridResetSymbol)
                .font(.system(size: layout.gridButton.width * 0.35, weight: .semibold))
                .contentTransition(.symbolEffect(.replace))
        }
    }

    private var filmReelButton: some View {
        return GlassCircleButton(
            label: "Film Studio",
            value: "\(appState.selectedFilmStockDisplayName)\(appState.filmLab.isCustomized ? ", custom timing" : "")",
            hint: "Opens the full-screen Film Studio film catalog and film lab.",
            diameter: layout.reelButton.width,
            isActive: appState.filmLab.isCustomized,
            action: onOpenFilmStudio
        ) {
            FilmReelIcon(size: layout.reelButton.width * 0.56)
        }
    }

    // MARK: - Grid / Reset state

    private var gridResetSymbol: String {
        if appState.hasManualOverrides { return "arrow.counterclockwise" }
        return appState.showsRuleOfThirds ? "square.grid.3x3.fill" : "square.grid.3x3"
    }

    private var gridResetLabel: String {
        if appState.hasManualOverrides { return "Reset all manual overrides" }
        return appState.showsRuleOfThirds ? "Hide rule of thirds grid" : "Show rule of thirds grid"
    }

    private var gridResetValue: String {
        if appState.hasManualOverrides { return "Manual overrides active" }
        return appState.showsRuleOfThirds ? "Grid on" : "Grid off"
    }

    private var gridResetHint: String {
        appState.hasManualOverrides
            ? "Resets focal length, aperture, exposure, white balance, focus, and EV to Auto."
            : "Toggles the rule of thirds grid."
    }

    private func handleGridReset() {
        if appState.hasManualOverrides {
            appState.resetAllToAuto()
        } else {
            appState.toggleRuleOfThirds()
        }
    }
}
