import SwiftUI

/// Root CineGlass viewfinder (Stage 2).
///
/// Layout: full-bleed edge-to-edge live preview (with a clean Matte Obsidian Simulator fallback),
/// top/bottom scrims, frame guides + focus reticle, safe-area top HUD, and the one-handed bottom
/// thumb deck: `LensBarrelDial` → `ParameterControlStrip` → `ShutterActionBar`, with
/// `ManualScrubberPopover` floating directly above the deck.
struct CameraRootView: View {
    @State private var appState = AppState()
    @State private var isInspectorPresented = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var popoverAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.18) : .spring(duration: 0.34, bounce: 0.14)
    }

    var body: some View {
        ZStack {
            ThemeTokens.obsidian
                .ignoresSafeArea()

            viewfinderCanvas

            if appState.activePopover != nil {
                tapOutsideScrim
            }

            hudOverlay
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        }
        .animation(popoverAnimation, value: appState.activePopover)
        .preferredColorScheme(.dark)
        .task {
            await appState.start()
            HapticsEngine.shared.prepare()
        }
        .onChange(of: scenePhase) { _, newPhase in
            HapticsEngine.shared.handleScenePhase(isActive: newPhase == .active)
        }
        .sheet(isPresented: $isInspectorPresented) {
            CaptureInspectorSheet(
                summary: appState.lastCapture,
                thumbnailData: appState.lastThumbnailData
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
            .presentationBackground(ThemeTokens.obsidian)
        }
    }

    // MARK: - Full-bleed viewfinder canvas (ignores safe areas; origin = screen top-leading)

    private var viewfinderCanvas: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                previewSurface(size: proxy.size)

                ViewfinderScrims()

                FrameGuideOverlay(
                    containerSize: proxy.size,
                    selectedGuide: appState.selectedFrameGuide,
                    lensNativeGuide: appState.selectedLens?.aspectRatioGuide ?? "3:2",
                    digitalCropFactor: appState.mapping.digitalCropFactor,
                    showsRuleOfThirds: appState.showsRuleOfThirds,
                    reticle: appState.focusReticle
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
        .ignoresSafeArea()
    }

    @ViewBuilder
    private func previewSurface(size: CGSize) -> some View {
        if appState.isCameraAvailable {
            PreviewViewRepresentable(
                session: appState.camera.preview.session,
                geometry: appState.geometry,
                currentZoomFactor: appState.telemetry.zoomFactor,
                onTapToFocus: { devicePoint in
                    appState.focus(at: devicePoint)
                },
                onPinchFocalLength: { focalLength in
                    appState.setManualFocalLength(focalLength)
                },
                onTapToFocusAtPoint: { devicePoint, viewPoint in
                    appState.focus(at: devicePoint, viewPoint: viewPoint)
                }
            )
            .frame(width: size.width, height: size.height)
        } else if appState.isCameraStarting {
            ViewfinderWarmupView()
                .frame(width: size.width, height: size.height)
        } else if let cameraError = appState.cameraError, cameraError != .cameraUnavailable {
            CameraUnavailableView(error: cameraError)
                .frame(width: size.width, height: size.height)
        } else {
            SimulatorViewfinderView(appState: appState, size: size)
        }
    }

    /// Tap-outside dismissal layer for the scrubber popover. Sits above the preview and below the
    /// HUD, so pills, lens dial, shutter, and popover controls stay interactive while any tap on
    /// the open viewfinder closes the popover.
    private var tapOutsideScrim: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                appState.dismissPopover()
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }

    // MARK: - Safe-area HUD

    private var hudOverlay: some View {
        VStack(spacing: 0) {
            TopStatusBarView(appState: appState)
                .padding(.horizontal, ThemeTokens.Spacing.lg)
                .padding(.top, 2)

            ZStack(alignment: .bottom) {
                Color.clear
                    .allowsHitTesting(false)

                if let popover = appState.activePopover {
                    ManualScrubberPopover(appState: appState, parameter: popover)
                        .padding(.horizontal, ThemeTokens.Spacing.md)
                        .padding(.bottom, ThemeTokens.Spacing.sm)
                        .transition(popoverTransition)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .overlay(alignment: .top) {
                toastStack
            }

            bottomDeck
        }
    }

    private var bottomDeck: some View {
        VStack(spacing: ThemeTokens.Spacing.sm) {
            LensBarrelDial(appState: appState)
                .padding(.horizontal, ThemeTokens.Spacing.lg)

            ParameterControlStrip(appState: appState)

            ShutterActionBar(appState: appState) {
                isInspectorPresented = true
            }
            .padding(.horizontal, ThemeTokens.Spacing.lg)
        }
        .padding(.top, 6)
        .padding(.bottom, 4)
    }

    // MARK: - Transitions

    private var popoverTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.96, anchor: .bottom))
                .combined(with: .offset(y: 10)),
            removal: .opacity
                .combined(with: .scale(scale: 0.98, anchor: .bottom))
                .combined(with: .offset(y: 6))
        )
    }

    /// Floating toast slot at the top of the open preview area (auto-zoom confirmation + notices).
    private var toastStack: some View {
        VStack(spacing: ThemeTokens.Spacing.sm) {
            if let notice = appState.statusNoticeMessage {
                StatusNoticeToastView(message: notice)
                    .transition(toastTransition)
            }
            if let toast = appState.autoZoomToast {
                AutoZoomToastView(toast: toast)
                    .transition(toastTransition)
            }
        }
        .padding(.top, ThemeTokens.Spacing.sm)
        .padding(.horizontal, ThemeTokens.Spacing.lg)
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.2) : Animation.spring(duration: 0.32, bounce: 0.16),
            value: appState.autoZoomToast?.token
        )
        .animation(
            reduceMotion ? Animation.easeOut(duration: 0.2) : Animation.spring(duration: 0.32, bounce: 0.10),
            value: appState.statusNoticeMessage
        )
        .allowsHitTesting(false)
    }

    private var toastTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .opacity
            .combined(with: .scale(scale: 0.94, anchor: .top))
            .combined(with: .offset(y: -6))
    }
}
