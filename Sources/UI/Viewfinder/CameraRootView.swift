import SwiftUI
import UIKit

/// Root CineGlass viewfinder (Stage 8 — Full UI Redesign).
///
/// An unobstructed edge-to-edge live `AVCaptureVideoPreviewLayer` (or cinematic Simulator
/// fallback) under a floating refractive-glass HUD. All chrome is positioned from
/// `ViewfinderLayoutMetrics` in full-screen coordinates so nothing can ever overflow past the
/// 16 pt side padding in Portrait (`375 / 393 / 430`) or Landscape (`852 / 932`), with Dynamic
/// Island / Home indicator safe-area clearance preserved. Portrait uses a three-row bottom thumb
/// deck; Landscape switches automatically to a right vertical thumb rail + bottom bar.
struct CameraRootView: View {
    @State private var appState = AppState()
    @State private var installer = ModelInstallerModel.shared
    @State private var isDarkroomPresented = false
    @State private var showsModelInstaller = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        GeometryReader { proxy in
            let insets = proxy.safeAreaInsets
            let layout = ViewfinderLayoutMetrics(
                screenSize: proxy.size,
                safeArea: ViewfinderSafeInsets(
                    top: insets.top,
                    leading: insets.leading,
                    bottom: insets.bottom,
                    trailing: insets.trailing
                ),
                isAccessibilitySize: dynamicTypeSize.isAccessibilitySize
            )
            ZStack(alignment: .topLeading) {
                ThemeTokens.obsidian
                    .frame(width: proxy.size.width, height: proxy.size.height)

                viewfinderCanvas(size: proxy.size)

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
                syncOrientation(for: proxy.size)
            }
            .onChange(of: proxy.size) { _, newSize in
                syncOrientation(for: newSize)
            }
        }
        .ignoresSafeArea()
        .background(ThemeTokens.obsidian)
        .preferredColorScheme(.dark)
        .task {
            await appState.start()
            HapticsEngine.shared.prepare()
            await installer.start()
        }
        .onChange(of: scenePhase) { _, newPhase in
            HapticsEngine.shared.handleScenePhase(isActive: newPhase == .active)
        }
        .fullScreenCover(isPresented: $isDarkroomPresented) {
            DarkroomEditorView(initialSessionId: appState.lastCaptureSessionId)
        }
        .sheet(isPresented: $showsModelInstaller) {
            ModelDownloadSheet(installer: installer)
        }
    }

    // MARK: - Full-bleed viewfinder canvas (ignores safe areas; origin = screen top-leading)

    private func viewfinderCanvas(size: CGSize) -> some View {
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

    // MARK: - Orientation

    /// Resolves the scene's interface orientation whenever the full-screen size changes (launch
    /// and rotation) and forwards the matching `videoRotationAngle` to the preview + photo output.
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
