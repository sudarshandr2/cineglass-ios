import PhotosUI
import SwiftUI

/// Stage 7 Darkroom Re-Creation editor (PLAN.md §1.3).
///
/// Opens from the viewfinder's bottom-left thumbnail as a full-screen cover with the just-captured
/// session loaded. Users can browse saved sessions (RAW DNG + cached depth map) or import any
/// photo with `PhotosPicker`, swap among the 6 calibrated lenses, scrub the virtual aperture,
/// tap anywhere to move the optical focus plane retroactively, re-grade with the Film Lab, save /
/// apply recipes, compare Before/After with a swipable curtain, and export a full-resolution
/// 10-bit render to Photos with live stage progress.
struct DarkroomEditorView: View {
    let initialSessionId: UUID?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var darkroom = DarkroomState()
    @State private var installer = ModelInstallerModel.shared
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var compareFraction: Double = 0.5
    @State private var showsModelInstaller = false
    @State private var showsLibrary = false

    init(initialSessionId: UUID? = nil) {
        self.initialSessionId = initialSessionId
    }

    var body: some View {
        ZStack {
            ThemeTokens.obsidian.ignoresSafeArea()

            VStack(spacing: 0) {
                DarkroomTopBar(
                    darkroom: darkroom,
                    onClose: { dismiss() },
                    onCompare: { darkroom.isCompareEnabled.toggle() },
                    onModelStatus: { showsModelInstaller = true },
                    onExport: { Task { await darkroom.exportToPhotos() } }
                )

                bannerStack

                content
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay(alignment: .top) {
                        exportHUD
                    }
            }
        }
        .preferredColorScheme(.dark)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .animation(hudAnimation, value: darkroom.exportProgress != nil)
        .animation(bannerAnimation, value: bannerKey)
        .task {
            await darkroom.start(initialSessionId: initialSessionId)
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

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if darkroom.hasActiveSession {
            editorContent
        } else {
            DarkroomLibraryView(
                darkroom: darkroom,
                selectedPhotoItem: $selectedPhotoItem,
                onSelect: { id in
                    Task { await darkroom.openSession(id: id) }
                },
                title: "Darkroom"
            )
        }
    }

    private var editorContent: some View {
        VStack(spacing: 0) {
            DarkroomCanvasView(
                darkroom: darkroom,
                renderedImage: darkroom.displayedRenderedImage,
                originalImage: darkroom.sourcePreviewImage,
                imageAspectRatio: darkroom.imageAspectRatio,
                isCompareEnabled: darkroom.isCompareEnabled,
                compareFraction: $compareFraction,
                focusPoint: darkroom.focusPoint,
                focusDistanceMeters: darkroom.resolvedFocusDistanceMeters,
                isRendering: darkroom.isRendering,
                isEstimatingDepth: darkroom.isEstimatingDepth && darkroom.depthMap == nil,
                onTapFocus: { point in
                    darkroom.tapToFocus(at: point)
                },
                onOpenLibrary: {
                    showsLibrary = true
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            DarkroomBottomPanel(darkroom: darkroom)
        }
    }

    // MARK: - Export HUD

    @ViewBuilder
    private var exportHUD: some View {
        if let progress = darkroom.exportProgress {
            RenderProgressHUD(
                progress: progress,
                depthSourceLabel: darkroom.depthSourceLabel,
                depthSourceBadge: DarkroomState.depthSourceBadge(for: darkroom.depthMap?.source)
            )
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .padding(.top, ThemeTokens.Spacing.xs)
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
            .padding(.horizontal, ThemeTokens.Spacing.md)
            .padding(.bottom, ThemeTokens.Spacing.xs)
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
                await darkroom.importPhoto(data: data)
            } else {
                darkroom.errorMessage = "Couldn't read the selected photo."
            }
        } catch {
            darkroom.errorMessage = "Couldn't load the selected photo: \(error.localizedDescription)"
        }
        selectedPhotoItem = nil
    }
}
