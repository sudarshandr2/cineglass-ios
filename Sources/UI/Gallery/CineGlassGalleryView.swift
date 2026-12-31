import CoreGraphics
import Foundation
@preconcurrency import Photos
import SwiftUI

/// Full-screen Rams Photo Gallery Contact Sheet opened from the viewfinder's last-photo thumbnail.
///
/// * **Single 44 pt header bar** on `chassis` (16 pt margins): 44 × 44 `RamsIconButton` Close,
///   centered matte `recessedWell` `[ All | CineGlass ]` segmented switch (`tactileKey` active
///   segment, `boneWhite` text, 1 px `white 7%` edge — no solid amber fill), trailing tabular
///   `.monospacedDigit()` photo count in `graphite`.
/// * **3-column contact sheet** (2 pt gap): full-bleed square thumbnails, `recessedWell`
///   placeholders, zero cell borders. In `All`, CineGlass-editable sessions carry a single 8 pt
///   `signalAmber` corner dot (6 pt inset, 1.5 pt chassis rim); the `CineGlass` tab shows zero
///   badges.
/// * **Unified Photo Mode:** tapping any tile transitions inside this same container to
///   `GalleryPhotoEditorView` — the full photograph with the Rams editing controls integrated at
///   the bottom (Back to Grid, Share, Delete, Save, utility strip, Looks/Film/Lens/Depth/Tone
///   deck). The grid stays mounted underneath so scroll position is preserved, and the single
///   `DarkroomState` is torn down cancel-safely on every return to Grid.
struct CineGlassGalleryView: View {
    let sessionStore: DarkroomSessionStore
    let onClose: () -> Void

