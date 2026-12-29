import PhotosUI
import SwiftUI

/// Stage 7/8 Darkroom Re-Creation editor (PLAN.md §1.3) in its Stage 8 refractive-glass redesign.
///
/// Opens from the viewfinder's bottom-left thumbnail as a full-screen cover with the just-captured
/// session loaded. The screen is an Obsidian canvas dominated by a large photo canvas (~65% of
/// height) with crisp floating glass top controls (`×`, title chip, Compare Split, Depth model
/// chip, amber `Export`), an interactive tap-to-focus open-center crosshair reticle, and a sleek
/// floating bottom glass editing dock (`Lens`, `Film Lab`, `Recipes`).
///
/// Stage 9A P0 safe-area fix: the root no longer calls `.ignoresSafeArea()`. Only the Obsidian
/// backdrop bleeds under the status bar / Dynamic Island; the top chrome is hosted in
/// `.safeAreaInset(edge: .top)` so `DarkroomTopBar` (Close, Compare, Depth model, Export) always
/// sits below the status bar / Dynamic Island and every button stays tappable on device.
struct DarkroomEditorView: View {
    let initialSessionId: UUID?
    /// Stage 9C: upright, pre-cropped quick preview for an in-flight capture job.
    let initialPreviewJPEGData: Data?
    /// Exact capture sequence token for the pending quick preview (targets the right session).
    let pendingCaptureSequence: Int?
    /// Exact capture look/framing snapshot (lens, aperture, film stock, pipeline, aspect, Film Lab).
    let initialLaunchSnapshot: DarkroomLaunchSnapshot?
    /// Slice 9D: Photos asset `localIdentifier` linked to the launched capture session (so a
    /// Darkroom export re-edits that same asset in place instead of duplicating it).
    let initialPhotosAssetIdentifier: String?
    /// Gallery → Darkroom import of a Photos tile that has no CineGlass session yet.
    let initialImportPhotoData: Data?
    let initialImportAssetIdentifier: String?
    /// Waits for that sequence's persisted session (or nil on failure/timeout).
    let resolvePendingSession: (@MainActor (Int) async -> UUID?)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var darkroom = DarkroomState()
    @State private var installer = ModelInstallerModel.shared
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var compareFraction: Double = 0.5
    @State private var showsModelInstaller = false
    @State private var showsLibrary = false

    init(
        initialSessionId: UUID? = nil,
        initialPreviewJPEGData: Data? = nil,
        pendingCaptureSequence: Int? = nil,
        initialLaunchSnapshot: DarkroomLaunchSnapshot? = nil,
        initialPhotosAssetIdentifier: String? = nil,
        initialImportPhotoData: Data? = nil,
        initialImportAssetIdentifier: String? = nil,
        resolvePendingSession: (@MainActor (Int) async -> UUID?)? = nil
    ) {
        self.initialSessionId = initialSessionId
        self.initialPreviewJPEGData = initialPreviewJPEGData
        self.pendingCaptureSequence = pendingCaptureSequence
        self.initialLaunchSnapshot = initialLaunchSnapshot
        self.initialPhotosAssetIdentifier = initialPhotosAssetIdentifier
        self.initialImportPhotoData = initialImportPhotoData
        self.initialImportAssetIdentifier = initialImportAssetIdentifier
        self.resolvePendingSession = resolvePendingSession
    }

