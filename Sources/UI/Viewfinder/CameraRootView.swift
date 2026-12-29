import Combine
import SwiftUI
import UIKit

/// Root CineGlass viewfinder (Stage 9A.2 — Framed Optical Viewfinder + Real-Device Fixes).
///
/// * **Portrait:** a three-zone vertical instrument chassis on Matte Obsidian. The root
///   `GeometryReader` ignores the safe area so `proxy.size` is the full physical screen and
///   `safeArea.top / bottom` are applied exactly ONCE by `ViewfinderLayoutMetrics` (no double
///   top dead space). Zone 1 is one sleek 46 pt primary row + one 30 pt micro-pill strip
///   (84 pt total, 8 pt below the Dynamic Island); Zone 2 is the bordered optical viewfinder
///   window (`RoundedRectangle(cornerRadius: 20)`, 1 pt `white.opacity(0.16)` border) clipped
///   to the active aspect ratio and widened to 12 pt side margins with the transient toast slot
///   16 pt inside its top edge; Zone 3 is the trimmed bottom instrument deck above the home
///   indicator.
/// * **Landscape:** edge-to-edge preview under the right rail + bottom bar; floating panels stay
///   inside the leading/trailing safe-area content region.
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
    @State private var darkroomLaunch = AppState.DarkroomLaunch(
        sessionId: nil,
        previewJPEGData: nil,
        pendingCaptureSequence: nil,
        snapshot: nil,
        photosAssetIdentifier: nil
    )
    /// Single full-screen cover state so Gallery → Darkroom transitions never stack two covers.
    private enum ActiveCover: String, Identifiable {
        case gallery
        case darkroom

        var id: String { rawValue }
    }

    @State private var activeCover: ActiveCover?
    @State private var isFilmStudioPresented = false
    @State private var showsModelInstaller = false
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
        .background(ThemeTokens.obsidian.ignoresSafeArea())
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
        .fullScreenCover(item: $activeCover) { cover in
            switch cover {
            case .darkroom:
                DarkroomEditorView(
                    initialSessionId: darkroomLaunch.sessionId,
                    initialPreviewJPEGData: darkroomLaunch.previewJPEGData,
                    pendingCaptureSequence: darkroomLaunch.pendingCaptureSequence,
                    initialLaunchSnapshot: darkroomLaunch.snapshot,
                    initialPhotosAssetIdentifier: darkroomLaunch.photosAssetIdentifier,
                    initialImportPhotoData: darkroomLaunch.importPhotoData,
                    initialImportAssetIdentifier: darkroomLaunch.importAssetIdentifier,
                    resolvePendingSession: { sequence in
                        await appState.waitForCaptureSession(sequence: sequence)
                    }
                )
            case .gallery:
                CineGlassGalleryView(
                    sessionStore: appState.sessionStore,
                    onOpenSession: { sessionId in
                        openDarkroom(sessionId: sessionId)
                    },
                    onEditPhoto: { data, assetIdentifier in
                        openDarkroomImport(data: data, assetIdentifier: assetIdentifier)
                    },
                    onClose: {
                        activeCover = nil
                    }
                )
            }
        }
        .onChange(of: activeCover) { oldValue, newValue in
            // Pause the live AVCaptureSession behind the Gallery / Darkroom covers and resume it
            // only once BOTH are dismissed.
            if newValue == .darkroom, oldValue != .darkroom {
                appState.suspendCameraForDarkroom()
            }
            if newValue == .gallery, oldValue != .gallery {
                appState.suspendCameraForGallery()
            }
            if oldValue == .gallery, newValue != .gallery {
                appState.resumeCameraFromGallery()
            }
            if oldValue == .darkroom, newValue != .darkroom {
                appState.resumeCameraFromDarkroom()
            }
        }
        .fullScreenCover(isPresented: $isFilmStudioPresented) {
            FilmStudioSheet(appState: appState)
        }
        .sheet(isPresented: $showsModelInstaller) {
            ModelDownloadSheet(installer: installer)
        }
    }

    /// Opens the Darkroom for an existing CineGlass session from the Gallery (pauses both covers
    /// cleanly so the camera only resumes when both Gallery and Darkroom are dismissed).
    private func openDarkroom(sessionId: UUID) {
        appState.suspendCameraForDarkroom()
        darkroomLaunch = AppState.DarkroomLaunch(
            sessionId: sessionId,
            previewJPEGData: nil,
            pendingCaptureSequence: nil,
            snapshot: nil,
            photosAssetIdentifier: nil,
            importPhotoData: nil,
            importAssetIdentifier: nil
        )
        activeCover = .darkroom
    }

    /// Imports a non-CineGlass Photos tile from the Gallery into the Darkroom.
    private func openDarkroomImport(data: Data, assetIdentifier: String) {
        appState.suspendCameraForDarkroom()
        darkroomLaunch = AppState.DarkroomLaunch(
            sessionId: nil,
            previewJPEGData: nil,
            pendingCaptureSequence: nil,
            snapshot: nil,
            photosAssetIdentifier: nil,
            importPhotoData: data,
            importAssetIdentifier: assetIdentifier
        )
        activeCover = .darkroom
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
                // Only the matte Obsidian canvas ignores the safe area.
                ThemeTokens.obsidian
                    .ignoresSafeArea()

                viewfinderCanvas(layout: layout, size: proxy.size)

                if appState.activePanel != nil || appState.isFilmStripPresented {
                    tapOutsideScrim
                }

                ViewfinderHUD(
                    layout: layout,
                    appState: appState,
                    isDepthModelReady: installer.isReady,
                    onOpenSettings: {
                        appState.dismissFilmStrip()
                        showsModelInstaller = true
                    },
                    onOpenGallery: {
                        appState.dismissFilmStrip()
                        activeCover = .gallery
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

    /// Zone 2: bordered optical viewfinder window clipped cleanly to the active aspect ratio.
    private func portraitViewfinder(layout: ViewfinderLayoutMetrics) -> some View {
        let frame = layout.viewfinderRect
        let cornerRadius = ViewfinderLayoutMetrics.viewfinderCornerRadius
        return ZStack(alignment: .topLeading) {
            previewSurface(size: frame.size)

            FrameGuideOverlay(
                containerSize: frame.size,
                selectedGuide: appState.selectedFrameGuide,
                lensNativeGuide: appState.selectedLens?.aspectRatioGuide ?? "3:2",
                digitalCropFactor: appState.mapping.digitalCropFactor,
                showsRuleOfThirds: appState.showsRuleOfThirds,
                reticle: appState.focusReticle
            )

            // Transient auto-zoom confirmation sits 16 pt INSIDE the top-centre of the clipped
            // viewfinder window (never straddling the border or slicing the corner brackets).
            // Status notices take priority in the same slot.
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
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: ViewfinderLayoutMetrics.viewfinderBorderWidth)
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .position(x: frame.midX, y: frame.midY)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Optical viewfinder window")
    }

    /// Landscape mirrors Portrait's clean presentation: the live viewfinder renders inside a
    /// dead-center rounded-rectangle frame container matching the active aspect ratio, clipped
    /// with a subtle border, with the corner brackets aligned strictly to that rendered frame.
    private func landscapeViewfinder(layout: ViewfinderLayoutMetrics, size: CGSize) -> some View {
        let frame = Self.landscapeViewfinderFrame(layout: layout, screenSize: size)
        let cornerRadius = ViewfinderLayoutMetrics.viewfinderCornerRadius
        return ZStack(alignment: .topLeading) {
            previewSurface(size: frame.size)

            FrameGuideOverlay(
                containerSize: frame.size,
                selectedGuide: appState.selectedFrameGuide,
                lensNativeGuide: appState.selectedLens?.aspectRatioGuide ?? "3:2",
                digitalCropFactor: appState.mapping.digitalCropFactor,
                showsRuleOfThirds: appState.showsRuleOfThirds,
                reticle: appState.focusReticle,
                frameRectOverride: CGRect(origin: .zero, size: frame.size)
            )
        }
        .frame(width: frame.width, height: frame.height, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: ViewfinderLayoutMetrics.viewfinderBorderWidth)
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .position(x: frame.midX, y: frame.midY)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Optical viewfinder window")
    }

    /// Dead-center Landscape frame rectangle: the largest active-aspect-ratio rect inside the
    /// safe-area content region between the top bar and bottom bar, centered with balanced
    /// left/right margins (Dynamic Island / safe-area insets respected on both sides) and clear
    /// of the right vertical control rail so the frame border and corner brackets never sit under
    /// the rail (e.g. 2.39:1 on 956×440).
    static func landscapeViewfinderFrame(layout: ViewfinderLayoutMetrics, screenSize: CGSize) -> CGRect {
        let content = layout.contentRect
        let top = layout.topBarRect.maxY + ViewfinderLayoutMetrics.viewfinderGap
        let bottom = layout.landscapeBottomBarRect.minY - ViewfinderLayoutMetrics.viewfinderGap
        let railClearance = layout.landscapeRailRect.width > 0
            ? layout.landscapeRailRect.minX - ViewfinderLayoutMetrics.viewfinderGap
            : content.maxX
        let regionMinX = content.minX
        let regionMaxX = max(min(content.maxX, railClearance), regionMinX)
        let regionWidth = regionMaxX - regionMinX
        let regionHeight = max(bottom - top, 0)
        guard regionWidth > 1, regionHeight > 1 else {
            return CGRect(origin: .zero, size: screenSize)
        }
        let rawRatio = CGFloat(layout.viewfinderAspectRatio)
        let ratio = rawRatio.isFinite && rawRatio > 0.1 ? rawRatio : 3.0 / 2.0
        let fitWidth: CGFloat
        let fitHeight: CGFloat
        if regionWidth / regionHeight > ratio {
            fitHeight = regionHeight
            fitWidth = fitHeight * ratio
        } else {
            fitWidth = regionWidth
            fitHeight = fitWidth / ratio
        }
        return CGRect(
            x: regionMinX + (regionWidth - fitWidth) / 2,
            y: top + (regionHeight - fitHeight) / 2,
            width: fitWidth,
            height: fitHeight
        )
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
