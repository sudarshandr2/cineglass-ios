import SwiftUI

/// Complete Stage 9A.1 floating refractive-glass HUD, shared by Portrait and Landscape layouts.
///
/// Every control is placed from `ViewfinderLayoutMetrics` rects in full-screen coordinates so
/// nothing can overflow the strict 16 pt side padding or collide with the status bar / Dynamic
/// Island. Portrait: two-row top deck (Settings · Flash · Film Stock · Aspect / Mode · Resolution
/// · Histogram), a bordered optical viewfinder window (rendered by `CameraRootView`), and the
/// three-row bottom instrument deck. Landscape: single top row + right vertical rail + bottom bar.
///
/// Portrait auto-zoom toast is rendered inside the clipped viewfinder window by `CameraRootView`;
/// this HUD keeps the transient status-notice toast (floating 16 pt inside the top-centre of the
/// viewfinder window, never straddling its border or the corner brackets, with a tappable Retry
/// Camera action when the camera is unavailable) and all floating glass panels bounded to
/// `panelRegion`, which strictly respects leading/trailing safe-area insets (Dynamic Island clear).
struct ViewfinderHUD: View {
    let layout: ViewfinderLayoutMetrics
    let appState: AppState
    let isDepthModelReady: Bool
    let onOpenSettings: () -> Void
    let onOpenGallery: () -> Void
    let onOpenFilmStudio: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack(alignment: .topLeading) {
            ViewfinderTopBar(
                layout: layout,
                appState: appState,
                isDepthModelReady: isDepthModelReady,
                onOpenSettings: onOpenSettings
            )

            if layout.orientation == .portrait {
                PortraitBottomDeck(
                    layout: layout,
                    appState: appState,
                    onOpenGallery: onOpenGallery,
                    onOpenFilmStudio: onOpenFilmStudio
                )
            } else {
                LandscapeRightRail(
                    layout: layout,
                    appState: appState,
                    onOpenFilmStudio: onOpenFilmStudio
                )
                LandscapeBottomBar(
                    layout: layout,
                    appState: appState,
                    onOpenGallery: onOpenGallery
                )
            }

            manualOverlay
            filmStripOverlay
            toastStack
            panelHost
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
    }

    // MARK: - Floating A/M manual exposure & focus overlay (Slice 9D)

    @ViewBuilder
    private var manualOverlay: some View {
        let rect = layout.manualOverlayRect
        ZStack(alignment: .topLeading) {
            if appState.isManualModeEnabled,
               appState.activePanel == nil,
               !appState.isFilmStripPresented,
               rect.height > 80 {
                ManualExposureOverlay(appState: appState)
                    .frame(width: rect.width, height: rect.height)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .offset(y: 10))
                    )
            }
        }
        .frame(width: rect.width, height: rect.height, alignment: .topLeading)
        .offset(x: rect.minX, y: rect.minY)
        // Never intercept taps on the live preview when the overlay is hidden.
        .allowsHitTesting(appState.isManualModeEnabled && appState.activePanel == nil && !appState.isFilmStripPresented)
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.16) : Animation.spring(duration: 0.28, bounce: 0.10),
            value: appState.isManualModeEnabled
        )
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.16) : Animation.spring(duration: 0.28, bounce: 0.10),
            value: appState.activePanel
        )
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.16) : Animation.spring(duration: 0.28, bounce: 0.10),
            value: appState.isFilmStripPresented
        )
    }

    // MARK: - Compact horizontal film canister swipe strip

    @ViewBuilder
    private var filmStripOverlay: some View {
        let rect = layout.filmStripRect
        ZStack(alignment: .topLeading) {
            if appState.isFilmStripPresented, rect.height > 40 {
                FilmStockStripView(appState: appState)
                    .frame(width: rect.width, height: rect.height)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .offset(y: -8))
                    )
            }
        }
        .frame(width: rect.width, height: rect.height, alignment: .topLeading)
        .offset(x: rect.minX, y: rect.minY)
        .allowsHitTesting(appState.isFilmStripPresented)
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.16) : Animation.spring(duration: 0.28, bounce: 0.10),
            value: appState.isFilmStripPresented
        )
    }

    // MARK: - Floating status notice / landscape auto-zoom toast

    private var toastStack: some View {
        let notice = appState.statusNoticeMessage
        let canRetry = notice != nil && !appState.isCameraAvailable
        let retryAction: (() -> Void)? = canRetry ? { appState.retryCamera() } : nil
        let origin = layout.toastRect
        return VStack(spacing: ThemeTokens.Spacing.sm) {
            if let depthNotice = appState.liveDepth.hardwareNotice {
                StatusNoticeToastView(message: depthNotice)
                    .transition(toastTransition)
            }
            if appState.liveDepth.showsTelemetryPill, appState.liveDepth.mode != .off {
                LiveDepthTelemetryPill(text: appState.liveDepth.telemetry.pillText)
                    .transition(.opacity)
            }
            if let notice {
                StatusNoticeToastView(message: notice, onRetry: retryAction)
                    .transition(toastTransition)
            }
            // Portrait renders the auto-zoom toast inside the clipped optical viewfinder window.
            if layout.orientation == .landscape,
               let toast = appState.autoZoomToast,
               appState.activePanel == nil {
                AutoZoomToastView(toast: toast)
                    .transition(toastTransition)
            }
        }
        .frame(width: origin.width)
        .fixedSize(horizontal: false, vertical: true)
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.2) : Animation.spring(duration: 0.32, bounce: 0.10),
            value: appState.autoZoomToast?.token
        )
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.2) : Animation.spring(duration: 0.32, bounce: 0.06),
            value: appState.statusNoticeMessage
        )
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.16) : Animation.easeOut(duration: 0.20),
            value: appState.liveDepth.hardwareNotice
        )
        // Only interactive when the Retry Camera button is actually present; plain notices stay
        // tap-through so they never block the viewfinder underneath.
        .allowsHitTesting(canRetry)
        .offset(x: origin.minX, y: origin.minY)
    }

    private var toastTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .opacity
            .combined(with: .scale(scale: 0.94, anchor: .top))
            .combined(with: .offset(y: -6))
    }

    // MARK: - Floating glass panels

    @ViewBuilder
    private var panelHost: some View {
        let region = layout.panelRegion
        ZStack(alignment: .bottomLeading) {
            if let panel = appState.activePanel {
                ViewfinderPanelHost(panel: panel, appState: appState, maxHeight: region.height)
                    .transition(panelTransition)
            }
        }
        .frame(width: region.width, height: region.height, alignment: .bottomLeading)
        .offset(x: region.minX, y: region.minY)
        .allowsHitTesting(appState.activePanel != nil)
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.18) : Animation.spring(duration: 0.30, bounce: 0.12),
            value: appState.activePanel
        )
    }

    private var panelTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.95, anchor: .bottomLeading))
                .combined(with: .offset(y: 8)),
            removal: .opacity
                .combined(with: .scale(scale: 0.98, anchor: .bottomLeading))
        )
    }
}
