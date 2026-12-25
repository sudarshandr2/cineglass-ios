import CoreGraphics
import Foundation
import Observation
import UIKit

/// MainActor coordinator for the Stage 7 Darkroom editor.
///
/// Owns the non-destructive edit parameters of the open session (lens, virtual aperture,
/// tap-to-focus coordinate, film stock, Film Lab overrides, pipeline mode), browses and imports
/// sessions from `DarkroomSessionStore`, saves custom recipes through `PresetStore`, runs
/// debounced `.interactivePreview` renders through `MasterRenderCoordinator` with
/// generation-token cancellation, and drives `.fullCinemaExport` with live `OpticalStageProgress`
/// streaming into `RenderProgressHUD` before saving to Photos via `PhotoKitSaver`.
@MainActor
@Observable
final class DarkroomState {
    /// Debounce window for interactive previews (PLAN.md §4.1 target ~80–150 ms).
    static let previewDebounceMilliseconds = 110
    /// Interactive preview long-edge limit (`.interactivePreview` tier).
    static let previewMaxLongEdge = 1024
    /// Long-edge size of decoded "Before" / preview images kept in memory.
    static let displayImageMaxPixelSize: CGFloat = 1600
    /// Full Cinema Export optical stage count (PLAN.md §4.2).
    static let opticalStageCount = 23

    /// Equatable fingerprint of everything that changes the rendered image. The editor observes
    /// `renderSignature` with `.onChange` and calls `schedulePreview()` — sliders and pickers bind
    /// directly to the stored properties, so no `Binding(get:set:)` is needed anywhere.
    struct RenderSignature: Equatable {
        var sessionId: UUID?
        var lensId: String
        var aperture: Double
        var focusPoint: FocusPointRecord?
        var filmStockId: String
        var pipelineMode: PipelineMode
        var lab: FilmLabSettings
    }

    // MARK: - Dependencies

    let lenses: [LensProfile]
    /// Complete 26-lens catalog (6 calibrated legacy + 20 Surface & Stop patent lenses).
    let lensCatalog: [LensProfile]
    /// Legacy 4-stock Film V2 roster (kept intact for Stage 4 parity + existing tests).
    let filmStocks: [FilmStockProfile]
    /// Stage 9B complete 23-stock calibrated catalog (4 legacy + 19 new) used for discovery and
    /// by-id binding end-to-end.
    let filmCatalog: [FilmStockProfile]
    let sessionStore: DarkroomSessionStore
    let presetStore: PresetStore
    let photoSaver: PhotoKitSaver
    let haptics: HapticsEngine
    let coordinator: MasterRenderCoordinator?
    let modelInstaller: ModelInstallerModel

    // MARK: - Library

    private(set) var sessions: [DarkroomSessionSummary] = []
    private(set) var recipes: [CineGlassRecipe] = []
    private(set) var isLoadingLibrary = false
    private(set) var totalSessionBytes: Int64 = 0

    // MARK: - Active session

    private(set) var activeSessionId: UUID?
    private(set) var activeRecord: DarkroomSessionRecord?
    private(set) var isOpeningSession = false
    private(set) var isImportingPhoto = false
    private(set) var isEstimatingDepth = false
    /// Unrendered original photo (capture companion HEIF, or the imported photo itself).
    private(set) var sourcePreviewImage: UIImage?
    /// Latest rendered preview (Optical 23 + Film V2 at the interactive tier).
    private(set) var renderedImage: UIImage?
    private(set) var imageAspectRatio: CGFloat = 3.0 / 2.0
    private(set) var depthMap: MetricDepthMap?
    private(set) var depthSourceLabel = "Preparing…"
    /// Live Depth Pro 2 runtime snapshot (load state, ms, source, memory estimate).
    private(set) var depthRuntime = DepthEngineRuntimeSnapshot.idle
    private(set) var fullPixelWidth = 0
    private(set) var fullPixelHeight = 0

    // MARK: - Edit parameters (bindable directly from the editing tabs)

    var selectedLensId: String
    var aperture: Double = 2.8
    var focusPoint: FocusPointRecord?
    var focusDistanceMeters: Double?
    var selectedFilmStockId: String
    var pipelineMode: PipelineMode = .cinemaFull

    // Film Lab (Film V2) — non-optional UI mirrors; `*IsManual == false` ⇒ automatic timing.
    var negativeExposureIsManual = false
    /// Manual negative exposure offset in stops (`-3 ... +3`).
    var negativeExposureEV: Double = 0
    var printerLightsAreManual = false
    /// R/G/B printer lights on the 0…50 cinema scale (neutral 25/25/25).
    var printerLightRed: Double = 25
    var printerLightGreen: Double = 25
    var printerLightBlue: Double = 25
    var printContrastIsManual = false
    var printContrast: Double = 1.0
    /// Halation multiplier on the stock strength (`0...2`, `1.0` = stock profile).
    var halationScale: Double = 1.0
    /// Negative-space grain sigma multiplier (`0...2`, `1.0` = stock profile).
    var grainScale: Double = 1.0
    var grainEnabled = true
    var negativeFadeEnabled = false
    var printFadeEnabled = false
    /// Stage 9B working aspect crop (`.native` = full uncropped sensor frame).
    var selectedAspectRatio: AspectRatioOption = .native
    /// Orientation assumed when resolving the orientation-aware export crop.
    var exportOrientation: CameraInterfaceOrientation = .portrait

    /// Persisted Stage 9B non-destructive Chromagraph sidecar for the open session.
    var activeFilmEditSidecar: FilmEditSidecar? {
        activeRecord?.filmEditSidecar
    }

    // MARK: - Preview / export state

    private(set) var isRendering = false
    private(set) var previewRenderMilliseconds: Double?
    private(set) var previewErrorMessage: String?
    /// Monotonic request token: only the render matching the newest generation may publish.
    private(set) var previewGeneration = 0
    /// Generation of the most recently published preview.
    private(set) var lastRenderedGeneration = 0
    /// Metric focus distance (meters) sampled at `focusPoint` for the reticle readout.
    private(set) var resolvedFocusDistanceMeters: Double?
    private(set) var isExporting = false
    private(set) var exportProgress: RenderProgressState?
    private(set) var exportErrorMessage: String?
    private(set) var exportSuccessMessage: String?
    private(set) var lastExportMilliseconds: Double?
    private(set) var lastExportPixelWidth = 0
    private(set) var lastExportPixelHeight = 0
    var errorMessage: String?
    var noticeMessage: String?
    var isCompareEnabled = false
    var activeTab: DarkroomTab = .lens

