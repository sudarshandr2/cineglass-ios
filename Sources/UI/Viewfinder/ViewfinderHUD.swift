import SwiftUI

/// Complete Stage 8 floating refractive-glass HUD, shared by Portrait and Landscape layouts.
///
/// Every control is placed from `ViewfinderLayoutMetrics` rects in full-screen coordinates, so
/// the HUD is structurally incapable of pushing a control past the 16 pt side padding. Portrait:
/// top bar + 3-row bottom thumb deck. Landscape: top bar + right vertical rail + bottom bar.
/// Floating panels appear inside the bounded `panelRegion` (above the deck in Portrait, bottom-
/// leading in Landscape); toasts float just below the top bar, clear of the Dynamic Island.
struct ViewfinderHUD: View {
    let layout: ViewfinderLayoutMetrics
    let appState: AppState
    let isDepthModelReady: Bool
    let onOpenSettings: () -> Void
    let onOpenDarkroom: () -> Void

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
                PortraitBottomDeck(layout: layout, appState: appState, onOpenDarkroom: onOpenDarkroom)
            } else {
                LandscapeRightRail(layout: layout, appState: appState)
                LandscapeBottomBar(layout: layout, appState: appState, onOpenDarkroom: onOpenDarkroom)
            }

            toastStack
            panelHost

            if showsCaptureBar {
                Stage9ACaptureBar(
                    appState: appState,
                    width: captureBarWidth
                )
                .offset(x: layout.contentRect.minX, y: layout.toastTopY)
            }
        }
        .frame(width: layout.screenSize.width, height: layout.screenSize.height, alignment: .topLeading)
    }

    // MARK: - Temporary Stage 9A capture bar (mode · resolution · physical lens)

    /// The temporary bar is hidden while a floating glass panel is open (the panel owns the region).
    private var showsCaptureBar: Bool {
        appState.activePanel == nil
    }

    private var captureBarWidth: CGFloat {
        if layout.orientation == .landscape {
            return min(layout.contentRect.width, 420)
        }
        return layout.contentRect.width
    }

    // MARK: - Floating auto-zoom / notice toasts

    private var toastStack: some View {
        VStack(spacing: ThemeTokens.Spacing.sm) {
            if let notice = appState.statusNoticeMessage {
                StatusNoticeToastView(message: notice)
                    .transition(toastTransition)
            }
            if let toast = appState.autoZoomToast, appState.activePanel == nil {
                AutoZoomToastView(toast: toast)
                    .transition(toastTransition)
            }
        }
        .frame(width: layout.contentRect.width)
        .fixedSize(horizontal: false, vertical: true)
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.2) : Animation.spring(duration: 0.32, bounce: 0.10),
            value: appState.autoZoomToast?.token
        )
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.2) : Animation.spring(duration: 0.32, bounce: 0.06),
            value: appState.statusNoticeMessage
        )
        .allowsHitTesting(false)
        // When the temporary Stage 9A capture bar is visible, toasts stack just below it.
        .offset(x: layout.contentRect.minX, y: layout.toastTopY + (showsCaptureBar ? 50 : 0))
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
