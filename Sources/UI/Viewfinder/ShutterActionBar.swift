import SwiftUI

/// Bottom action bar: last-capture thumbnail (opens the Stage 7 Darkroom editor on the persisted
/// capture session), centered mechanical shutter button with capture progress ring, and quick
/// Reset-All / Grid + Film Stock controls.
struct ShutterActionBar: View {
    let appState: AppState
    let onOpenDarkroom: () -> Void

    var body: some View {
        ZStack {
            HStack(alignment: .center, spacing: ThemeTokens.Spacing.sm) {
                CaptureThumbnailButton(
                    thumbnailData: appState.lastThumbnailData,
                    thumbnailToken: appState.lastCapture?.timestamp,
                    summaryText: appState.lastCapture?.summaryText,
                    action: onOpenDarkroom
                )

                Spacer(minLength: ThemeTokens.Spacing.md)

                HStack(spacing: ThemeTokens.Spacing.sm) {
                    QuickActionButton(
                        systemImage: quickActionSymbol,
                        label: quickActionLabel,
                        isHighlighted: quickActionHighlighted,
                        action: handleQuickAction
                    )
                    FilmStockQuickButton(
                        stock: appState.selectedFilmStock,
                        onCycle: { appState.cycleFilmStock() }
                    )
                }
            }

            ShutterButton(
                isCapturing: appState.isCapturing,
                onPressDown: { appState.shutterPressFeedback() },
                action: handleCapture
            )
        }
        .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.shutterTouchSize)
    }

    private var quickActionSymbol: String {
        appState.hasManualOverrides ? "arrow.uturn.backward" : "square.grid.3x3"
    }

    private var quickActionLabel: String {
        if appState.hasManualOverrides {
            return "Reset all manual controls to auto"
        }
        return appState.showsRuleOfThirds ? "Hide rule of thirds grid" : "Show rule of thirds grid"
    }

    private var quickActionHighlighted: Bool {
        appState.hasManualOverrides || appState.showsRuleOfThirds
    }

    private func handleQuickAction() {
        if appState.hasManualOverrides {
            appState.resetAllToAuto()
        } else {
            appState.toggleRuleOfThirds()
        }
    }

    private func handleCapture() {
        appState.capture()
    }
}