    // MARK: - Internal state

    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var exportPhaseTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var depthRuntimeTask: Task<Void, Never>?
    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var openGeneration = 0
    @ObservationIgnored private var exportGeneration = 0
    @ObservationIgnored private var previewSource: LinearPreviewSource?
    @ObservationIgnored private var activeSourceData: Data?
    @ObservationIgnored private var activeCompanionData: Data?
    @ObservationIgnored private var activeSourceFormat: DarkroomSessionRecord.SourceFormat = .jpeg
    @ObservationIgnored private var activeBaseMetadata: CaptureMetadata?
    @ObservationIgnored private var sceneIlluminantKelvinOverride: Double?
    @ObservationIgnored private var lastPersistedSignature: RenderSignature?
    @ObservationIgnored private var lastPersistedSessionId: UUID?

    init(
        lenses: [LensProfile]? = nil,
        lensCatalog: [LensProfile]? = nil,
        filmStocks: [FilmStockProfile]? = nil,
        filmCatalog: [FilmStockProfile]? = nil,
        sessionStore: DarkroomSessionStore = .shared,
        presetStore: PresetStore = .shared,
        photoSaver: PhotoKitSaver = .shared,
        haptics: HapticsEngine = .shared,
        coordinator: MasterRenderCoordinator? = MasterRenderCoordinator.shared,
        modelInstaller: ModelInstallerModel = .shared
    ) {
        let loadedLenses = lenses ?? LensProfileLoader.loadAll(from: .main)
        let loadedStocks = filmStocks ?? FilmStockLoader.loadAll(from: .main)
        self.lenses = loadedLenses
        self.lensCatalog = lensCatalog ?? LensProfileLoader.loadAllCatalog(from: .main)
        self.filmStocks = loadedStocks
        self.filmCatalog = filmCatalog ?? FilmStockLoader.loadCatalog(from: .main)
        self.sessionStore = sessionStore
        self.presetStore = presetStore
        self.photoSaver = photoSaver
        self.haptics = haptics
        self.coordinator = coordinator
        self.modelInstaller = modelInstaller
        let defaultLens = loadedLenses.first(where: { $0.id == "hc_80_f28" }) ?? loadedLenses.first
        self.selectedLensId = defaultLens?.id ?? ""
        self.aperture = defaultLens?.defaultAperture ?? 2.8
        self.selectedFilmStockId = loadedStocks.first?.id ?? FilmStockOption.default.rawValue
        if let stock = loadedStocks.first {
            self.negativeFadeEnabled = stock.negativeFade.enabled
            self.printFadeEnabled = stock.printFade.enabled
        }
    }

    deinit {
        previewTask?.cancel()
        exportPhaseTask?.cancel()
        noticeTask?.cancel()
    }

    // MARK: - Derived state

    var selectedLens: LensProfile? {
        lenses.first { $0.id == selectedLensId }
            ?? lensCatalog.first { $0.id == selectedLensId }
            ?? lenses.first
    }

    /// Active film stock bound directly by `FilmStockProfile.id` (no silent vision3 fallback).
    var selectedFilmStock: FilmStockProfile? {
        filmCatalog.first { $0.id == selectedFilmStockId }
            ?? filmStocks.first { $0.id == selectedFilmStockId }
    }

    var hasActiveSession: Bool { activeSessionId != nil }

    var apertureRange: ClosedRange<Double> {
        CameraControlState.apertureRange(for: selectedLens)
    }

    var canExport: Bool {
        hasActiveSession && !isExporting && !isOpeningSession
            && (coordinator != nil || activeRecord?.filmEditSidecar != nil)
    }

    /// Persists a non-destructive Chromagraph sidecar update for the open session.
    func updateFilmEditSidecar(_ sidecar: FilmEditSidecar?) async {
        guard let sessionId = activeSessionId else { return }
        do {
            let updated = try await sessionStore.storeFilmEditSidecar(id: sessionId, sidecar: sidecar)
            guard sessionId == activeSessionId else { return }
            activeRecord = updated
        } catch {
            noticeMessage = "Couldn't save Chromagraph edits."
        }
    }

    var displayedRenderedImage: UIImage? { renderedImage ?? sourcePreviewImage }

    var filmLabHasCustomTiming: Bool {
        negativeExposureIsManual
            || printerLightsAreManual
            || printContrastIsManual
            || abs(halationScale - 1.0) > 1e-6
            || abs(grainScale - 1.0) > 1e-6
            || !grainEnabled
    }

    /// Current Film Lab values converted to the persisted override model (`nil` = automatic).
    var effectiveLabSettings: FilmLabSettings {
        var settings = FilmLabSettings()
        settings.negativeExposureEV = negativeExposureIsManual ? negativeExposureEV : nil
        settings.printerLights = printerLightsAreManual
            ? SIMD3<Double>(printerLightRed, printerLightGreen, printerLightBlue)
            : nil
        settings.printContrast = printContrastIsManual ? printContrast : nil
        settings.halationScale = halationScale
        settings.grainScale = grainScale
        settings.grainEnabled = grainEnabled
        settings.negativeFade = negativeFadeEnabled
        settings.printFade = printFadeEnabled
        settings.sceneIlluminantKelvinOverride = sceneIlluminantKelvinOverride
        return settings
    }

    var renderSignature: RenderSignature {
        RenderSignature(
            sessionId: activeSessionId,
            lensId: selectedLensId,
            aperture: aperture,
            focusPoint: focusPoint,
            filmStockId: selectedFilmStockId,
            pipelineMode: pipelineMode,
            lab: effectiveLabSettings
        )
    }

    // MARK: - Lifecycle

