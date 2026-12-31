import SwiftUI

/// Complete Rams viewfinder HUD, shared by Portrait and Landscape layouts.
///
/// Every control is placed from `ViewfinderLayoutMetrics` rects in full-screen coordinates so
/// nothing overflows the strict 16 pt side margins or collides with the status bar / Dynamic
/// Island. Portrait: single 44 pt top instrument bar, untouchable optical frame (rendered by
/// `CameraRootView`), two-row lower camera deck, and at most one open drawer/popover/manual tray.
/// Landscape: the same top instrument bar, a right thumb rail (LENS/FILM tiles + shutter dock),
/// and the same single-drawer discipline.
///
/// Tap-to-focus passes through every non-interactive overlay (`FrameGuideOverlay`, toasts, the
/// developer telemetry tag); only the manual tray and the active drawer/popover accept touches.
/// `CameraRootView` inserts the tap-outside scrim below this HUD only while a drawer is open.
struct ViewfinderHUD: View {
    let layout: ViewfinderLayoutMetrics
    let appState: AppState
    let installer: ModelInstallerModel
    let onOpenSettings: () -> Void
    let onOpenGallery: () -> Void
    let onOpenFilmStudio: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isDrawerPresented: Bool {
        appState.activePanel != nil || appState.isFilmStripPresented
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            ViewfinderTopBar(
                layout: layout,
                appState: appState,
                isDepthModelReady: installer.isReady,
                onOpenSettings: onOpenSettings
            )

            if layout.orientation == .portrait {
                PortraitBottomDeck(
                    layout: layout,
                    appState: appState,
                    installer: installer,
                    onOpenGallery: onOpenGallery,
                    onOpenSettings: onOpenSettings
                )
            } else {
                LandscapeRightRail(
                    layout: layout,
                    appState: appState,
                    installer: installer,
                    onOpenGallery: onOpenGallery,
                    onOpenSettings: onOpenSettings
                )
            }

            manualOverlay
            filmDrawer
            toastStack
            panelHost
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
    }

    // MARK: - Expandable manual exposure tray (hidden by default in A)

    @ViewBuilder
    private var manualOverlay: some View {
        let rect = layout.manualOverlayRect
        let isVisible = appState.isManualModeEnabled && !isDrawerPresented && rect.height > 80
        ZStack(alignment: .topLeading) {
            if isVisible {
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
        .allowsHitTesting(isVisible)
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

    // MARK: - Bottom Film Strip drawer

    @ViewBuilder
    private var filmDrawer: some View {
        let rect = layout.filmDrawerRect
        let isVisible = appState.isFilmStripPresented && rect.height > 40
        ZStack(alignment: .topLeading) {
            if isVisible {
                FilmDrawer(appState: appState, onOpenFilmStudio: onOpenFilmStudio)
                    .frame(width: rect.width, height: rect.height)
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .offset(y: 12))
                    )
            }
        }
        .frame(width: rect.width, height: rect.height, alignment: .topLeading)
        .offset(x: rect.minX, y: rect.minY)
        .allowsHitTesting(isVisible)
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.16) : Animation.spring(duration: 0.30, bounce: 0.10),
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

    // MARK: - Single active drawer / popover

    @ViewBuilder
    private var panelHost: some View {
        ZStack(alignment: .topLeading) {
            if let panel = appState.activePanel {
                ViewfinderPanelHost(panel: panel, appState: appState, layout: layout)
                    .transition(panelTransition(for: panel))
            }
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
        .allowsHitTesting(appState.activePanel != nil)
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.16) : Animation.spring(duration: 0.30, bounce: 0.10),
            value: appState.activePanel
        )
    }

    private func panelTransition(for panel: ViewfinderPanel) -> AnyTransition {
        if reduceMotion {
            return .opacity
        }
        switch panel {
        case .format:
            return .opacity.combined(with: .offset(y: -6))
        default:
            return .opacity.combined(with: .offset(y: 12))
        }
    }
}