    var body: some View {
        ZStack(alignment: .top) {
            obsidianCanvas
                .ignoresSafeArea()

            GeometryReader { proxy in
                let availableHeight = max(proxy.size.height, 0)
                // Stage 9B-Fix-1C: compact bokeh-style horizontal dock (7-tab pill row + one
                // horizontal panel) keeps the photo canvas at ~65-70% of the editing workspace.
                let dockFraction: CGFloat = dynamicTypeSize.isAccessibilitySize ? 0.42 : 0.30
                let dockHeight = min(dynamicTypeSize.isAccessibilitySize ? 320 : 264, max(214, availableHeight * dockFraction))

                ZStack(alignment: .top) {
                    VStack(spacing: 0) {
                        if darkroom.hasActiveSession {
                            editorContent
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                            DarkroomBottomPanel(darkroom: darkroom)
                                .frame(height: dockHeight)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 6)
                        } else {
                            libraryContent
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        bannerStack
                            .padding(.horizontal, 12)
                            .padding(.bottom, 4)
                    }
                    .padding(.top, 6)

                    exportOverlay
                }
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .top)
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                DarkroomTopBar(
                    darkroom: darkroom,
                    onClose: { dismiss() },
                    onCompare: { darkroom.toggleCompareMode() },
                    onDepthMap: { darkroom.toggleDepthMapView() },
                    onModelStatus: { showsModelInstaller = true },
                    onExport: { Task { await darkroom.exportToPhotos() } }
                )
                .padding(.horizontal, 12)
                .padding(.top, 4)
                .padding(.bottom, 6)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2)
            }
        }
        .preferredColorScheme(.dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(hudAnimation, value: darkroom.exportProgress != nil)
        .animation(bannerAnimation, value: bannerKey)
        .task {
            await darkroom.start(
                initialSessionId: initialSessionId,
                initialPreviewJPEGData: initialPreviewJPEGData,
                pendingCaptureSequence: pendingCaptureSequence,
                launchSnapshot: initialLaunchSnapshot,
                photosAssetIdentifier: initialPhotosAssetIdentifier,
                resolvePendingSession: resolvePendingSession
            )
            if let data = initialImportPhotoData, initialSessionId == nil {
                await darkroom.importPhoto(data: data, assetIdentifier: initialImportAssetIdentifier)
            }
        }
        .onDisappear {
            darkroom.cancelPendingHandoff()
        }
        .onChange(of: darkroom.renderSignature) { _, _ in
            darkroom.schedulePreview()
        }
        .onChange(of: darkroom.activeSessionId) { _, _ in
            compareFraction = 0.5
        }
        .onChange(of: selectedPhotoItem) { _, item in
            guard let item else { return }
            Task { await loadPickedPhoto(item) }
        }
        .sheet(isPresented: $showsModelInstaller) {
            ModelDownloadSheet(installer: installer)
        }
        .sheet(isPresented: $showsLibrary) {
            DarkroomLibraryView(
                darkroom: darkroom,
                selectedPhotoItem: $selectedPhotoItem,
                onSelect: { id in
                    showsLibrary = false
                    Task { await darkroom.openSession(id: id) }
                },
                onClose: { showsLibrary = false },
                title: "Recent Sessions"
            )
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
            .presentationBackground(ThemeTokens.obsidian)
        }
    }

    // MARK: - Canvas backdrop

    private var obsidianCanvas: some View {
        ZStack {
            ThemeTokens.obsidian
            RadialGradient(
                colors: [
                    Color(red: 0.10, green: 0.10, blue: 0.13),
                    ThemeTokens.obsidian
                ],
                center: UnitPoint(x: 0.5, y: 0.34),
                startRadius: 10,
                endRadius: 520
            )
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var editorContent: some View {
        DarkroomCanvasView(
            darkroom: darkroom,
            renderedImage: darkroom.displayedRenderedImage,
            originalImage: darkroom.sourcePreviewImage,
            imageAspectRatio: darkroom.imageAspectRatio,
            isCompareEnabled: darkroom.isCompareEnabled,
            compareFraction: $compareFraction,
            focusPoint: darkroom.focusPoint,
            focusDistanceMeters: darkroom.resolvedFocusDistanceMeters,
            isRendering: darkroom.isRendering || darkroom.isAwaitingCaptureSession,
            isEstimatingDepth: darkroom.isEstimatingDepth && darkroom.depthMap == nil,
            isDepthMapViewEnabled: darkroom.isDepthMapViewEnabled,
            depthMapImage: darkroom.depthMapPreviewImage,
            depthMapFocusMeters: darkroom.depthMapFocusPlaneMeters,
            onTapFocus: { point in
                darkroom.tapToFocus(at: point)
            },
            onOpenLibrary: {
                showsLibrary = true
            }
        )
    }

    private var libraryContent: some View {
        DarkroomLibraryView(
            darkroom: darkroom,
            selectedPhotoItem: $selectedPhotoItem,
            onSelect: { id in
                Task { await darkroom.openSession(id: id) }
            },
            title: "Darkroom"
        )
        .padding(.top, 8)
    }

    // MARK: - Export HUD

    /// Floating render progress HUD, positioned at the top of the safe content area (below the
    /// safe-area top bar), never underneath the status bar or Dynamic Island.
    @ViewBuilder
    private var exportOverlay: some View {
        if let progress = darkroom.exportProgress {
            RenderProgressHUD(
                progress: progress,
                depthSourceLabel: darkroom.depthSourceLabel,
                depthSourceBadge: DarkroomState.depthSourceBadge(for: darkroom.depthMap?.source)
            )
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .frame(maxWidth: .infinity, alignment: .top)
            .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            .allowsHitTesting(false)
        }
    }

    // MARK: - Banners

    @ViewBuilder
    private var bannerStack: some View {
        let error = darkroom.errorMessage ?? darkroom.exportErrorMessage ?? darkroom.previewErrorMessage
        if error != nil || darkroom.exportSuccessMessage != nil || darkroom.noticeMessage != nil {
            VStack(spacing: ThemeTokens.Spacing.xs) {
                if let error {
                    DarkroomBannerView(kind: .error, message: error) {
                        darkroom.dismissError()
                    }
                }
                if let success = darkroom.exportSuccessMessage {
                    DarkroomBannerView(kind: .success, message: success) {
                        darkroom.dismissExportSuccess()
                    }
                }
                if let notice = darkroom.noticeMessage {
                    DarkroomBannerView(kind: .info, message: notice)
                }
            }
            .transition(.opacity)
        }
    }

    private var bannerKey: String {
        [
            darkroom.errorMessage ?? "",
            darkroom.exportErrorMessage ?? "",
            darkroom.previewErrorMessage ?? "",
            darkroom.exportSuccessMessage ?? "",
            darkroom.noticeMessage ?? ""
        ].joined(separator: "|")
    }

    private var hudAnimation: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0.12)
    }

    private var bannerAnimation: Animation {
        .easeOut(duration: 0.18)
    }

    // MARK: - PhotosPicker import

    private func loadPickedPhoto(_ item: PhotosPickerItem) async {
        do {
            if let data = try await item.loadTransferable(type: Data.self) {
                await darkroom.importPhoto(data: data, assetIdentifier: item.itemIdentifier)
            } else {
                darkroom.errorMessage = "Couldn't read the selected photo."
            }
        } catch {
            darkroom.errorMessage = "Couldn't load the selected photo: \(error.localizedDescription)"
        }
        selectedPhotoItem = nil
    }
}