    private enum GalleryFilter: String, CaseIterable, Identifiable {
        case all
        case cineglass

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: "All"
            case .cineglass: "CineGlass"
            }
        }

        var accessibilityLabel: String {
            switch self {
            case .all: "All photos"
            case .cineglass: "CineGlass sessions"
            }
        }
    }

    @State private var assets: [PHAsset] = []
    @State private var sessionLinks: [String: GalleryPhotoEditorView.SessionLink] = [:]
    @State private var filter: GalleryFilter = .all
    @State private var isLoading = true
    @State private var selectedAsset: PHAsset?
    /// Canonical non-destructive editing / render / export state owner, created once when the
    /// Gallery appears, reused across photos, and torn down cancel-safely on every return to Grid.
    @State private var darkroom: DarkroomState?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let columns = Array(
        repeating: GridItem(.flexible(minimum: 40), spacing: GalleryThumbnailSpec.gridGapPoints),
        count: GalleryThumbnailSpec.columnCount
    )

    private var visibleAssets: [PHAsset] {
        switch filter {
        case .all:
            return assets
        case .cineglass:
            return assets.filter { sessionLinks[$0.localIdentifier] != nil }
        }
    }

    var body: some View {
        ZStack {
            ThemeTokens.chassis.ignoresSafeArea()

            VStack(spacing: 0) {
                headerBar
                gridContent
            }
            .accessibilityHidden(selectedAsset != nil)

            if let selectedAsset, let darkroom {
                GalleryPhotoEditorView(
                    asset: selectedAsset,
                    sessionLink: sessionLinks[selectedAsset.localIdentifier],
                    darkroom: darkroom,
                    onBackToGrid: { closePhoto() },
                    onDeleted: { deleteLocalAsset(selectedAsset) }
                )
                .transition(.opacity)
                .zIndex(1)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            if darkroom == nil {
                darkroom = DarkroomState()
            }
            await loadLibrary()
        }
        .onDisappear {
            GalleryPhotoLibrary.shared.resetPreheatWindow()
            // closePhoto() already tears down the editor; only reset here when the whole Gallery
            // was dismissed while a photo was still open.
            if selectedAsset != nil {
                darkroom?.resetForDismissal()
            }
        }
    }

    // MARK: - Single 44 pt header bar

    private var headerBar: some View {
        ZStack {
            HStack(spacing: ThemeTokens.Spacing.sm) {
                RamsIconButton(
                    label: "Close gallery",
                    action: onClose
                ) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                }

                Spacer(minLength: 0)

                Text(visibleAssets.count.formatted())
                    .font(ThemeTokens.monoDigits(.footnote, weight: .medium))
                    .foregroundStyle(ThemeTokens.graphite)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(minWidth: ThemeTokens.Layout.minTouchTarget, alignment: .trailing)
                    .accessibilityLabel(countAccessibilityLabel)
            }

            filterSwitch
        }
        .padding(.horizontal, ThemeTokens.Layout.screenPadding)
        .frame(height: ThemeTokens.Layout.minTouchTarget)
        .background(ThemeTokens.chassis)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var countAccessibilityLabel: String {
        let count = visibleAssets.count
        switch filter {
        case .all:
            return "\(count) photos"
        case .cineglass:
            return "\(count) CineGlass sessions"
        }
    }

    private var filterSwitch: some View {
        HStack(spacing: 0) {
            ForEach(GalleryFilter.allCases) { option in
                filterSegment(option)
            }
        }
        .background(ThemeTokens.recessedWell, in: Capsule())
        .overlay {
            Capsule()
                .strokeBorder(ThemeTokens.tactileHairline, lineWidth: 1)
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: filter)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Photo library filter")
    }

    private func filterSegment(_ option: GalleryFilter) -> some View {
        let isSelected = filter == option
        return Button {
            guard filter != option else { return }
            filter = option
        } label: {
            Text(option.title)
                .font(.system(.footnote, design: .default, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(isSelected ? ThemeTokens.boneWhite : ThemeTokens.graphite)
                .padding(.horizontal, ThemeTokens.Spacing.md)
                .frame(minWidth: ThemeTokens.Layout.minTouchTarget, minHeight: ThemeTokens.Layout.minTouchTarget)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(ThemeTokens.tactileKey)
                            .padding(2)
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(option.accessibilityLabel)
        .accessibilityValue(isSelected ? "Selected" : "Not selected")
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    // MARK: - 3-column contact sheet

    @ViewBuilder
    private var gridContent: some View {
        if isLoading {
            ProgressView()
                .tint(ThemeTokens.boneWhite)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ThemeTokens.chassis)
        } else if visibleAssets.isEmpty {
            emptyState
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: GalleryThumbnailSpec.gridGapPoints) {
                    ForEach(visibleAssets, id: \.localIdentifier) { asset in
                        let isCineGlassSession = sessionLinks[asset.localIdentifier] != nil
                        GalleryThumbnailTile(
                            asset: asset,
                            isCineGlassSession: isCineGlassSession,
                            showsEditableDot: filter == .all && isCineGlassSession,
                            onTap: { openPhoto(asset) }
                        )
                    }
                }
                .padding(.horizontal, GalleryThumbnailSpec.gridGapPoints)
                .padding(.bottom, ThemeTokens.Spacing.xl)
            }
            .scrollIndicators(.hidden)
            .background(ThemeTokens.chassis)
        }
    }

    private var emptyState: some View {
        VStack(spacing: ThemeTokens.Spacing.sm) {
            Text(filter == .cineglass ? "No CineGlass Sessions" : "No Photos")
                .font(.system(.headline, weight: .semibold))
                .foregroundStyle(ThemeTokens.boneWhite)
            Text(
                filter == .cineglass
                    ? "Captures saved to Photos appear here."
                    : "Photos in your library appear here."
            )
            .font(.footnote)
            .foregroundStyle(ThemeTokens.graphite)
            .multilineTextAlignment(.center)
        }
        .padding(ThemeTokens.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ThemeTokens.chassis)
    }

    // MARK: - Data & navigation

    private func loadLibrary() async {
        isLoading = true
        await refreshSessionLinks()
        assets = await GalleryPhotoLibrary.shared.fetchImageAssets()
        isLoading = false
    }

    private func refreshSessionLinks() async {
        let sessions = (try? await sessionStore.listSessions()) ?? []
        var links: [String: GalleryPhotoEditorView.SessionLink] = [:]
        if !sessions.isEmpty {
            let lensCatalog = LensProfileLoader.loadAllCatalog(from: .main)
            let filmCatalog = FilmStockLoader.loadCatalog(from: .main)
            var lensNames: [String: String] = [:]
            for lens in lensCatalog {
                lensNames[lens.id] = lens.dialName
            }
            var filmNames: [String: String] = [:]
            for film in filmCatalog {
                filmNames[film.id] = GalleryPhotoEditorView.compactFilmName(film)
            }
            for summary in sessions {
                let record = summary.record
                guard let assetId = record.photosAssetIdentifier, !assetId.isEmpty else { continue }
                let provenance = GalleryPhotoEditorView.cineGlassProvenance(
                    record: record,
                    lensName: lensNames[record.lensId],
                    filmName: filmNames[record.filmStockId]
                )
                links[assetId] = GalleryPhotoEditorView.SessionLink(
                    sessionId: record.id,
                    provenance: provenance,
                    captureDate: record.createdAt
                )
            }
        }
        sessionLinks = links
    }

    private func openPhoto(_ asset: PHAsset) {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            selectedAsset = asset
        }
    }

    /// Returns to Grid inside the same Gallery container, cancelling every in-flight preview /
    /// depth / export task, unloading transient Depth Pro 2 state and dropping DarkroomState
    /// buffers; the mounted grid keeps its scroll position.
    private func closePhoto() {
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) {
            selectedAsset = nil
        }
        darkroom?.resetForDismissal()
        Task { await refreshSessionLinks() }
    }

    private func deleteLocalAsset(_ asset: PHAsset) {
        let linkedSessionId = sessionLinks[asset.localIdentifier]?.sessionId
        assets.removeAll { $0.localIdentifier == asset.localIdentifier }
        sessionLinks.removeValue(forKey: asset.localIdentifier)
        if let linkedSessionId {
            Task { try? await sessionStore.deleteSession(id: linkedSessionId) }
        }
        closePhoto()
    }
}
