import Combine
import SwiftUI
import UIKit

/// Root CineGlass viewfinder (Stage 9A.1 — Framed Optical Viewfinder + Stability Hotfix).
///
/// * **Portrait:** a three-zone vertical instrument chassis on Matte Obsidian — only the
///   `#09090B` background uses `.ignoresSafeArea()`. Zone 1 is the two-row top deck (strictly
///   below the status bar / Dynamic Island safe area); Zone 2 is the bordered optical viewfinder
///   window (`RoundedRectangle(cornerRadius: 20)` clipped to the active aspect ratio with a 1 pt
///   `white.opacity(0.16)` border) containing the live preview, frame-guide brackets, tap-to-focus
///   reticle and auto-zoom toast; Zone 3 is the three-row bottom instrument deck above the home
///   indicator.
/// * **Landscape:** edge-to-edge preview under the right rail + bottom bar; floating panels stay
///   inside the leading/trailing safe-area content region.
/// * **Stability hooks:** background stops the capture session and unloads Depth Pro 2 from RAM;
///   foreground performs a guarded restart; memory warnings unload the resident model immediately.
struct CameraRootView: View {
    @State private var appState = AppState()
    @State private var installer = ModelInstallerModel.shared
    @State private var isDarkroomPresented = false
    @State private var showsModelInstaller = false
    @State private var fallbackSafeInsets = ViewfinderSafeInsets.zero
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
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

                if appState.activePanel != nil {
                    tapOutsideScrim
                }

                ViewfinderHUD(
                    layout: layout,
                    appState: appState,
                    isDepthModelReady: installer.isReady,
                    onOpenSettings: { showsModelInstaller = true },
                    onOpenDarkroom: { isDarkroomPresented = true }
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
        .background(ThemeTokens.obsidian.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .task {
            await appState.start()
            HapticsEngine.shared.prepare()
            await installer.start()
        }
        .onChange(of: scenePhase) { _, newPhase in
            HapticsEngine.shared.handleScenePhase(isActive: newPhase == .active)
            if newPhase == .background {
                appState.enterBackground()
            } else if newPhase == .active {
                appState.enterForeground()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            appState.handleMemoryWarning()
        }
        .fullScreenCover(isPresented: $isDarkroomPresented) {
            DarkroomEditorView(initialSessionId: appState.lastCaptureSessionId)
        }
        .sheet(isPresented: $showsModelInstaller) {
            ModelDownloadSheet(installer: installer)
        }
    }

    // MARK: - Viewfinder canvas

    @ViewBuilder
    private func viewfinderCanvas(layout: ViewfinderLayoutMetrics, size: CGSize) -> some View {
        if layout.orientation == .portrait {
            portraitViewfinder(layout: layout)
        } else {
            landscapeViewfinder(size: size)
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

            if appState.activePanel == nil, let toast = appState.autoZoomToast {
                AutoZoomToastView(toast: toast)
                    .padding(.horizontal, 8)
                    .frame(width: max(frame.width - 16, 0))
                    .position(x: frame.width / 2, y: min(34, max(frame.height / 2, 22)))
                    .transition(.opacity)
                    .allowsHitTesting(false)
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

    /// Landscape keeps the edge-to-edge live preview with the right rail + bottom bar above it.
    private func landscapeViewfinder(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            previewSurface(size: size)

            FrameGuideOverlay(
                containerSize: size,
                selectedGuide: appState.selectedFrameGuide,
                lensNativeGuide: appState.selectedLens?.aspectRatioGuide ?? "3:2",
                digitalCropFactor: appState.mapping.digitalCropFactor,
                showsRuleOfThirds: appState.showsRuleOfThirds,
                reticle: appState.focusReticle
            )
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    @ViewBuilder
    private func previewSurface(size: CGSize) -> some View {
        if appState.isCameraAvailable {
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
        } else if appState.isCameraStarting {
            ViewfinderWarmupView()
                .frame(width: size.width, height: size.height)
        } else if let cameraError = appState.cameraError, cameraError != .cameraUnavailable {
            CameraUnavailableView(
                error: cameraError,
                onRetry: { appState.retryCamera() }
            )
            .frame(width: size.width, height: size.height)
        } else {
            SimulatorViewfinderView(appState: appState, size: size)
        }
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