    /// Loads the library + recipes, starts the model installer observer, and opens
    /// `initialSessionId` when provided (e.g. the capture that was just saved).
    func start(initialSessionId: UUID? = nil) async {
        if !hasStarted {
            hasStarted = true
            await modelInstaller.start()
            let estimator = DepthPro2CoreMLEstimator.shared
            let runtimeStream = await estimator.runtimeStream()
            depthRuntimeTask?.cancel()
            depthRuntimeTask = Task { [weak self] in
                for await snapshot in runtimeStream {
                    guard !Task.isCancelled, let self else { break }
                    self.depthRuntime = snapshot
                }
            }
            depthRuntime = await estimator.runtimeSnapshot()
            await refreshLibrary()
        }
        if let initialSessionId, sessions.contains(where: { $0.id == initialSessionId }) {
            await openSession(id: initialSessionId)
        }
    }

    func refreshLibrary() async {
        isLoadingLibrary = true
        defer { isLoadingLibrary = false }
        let storedSessions = (try? await sessionStore.listSessions()) ?? []
        let storedRecipes = await presetStore.listRecipes()
        let bytes = await sessionStore.totalDiskUsageBytes()
        sessions = storedSessions
        recipes = storedRecipes
        totalSessionBytes = bytes
    }

    // MARK: - Open / close sessions

