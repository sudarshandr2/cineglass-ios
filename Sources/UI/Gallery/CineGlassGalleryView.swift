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
    // Stage 12B Grid Multi-Select, mass actions and Smart Pick.
    @State private var isSelecting = false
    @State private var selectedIDs: Set<String> = []
    @State private var showsBatchEdit = false
    @State private var showsMassDeleteConfirmation = false
    @State private var massError: String?
    @State private var batchProgress = GalleryBatchProgressModel()
    @State private var massTask: Task<Void, Never>?
    @State private var massShareItem: MassShareItem?
    @State private var massTempDirectory: URL?
    @State private var smartCullScores: [SmartCullScore] = []
    @State private var smartCullTopCount = 0
    @State private var isScoringSmartPick = false
    @State private var showsSmartCullStrip = false
    @State private var smartCullTask: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct MassShareItem: Identifiable {
        let id = UUID()
        let items: [Any]
    }

    private let batchFilmCatalog = FilmStockLoader.loadCatalog(from: .main)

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
                if showsSmartCullStrip {
                    GallerySmartCullStrip(
                        topPicksCount: smartCullTopCount,
                        isScoring: isScoringSmartPick,
                        onSelectKeepers: selectSmartCullKeepers,
                        onSelectRest: selectSmartCullRest,
                        onCancel: {
                            showsSmartCullStrip = false
                            smartCullTask?.cancel()
                            isScoringSmartPick = false
                        }
                    )
                }
                if let progress = batchProgress.progress, batchProgress.isRunning {
                    GalleryMassProgressBar(
                        progress: progress,
                        title: batchProgress.title,
                        onCancel: cancelMassTask
                    )
                }
                if isSelectingBarVisible {
                    GalleryMassActionBar(
                        selectedCount: selectedIDs.count,
                        isBusy: batchProgress.isRunning || isScoringSmartPick,
                        onBest: runSmartPick,
                        onBatchEdit: { showsBatchEdit = true },
                        onExport: exportSelectedToPhotos,
                        onShare: shareSelected,
                        onDelete: { showsMassDeleteConfirmation = true }
                    )
                }
            }
            .accessibilityHidden(selectedAsset != nil || showsMassDeleteConfirmation)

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

            if showsMassDeleteConfirmation {
                massDeleteConfirmation
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            if darkroom == nil {
                darkroom = DarkroomState()
            }
            await loadLibrary()
        }
        .sheet(isPresented: $showsBatchEdit) {
            GalleryBatchEditSheet(
                selectedCount: selectedIDs.count,
                filmCatalog: batchFilmCatalog,
                presets: PresetsPanel.signatureLooks,
                onApply: { look, categories in
                    showsBatchEdit = false
                    applyBatchEdit(look: look, categories: categories)
                },
                onCancel: { showsBatchEdit = false }
            )
            .presentationDetents([.medium, .large])
            .presentationBackground(ThemeTokens.chassis)
        }
        .sheet(item: $massShareItem, onDismiss: cleanupMassTempDirectory) { item in
            GalleryMassActivityView(activityItems: item.items)
        }
        .alert(
            "Batch Action Failed",
            isPresented: Binding(
                get: { massError != nil },
                set: { if !$0 { massError = nil } }
            )
        ) {
            Button("OK", role: .cancel) { massError = nil }
        } message: {
            Text(massError ?? "")
        }
        .onDisappear {
            GalleryPhotoLibrary.shared.resetPreheatWindow()
            massTask?.cancel()
            smartCullTask?.cancel()
            cleanupMassTempDirectory()
            // closePhoto() already tears down the editor; only reset here when the whole Gallery
            // was dismissed while a photo was still open.
            if selectedAsset != nil {
                darkroom?.resetForDismissal()
            }
        }
    }

    private var isSelectingBarVisible: Bool {
        isSelecting && selectedAsset == nil
    }

    // MARK: - Single 44 pt header bar

    private var headerBar: some View {
        Group {
            if isSelecting {
                selectionHeaderBar
            } else {
                HStack(spacing: ThemeTokens.Spacing.sm) {
                    RamsIconButton(
                        label: "Close gallery",
                        action: onClose
                    ) {
                        Image(systemName: "xmark")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    Spacer(minLength: 4)
                    filterSwitch
                    Spacer(minLength: 4)
                    Text(visibleAssets.count.formatted())
                        .font(ThemeTokens.monoDigits(.footnote, weight: .medium))
                        .foregroundStyle(ThemeTokens.graphite)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .accessibilityLabel(countAccessibilityLabel)
                    headerTextButton("Select", label: "Select photos") {
                        beginSelection()
                    }
                }
            }
        }
        .padding(.horizontal, ThemeTokens.Layout.screenPadding)
        .frame(height: ThemeTokens.Layout.minTouchTarget)
        .background(ThemeTokens.chassis)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }

    private var selectionHeaderBar: some View {
        HStack(spacing: ThemeTokens.Spacing.sm) {
            headerTextButton("Cancel", label: "Cancel selection") {
                endSelection()
            }
            Spacer(minLength: 4)
            Text("\(selectedIDs.count) Selected")
                .font(ThemeTokens.monoDigits(.footnote, weight: .semibold))
                .foregroundStyle(ThemeTokens.boneWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityLabel("\(selectedIDs.count) selected")
            Spacer(minLength: 4)
            headerTextButton("Select All", label: "Select all visible photos") {
                selectedIDs = Set(visibleAssets.map(\.localIdentifier))
            }
            headerTextButton("Clear", label: "Clear selection") {
                selectedIDs.removeAll()
                showsSmartCullStrip = false
            }
        }
    }

    private func headerTextButton(
        _ title: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(ThemeTokens.monoDigits(.caption, weight: .semibold))
                .foregroundStyle(ThemeTokens.boneWhite)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, ThemeTokens.Spacing.xs)
                .frame(minWidth: ThemeTokens.Layout.minTouchTarget, minHeight: ThemeTokens.Layout.minTouchTarget)
                .contentShape(Rectangle())
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(label)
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
                            isSelecting: isSelecting,
                            isSelected: selectedIDs.contains(asset.localIdentifier),
                            onTap: {
                                if isSelecting {
                                    toggleSelection(asset.localIdentifier)
                                } else {
                                    openPhoto(asset)
                                }
                            }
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

    // MARK: - Stage 12B Multi-Select, Mass Actions & Smart Pick

    private var selectedAssets: [PHAsset] {
        visibleAssets.filter { selectedIDs.contains($0.localIdentifier) }
    }

    private func beginSelection() {
        showsSmartCullStrip = false
        smartCullScores = []
        selectedIDs.removeAll()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            isSelecting = true
        }
    }

    private func endSelection() {
        resetSelectionUI()
        cancelMassTask()
    }

    private func resetSelectionUI() {
        smartCullTask?.cancel()
        isScoringSmartPick = false
        showsSmartCullStrip = false
        smartCullScores = []
        selectedIDs.removeAll()
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
            isSelecting = false
        }
    }

    private func toggleSelection(_ id: String) {
        if selectedIDs.contains(id) {
            selectedIDs.remove(id)
        } else {
            selectedIDs.insert(id)
        }
        showsSmartCullStrip = false
    }

    private func sessionLinksByAsset() -> [String: UUID] {
        var links: [String: UUID] = [:]
        for (assetID, link) in sessionLinks {
            links[assetID] = link.sessionId
        }
        return links
    }

    private func startBatch(
        runner: GalleryBatchRunner,
        items: [BatchRenderItem],
        title: String,
        onDone: @escaping @MainActor (BatchRenderProgress) -> Void
    ) {
        let previous = massTask
        previous?.cancel()
        let coordinator = BatchRenderCoordinator(depthLifecycle: .live)
        let token = batchProgress.begin(title: title, total: items.count)
        massTask = Task { @MainActor in
            // Serialize behind any cancelled batch so its Depth Pro 2 teardown cannot race ours.
            _ = await previous?.value
            guard !Task.isCancelled, token == batchProgress.generation else { return }
            let progress = await coordinator.run(items: items, runner: runner) { update in
                batchProgress.update(update, generation: token)
            }
            guard !Task.isCancelled, token == batchProgress.generation else { return }
            batchProgress.update(progress, generation: token)
            batchProgress.isRunning = false
            if progress.failedCount > 0 {
                massError = "\(progress.failedCount) of \(progress.total) photos couldn't be processed."
            }
            onDone(progress)
            if token == batchProgress.generation {
                massTask = nil
            }
        }
    }

    /// Determines which selected items genuinely need Depth Pro 2 for an export batch: a linked
    /// session with an optical lens (not Film Only / Lens: None) and no cached depth map. Plain
    /// Photos items export neutral and never trigger a Depth Pro 2 load.
    private func batchItems(for targets: [PHAsset], exporting: Bool) async -> [BatchRenderItem] {
        guard exporting else {
            return targets.map { BatchRenderItem(id: $0.localIdentifier, requiresDepth: false) }
        }
        let summaries = (try? await sessionStore.listSessions()) ?? []
        var depthBySession: [UUID: Bool] = [:]
        var recordBySession: [UUID: DarkroomSessionRecord] = [:]
        for summary in summaries {
            recordBySession[summary.record.id] = summary.record
            depthBySession[summary.record.id] = summary.hasDepth
        }
        return targets.map { asset in
            var requiresDepth = false
            if let sessionId = sessionLinks[asset.localIdentifier]?.sessionId,
               let record = recordBySession[sessionId] {
                let usesOptical = !CameraNoneSelection.isNone(record.lensId) && record.pipelineMode != .filmOnly
                // Stage 13A: Mist lazily requires Depth Pro 2 even when Lens: None; Hair Matte only
                // runs with an optical lens (strictly bypassed for Lens: None).
                let needsDepth = usesOptical || record.mistDensity > 0.001
                requiresDepth = needsDepth && !(depthBySession[sessionId] ?? false)
            }
            return BatchRenderItem(id: asset.localIdentifier, requiresDepth: requiresDepth)
        }
    }

    private func applyBatchEdit(look: CopiedLook, categories: CopiedLookCategories) {
        let targets = selectedAssets
        guard !targets.isEmpty else { return }
        let runner = GalleryBatchRunner(
            assets: targets,
            sessionLinks: sessionLinksByAsset(),
            operation: .edit(look: look, categories: categories)
        )
        let items = targets.map { BatchRenderItem(id: $0.localIdentifier, requiresDepth: false) }
        startBatch(runner: runner, items: items, title: "Editing") { _ in
            Task { await refreshSessionLinks() }
        }
    }

    private func exportSelectedToPhotos() {
        let targets = selectedAssets
        guard !targets.isEmpty else { return }
        let links = sessionLinksByAsset()
        Task { @MainActor in
            let items = await batchItems(for: targets, exporting: true)
            let runner = GalleryBatchRunner(
                assets: targets,
                sessionLinks: links,
                operation: .exportToPhotos(look: nil, categories: .all)
            )
            startBatch(runner: runner, items: items, title: "Exporting") { progress in
                if progress.failedCount == 0 {
                    resetSelectionUI()
                }
                Task { await refreshSessionLinks() }
            }
        }
    }

    private func shareSelected() {
        let targets = selectedAssets
        guard !targets.isEmpty else { return }
        let links = sessionLinksByAsset()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CineGlassMassShare-\(UUID().uuidString)", isDirectory: true)
        massTempDirectory = directory
        Task { @MainActor in
            let items = await batchItems(for: targets, exporting: true)
            let runner = GalleryBatchRunner(
                assets: targets,
                sessionLinks: links,
                operation: .exportToFiles(look: nil, categories: .all, directory: directory)
            )
            startBatch(runner: runner, items: items, title: "Exporting") { progress in
                let urls = runner.exportedURLs
                if progress.failedCount == 0, !urls.isEmpty {
                    massShareItem = MassShareItem(items: urls)
                } else {
                    cleanupMassTempDirectory()
                }
            }
        }
    }

    private func cancelMassTask() {
        guard let task = massTask else {
            batchProgress.reset()
            cleanupMassTempDirectory()
            return
        }
        task.cancel()
        let token = batchProgress.generation
        Task { @MainActor in
            _ = await task.value
            guard token == batchProgress.generation else { return }
            batchProgress.reset()
            cleanupMassTempDirectory()
            if massTask != nil, token == batchProgress.generation {
                massTask = nil
            }
        }
    }

    private func cleanupMassTempDirectory() {
        if let directory = massTempDirectory {
            try? FileManager.default.removeItem(at: directory)
            massTempDirectory = nil
        }
    }

    private func runSmartPick() {
        let targets = selectedIDs.isEmpty ? Array(visibleAssets.prefix(SmartCullEngine.maximumBatchCount)) : selectedAssets
        guard !targets.isEmpty else { return }
        smartCullTask?.cancel()
        showsSmartCullStrip = true
        isScoringSmartPick = true
        smartCullScores = []
        smartCullTopCount = 0
        smartCullTask = Task { @MainActor in
            let scores = await SmartCullEngine.shared.scoreAssets(targets)
            guard !Task.isCancelled else { return }
            smartCullScores = scores
            smartCullTopCount = scores.isEmpty ? 0 : max(1, Int(ceil(Double(scores.count) * 0.4)))
            isScoringSmartPick = false
        }
    }

    private func selectSmartCullKeepers() {
        selectedIDs = Set(SmartCullMath.partition(smartCullScores, topCount: smartCullTopCount).keepers)
    }

    private func selectSmartCullRest() {
        selectedIDs = Set(SmartCullMath.partition(smartCullScores, topCount: smartCullTopCount).rejects)
    }

    private var massDeleteConfirmation: some View {
        ZStack {
            ThemeTokens.opticalCanvas.opacity(0.72)
                .ignoresSafeArea()
                .onTapGesture { showsMassDeleteConfirmation = false }
                .accessibilityHidden(true)
            VStack(spacing: ThemeTokens.Spacing.md) {
                Text("Delete \(selectedIDs.count) Photos?")
                    .font(.system(.headline, weight: .semibold))
                    .foregroundStyle(ThemeTokens.boneWhite)
                    .multilineTextAlignment(.center)
                Text("This removes the selected photos from your Photos library.")
                    .font(.footnote)
                    .foregroundStyle(ThemeTokens.graphite)
                    .multilineTextAlignment(.center)
                HStack(spacing: ThemeTokens.Spacing.sm) {
                    massConfirmButton(
                        title: "Cancel",
                        label: "Cancel delete",
                        fill: ThemeTokens.tactileKey,
                        color: ThemeTokens.boneWhite
                    ) {
                        showsMassDeleteConfirmation = false
                    }
                    massConfirmButton(
                        title: "Delete",
                        label: "Confirm delete selected photos",
                        fill: ThemeTokens.instrumentRed,
                        color: ThemeTokens.boneWhite
                    ) {
                        showsMassDeleteConfirmation = false
                        performMassDelete()
                    }
                }
            }
            .padding(ThemeTokens.Spacing.xl)
            .background(ThemeTokens.recessedWell, in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.card, style: .continuous))
            .padding(ThemeTokens.Spacing.xl)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) { showsMassDeleteConfirmation = false }
    }

    private func massConfirmButton(
        title: String,
        label: String,
        fill: Color,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.body, weight: .semibold))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity, minHeight: ThemeTokens.Layout.minTouchTarget)
                .background(fill, in: RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: ThemeTokens.Radius.key, style: .continuous))
        }
        .buttonStyle(CineGlassPressStyle())
        .accessibilityLabel(label)
    }

    private func performMassDelete() {
        let targets = selectedAssets
        guard !targets.isEmpty else { return }
        let ids = Set(targets.map(\.localIdentifier))
        let linkedSessionIDs = targets.compactMap { sessionLinks[$0.localIdentifier]?.sessionId }
        Task { @MainActor in
            let success = await GalleryPhotoLibrary.shared.delete(targets)
            guard success else {
                massError = "Couldn't delete the selected photos. Check Photos permission."
                return
            }
            assets.removeAll { ids.contains($0.localIdentifier) }
            for id in ids {
                sessionLinks.removeValue(forKey: id)
            }
            for sessionId in linkedSessionIDs {
                try? await sessionStore.deleteSession(id: sessionId)
            }
            GalleryPhotoLibrary.shared.resetPreheatWindow()
            endSelection()
        }
    }
}
