import Combine
import SwiftUI
import UIKit

/// Root CineGlass viewfinder — Rams industrial design system ("Less, but better").
///
/// * **Portrait:** three calm zones on the matte anodized chassis (`#0A0A0B`). The root
///   `GeometryReader` ignores the safe area so `proxy.size` is the full physical screen and
///   `safeArea.top / bottom` are applied exactly ONCE by `ViewfinderLayoutMetrics` (no double
///   top dead space). Zone 1 is a single 44 pt top instrument bar (8 pt below the Dynamic
///   Island, 16 pt side margins); Zone 2 is the untouchable optical viewfinder frame on
///   `opticalCanvas` (12 pt matte recess, zero border stroke, razor-thin corner ticks only for
///   non-native crops, transient toast slot 16 pt inside its top edge); Zone 3 is the two-row
///   lower camera deck (LENS/FILM instrument strip + shutter dock) above the home indicator.
/// * **Landscape:** the same single 44 pt top instrument bar, a 160 pt right thumb rail (LENS /
///   FILM tiles + shutter dock), and a dead-center optical frame clear of the rail; drawers stay
///   inside the leading/trailing safe-area content region.
/// * **Developer HUD:** engineering telemetry is hidden by default; when `DeveloperHUDSetting`
///   is enabled a compact monospace tag sits in the optical frame's top-trailing corner.
/// * **Camera startup:** while `isCameraStarting` the warmup view shows; on physical iPhones a
///   failed / stopped session always shows `CameraUnavailableView` with the real error and a
///   tappable **Retry Camera** button (the Simulator placeholder is compiled only for the
///   Simulator SDK).
/// * **Stability hooks:** background stops the capture session and unloads Depth Pro 2 from RAM;
///   foreground performs a guarded restart; memory warnings unload the resident model immediately.
struct CameraRootView: View {
    @State private var appState = AppState()
    @State private var installer = ModelInstallerModel.shared
    @State private var permissionGate = CameraPermissionGate()
    @State private var hasStartedCamera = false
    /// Unified Gallery (Grid + integrated Photo Mode) is the only full-screen cover — the
    /// separate Darkroom modal presentation hop is retired.
    @State private var showsGallery = false
    @State private var isFilmStudioPresented = false
    @State private var showsModelInstaller = false
    @State private var developerHUDEnabled = DeveloperHUDSetting.isEnabled()
    @State private var fallbackSafeInsets = ViewfinderSafeInsets.zero
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if permissionGate.isReady {
                viewfinderRoot
            } else {
                PermissionGateView(
                    gate: permissionGate,
                    onRetry: {
                        Task {
                            await permissionGate.refreshAfterSettings()
                            if permissionGate.isReady {
                                await startCameraIfNeeded()
                            }
                        }
                    }
                )
            }
        }
        .background(ThemeTokens.chassis.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task {
            // Stage 9C: Camera first, then Photos Read/Write, before the live viewfinder starts.
            await permissionGate.prepareOnLaunch()
            if permissionGate.isReady {
                await startCameraIfNeeded()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            HapticsEngine.shared.handleScenePhase(isActive: newPhase == .active)
            if newPhase == .background {
                appState.enterBackground()
            } else if newPhase == .active {
                Task {
                    if !permissionGate.isReady {
                        await permissionGate.refreshAfterSettings()
                    }
                    if permissionGate.isReady {
                        await startCameraIfNeeded()
                    }
                    appState.enterForeground()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            appState.handleMemoryWarning()
        }
        .fullScreenCover(isPresented: $showsGallery) {
            CineGlassGalleryView(
                sessionStore: appState.sessionStore,
                onClose: {
                    showsGallery = false
                }
            )
        }
        .onChange(of: showsGallery) { _, isPresented in
            // Single-source camera pause gate: Grid ↔ Photo Mode transitions stay inside the
            // Gallery cover, so the camera + Live Depth pause once on open and resume only when
            // the Gallery itself closes.
            if isPresented {
                appState.suspendCameraForGallery()
            } else {
                appState.resumeCameraFromGallery()
            }
        }
        .fullScreenCover(isPresented: $isFilmStudioPresented) {
            FilmStudioSheet(appState: appState)
        }
        .sheet(isPresented: $showsModelInstaller) {
            ModelDownloadSheet(installer: installer)
        }
        .onChange(of: showsModelInstaller) { _, isPresented in
            if isPresented {
                // Pause the live AVCaptureSession + Live Depth behind Settings (battery, heat, RAM).
                appState.suspendCameraForSettings()
            } else {
                // Refresh the Developer HUD + persisted assist / film-engine values after Settings
                // closes, then resume the camera only if active and no other cover is presented.
                developerHUDEnabled = DeveloperHUDSetting.isEnabled()
                appState.reloadPersistedSettings()
                appState.resumeCameraFromSettings()
            }
        }
        .onChange(of: appState.liveDepth.mode) { _, newMode in
            // Remember the user's last active Live Depth engine for the quick toggle.
            if newMode != .off {
                LiveDepthQuickPreference.save(newMode)
            }
        }
    }

    /// Starts the camera once the upfront permission gate has resolved.
    private func startCameraIfNeeded() async {
        guard !hasStartedCamera else { return }
        hasStartedCamera = true
        await appState.start()
        HapticsEngine.shared.prepare()
        await installer.start()
    }

    private var viewfinderRoot: some View {
        GeometryReader { proxy in
            let insets = Self.resolvedSafeInsets(proxy: proxy, fallback: fallbackSafeInsets)
            let layout = ViewfinderLayoutMetrics(
                screenSize: proxy.size,
                safeArea: insets,
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
                viewfinderAspectRatio: appState.resolvedViewfinderAspectRatio
            )
            ZStack(alignment: .topLeading) {
                // Only the matte chassis canvas ignores the safe area.
                ThemeTokens.chassis
                    .ignoresSafeArea()

                viewfinderCanvas(layout: layout, size: proxy.size)

                if appState.activePanel != nil || appState.isFilmStripPresented {
                    tapOutsideScrim
                }

                ViewfinderHUD(
                    layout: layout,
                    appState: appState,
                    installer: installer,
                    onOpenSettings: {
                        appState.dismissPanel()
                        appState.dismissFilmStrip()
                        showsModelInstaller = true
                    },
                    onOpenGallery: {
                        appState.dismissPanel()
                        appState.dismissFilmStrip()
                        showsGallery = true
                    },
                    onOpenFilmStudio: {
                        appState.dismissPanel()
                        appState.dismissFilmStrip()
                        isFilmStudioPresented = true
                    }
                )
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
            .onAppear {
                refreshWindowSafeInsets()
                syncOrientation(for: proxy.size)
            }
            // Lightweight safe-area refresh on size change only. Rotation itself is handled by
            // `PreviewLayerView.layoutSubviews()` (main thread, connection-only) — never by
            // reconfiguring the capture session.
            .onChange(of: proxy.size) { _, _ in
                refreshWindowSafeInsets()
            }
        }
        // Full-screen geometry: the Matte Obsidian canvas + layout metrics both receive the
        // physical screen size and apply the window safe-area insets exactly once.
        .ignoresSafeArea()
    }

    // MARK: - Viewfinder canvas

    @ViewBuilder
    private func viewfinderCanvas(layout: ViewfinderLayoutMetrics, size: CGSize) -> some View {
        if layout.orientation == .portrait {
            portraitViewfinder(layout: layout)
        } else {
            landscapeViewfinder(layout: layout, size: size)
        }
    }

    /// Zone 2: untouchable optical viewfinder frame on `opticalCanvas` — 12 pt matte recess into
    /// the chassis, zero border stroke. Razor-thin corner ticks appear only for non-native crops.
    private func portraitViewfinder(layout: ViewfinderLayoutMetrics) -> some View {
        let frame = layout.viewfinderRect
        let cornerRadius = ViewfinderLayoutMetrics.viewfinderCornerRadius
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            previewSurface(size: frame.size)

            FrameGuideOverlay(
                containerSize: frame.size,
                selectedGuide: appState.selectedFrameGuide,
                lensNativeGuide: appState.activeLensNativeGuide,
                digitalCropFactor: appState.mapping.digitalCropFactor,
                showsRuleOfThirds: appState.showsRuleOfThirds,
                reticle: appState.focusReticle,
                isNonNativeAspect: appState.selectedAspectRatio != .native
            )

            if appState.assistSettings.levelEnabled {
                HorizonLevelOverlayHost(monitor: appState.horizonLevel)
                    .frame(width: frame.width, height: frame.height)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // Transient auto-zoom confirmation sits 16 pt INSIDE the top-centre of the clipped
            // viewfinder window. Status notices take priority in the same slot.
            if appState.activePanel == nil,
               appState.statusNoticeMessage == nil,
               let toast = appState.autoZoomToast {
                AutoZoomToastView(toast: toast)
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .frame(width: frame.width, alignment: .top)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if developerHUDEnabled {
                DeveloperTelemetryTag(text: appState.liveDepth.telemetry.pillText)
                    .padding(ThemeTokens.Spacing.sm)
                    .frame(width: frame.width, height: frame.height, alignment: .topTrailing)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .background(ThemeTokens.opticalCanvas)
        .clipShape(shape)
        .contentShape(shape)
        .position(x: frame.midX, y: frame.midY)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Optical viewfinder window")
    }

    /// Landscape mirrors Portrait's clean presentation: the live viewfinder renders inside a
    /// dead-center rounded-rectangle frame container matching the active aspect ratio, recessed
    /// into the matte chassis with zero border stroke.
    private func landscapeViewfinder(layout: ViewfinderLayoutMetrics, size: CGSize) -> some View {
        let frame = Self.landscapeViewfinderFrame(layout: layout, screenSize: size)
        let cornerRadius = ViewfinderLayoutMetrics.viewfinderCornerRadius
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return ZStack(alignment: .topLeading) {
            previewSurface(size: frame.size)

            FrameGuideOverlay(
                containerSize: frame.size,
                selectedGuide: appState.selectedFrameGuide,
                lensNativeGuide: appState.activeLensNativeGuide,
                digitalCropFactor: appState.mapping.digitalCropFactor,
                showsRuleOfThirds: appState.showsRuleOfThirds,
                reticle: appState.focusReticle,
                isNonNativeAspect: appState.selectedAspectRatio != .native,
                frameRectOverride: CGRect(origin: .zero, size: frame.size)
            )

            if appState.assistSettings.levelEnabled {
                HorizonLevelOverlayHost(monitor: appState.horizonLevel)
                    .frame(width: frame.width, height: frame.height)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if developerHUDEnabled {
                DeveloperTelemetryTag(text: appState.liveDepth.telemetry.pillText)
                    .padding(ThemeTokens.Spacing.sm)
                    .frame(width: frame.width, height: frame.height, alignment: .topTrailing)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .background(ThemeTokens.opticalCanvas)
        .clipShape(shape)
        .contentShape(shape)
        .position(x: frame.midX, y: frame.midY)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Optical viewfinder window")
    }

    /// Dead-center Landscape frame rectangle: the largest active-aspect-ratio rect inside the
    /// safe-area content region between the top bar and bottom safe inset, clear of the right
    /// thumb rail (Dynamic Island / safe-area insets respected on both sides).
    static func landscapeViewfinderFrame(layout: ViewfinderLayoutMetrics, screenSize: CGSize) -> CGRect {
        let region = layout.landscapeViewfinderRegion
        guard region.width > 1, region.height > 1 else {
            return CGRect(origin: .zero, size: screenSize)
        }
        let frame = ViewfinderLayoutMetrics.fittedLandscapeFrame(in: region, aspectRatio: layout.viewfinderAspectRatio)
        return frame.width > 0 && frame.height > 0 ? frame : CGRect(origin: .zero, size: screenSize)
    }

    @ViewBuilder
    private func previewSurface(size: CGSize) -> some View {
        if appState.isCameraAvailable {
            // Stage 9B: 60 fps frame-driven Metal live viewfinder (single video-data output).
            if LiveMetalViewfinderView.isSupported {
                LiveMetalViewfinderView(
                    broker: appState.camera.frameBroker,
                    configuration: appState.livePreviewConfiguration,
                    rotationSteps: appState.livePreviewRotationSteps,
                    currentFocalLength35mm: appState.controlState.targetFocalLength35mm,
                    onTapToFocusAtPoint: { mapping, viewPoint, liveDepthMeters in
                        appState.focus(at: mapping, viewPoint: viewPoint, sampledLiveDepthMeters: liveDepthMeters)
                    },
                    onPinchFocalLength: { focalLength in
                        appState.setManualFocalLength(focalLength)
                    },
                    onRotationAngleResolved: { angle in
                        appState.previewResolvedRotationAngle(angle)
                    },
                    previewSessionGeneration: appState.previewSessionGeneration,
                    onFirstFramePresented: {
                        appState.notifyFirstViewfinderFramePresented()
                    },
                    liveDepth: appState.liveDepth
                )
                .frame(width: size.width, height: size.height)
            } else {
                PreviewViewRepresentable(
                    session: appState.camera.preview.session,
                    geometry: appState.geometry,
                    currentZoomFactor: appState.telemetry.zoomFactor,
                    videoRotationAngle: appState.videoRotationAngle,
                    onTapToFocus: { devicePoint in
                        appState.focus(at: devicePoint)
                    },
                    onPinchFocalLength: { focalLength in
                        appState.setManualFocalLength(focalLength)
                    },
                    onTapToFocusAtPoint: { devicePoint, viewPoint in
                        appState.focus(at: devicePoint, viewPoint: viewPoint)
                    },
                    onVideoRotationAngleChanged: { angle in
                        appState.previewResolvedRotationAngle(angle)
                    }
                )
                .frame(width: size.width, height: size.height)
            }
        } else if appState.isCameraStarting {
            ViewfinderWarmupView()
                .frame(width: size.width, height: size.height)
        } else {
            cameraUnavailableOrSimulatorSurface(size: size)
        }
    }

    /// Real iPhones never claim to be a Simulator: any failed / stopped camera surfaces the
    /// exact real error plus a tappable Retry Camera button. The Simulator placeholder only
    /// exists in Simulator builds and only when no back camera is present.
    @ViewBuilder
    private func cameraUnavailableOrSimulatorSurface(size: CGSize) -> some View {
        #if targetEnvironment(simulator)
        if let cameraError = appState.cameraError, cameraError != .cameraUnavailable {
            CameraUnavailableView(
                error: cameraError,
                onRetry: { appState.retryCamera() }
            )
            .frame(width: size.width, height: size.height)
        } else {
            SimulatorViewfinderView(appState: appState, size: size)
        }
        #else
        CameraUnavailableView(
            error: appState.cameraError ?? .cameraUnavailable,
            onRetry: { appState.retryCamera() }
        )
        .frame(width: size.width, height: size.height)
        #endif
    }

    /// Tap-outside dismissal layer for any floating glass panel. Sits above the preview and below
    /// the HUD, so pills, deck controls, shutter, and panel controls stay interactive while any
    /// tap on the open preview closes the panel.
    private var tapOutsideScrim: some View {
        Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                appState.dismissPanel()
                appState.dismissFilmStrip()
            }
            .accessibilityHidden(true)
    }

    // MARK: - Safe area & orientation

    private func refreshWindowSafeInsets() {
        let refreshed = Self.windowSafeAreaInsets()
        if refreshed != fallbackSafeInsets {
            fallbackSafeInsets = refreshed
        }
    }

    /// Uses the real GeometryReader safe-area insets when SwiftUI reports them; otherwise falls
    /// back to the active window's `safeAreaInsets` so chrome never collides with the Dynamic
    /// Island even if a container strips inset propagation.
    @MainActor
    private static func resolvedSafeInsets(
        proxy: GeometryProxy,
        fallback: ViewfinderSafeInsets
    ) -> ViewfinderSafeInsets {
        let insets = proxy.safeAreaInsets
        let direct = ViewfinderSafeInsets(
            top: insets.top,
            leading: insets.leading,
            bottom: insets.bottom,
            trailing: insets.trailing
        )
        if direct.top > 0 || direct.bottom > 0 || direct.leading > 0 || direct.trailing > 0 {
            return direct
        }
        return fallback
    }

    @MainActor
    private static func windowSafeAreaInsets() -> ViewfinderSafeInsets {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
        let window = scene?.windows.first(where: { $0.isKeyWindow }) ?? scene?.windows.first
        guard let inset = window?.safeAreaInsets else { return .zero }
        return ViewfinderSafeInsets(
            top: inset.top,
            leading: inset.left,
            bottom: inset.bottom,
            trailing: inset.right
        )
    }

    /// Resolves the scene's interface orientation once at launch and forwards the matching
    /// `videoRotationAngle` to the photo output (connection-only, never session reconfiguration).
    private func syncOrientation(for size: CGSize) {
        appState.updateInterfaceOrientation(Self.sceneInterfaceOrientation(), previewSize: size)
    }

    @MainActor
    private static func sceneInterfaceOrientation() -> CameraInterfaceOrientation {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive })
            ?? scenes.first(where: { $0.activationState == .foregroundInactive })
            ?? scenes.first
        switch scene?.interfaceOrientation {
        case .portrait: return .portrait
        case .portraitUpsideDown: return .portraitUpsideDown
        case .landscapeLeft: return .landscapeLeft
        case .landscapeRight: return .landscapeRight
        default: return .unknown
        }
    }
}