    /// Loads a saved session (record, original bytes, cached depth map, preview) and starts its
    /// first interactive render. Cached depth is reused immediately — no CoreML re-run on edit.
    func openSession(id: UUID) async {
        previewTask?.cancel()
        previewGeneration += 1
        openGeneration += 1
        let generation = openGeneration
        isOpeningSession = true
        previewErrorMessage = nil
        errorMessage = nil
        exportErrorMessage = nil
        exportSuccessMessage = nil
        defer {
            if generation == openGeneration {
                isOpeningSession = false
            }
        }
        do {
            let loaded = try await sessionStore.loadSession(id: id)
            guard generation == openGeneration else { return }
            applyLoadedSession(loaded)
            await loadDisplayImages(for: loaded, generation: generation)
            guard generation == openGeneration else { return }
            if coordinator != nil {
                await preparePreviewSource(generation: generation)
            }
        } catch {
            guard generation == openGeneration else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Leaves the open session and returns to the session browser.
    func closeSession() {
        previewTask?.cancel()
        previewGeneration += 1
        openGeneration += 1
        activeSessionId = nil
        activeRecord = nil
        activeSourceData = nil
        activeCompanionData = nil
        activeBaseMetadata = nil
        previewSource = nil
        sourcePreviewImage = nil
        renderedImage = nil
        depthMap = nil
        depthSourceLabel = "Preparing…"
        fullPixelWidth = 0
        fullPixelHeight = 0
        previewRenderMilliseconds = nil
        previewErrorMessage = nil
        isCompareEnabled = false
        isOpeningSession = false
        isRendering = false
        isEstimatingDepth = false
        focusPoint = nil
        focusDistanceMeters = nil
        resolvedFocusDistanceMeters = nil
        lastPersistedSignature = nil
        lastPersistedSessionId = nil
        selectedAspectRatio = .native
    }

    private func applyLoadedSession(_ loaded: LoadedDarkroomSession) {
        let record = loaded.record
        activeSessionId = record.id
        activeRecord = record
        activeSourceData = loaded.sourceData
        activeCompanionData = loaded.companionData
        activeSourceFormat = record.sourceFormat
        activeBaseMetadata = record.captureMetadata
        selectedLensId = record.lensId
        let savedLens = lenses.first(where: { $0.id == record.lensId })
            ?? lensCatalog.first(where: { $0.id == record.lensId })
            ?? lenses.first
        let range = CameraControlState.apertureRange(for: savedLens)
        aperture = min(max(record.aperture, range.lowerBound), range.upperBound)
        focusPoint = record.focusPoint
        focusDistanceMeters = record.focusDistanceMeters
        resolvedFocusDistanceMeters = record.focusDistanceMeters
        selectedFilmStockId = record.filmStockId
        pipelineMode = record.pipelineMode
        sceneIlluminantKelvinOverride = record.labTimingOverrides.sceneIlluminantKelvinOverride.map(Double.init)
        applyLabSettings(FilmLabSettings(record.labTimingOverrides))
        // Re-estimate a heuristic-plane cache when Depth Pro 2 has since been installed.
        var restoredDepth = loaded.depthMap
        if let map = restoredDepth, map.source == .heuristicFallback, modelInstaller.isReady {
            restoredDepth = nil
        }
        depthMap = restoredDepth
        depthSourceLabel = restoredDepth.map { Self.depthSourceLabel(for: $0.source) } ?? "Preparing…"
        renderedImage = loaded.previewJPEGData.flatMap { UIImage(data: $0) }
        previewRenderMilliseconds = nil
        previewSource = nil
        if record.pixelWidth > 0, record.pixelHeight > 0 {
            imageAspectRatio = CGFloat(record.pixelWidth) / CGFloat(record.pixelHeight)
        } else if let size = renderedImage?.size, size.height > 0 {
            imageAspectRatio = size.width / size.height
        }
        lastPersistedSignature = nil
        lastPersistedSessionId = record.id
    }

    private func loadDisplayImages(for loaded: LoadedDarkroomSession, generation: Int) async {
        let beforeData = loaded.companionData ?? loaded.sourceData
        if let beforeData {
            if let jpeg = await ThumbnailDecoder.shared.makeThumbnailJPEGData(
                from: beforeData,
                maxPixelSize: Self.displayImageMaxPixelSize
            ) {
                guard generation == openGeneration else { return }
                sourcePreviewImage = UIImage(data: jpeg)
            } else if let preview = loaded.previewJPEGData {
                guard generation == openGeneration else { return }
                sourcePreviewImage = UIImage(data: preview)
            }
        } else if let preview = loaded.previewJPEGData {
            guard generation == openGeneration else { return }
            sourcePreviewImage = UIImage(data: preview)
        }
        if renderedImage == nil {
            renderedImage = sourcePreviewImage
        }
    }

    /// Demosaics once at ≤1024 px and kicks the first interactive render (which also estimates
    /// depth on imported photos and caches it for every later edit).
    private func preparePreviewSource(generation: Int) async {
        guard let coordinator, let payload = makePayload() else { return }
        if depthMap == nil {
            isEstimatingDepth = true
        }
        do {
            let source = try await coordinator.makePreviewSource(
                payload: payload,
                maxLongEdge: Self.previewMaxLongEdge
            )
            guard generation == openGeneration else { return }
            previewSource = source
            fullPixelWidth = source.sourceWidth
            fullPixelHeight = source.sourceHeight
            if source.sourceWidth > 0, source.sourceHeight > 0 {
                imageAspectRatio = CGFloat(source.sourceWidth) / CGFloat(source.sourceHeight)
            }
            schedulePreview(debounceMilliseconds: 0)
        } catch {
            guard generation == openGeneration else { return }
            isEstimatingDepth = false
            previewErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    // MARK: - Editing actions

    func selectLens(_ lens: LensProfile) {
        guard selectedLensId != lens.id else { return }
        selectedLensId = lens.id
        let range = CameraControlState.apertureRange(for: lens)
        aperture = min(max(lens.defaultAperture, range.lowerBound), range.upperBound)
        haptics.play(.lensDetent)
    }

    func selectLens(id: String) {
        guard let lens = lensCatalog.first(where: { $0.id == id }) ?? lenses.first(where: { $0.id == id }) else {
            return
        }
        selectLens(lens)
    }

    /// Clamps the virtual aperture to the active lens's range (`open stop ... f/16`).
    func setAperture(_ value: Double) {
        let range = apertureRange
        let clamped = min(max(value.isFinite ? value : range.lowerBound, range.lowerBound), range.upperBound)
        if clamped != aperture {
            aperture = clamped
        }
    }

    /// Retroactive tap-to-focus: stores the normalized coordinate, samples the cached depth map
    /// for the metric focus distance readout, and lets the debounced preview re-render bokeh.
    func tapToFocus(at point: FocusPointRecord) {
        let clamped = FocusPointRecord(x: point.x, y: point.y)
        focusPoint = clamped
        refreshFocusDistanceFromDepth()
        haptics.play(.manualTick)
    }

    /// Convenience overload for raw normalized coordinates from the canvas gesture.
    func tapToFocus(normalizedX: Double, normalizedY: Double) {
        tapToFocus(at: FocusPointRecord(x: normalizedX, y: normalizedY))
    }

    /// Returns focus to frame center (tap-to-focus cleared).
    func clearFocusPoint() {
        focusPoint = nil
        focusDistanceMeters = nil
        resolvedFocusDistanceMeters = nil
    }

    /// Binds any of the 23 calibrated film stocks by `FilmStockProfile.id` (stocks 5–23 included).
    func selectFilmStock(id: String) {
        guard let stock = filmCatalog.first(where: { $0.id == id })
            ?? filmStocks.first(where: { $0.id == id }),
              selectedFilmStockId != id else { return }
        selectedFilmStockId = id
        negativeFadeEnabled = stock.negativeFade.enabled
        printFadeEnabled = stock.printFade.enabled
        haptics.play(.manualTick)
    }

    func setPipelineMode(_ mode: PipelineMode) {
        pipelineMode = mode
    }

    func resetFilmLab() {
        negativeExposureIsManual = false
        negativeExposureEV = 0
        printerLightsAreManual = false
        resetPrinterLights()
        printContrastIsManual = false
        printContrast = 1.0
        halationScale = 1.0
        grainScale = 1.0
        grainEnabled = true
        if let stock = selectedFilmStock {
            negativeFadeEnabled = stock.negativeFade.enabled
            printFadeEnabled = stock.printFade.enabled
        }
        haptics.play(.resetAuto)
    }

    /// Neutral `25/25/25` printer-light reset (cinema scale).
    func resetPrinterLights() {
        printerLightRed = 25
        printerLightGreen = 25
        printerLightBlue = 25
    }

    /// Applies a saved recipe to the current session and preview.
    func applyRecipe(_ recipe: CineGlassRecipe) {
        if lensCatalog.contains(where: { $0.id == recipe.lensId })
            || lenses.contains(where: { $0.id == recipe.lensId }) {
            selectedLensId = recipe.lensId
        }
        let range = CameraControlState.apertureRange(for: selectedLens)
        aperture = min(max(recipe.aperture, range.lowerBound), range.upperBound)
        if filmCatalog.contains(where: { $0.id == recipe.filmStockId })
            || filmStocks.contains(where: { $0.id == recipe.filmStockId }) {
            selectedFilmStockId = recipe.filmStockId
        }
        pipelineMode = recipe.pipelineMode
        applyLabSettings(FilmLabSettings(recipe.labTimingOverrides))
        haptics.play(.lensDetent)
    }

    /// Saves the current lens / aperture / stock / Film Lab / pipeline look as a named recipe
    /// (updates in place when the name already exists).
    @discardableResult
    func saveCurrentRecipe(named name: String) async -> CineGlassRecipe? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = PresetStoreError.emptyName.errorDescription
            return nil
        }
        do {
            let recipe = try await presetStore.saveRecipe(
                name: trimmed,
                lensId: selectedLensId,
                aperture: aperture,
                filmStockId: selectedFilmStockId,
                labTimingOverrides: effectiveLabSettings.toOverrides(),
                pipelineMode: pipelineMode
            )
            recipes = await presetStore.listRecipes()
            errorMessage = nil
            showNotice("Saved recipe “\(recipe.name)”.")
            haptics.play(.lensDetent)
            return recipe
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            return nil
        }
    }

    func deleteRecipe(_ recipe: CineGlassRecipe) async {
        do {
            _ = try await presetStore.deleteRecipe(id: recipe.id)
            recipes = await presetStore.listRecipes()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Deletes a session from disk (closing it first when it is the open one).
    func deleteSession(id: UUID) async {
        do {
            try await sessionStore.deleteSession(id: id)
            if activeSessionId == id {
                closeSession()
            }
            await refreshLibrary()
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func applyLabSettings(_ settings: FilmLabSettings) {
        negativeExposureIsManual = settings.negativeExposureEV != nil
        negativeExposureEV = min(
            max(settings.negativeExposureEV ?? 0, FilmLabSettings.minimumNegativeEV),
            FilmLabSettings.maximumNegativeEV
        )
        printerLightsAreManual = settings.printerLights != nil
        let lights = settings.printerLights ?? FilmLabSettings.neutralPrinterLights
        printerLightRed = min(max(lights.x, 0), 50)
        printerLightGreen = min(max(lights.y, 0), 50)
        printerLightBlue = min(max(lights.z, 0), 50)
        printContrastIsManual = settings.printContrast != nil
        printContrast = min(max(settings.printContrast ?? 1.0, FilmLabSettings.printContrastRange.lowerBound), FilmLabSettings.printContrastRange.upperBound)
        halationScale = settings.halationScale
        grainScale = settings.grainScale
        grainEnabled = settings.grainEnabled
        let stock = selectedFilmStock
        negativeFadeEnabled = settings.negativeFade ?? stock?.negativeFade.enabled ?? false
        printFadeEnabled = settings.printFade ?? stock?.printFade.enabled ?? false
        sceneIlluminantKelvinOverride = settings.sceneIlluminantKelvinOverride
    }

    // MARK: - Photo import (PhotosPicker)

    /// Imports photo bytes picked via `PhotosPicker` (ProRAW DNG, HEIF, or JPEG) as a new
    /// non-destructive session and opens it in the editor.
    func importPhoto(data: Data) async {
        guard !data.isEmpty else {
            errorMessage = "Couldn't read the selected photo."
            return
        }
        guard !isImportingPhoto else { return }
        isImportingPhoto = true
        errorMessage = nil
        defer { isImportingPhoto = false }
        let info = await PhotoImportInspector.shared.inspect(data)
            ?? PhotoImportInfo(pixelWidth: 0, pixelHeight: 0, focalLength35mm: nil)
        guard let lens = selectedLens ?? lenses.first else { return }
        let focal35 = info.focalLength35mm ?? lens.equivalentFocalLength35mm
        let shutter = CameraControlState.defaultShutterSeconds
        let iso = CameraControlState.defaultISO
        let baseMetadata = CaptureMetadata(
            lensID: lens.id,
            lensEngraving: lens.engravingLabel,
            exifFocalLength35mm: focal35,
            hardwareZoomFactor: 1.0,
            aperture: lens.defaultAperture,
            shutterSeconds: shutter,
            iso: iso,
            ev100: Self.ev100(aperture: lens.defaultAperture, shutterSeconds: shutter, iso: iso),
            focusMode: .auto,
            focusDistanceMeters: nil,
            whiteBalanceKelvin: nil,
            whiteBalanceTint: nil,
            timestamp: Date()
        )
        do {
            let record = try await sessionStore.importPhotoSession(
                imageData: data,
                metadata: baseMetadata,
                lensId: lens.id,
                aperture: lens.defaultAperture,
                filmStockId: selectedFilmStock?.id ?? selectedFilmStockId,
                labTimingOverrides: LabTimingOverrides(),
                pipelineMode: .cinemaFull,
                pixelWidth: info.pixelWidth,
                pixelHeight: info.pixelHeight
            )
            await refreshLibrary()
            await openSession(id: record.id)
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    // MARK: - Debounced interactive preview

    /// Cancels any in-flight preview task, bumps the generation token, and renders the newest
    /// state after `debounceMilliseconds` through `MasterRenderCoordinator` at
    /// `.interactivePreview` (≤1024 px, cached depth, 64/48 gather samples, RL skipped).
    func schedulePreview(debounceMilliseconds: Int = DarkroomState.previewDebounceMilliseconds) {
        guard activeSessionId != nil else { return }
        previewGeneration += 1
        let generation = previewGeneration
        previewTask?.cancel()
        previewTask = Task { [weak self] in
            if debounceMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(debounceMilliseconds))
            }
            guard !Task.isCancelled, let self else { return }
            await self.runPreview(generation: generation)
        }
    }

    private func runPreview(generation: Int) async {
        guard generation == previewGeneration,
              let sessionId = activeSessionId,
              let coordinator,
              let lens = selectedLens,
              let stock = selectedFilmStock,
              let source = previewSource else {
            return
        }
        isRendering = true
        previewErrorMessage = nil
        defer {
            if generation == previewGeneration {
                isRendering = false
            }
        }
        let request = makeRenderRequest(
            lens: lens,
            stock: stock,
            tier: .interactivePreview,
            width: source.width,
            height: source.height
        )
        do {
            let result = try await coordinator.renderLinear(
                linearRGB: source.rgb,
                width: source.width,
                height: source.height,
                depthMap: depthMap,
                metadata: nil,
                request: request
            )
            // Generation-token safety: a newer edit or a closed session discards this result.
            guard generation == previewGeneration, !Task.isCancelled, activeSessionId == sessionId else {
                return
            }
            renderedImage = UIImage(cgImage: result.cgImage)
            previewRenderMilliseconds = result.totalMilliseconds
            lastRenderedGeneration = generation
            absorbDepth(result.depthMap, sessionId: sessionId)
            await persistCurrentEdits(previewImage: renderedImage)
        } catch {
            guard generation == previewGeneration else { return }
            isEstimatingDepth = false
            previewErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Stores a freshly estimated depth map (first render of an imported photo) in memory, samples
    /// the focus distance readout, and caches it on disk for every later edit.
    private func absorbDepth(_ map: MetricDepthMap?, sessionId: UUID) {
        isEstimatingDepth = false
        guard let map else {
            depthSourceLabel = depthMap.map { Self.depthSourceLabel(for: $0.source) } ?? "Preparing…"
            return
        }
        depthSourceLabel = Self.depthSourceLabel(for: map.source)
        let needsCache = depthMap == nil
            || depthMap?.source != map.source
            || depthMap?.width != map.width
            || depthMap?.height != map.height
        guard needsCache else { return }
        depthMap = map
        refreshFocusDistanceFromDepth()
        Task { [weak self] in
            try? await self?.sessionStore.storeDepthMap(id: sessionId, depthMap: map)
        }
    }

    private func persistCurrentEdits(previewImage: UIImage?) async {
        guard let sessionId = activeSessionId else { return }
        let signature = renderSignature
        let previewData = previewImage?.jpegData(compressionQuality: 0.82)
        do {
            let updated = try await sessionStore.updateSessionParams(
                id: sessionId,
                lensId: selectedLensId,
                aperture: aperture,
                focusPoint: focusPoint,
                focusDistanceMeters: focusDistanceMeters,
                filmStockId: selectedFilmStockId,
                labTimingOverrides: effectiveLabSettings.toOverrides(),
                pipelineMode: pipelineMode,
                previewJPEGData: previewData
            )
            guard sessionId == activeSessionId else { return }
            activeRecord = updated
            lastPersistedSignature = signature
            lastPersistedSessionId = sessionId
            if let index = sessions.firstIndex(where: { $0.id == sessionId }) {
                let previewURL: URL?
                if previewData != nil {
                    previewURL = sessionStore.rootDirectory
                        .appendingPathComponent(sessionId.uuidString, isDirectory: true)
                        .appendingPathComponent(DarkroomSessionStore.previewFileName)
                } else {
                    previewURL = sessions[index].previewURL
                }
                sessions[index] = DarkroomSessionSummary(
                    record: updated,
                    previewURL: previewURL ?? sessions[index].previewURL,
                    totalBytes: sessions[index].totalBytes,
                    hasDepth: sessions[index].hasDepth || depthMap != nil
                )
            } else {
                await refreshLibrary()
            }
        } catch {
            // Persistence failures never drop the on-screen render; the next edit retries.
        }
    }

    // MARK: - Full Cinema Export

    /// Runs `.fullCinemaExport` (full resolution, all 23 optical stages + Film V2 Steps 1–15),
    /// streams `OpticalStageProgress` into `exportProgress` (→ `RenderProgressHUD`), encodes with
    /// full lens + film EXIF metadata, and saves directly to Photos via `PhotoKitSaver`.
    func exportToPhotos() async {
        guard !isExporting else { return }
        // Stage 9B: when the open DNG session carries a Chromagraph `FilmEditSidecar`, export
        // through the scene-linear decoder + Chromagraph film graph (Display P3 10-bit HEIC).
        if activeSourceFormat == .dng, activeRecord?.filmEditSidecar != nil {
            exportGeneration += 1
            await exportChromagraphSidecar(generation: exportGeneration)
            return
        }
        guard let coordinator else {
            exportErrorMessage = MasterRenderError.metalUnavailable.errorDescription
            return
        }
        guard let sessionId = activeSessionId, let lens = selectedLens, let stock = selectedFilmStock,
              let payload = makePayload() else {
            exportErrorMessage = "Open a session before exporting."
            return
        }
        ActionBreadcrumb.write("export:prepare")
        // Free the resident CoreML Depth Pro 2 model BEFORE `.fullCinemaExport` allocates
        // full-resolution Metal textures: depth is already cached, so CoreML RAM never overlaps
        // the optical/film render heaps.
        if depthMap != nil {
            let estimator = DepthPro2CoreMLEstimator.shared
            await estimator.unloadModel()
            depthRuntime = await estimator.runtimeSnapshot()
        }
        exportGeneration += 1
        let generation = exportGeneration
        isExporting = true
        exportErrorMessage = nil
        exportSuccessMessage = nil
        exportPhaseTask?.cancel()
        exportProgress = RenderProgressState(
            phase: .optical,
            stage: 1,
            total: Self.opticalStageCount,
            label: "Preparing Full-Resolution Render"
        )
        haptics.play(.shutterPress)
        defer {
            if generation == exportGeneration {
                isExporting = false
                exportProgress = nil
                ActionBreadcrumb.finish()
            }
        }
        do {
            let request = makeRenderRequest(
                lens: lens,
                stock: stock,
                tier: .fullCinemaExport,
                width: fullPixelWidth,
                height: fullPixelHeight
            )
            ActionBreadcrumb.write("export:render")
            let result = try await coordinator.render(
                payload: payload,
                request: request,
                cachedDepthMap: depthMap,
                progress: { [weak self] event in
                    Task { @MainActor [weak self] in
                        self?.handleExportProgress(event, generation: generation)
                    }
                }
            )
            guard generation == exportGeneration else { return }
            exportPhaseTask?.cancel()
            if let map = result.depthMap, depthMap == nil {
                depthMap = map
                depthSourceLabel = Self.depthSourceLabel(for: map.source)
                refreshFocusDistanceFromDepth()
                try? await sessionStore.storeDepthMap(id: sessionId, depthMap: map)
            }
            guard result.encodedData != nil else {
                throw MasterRenderError.encodingFailed
            }
            ActionBreadcrumb.write("export:encode")
            // Stage 9B working aspect crop: reframes the exported HEIF/JPEG while the full
            // uncropped RAW DNG stays in DarkroomSessionStore.
            let exportData = try croppedMasterExportData(result: result, lens: lens, stock: stock)
            exportProgress = .savingPhase
            ActionBreadcrumb.write("export:save")
            try await photoSaver.save(encodedData: exportData)
            guard generation == exportGeneration else { return }
            lastExportMilliseconds = result.totalMilliseconds
            lastExportPixelWidth = result.width
            lastExportPixelHeight = result.height
            let megapixels = Double(result.width * result.height) / 1_000_000.0
            let megapixelText = megapixels.formatted(.number.precision(.fractionLength(1)).grouping(.never))
            exportSuccessMessage = "Saved to Photos · \(result.width)×\(result.height) (\(megapixelText) MP) · \(Int(result.totalMilliseconds.rounded())) ms"
            haptics.play(.lensDetent)
        } catch let error as PhotoKitSaveError {
            guard generation == exportGeneration else { return }
            exportErrorMessage = error.errorDescription ?? "Couldn't save to Photos."
        } catch {
            guard generation == exportGeneration else { return }
            exportErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func handleExportProgress(_ event: OpticalStageProgress, generation: Int) {
        guard generation == exportGeneration, isExporting else { return }
        ActionBreadcrumb.write("export:stage-\(event.stage)")
        exportProgress = RenderProgressState(opticalEvent: event)
        guard event.stage >= event.total else { return }
        // Stage 23 is the final optical pass; Film V2 Steps 6–15 run immediately after it.
        exportPhaseTask?.cancel()
        exportPhaseTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self, self.exportGeneration == generation, self.isExporting else {
                return
            }
            ActionBreadcrumb.write("export:film")
            self.exportProgress = .filmPhase
        }
    }

    // MARK: - Stage 9B Chromagraph sidecar export & working aspect crop

    /// Exports the open DNG session through the non-destructive Chromagraph film graph:
    /// untouched `raw.dng` -> `SceneLinearDecoder` (ACEScg scene-linear) -> `FilmPipelineEngine`
    /// -> optional working aspect crop -> Display P3 10-bit HEIC/JPEG with rewritten EXIF.
    private func exportChromagraphSidecar(generation: Int) async {
        guard let sessionId = activeSessionId,
              let record = activeRecord,
              let sidecar = record.filmEditSidecar,
              let dngData = activeSourceData, !dngData.isEmpty,
              let lens = selectedLens,
              let stock = selectedFilmStock,
              let exporter = ChromagraphExporter.shared else {
            exportErrorMessage = ChromagraphExporterError.engineUnavailable.errorDescription
            return
        }
        ActionBreadcrumb.write("export:chromagraph-prepare")
        // Chromagraph export never needs CoreML depth: unload it before full-res GPU decode.
        let estimator = DepthPro2CoreMLEstimator.shared
        await estimator.unloadModel()
        depthRuntime = await estimator.runtimeSnapshot()
        isExporting = true
        exportErrorMessage = nil
        exportSuccessMessage = nil
        exportPhaseTask?.cancel()
        exportProgress = RenderProgressState(
            phase: .film,
            stage: 1,
            total: 1,
            label: "Chromagraph Scene-Linear Develop → Display P3"
        )
        haptics.play(.shutterPress)
        defer {
            if generation == exportGeneration {
                isExporting = false
                exportProgress = nil
                ActionBreadcrumb.finish()
            }
        }
        do {
            let metadata = resolvedMetadata(lens: lens)
            let tag = FilmExifTag(
                lensId: lens.id,
                filmStockId: stock.id,
                printStock: stock.printStock.name,
                printerLightsRGB: [25, 25, 25],
                pipeline: "Chromagraph"
            )
            let crop = AspectCropRequest(
                option: selectedAspectRatio,
                lensNativeGuide: lens.aspectRatioGuide,
                orientation: exportOrientation
            )
            ActionBreadcrumb.write("export:chromagraph-decode")
            let workingCap = MasterRenderCoordinator.fullExportWorkingLongEdge(
                totalPhysicalBytes: MemoryBudgetMonitor.current().totalPhysicalBytes
            )
            let result = try await exporter.export(
                dngData: dngData,
                label: "\(sessionId.uuidString).dng",
                sidecar: sidecar,
                metadata: metadata,
                filmTag: tag,
                lutCubeText: nil,
                maxLongEdge: CGFloat(workingCap),
                crop: crop
            )
            guard generation == exportGeneration else { return }
            exportProgress = .savingPhase
            ActionBreadcrumb.write("export:chromagraph-save")
            try await photoSaver.save(encodedData: result.encodedData)
            guard generation == exportGeneration else { return }
            lastExportMilliseconds = result.renderMilliseconds
            lastExportPixelWidth = result.width
            lastExportPixelHeight = result.height
            let megapixels = Double(result.width * result.height) / 1_000_000.0
            let megapixelText = megapixels.formatted(.number.precision(.fractionLength(1)).grouping(.never))
            exportSuccessMessage = "Saved to Photos · \(result.width)×\(result.height) (\(megapixelText) MP) · Display P3 · \(Int(result.renderMilliseconds.rounded())) ms"
            haptics.play(.lensDetent)
        } catch let error as PhotoKitSaveError {
            guard generation == exportGeneration else { return }
            exportErrorMessage = error.errorDescription ?? "Couldn't save to Photos."
        } catch {
            guard generation == exportGeneration else { return }
            exportErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Applies the working aspect-ratio crop to a full-cinema export when a non-native crop is
    /// selected and the rendered image is already upright for `exportOrientation`.
    private func croppedMasterExportData(
        result: MasterRenderResult,
        lens: LensProfile,
        stock: FilmStockProfile
    ) throws -> Data {
        guard selectedAspectRatio != .native, let original = result.encodedData else {
            return result.encodedData ?? Data()
        }
        let width = result.width
        let height = result.height
        let oriented = AspectCropper.orientedDimensions(width: width, height: height, orientation: exportOrientation)
        let geometry = AspectCropper.cropGeometry(
            pixelWidth: width,
            pixelHeight: height,
            option: selectedAspectRatio,
            lensNativeGuide: lens.aspectRatioGuide,
            orientation: exportOrientation
        )
        let rect = geometry.rect
        // Only crop directly when the render buffer already matches the upright orientation.
        guard oriented.width == width, oriented.height == height,
              rect.width < CGFloat(width) || rect.height < CGFloat(height),
              let cropped = result.cgImage.cropping(to: rect) else {
            return original
        }
        let tag = FilmExifTag(
            lensId: lens.id,
            filmStockId: stock.id,
            printStock: stock.printStock.name,
            printerLightsRGB: [25, 25, 25],
            pipeline: "Optical23+FilmV2"
        )
        let metadata = resolvedMetadata(lens: lens)
        return try PhotoKitSaver.encodeImageWithMetadata(cropped, metadata: metadata, filmTag: tag)
    }

    // MARK: - Request building

    private func makeRenderRequest(
        lens: LensProfile,
        stock: FilmStockProfile,
        tier: RenderQualityTier,
        width: Int,
        height: Int
    ) -> RenderRequest {
        var tapX: Int?
        var tapY: Int?
        if let point = focusPoint, width > 0, height > 0 {
            tapX = min(max(Int((point.x * Double(width)).rounded()), 0), max(width - 1, 0))
            tapY = min(max(Int((point.y * Double(height)).rounded()), 0), max(height - 1, 0))
        }
        return RenderRequest(
            mode: pipelineMode,
            stock: stock,
            lens: lens,
            aperture: aperture,
            manualFocalLengthMM: nil,
            manualFocusDistanceMeters: nil,
            focusTapX: tapX,
            focusTapY: tapY,
            overrides: effectiveLabSettings.toOverrides(),
            qualityTier: tier,
            applyGlare: true,
            applyDistortion: true
        )
    }

    /// Builds a `CapturedFramePayload` from the active session's original bytes with metadata
    /// rewritten for the currently selected lens, virtual aperture, and film stock.
    private func makePayload() -> CapturedFramePayload? {
        guard let data = activeSourceData, let lens = selectedLens else {
            return nil
        }
        let isRaw = activeSourceFormat == .dng
        return CapturedFramePayload(
            rawDNGData: isRaw ? data : nil,
            heifData: isRaw ? nil : data,
            depthMapData: nil,
            metadata: resolvedMetadata(lens: lens),
            pixelWidth: fullPixelWidth > 0 ? fullPixelWidth : (activeRecord?.pixelWidth ?? 0),
            pixelHeight: fullPixelHeight > 0 ? fullPixelHeight : (activeRecord?.pixelHeight ?? 0)
        )
    }

    /// Capture metadata rewritten for retroactive lens / aperture / film edits so exported EXIF
    /// (`ExifLensModel`, 35mm focal length, `FNumber`, JSON `UserComment`) reflects the look.
    private func resolvedMetadata(lens: LensProfile) -> CaptureMetadata {
        let base = activeBaseMetadata
        let shutter = base?.shutterSeconds ?? CameraControlState.defaultShutterSeconds
        let iso = base?.iso ?? CameraControlState.defaultISO
        return CaptureMetadata(
            lensID: lens.id,
            lensEngraving: lens.engravingLabel,
            exifFocalLength35mm: lens.equivalentFocalLength35mm,
            hardwareZoomFactor: base?.hardwareZoomFactor ?? 1.0,
            aperture: aperture,
            shutterSeconds: shutter,
            iso: iso,
            ev100: base?.ev100 ?? Self.ev100(aperture: aperture, shutterSeconds: shutter, iso: iso),
            focusMode: focusPoint == nil ? .auto : .manual,
            focusDistanceMeters: focusDistanceMeters ?? base?.focusDistanceMeters,
            whiteBalanceKelvin: base?.whiteBalanceKelvin,
            whiteBalanceTint: base?.whiteBalanceTint,
            timestamp: base?.timestamp ?? Date()
        )
    }

    // MARK: - Focus distance sampling

    /// Re-samples the cached depth map at `focusPoint` and publishes the metric distance readout.
    func refreshFocusDistanceFromDepth() {
        guard let point = focusPoint, let map = depthMap else {
            resolvedFocusDistanceMeters = focusPoint == nil ? nil : focusDistanceMeters
            return
        }
        if let distance = Self.sampleDepthMeters(map, normalizedX: point.x, normalizedY: point.y) {
            focusDistanceMeters = distance
            resolvedFocusDistanceMeters = distance
        }
    }

    /// Bilinear metric depth sample at a normalized image coordinate (harmonic in inverse depth,
    /// matching `OpticalPipeline.depthMeters(from:width:height:)`).
    static func sampleDepthMeters(_ map: MetricDepthMap, normalizedX: Double, normalizedY: Double) -> Double? {
        FocusDepthSampler.depthMeters(in: map, normalizedX: normalizedX, normalizedY: normalizedY)
    }

    // MARK: - Notices

    func dismissError() {
        errorMessage = nil
        exportErrorMessage = nil
        previewErrorMessage = nil
    }

    func dismissExportSuccess() {
        exportSuccessMessage = nil
    }

    private func showNotice(_ message: String) {
        noticeMessage = message
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(3600))
            guard !Task.isCancelled, let self, self.noticeMessage == message else { return }
            self.noticeMessage = nil
        }
    }

    // MARK: - Static formatting helpers

    /// Live, actionable depth-engine chip copy for the Darkroom canvas:
    /// `"Depth Pro 2 · Running…"` → `"Depth Pro 2 S · 410 ms"` or `"AVDepthData"` / `"Fallback"`.
    var liveDepthStatusText: String {
        switch depthRuntime.loadState {
        case .loading(let tier, _):
            return "Depth Pro 2 \(tier.shortName) · Running…"
        case .inferring(let tier, _, _):
            return "Depth Pro 2 \(tier.shortName) · Running…"
        case .loaded(let tier, _, _):
            if let ms = depthRuntime.lastInferenceMs, ms.isFinite, ms >= 0 {
                return "Depth Pro 2 \(tier.shortName) · \(Int(ms.rounded())) ms"
            }
            return "Depth Pro 2 \(tier.shortName) · Ready"
        case .failed:
            return depthMap?.source == .avDepthData || depthRuntime.lastDepthSource == .avDepthData
                ? "AVDepthData"
                : "Fallback"
        case .unloaded:
            if isEstimatingDepth {
                return "Depth Pro 2 · Running…"
            }
            if let source = depthMap?.source ?? depthRuntime.lastDepthSource {
                switch source {
                case .depthPro2Tiled, .depthPro2Global:
                    if let ms = depthRuntime.lastInferenceMs, ms.isFinite, ms >= 0 {
                        return "Depth Pro 2 · \(Int(ms.rounded())) ms"
                    }
                    return "Depth Pro 2 · Ready"
                case .avDepthData:
                    return "AVDepthData"
                case .heuristicFallback:
                    return "Fallback"
                }
            }
            return "Preparing depth…"
        }
    }

    static func depthSourceLabel(for source: DepthSource?) -> String {
        guard let source else { return "Preparing…" }
        switch source {
        case .depthPro2Tiled: return "Depth Pro 2 · Tiled 3×3"
        case .depthPro2Global: return "Depth Pro 2 · Global"
        case .avDepthData: return "AVDepthData"
        case .heuristicFallback: return "Metric Plane Fallback"
        }
    }

    static func depthSourceBadge(for source: DepthSource?) -> String {
        guard let source else { return "DEPTH" }
        switch source {
        case .depthPro2Tiled, .depthPro2Global: return "DEPTH PRO 2"
        case .avDepthData: return "AVDEPTHDATA"
        case .heuristicFallback: return "FALLBACK"
        }
    }

    static func ev100(aperture: Double, shutterSeconds: Double, iso: Float) -> Double {
        let n = max(aperture, 0.5)
        let t = max(shutterSeconds, 1e-6)
        let s = Double(max(iso, 1))
        return log2((n * n) / t) - log2(s / 100.0)
    }
}
