import CoreGraphics
import Foundation
import Observation
import UIKit

/// Exact capture-time look and framing snapshot passed to the Darkroom launch (Gallery session open / Deep links).
///
/// The Darkroom must open on the capture's **actual** lens, aperture, film stock, pipeline mode,
/// aspect ratio and Film Lab overrides — never on constructor defaults or a signature preset —
/// even while the background capture job is still persisting its session record. The persisted
/// `DarkroomSessionRecord` remains authoritative once loaded.
struct DarkroomLaunchSnapshot: Sendable, Equatable {
    let lensId: String
    let aperture: Double
    let filmStockId: String
    let pipelineMode: PipelineMode
    let aspectRatio: AspectRatioOption
    let filmLab: FilmLabSettings
    let exportOrientation: CameraInterfaceOrientation
    let targetFocalLengthMm: Double
    let physicalCameraBaseFocalMm: Double
    let cropZoomFactor: Double
    let lensNativeGuide: String
    /// Slice 9D: canonical capture mode shown in the Darkroom metadata pill before the record lands.
    var captureMode: CaptureProcessingMode = .nativeFilm
    /// Two clean user-facing modes (`Film` / `Normal`).
    var cameraMode: CameraMode = .film
}

/// MainActor coordinator for the Stage 7 Darkroom editor.
///
/// Owns the non-destructive edit parameters of the open session (lens, virtual aperture,
/// tap-to-focus coordinate, film stock, Film Lab overrides, pipeline mode), browses and imports
/// sessions from `DarkroomSessionStore`, saves custom recipes through `PresetStore`, runs
/// debounced `.interactivePreview` renders through `MasterRenderCoordinator` with
/// generation-token cancellation, and drives `.fullCinemaExport` with live `OpticalStageProgress`
/// streaming into `exportProgress` (surfaced by Gallery Photo Mode) before saving to Photos via
/// `PhotoKitSaver`.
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
        var aspectRatio: AspectRatioOption
        var exportOrientation: CameraInterfaceOrientation
        var hairMatteEnabled: Bool
        var mistDensity: Float
        var mistStartMeters: Float
        var mistWarmth: Float
        var tiltStrength: Float
        var tiltAxisDegrees: Float
    }

    /// Snapshot of the edit parameters at the moment the photo was opened (persisted record or
    /// capture launch snapshot). Drives the Gallery Photo Mode `Save` highlight and `Reset` key.
    struct EditBaseline: Equatable {
        var lensId: String
        var aperture: Double
        var focusPoint: FocusPointRecord?
        var focusDistanceMeters: Double?
        var filmStockId: String
        var pipelineMode: PipelineMode
        var lab: FilmLabSettings
        var aspectRatio: AspectRatioOption
        var hairMatteEnabled: Bool
        var mistDensity: Float
        var mistStartMeters: Float
        var mistWarmth: Float
        var tiltStrength: Float
        var tiltAxisDegrees: Float
        var hdrGainMapEnabled: Bool
    }

    // MARK: - Dependencies

    let lenses: [LensProfile]
    /// Complete 30-lens catalog (6 calibrated legacy + 20 Surface & Stop patent + 4 Stage 11B cinema lenses).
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
    /// Stage 9C: upright pre-framed quick preview shown while an in-flight background capture
    /// job finishes its first render (opened immediately after the shutter).
    private(set) var pendingCapturePreviewImage: UIImage?
    /// `true` while the pending preview is waiting for its completed session to be persisted.
    private(set) var isAwaitingCaptureSession = false
    private(set) var imageAspectRatio: CGFloat = 3.0 / 2.0
    /// Derived cropped depth view matching the currently displayed preview crop (Depth Overlay
    /// band + tap-to-focus sampling both read this exact texture).
    private(set) var depthMap: MetricDepthMap?
    /// Immutable base depth map (source of truth: a restored full-frame map or a fresh Depth Pro 2
    /// estimate). `depthMap` is always derived fresh from this base; the base is NEVER overwritten
    /// by a cropped output (prevents recursive 1/cropZoom depth cropping).
    private(set) var baseDepthMap: MetricDepthMap?
    /// Geometry the base map was **estimated in** when it is a cropped working-frame estimate
    /// (`nil` = restored full-frame base that can be re-cropped for any geometry). A cropped
    /// estimate is only valid for the same crop aspect/orientation; an aspect/guide change drops
    /// it so the next render re-estimates depth on the new working frame (never mis-crops it).
    private(set) var baseDepthGeometry: CaptureCropGeometry?
    private(set) var depthSourceLabel = "Preparing…"
    /// Live Depth Pro 2 runtime snapshot (load state, ms, source, memory estimate).
    private(set) var depthRuntime = DepthEngineRuntimeSnapshot.idle
    /// Persisted Depth Pro 2 tier / input-resolution / inference-ms provenance for this session.
    private(set) var recordedDepthTelemetry: DepthSessionTelemetry?
    /// Guided-refined metric depth map from the latest interactive preview render (aligned 1:1
    /// with the rendered crop). Drives the live Darkroom Depth Map View.
    private(set) var refinedDepthPreview: MetricDepthMap?
    /// Colorized Inferno depth map + Tungsten Amber focus-plane band for the Depth Map View.
    private(set) var depthMapPreviewImage: UIImage?
    /// Focus plane distance (meters) computed by the latest optical preview when no tap is set.
    private(set) var renderedFocusDistanceMeters: Double?
    /// Live Depth Map View toggle in the Darkroom canvas top bar.
    var isDepthMapViewEnabled = false
    private(set) var fullPixelWidth = 0
    private(set) var fullPixelHeight = 0

    // MARK: - Edit parameters (bindable directly from the editing tabs)

    var selectedLensId: String
    var aperture: Double = 2.8
    var focusPoint: FocusPointRecord?
    var focusDistanceMeters: Double?
    var selectedFilmStockId: String
    var pipelineMode: PipelineMode = .cinemaFull
    /// Slice 9D: canonical capture mode restored from the `PHAdjustmentData` vault / saved session.
    private(set) var captureMode: CaptureProcessingMode?
    /// Two clean user-facing modes (`Film` / `Normal`), legacy-decoded from old session records.
    private(set) var cameraMode: CameraMode?
    /// Photos asset local identifier when the open session came from the Photos library — Darkroom
    /// exports update that asset in place through `PHContentEditingOutput` (no duplicates).
    private(set) var sourcePhotoAssetIdentifier: String?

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
    /// Stage 13A: Vision hair-sharp bokeh matte (per photo; strictly false when Lens: None).
    var hairMatteEnabled = false
    /// Stage 13A: physical volumetric mist density (`0...1`), start plane (m), warmth (`-1...1`).
    var mistDensity: Float = 0.0
    var mistStartMeters: Float = 2.0
    var mistWarmth: Float = 0.0
    /// Stage 13A: computational Scheimpflug tilt-shift strength (`0...1`) and axis degrees (`-90...90`).
    var tiltStrength: Float = 0.0
    var tiltAxisDegrees: Float = 0.0
    /// Stage 13A: per-photo ISO 21496-1 HDR gain map export flag.
    var hdrGainMapEnabled = false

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
    /// Opens on the captured film look (stock / Film Lab), not the signature-preset grid.
    var activeTab: DarkroomTab = .film

    // MARK: - Internal state

    @ObservationIgnored private var previewTask: Task<Void, Never>?
    @ObservationIgnored private var pendingSessionPollTask: Task<Void, Never>?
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
    /// Capture snapshot applied at launch until the persisted session record takes over.
    @ObservationIgnored private var launchSnapshot: DarkroomLaunchSnapshot?
    @ObservationIgnored private var launchPhotosAssetIdentifier: String?
    @ObservationIgnored private var previewGradeGeneration = 0
    /// Opening edit parameters for the current photo (nil until a session / snapshot is loaded).
    @ObservationIgnored private var editBaseline: EditBaseline?
    /// Serializes Depth Pro 2 unload + render-cache purge from `resetForDismissal()` before the
    /// next photo opens.
    @ObservationIgnored private var teardownTask: Task<Void, Never>?
    /// Generation of the import currently holding `isImportingPhoto` (a newer open generation
    /// may supersede a stale, generation-invalidated import instead of silently bailing out).
    @ObservationIgnored private var activeImportGeneration: Int?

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

    /// `nil` when the Darkroom Lens picker is the explicit `None` bypass option.
    var selectedLens: LensProfile? {
        guard !CameraNoneSelection.isNone(selectedLensId) else { return nil }
        return lenses.first { $0.id == selectedLensId }
            ?? lensCatalog.first { $0.id == selectedLensId }
    }

    /// Active film stock bound directly by `FilmStockProfile.id` (no silent vision3 fallback).
    /// `nil` when the Darkroom Film picker is the explicit `None` bypass option.
    var selectedFilmStock: FilmStockProfile? {
        guard !CameraNoneSelection.isNone(selectedFilmStockId) else { return nil }
        return filmCatalog.first { $0.id == selectedFilmStockId }
            ?? filmStocks.first { $0.id == selectedFilmStockId }
    }

    /// `true` when the Darkroom Lens picker is set to None (skip Optical23 depth/bokeh passes).
    var isLensNoneSelected: Bool {
        CameraNoneSelection.isNone(selectedLensId)
    }

    /// `true` when the Darkroom Film picker is set to None (skip Film V2 emulsion/grain/halation).
    var isFilmNoneSelected: Bool {
        CameraNoneSelection.isNone(selectedFilmStockId)
    }

    /// Human-readable lens catalog `displayName` for a persisted `lensId` — Recent Sessions and
    /// library rows must never show raw snake_case storage identifiers like `nikon_afs_28_f14e`.
    func lensDisplayName(for lensId: String) -> String {
        if CameraNoneSelection.isNone(lensId) {
            return CameraNoneSelection.displayName
        }
        if let lens = lensCatalog.first(where: { $0.id == lensId }) ?? lenses.first(where: { $0.id == lensId }) {
            return lens.displayName
        }
        return lensId
    }

    var hasActiveSession: Bool {
        activeSessionId != nil || pendingCapturePreviewImage != nil || isAwaitingCaptureSession
    }

    var apertureRange: ClosedRange<Double> {
        CameraControlState.apertureRange(for: selectedLens)
    }

    var canExport: Bool {
        activeSessionId != nil && !isExporting && !isOpeningSession && coordinator != nil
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
            lab: effectiveLabSettings,
            aspectRatio: selectedAspectRatio,
            exportOrientation: exportOrientation,
            hairMatteEnabled: hairMatteEnabled,
            mistDensity: mistDensity,
            mistStartMeters: mistStartMeters,
            mistWarmth: mistWarmth,
            tiltStrength: tiltStrength,
            tiltAxisDegrees: tiltAxisDegrees
        )
    }

    /// `true` when the current edit parameters differ from the photo's opening baseline.
    var hasModifiedEdits: Bool {
        guard let baseline = editBaseline else { return false }
        if selectedLensId != baseline.lensId { return true }
        if abs(aperture - baseline.aperture) > 1e-4 { return true }
        if focusPoint != baseline.focusPoint { return true }
        if selectedFilmStockId != baseline.filmStockId { return true }
        if pipelineMode != baseline.pipelineMode { return true }
        if selectedAspectRatio != baseline.aspectRatio { return true }
        if hairMatteEnabled != baseline.hairMatteEnabled { return true }
        if abs(mistDensity - baseline.mistDensity) > 1e-4 { return true }
        if abs(mistStartMeters - baseline.mistStartMeters) > 1e-4 { return true }
        if abs(mistWarmth - baseline.mistWarmth) > 1e-4 { return true }
        if abs(tiltStrength - baseline.tiltStrength) > 1e-4 { return true }
        if abs(tiltAxisDegrees - baseline.tiltAxisDegrees) > 1e-4 { return true }
        if hdrGainMapEnabled != baseline.hdrGainMapEnabled { return true }
        return effectiveLabSettings != baseline.lab
    }

    /// `true` when any metric depth map is available for the open photo.
    var hasDepthMap: Bool {
        baseDepthMap != nil || depthMap != nil || depthMapPreviewImage != nil
    }

    private func captureEditBaseline() {
        editBaseline = EditBaseline(
            lensId: selectedLensId,
            aperture: aperture,
            focusPoint: focusPoint,
            focusDistanceMeters: focusDistanceMeters,
            filmStockId: selectedFilmStockId,
            pipelineMode: pipelineMode,
            lab: effectiveLabSettings,
            aspectRatio: selectedAspectRatio,
            hairMatteEnabled: hairMatteEnabled,
            mistDensity: mistDensity,
            mistStartMeters: mistStartMeters,
            mistWarmth: mistWarmth,
            tiltStrength: tiltStrength,
            tiltAxisDegrees: tiltAxisDegrees,
            hdrGainMapEnabled: hdrGainMapEnabled
        )
    }

    /// Restores every edit parameter to the photo's opening baseline (utility-strip Reset key).
    func resetEdits() {
        guard let baseline = editBaseline else { return }
        selectedLensId = baseline.lensId
        let savedLens = lenses.first(where: { $0.id == baseline.lensId })
            ?? lensCatalog.first(where: { $0.id == baseline.lensId })
            ?? lenses.first
        let range = CameraControlState.apertureRange(for: savedLens)
        aperture = min(max(baseline.aperture, range.lowerBound), range.upperBound)
        focusPoint = baseline.focusPoint
        focusDistanceMeters = baseline.focusDistanceMeters
        resolvedFocusDistanceMeters = baseline.focusPoint == nil ? nil : baseline.focusDistanceMeters
        renderedFocusDistanceMeters = nil
        selectedFilmStockId = baseline.filmStockId
        pipelineMode = baseline.pipelineMode
        selectedAspectRatio = baseline.aspectRatio
        hairMatteEnabled = baseline.hairMatteEnabled && selectedLens != nil
        mistDensity = baseline.mistDensity
        mistStartMeters = baseline.mistStartMeters
        mistWarmth = baseline.mistWarmth
        tiltStrength = baseline.tiltStrength
        tiltAxisDegrees = baseline.tiltAxisDegrees
        hdrGainMapEnabled = baseline.hdrGainMapEnabled
        applyLabSettings(baseline.lab)
        refreshDerivedDepthView()
        refreshFocusDistanceFromDepth()
        refreshDepthMapPreviewImage()
        haptics.play(.resetAuto)
    }

    // MARK: - Lifecycle

    /// Loads the library + recipes, starts the model installer observer, applies the capture
    /// launch snapshot (exact lens / aperture / film stock / pipeline / aspect / Film Lab), and
    /// opens `initialSessionId` when provided (e.g. the capture that was just saved).
    func start(
        initialSessionId: UUID? = nil,
        initialPreviewJPEGData: Data? = nil,
        pendingCaptureSequence: Int? = nil,
        launchSnapshot: DarkroomLaunchSnapshot? = nil,
        photosAssetIdentifier: String? = nil,
        resolvePendingSession: (@MainActor (Int) async -> UUID?)? = nil
    ) async {
        let pendingTeardown = teardownTask
        let startGeneration = openGeneration
        await pendingTeardown?.value
        guard startGeneration == openGeneration, !Task.isCancelled else { return }
        launchPhotosAssetIdentifier = photosAssetIdentifier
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
        // A dismissal reset during first-open initialization bumps `openGeneration`: keep the
        // populated library/installer state but never apply a launch snapshot or open a session.
        guard startGeneration == openGeneration, !Task.isCancelled else { return }
        // Capture look/framing is visible immediately (pending preview, completed session, or
        // before the record lands). The persisted session record stays authoritative below.
        if let launchSnapshot {
            applyLaunchSnapshot(launchSnapshot)
        }
        if let initialSessionId, sessions.contains(where: { $0.id == initialSessionId }) {
            pendingSessionPollTask?.cancel()
            pendingSessionPollTask = nil
            pendingCapturePreviewImage = nil
            isAwaitingCaptureSession = false
            await openSession(
                id: initialSessionId,
                photoAssetIdentifier: photosAssetIdentifier,
                expectedGeneration: startGeneration
            )
            return
        }
        // Stage 9C: tapped immediately after the shutter while the capture job is still
        // rendering — show the already upright, pre-framed quick preview (same FramingGeometry
        // as the viewfinder / capture) instead of flashing a library empty state, then hand off
        // to that EXACT capture's completed session via its synchronous sequence token.
        if initialPreviewJPEGData != nil || pendingCaptureSequence != nil {
            isAwaitingCaptureSession = true
            if let initialPreviewJPEGData, let image = UIImage(data: initialPreviewJPEGData) {
                pendingCapturePreviewImage = image
                sourcePreviewImage = image
                renderedImage = image
                if image.size.height > 0 {
                    imageAspectRatio = image.size.width / image.size.height
                }
                gradePendingQuickPreview(from: initialPreviewJPEGData, with: launchSnapshot)
            }
            beginPendingCaptureSessionHandoff(
                sequence: pendingCaptureSequence,
                resolve: resolvePendingSession
            )
        }
    }

    /// Applies the exact capture-time look and framing (no preset is ever auto-applied).
    func applyLaunchSnapshot(_ snapshot: DarkroomLaunchSnapshot) {
        launchSnapshot = snapshot
        selectedLensId = snapshot.lensId
        let savedLens = lenses.first(where: { $0.id == snapshot.lensId })
            ?? lensCatalog.first(where: { $0.id == snapshot.lensId })
            ?? lenses.first
        let range = CameraControlState.apertureRange(for: savedLens)
        aperture = min(max(snapshot.aperture, range.lowerBound), range.upperBound)
        selectedFilmStockId = snapshot.filmStockId
        pipelineMode = snapshot.pipelineMode
        captureMode = snapshot.captureMode
        cameraMode = snapshot.cameraMode
        selectedAspectRatio = snapshot.aspectRatio
        exportOrientation = snapshot.exportOrientation
        refreshDerivedDepthView()
        applyLabSettings(snapshot.filmLab)
        if renderedImage == nil, let aspect = snapshotDisplayAspect(snapshot) {
            imageAspectRatio = CGFloat(aspect)
        }
        captureEditBaseline()
        lastPersistedSignature = nil
    }

    /// Display aspect (width ÷ height in the capture orientation) of a launch snapshot's framing.
    private func snapshotDisplayAspect(_ snapshot: DarkroomLaunchSnapshot) -> Double? {
        let landscape = AspectCropper.resolvedLandscapeAspectRatio(
            option: snapshot.aspectRatio,
            lensNativeGuide: snapshot.lensNativeGuide
        )
        guard landscape.isFinite, landscape > 0.05 else { return nil }
        return AspectCropper.isPortrait(snapshot.exportOrientation) ? 1.0 / landscape : landscape
    }

    /// Grades the ungraded `.speed` companion quick preview with the captured stock's live 33³
    /// Film V2 LUT (same look as the Metal viewfinder) while the capture render finishes.
    private func gradePendingQuickPreview(from rawPreview: Data?, with snapshot: DarkroomLaunchSnapshot?) {
        guard let snapshot,
              let rawPreview,
              let stock = filmCatalog.first(where: { $0.id == snapshot.filmStockId })
                ?? filmStocks.first(where: { $0.id == snapshot.filmStockId }) else {
            return
        }
        let overrides = snapshot.filmLab.toOverrides()
        previewGradeGeneration += 1
        let generation = previewGradeGeneration
        Task { [weak self] in
            let graded = await LiveFilmLUTBaker.shared.grade(
                jpegData: rawPreview,
                stock: stock,
                overrides: overrides
            )
            guard let self, !Task.isCancelled, generation == self.previewGradeGeneration else { return }
            guard self.activeSessionId == nil,
                  self.isAwaitingCaptureSession,
                  let graded, let image = UIImage(data: graded) else { return }
            self.pendingCapturePreviewImage = image
            self.sourcePreviewImage = image
            if self.renderedImage != nil {
                self.renderedImage = image
            }
        }
    }

    private func beginPendingCaptureSessionHandoff(
        sequence: Int?,
        resolve: (@MainActor (Int) async -> UUID?)?
    ) {
        pendingSessionPollTask?.cancel()
        pendingSessionPollTask = Task { [weak self] in
            let resolvedSessionId: UUID?
            if let sequence, let resolve {
                resolvedSessionId = await resolve(sequence)
            } else {
                // No capture token (e.g. direct launch without AppState): never hang on the
                // pending preview — give the caller a short grace period, then clear it.
                try? await Task.sleep(for: .milliseconds(750))
                resolvedSessionId = nil
            }
            guard !Task.isCancelled, let self else { return }
            self.pendingSessionPollTask = nil
            if let resolvedSessionId {
                await self.openSession(
                    id: resolvedSessionId,
                    photoAssetIdentifier: self.launchPhotosAssetIdentifier
                )
                if self.activeSessionId != resolvedSessionId {
                    self.clearPendingCapturePreview()
                }
            } else {
                if self.errorMessage == nil {
                    self.errorMessage = "Capture render did not finish — check the viewfinder for details, then reopen Darkroom."
                }
                self.clearPendingCapturePreview()
            }
        }
    }

    /// Cancels the handoff wait when the Darkroom cover is dismissed (e.g. top-bar Close).
    func cancelPendingHandoff() {
        pendingSessionPollTask?.cancel()
        pendingSessionPollTask = nil
    }

    /// Cancel-safe Gallery Photo Mode → Grid teardown: cancels every in-flight preview / depth /
    /// export / notice task, bumps generation tokens so late results are dropped, closes the
    /// session (drops image / depth / preview buffers), resets edit fields to engine defaults,
    /// then unloads transient Depth Pro 2 state and purges idle render caches off the current
    /// hop. `start` / `openSession` / `importPhoto` await the teardown before opening the next
    /// photo, so RAM stays flat across repeated grid ↔ photo hops.
    func resetForDismissal() {
        previewTask?.cancel()
        previewTask = nil
        pendingSessionPollTask?.cancel()
        pendingSessionPollTask = nil
        exportPhaseTask?.cancel()
        exportPhaseTask = nil
        noticeTask?.cancel()
        noticeTask = nil
        previewGeneration += 1
        openGeneration += 1
        exportGeneration += 1
        previewGradeGeneration += 1
        isExporting = false
        exportProgress = nil
        exportSuccessMessage = nil
        exportErrorMessage = nil
        errorMessage = nil
        noticeMessage = nil
        activeImportGeneration = nil
        isImportingPhoto = false
        closeSession()
        previewErrorMessage = nil
        editBaseline = nil
        resetEditFieldsToDefaults()
        teardownTask?.cancel()
        let coordinator = self.coordinator
        teardownTask = Task { [weak self] in
            let estimator = DepthPro2CoreMLEstimator.shared
            await estimator.unloadModel()
            let snapshot = await estimator.runtimeSnapshot()
            _ = await coordinator?.purgeIdleRenderCaches()
            guard !Task.isCancelled, let self else { return }
            self.depthRuntime = snapshot
        }
    }

    /// Resets every edit mirror to the same defaults a freshly constructed `DarkroomState` uses,
    /// so the reused Gallery editor opens the next imported photo from a clean baseline.
    private func resetEditFieldsToDefaults() {
        let defaultLens = lenses.first(where: { $0.id == "hc_80_f28" }) ?? lenses.first
        selectedLensId = defaultLens?.id ?? ""
        aperture = defaultLens?.defaultAperture ?? 2.8
        focusPoint = nil
        focusDistanceMeters = nil
        resolvedFocusDistanceMeters = nil
        selectedFilmStockId = filmStocks.first?.id ?? FilmStockOption.default.rawValue
        pipelineMode = .cinemaFull
        captureMode = nil
        cameraMode = nil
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
        } else {
            negativeFadeEnabled = false
            printFadeEnabled = false
        }
        sceneIlluminantKelvinOverride = nil
        selectedAspectRatio = .native
        exportOrientation = .portrait
        hairMatteEnabled = false
        mistDensity = 0.0
        mistStartMeters = 2.0
        mistWarmth = 0.0
        tiltStrength = 0.0
        tiltAxisDegrees = 0.0
        hdrGainMapEnabled = false
        activeTab = .film
        isCompareEnabled = false
        isDepthMapViewEnabled = false
        depthSourceLabel = "Preparing…"
        depthRuntime = .idle
    }

    /// Clears the transient quick-preview state on failure / timeout so the Darkroom never stays
    /// stuck on "Rendering preview." — falls back to the library (with any error banner).
    private func clearPendingCapturePreview() {
        pendingCapturePreviewImage = nil
        isAwaitingCaptureSession = false
        if activeSessionId == nil {
            renderedImage = nil
            sourcePreviewImage = nil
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
    func openSession(id: UUID, photoAssetIdentifier: String? = nil) async {
        await openSession(
            id: id,
            photoAssetIdentifier: photoAssetIdentifier,
            expectedGeneration: openGeneration
        )
    }

    /// Generation-guarded open used by `start` / `importPhoto` / public callers: a dismissal
    /// reset that lands while awaiting teardown or session I/O bumps `openGeneration`, so a stale
    /// caller can never reopen a session after Photo Mode closed back to Grid.
    private func openSession(
        id: UUID,
        photoAssetIdentifier: String?,
        expectedGeneration: Int
    ) async {
        let pendingTeardown = teardownTask
        await pendingTeardown?.value
        guard expectedGeneration == openGeneration, !Task.isCancelled else { return }
        previewTask?.cancel()
        previewGeneration += 1
        openGeneration += 1
        let generation = openGeneration
        isOpeningSession = true
        sourcePhotoAssetIdentifier = photoAssetIdentifier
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
            guard generation == openGeneration, !Task.isCancelled else { return }
            applyLoadedSession(loaded)
            // Slice 9D: keep the Photos asset link — explicit launch link first, otherwise the
            // identifier persisted on the session record (set after the capture's Photos save).
            sourcePhotoAssetIdentifier = photoAssetIdentifier ?? loaded.record.photosAssetIdentifier
            await loadDisplayImages(for: loaded, generation: generation)
            guard generation == openGeneration, !Task.isCancelled else { return }
            if coordinator != nil {
                await preparePreviewSource(generation: generation)
            }
        } catch {
            guard generation == openGeneration, !Task.isCancelled else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Leaves the open session and returns to the session browser.
    func closeSession() {
        previewTask?.cancel()
        pendingSessionPollTask?.cancel()
        pendingSessionPollTask = nil
        previewGeneration += 1
        openGeneration += 1
        activeSessionId = nil
        activeRecord = nil
        sourcePhotoAssetIdentifier = nil
        launchPhotosAssetIdentifier = nil
        captureMode = nil
        cameraMode = nil
        activeSourceData = nil
        activeCompanionData = nil
        activeBaseMetadata = nil
        previewSource = nil
        sourcePreviewImage = nil
        renderedImage = nil
        pendingCapturePreviewImage = nil
        isAwaitingCaptureSession = false
        depthMap = nil
        baseDepthMap = nil
        baseDepthGeometry = nil
        depthSourceLabel = "Preparing…"
        recordedDepthTelemetry = nil
        refinedDepthPreview = nil
        depthMapPreviewImage = nil
        renderedFocusDistanceMeters = nil
        fullPixelWidth = 0
        fullPixelHeight = 0
        previewRenderMilliseconds = nil
        previewErrorMessage = nil
        isCompareEnabled = false
        isDepthMapViewEnabled = false
        isOpeningSession = false
        isRendering = false
        isEstimatingDepth = false
        focusPoint = nil
        focusDistanceMeters = nil
        resolvedFocusDistanceMeters = nil
        lastPersistedSignature = nil
        lastPersistedSessionId = nil
        selectedAspectRatio = .native
        launchSnapshot = nil
        editBaseline = nil
        previewGradeGeneration += 1
    }

    private func applyLoadedSession(_ loaded: LoadedDarkroomSession) {
        let record = loaded.record
        launchSnapshot = nil
        previewGradeGeneration += 1
        pendingSessionPollTask?.cancel()
        pendingSessionPollTask = nil
        pendingCapturePreviewImage = nil
        isAwaitingCaptureSession = false
        activeSessionId = record.id
        activeRecord = record
        // Reset any previous session's full-resolution dims so the derived depth view resolves
        // against THIS record's pixel size until `preparePreviewSource` refreshes them.
        fullPixelWidth = 0
        fullPixelHeight = 0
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
        captureMode = record.captureMode
        cameraMode = record.cameraMode
        selectedAspectRatio = record.aspectRatio
        exportOrientation = record.captureOrientation
        hairMatteEnabled = record.hairMatteEnabled && selectedLens != nil
        mistDensity = record.mistDensity
        mistStartMeters = record.mistStartMeters
        mistWarmth = record.mistWarmth
        tiltStrength = record.tiltStrength
        tiltAxisDegrees = record.tiltAxisDegrees
        hdrGainMapEnabled = record.hdrGainMapEnabled || ProOpticsSettings.load().hdrGainMapEnabled
        sceneIlluminantKelvinOverride = record.labTimingOverrides.sceneIlluminantKelvinOverride.map(Double.init)
        applyLabSettings(FilmLabSettings(record.labTimingOverrides))
        // Re-estimate a heuristic-plane cache when Depth Pro 2 has since been installed.
        var restoredDepth = loaded.depthMap
        if let map = restoredDepth, map.source == .heuristicFallback, modelInstaller.isReady {
            restoredDepth = nil
        }
        // The loaded map is the immutable base; the cropped view is derived fresh for the open
        // session's crop geometry (never chain-cropped from a previous view). A persisted map
        // whose aspect/orientation already matches the open crop is a cropped working-frame
        // estimate (tagged with this geometry so an aspect/guide change re-estimates); otherwise
        // it is a legacy full-frame map that `derivedCroppedDepthMap` crops fresh per render.
        baseDepthMap = restoredDepth
        baseDepthGeometry = nil
        depthMap = restoredDepth
        if let restoredDepth, let geometry = activeCropGeometry,
           restoredDepth.matchesCroppedFrame(geometry), !Self.isFullFrameCrop(geometry) {
            baseDepthGeometry = geometry
        }
        refreshDerivedDepthView(scheduleReEstimate: false)
        depthSourceLabel = restoredDepth.map { Self.depthSourceLabel(for: $0.source) } ?? "Preparing…"
        recordedDepthTelemetry = record.depthTelemetry
        refinedDepthPreview = nil
        depthMapPreviewImage = nil
        renderedFocusDistanceMeters = nil
        renderedImage = loaded.previewJPEGData.flatMap { UIImage(data: $0) }
        previewRenderMilliseconds = nil
        previewSource = nil
        // Stage 9C: the persisted session preview is already upright and pre-cropped to the
        // exact FramingGeometry output, so its own aspect drives the first Darkroom frame (no
        // uncropped / landscape frame flash before the interactive render lands).
        if let size = renderedImage?.size, size.height > 0 {
            imageAspectRatio = size.width / size.height
        } else if record.pixelWidth > 0, record.pixelHeight > 0 {
            imageAspectRatio = CGFloat(record.pixelWidth) / CGFloat(record.pixelHeight)
        }
        captureEditBaseline()
        lastPersistedSignature = nil
        lastPersistedSessionId = record.id
    }

    private func loadDisplayImages(for loaded: LoadedDarkroomSession, generation: Int) async {
        // Stage 9C: the persisted session preview is already upright and pre-cropped to the
        // exact FramingGeometry shared by the viewfinder / capture pipeline. Prefer it for the
        // opening canvas so Darkroom never flashes a sideways or uncropped frame.
        if let preview = loaded.previewJPEGData, let image = UIImage(data: preview) {
            guard generation == openGeneration else { return }
            sourcePreviewImage = image
            if renderedImage == nil {
                renderedImage = image
            }
            if image.size.height > 0 {
                imageAspectRatio = image.size.width / image.size.height
            }
            return
        }
        let beforeData = loaded.companionData ?? loaded.sourceData
        if let beforeData {
            if let jpeg = await ThumbnailDecoder.shared.makeThumbnailJPEGData(
                from: beforeData,
                maxPixelSize: Self.displayImageMaxPixelSize
            ) {
                guard generation == openGeneration else { return }
                sourcePreviewImage = UIImage(data: jpeg)
            }
        }
        if renderedImage == nil {
            renderedImage = sourcePreviewImage
        }
    }

    /// Demosaics once at ≤1024 px and kicks the first interactive render (which also estimates
    /// depth on imported photos and caches it for every later edit).
    private func preparePreviewSource(generation: Int) async {
        guard let coordinator, let payload = makePayload() else { return }
        if baseDepthMap == nil {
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
                // The canvas opens on the upright, cropped working frame (e.g. 3:2) — not the
                // raw 4:3 sensor frame — until the interactive preview reports its exact size.
                imageAspectRatio = croppedDisplayAspect(
                    sourceWidth: source.sourceWidth,
                    sourceHeight: source.sourceHeight
                )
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
        // Keep the derived depth view aligned with the displayed crop while the debounced render
        // is in flight (tap-to-focus sampling in the debounce window uses `depthMap`).
        refreshDerivedDepthView()
        haptics.play(.lensDetent)
    }

    func selectLens(id: String) {
        if CameraNoneSelection.isNone(id) {
            selectLensNone()
            return
        }
        guard let lens = lensCatalog.first(where: { $0.id == id }) ?? lenses.first(where: { $0.id == id }) else {
            return
        }
        selectLens(lens)
    }

    /// Explicit `Lens: None` in the Darkroom — skips Optical23 depth/bokeh/vignette/CA on export
    /// unless the user picks a Lens again.
    func selectLensNone() {
        guard selectedLensId != CameraNoneSelection.id else { return }
        selectedLensId = CameraNoneSelection.id
        // Hair matte is strictly bypassed when Lens: None.
        hairMatteEnabled = false
        refreshDerivedDepthView()
        haptics.play(.manualTick)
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
        renderedFocusDistanceMeters = nil
        refreshFocusDistanceFromDepth()
        refreshDepthMapPreviewImage()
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
        renderedFocusDistanceMeters = nil
        refreshDepthMapPreviewImage()
    }

    // MARK: - Depth Map View

    /// Toggles the live Depth Map View (mutually exclusive with the Before/After compare curtain).
    func toggleDepthMapView() {
        isDepthMapViewEnabled.toggle()
        if isDepthMapViewEnabled {
            isCompareEnabled = false
        }
        refreshDepthMapPreviewImage()
    }

    /// Toggles the Before/After compare curtain (turns off the Depth Map View).
    func toggleCompareMode() {
        isCompareEnabled.toggle()
        if isCompareEnabled {
            isDepthMapViewEnabled = false
            depthMapPreviewImage = nil
        }
    }

    /// Effective focus plane distance highlighted in the Depth Map View band. Prefers the focus
    /// plane actually computed by the latest optical render (CoC median on the guided-refined
    /// depth map); falls back to the immediate coarse tap sample while that render is in flight.
    var depthMapFocusPlaneMeters: Double? {
        if let rendered = renderedFocusDistanceMeters, rendered.isFinite, rendered > 0 {
            return rendered
        }
        if let resolved = resolvedFocusDistanceMeters, resolved.isFinite, resolved > 0 {
            return resolved
        }
        if let focus = focusDistanceMeters, focus.isFinite, focus > 0 {
            return focus
        }
        return nil
    }

    /// Rebuilds the colorized depth map with the current focus-plane band. Uses the guided-refined
    /// preview map when available, otherwise a cropped view of the cached coarse map so the view is
    /// usable immediately after opening a session.
    func refreshDepthMapPreviewImage() {
        guard isDepthMapViewEnabled else {
            depthMapPreviewImage = nil
            return
        }
        // Make sure a tagged cropped estimate is still valid for the displayed crop before the
        // fallback view is derived from it.
        refreshDerivedDepthView(scheduleReEstimate: false)
        let map = refinedDepthPreview ?? fallbackCroppedDepthPreview()
        guard let map else {
            depthMapPreviewImage = nil
            return
        }
        depthMapPreviewImage = DepthMapVisualizer.makeImage(
            from: map,
            targetLongEdge: DepthMapVisualizer.maximumLongEdge,
            focusDistanceMeters: depthMapFocusPlaneMeters
        )
    }

    private func fallbackCroppedDepthPreview() -> MetricDepthMap? {
        guard let base = baseDepthMap, base.width > 0, base.height > 0 else { return nil }
        guard let geometry = activeCropGeometry else { return base }
        // Always derive from the immutable base (never from a previously cropped view).
        let derived = MasterRenderCoordinator.derivedCroppedDepthMap(base, geometry: geometry)
        let longEdge = max(derived.width, derived.height)
        guard longEdge > DepthMapVisualizer.maximumLongEdge else { return derived }
        let scale = Double(DepthMapVisualizer.maximumLongEdge) / Double(max(longEdge, 1))
        let width = max(Int((Double(derived.width) * scale).rounded()), 1)
        let height = max(Int((Double(derived.height) * scale).rounded()), 1)
        return AspectCropper.cropDepthMap(
            base,
            geometry: geometry,
            outputWidth: width,
            outputHeight: height
        )
    }

    /// Recomputes the cropped `depthMap` view for the open session's active crop geometry from the
    /// immutable `baseDepthMap`. Pure derivation — repeated calls for the same geometry return
    /// identical dimensions and never shrink the base (Stage 10C Bug 1).
    ///
    /// A base tagged as a **cropped working-frame estimate** (`baseDepthGeometry != nil`) is only
    /// valid while the displayed crop geometry keeps the same aspect/orientation. When an aspect /
    /// guide change makes it mismatch, the cropped estimate cannot cover the new crop — it is
    /// dropped (with its stale derived state cleared) so the coordinator estimates depth fresh on
    /// the new working frame; `runPreview` / `exportToPhotos` call this before rendering so a
    /// mismatched estimate is never consumed. External geometry edits schedule a re-render when
    /// `scheduleReEstimate` is true.
    func refreshDerivedDepthView(scheduleReEstimate: Bool = true) {
        guard let base = baseDepthMap else {
            depthMap = nil
            return
        }
        guard let geometry = activeCropGeometry else {
            depthMap = base
            return
        }
        if baseDepthGeometry != nil {
            if base.matchesCroppedFrame(geometry) {
                depthMap = base
            } else {
                baseDepthMap = nil
                baseDepthGeometry = nil
                depthMap = nil
                refinedDepthPreview = nil
                renderedFocusDistanceMeters = nil
                recordedDepthTelemetry = nil
                depthMapPreviewImage = nil
                depthSourceLabel = "Preparing…"
                if activeSessionId != nil {
                    isEstimatingDepth = true
                    if scheduleReEstimate {
                        schedulePreview(debounceMilliseconds: 0)
                    }
                }
            }
            return
        }
        depthMap = MasterRenderCoordinator.derivedCroppedDepthMap(base, geometry: geometry)
    }

    /// `true` when the crop geometry's working frame is the full upright sensor frame (no zoom, no
    /// aspect crop, no rotation): a fresh estimate on it covers the whole frame and can be treated
    /// as a full-frame base; any other geometry produces a cropped working-frame estimate.
    private static func isFullFrameCrop(_ geometry: CaptureCropGeometry) -> Bool {
        let rect = geometry.normalizedRect
        return geometry.rotationSteps == 0
            && abs(rect.origin.x) < 1e-6 && abs(rect.origin.y) < 1e-6
            && abs(rect.width - 1.0) < 1e-6 && abs(rect.height - 1.0) < 1e-6
    }

    /// Binds any of the 23 calibrated film stocks by `FilmStockProfile.id` (stocks 5–23 included).
    func selectFilmStock(id: String) {
        if CameraNoneSelection.isNone(id) {
            selectFilmStockNone()
            return
        }
        guard let stock = filmCatalog.first(where: { $0.id == id })
            ?? filmStocks.first(where: { $0.id == id }),
              selectedFilmStockId != id else { return }
        selectedFilmStockId = id
        negativeFadeEnabled = stock.negativeFade.enabled
        printFadeEnabled = stock.printFade.enabled
        haptics.play(.manualTick)
    }

    /// Explicit `Film: None` in the Darkroom — clean neutral output (no LUT/emulsion/grain/halation).
    func selectFilmStockNone() {
        guard selectedFilmStockId != CameraNoneSelection.id else { return }
        selectedFilmStockId = CameraNoneSelection.id
        negativeFadeEnabled = false
        printFadeEnabled = false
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
        if CameraNoneSelection.isNone(recipe.lensId)
            || lensCatalog.contains(where: { $0.id == recipe.lensId })
            || lenses.contains(where: { $0.id == recipe.lensId }) {
            selectedLensId = recipe.lensId
        }
        let range = CameraControlState.apertureRange(for: selectedLens)
        aperture = min(max(recipe.aperture, range.lowerBound), range.upperBound)
        if CameraNoneSelection.isNone(recipe.filmStockId)
            || filmCatalog.contains(where: { $0.id == recipe.filmStockId })
            || filmStocks.contains(where: { $0.id == recipe.filmStockId }) {
            selectedFilmStockId = recipe.filmStockId
        }
        pipelineMode = recipe.pipelineMode
        applyLabSettings(FilmLabSettings(recipe.labTimingOverrides))
        hairMatteEnabled = (recipe.hairMatteEnabled ?? false) && selectedLens != nil
        mistDensity = recipe.mistDensity ?? 0.0
        mistStartMeters = recipe.mistStartMeters ?? 2.0
        mistWarmth = recipe.mistWarmth ?? 0.0
        tiltStrength = recipe.tiltStrength ?? 0.0
        tiltAxisDegrees = recipe.tiltAxisDegrees ?? 0.0
        hdrGainMapEnabled = recipe.hdrGainMapEnabled ?? false
        haptics.play(.lensDetent)
    }

    // MARK: - Stage 12B Copy Look / Describe Look

    /// Current edit look snapshot stored by `Copy Look` (in-memory clipboard).
    func copiedLookSnapshot() -> CopiedLook {
        let lab = effectiveLabSettings
        return CopiedLook(
            filmStockId: selectedFilmStockId,
            filmSettings: CopiedLookFilmSettings(lab),
            lensProfileId: selectedLensId,
            aperture: aperture,
            aspect: selectedAspectRatio,
            toneSettings: CopiedLookToneSettings(lab),
            tiltStrength: tiltStrength,
            tiltAxisDegrees: tiltAxisDegrees,
            mistDensity: mistDensity,
            mistStartMeters: mistStartMeters,
            mistWarmth: mistWarmth,
            hairMatteEnabled: hairMatteEnabled && selectedLens != nil
        )
    }

    /// Copies the current look into the in-memory clipboard (next to Save Look in Looks tab).
    func copyLookToClipboard() {
        CopiedLookClipboard.shared.copy(copiedLookSnapshot())
        showNotice("Look copied.")
        haptics.play(.manualTick)
    }

    /// Applies a directed look (Describe Look) to the live Darkroom edit fields; participates in
    /// EditBaseline / Reset / Save / Copy Look like any manual edit.
    func applyDirectedLook(_ look: DirectedLook) {
        let catalog = LookDirectorCatalog(
            stockIDs: filmCatalog.isEmpty ? filmStocks.map(\.id) : filmCatalog.map(\.id),
            lensIDs: lensCatalog.isEmpty ? lenses.map(\.id) : lensCatalog.map(\.id),
            defaultStockID: filmCatalog.first?.id ?? filmStocks.first?.id ?? selectedFilmStockId,
            defaultLensID: selectedLensId
        )
        let sanitized = look.sanitized(against: catalog)
        if CameraNoneSelection.isNone(sanitized.filmStockId)
            || filmCatalog.contains(where: { $0.id == sanitized.filmStockId })
            || filmStocks.contains(where: { $0.id == sanitized.filmStockId }) {
            selectedFilmStockId = sanitized.filmStockId
        }
        if let lensId = sanitized.lensProfileId,
           (lensCatalog.contains(where: { $0.id == lensId }) || lenses.contains(where: { $0.id == lensId })) {
            selectedLensId = lensId
            if let aperture = sanitized.aperture {
                let range = CameraControlState.apertureRange(for: selectedLens)
                self.aperture = min(max(aperture, range.lowerBound), range.upperBound)
            }
        }
        var lab = FilmLabSettings()
        lab.negativeExposureEV = sanitized.negativeExposureEV
        lab.printerLights = sanitized.printerLights
        lab.printContrast = sanitized.printContrast
        lab.halationScale = sanitized.halationScale
        lab.grainScale = sanitized.grainScale
        lab.grainEnabled = sanitized.grainEnabled
        applyLabSettings(lab)
        refreshDerivedDepthView()
        showNotice(sanitized.rationale.isEmpty ? "Applied directed look." : sanitized.rationale)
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
                pipelineMode: pipelineMode,
                hairMatteEnabled: hairMatteEnabled && selectedLens != nil,
                mistDensity: mistDensity,
                mistStartMeters: mistStartMeters,
                mistWarmth: mistWarmth,
                tiltStrength: tiltStrength,
                tiltAxisDegrees: tiltAxisDegrees,
                hdrGainMapEnabled: hdrGainMapEnabled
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
    ///
    /// Slice 9D vault restore: when the Photos asset carries CineGlass `PHAdjustmentData`, the
    /// exact lens / aperture / film stock / mode / Film Lab / FramingGeometry are restored and the
    /// linked vault RAW + depth sidecars are resolved (opening the existing vault session when its
    /// sidecars are still present, or re-importing the Photos base image with the restored look
    /// when local vault files were purged). Missing / foreign / version-mismatched adjustment data
    /// opens cleanly as a standard non-destructive edit.
    func importPhoto(data: Data, assetIdentifier: String? = nil) async {
        let pendingTeardown = teardownTask
        let importGeneration = openGeneration
        await pendingTeardown?.value
        guard importGeneration == openGeneration, !Task.isCancelled else { return }
        guard !data.isEmpty else {
            errorMessage = "Couldn't read the selected photo."
            return
        }
        // A newer open generation supersedes a stale in-flight import; same-generation double
        // invocations still coalesce into one import.
        if activeImportGeneration == importGeneration { return }
        activeImportGeneration = importGeneration
        isImportingPhoto = true
        errorMessage = nil
        defer {
            if activeImportGeneration == importGeneration {
                activeImportGeneration = nil
                isImportingPhoto = false
            }
        }
        var inspection: PhotoKitAdjustmentInspection?
        if let assetIdentifier {
            inspection = await photoSaver.inspectAdjustment(
                forAssetIdentifier: assetIdentifier,
                sessionStore: sessionStore
            )
            guard importGeneration == openGeneration, !Task.isCancelled else { return }
        }
        let restoredPayload = inspection?.decodeResult.restoredPayload
        if let restoredPayload, let sessionUUID = UUID(uuidString: restoredPayload.sessionID) {
            let loaded = try? await sessionStore.loadSession(id: sessionUUID)
            guard importGeneration == openGeneration, !Task.isCancelled else { return }
            if let loaded {
                await refreshLibrary()
                guard importGeneration == openGeneration, !Task.isCancelled else { return }
                let expectedAfterOpen = openGeneration + 1
                await openSession(
                    id: loaded.record.id,
                    photoAssetIdentifier: assetIdentifier,
                    expectedGeneration: importGeneration
                )
                guard openGeneration == expectedAfterOpen, !Task.isCancelled else { return }
                logVaultLoad(
                    assetIdentifier: assetIdentifier,
                    restored: true,
                    sidecars: inspection?.sidecars ?? .none
                )
                return
            }
        }
        let info = await PhotoImportInspector.shared.inspect(data)
            ?? PhotoImportInfo(pixelWidth: 0, pixelHeight: 0, focalLength35mm: nil)
        guard importGeneration == openGeneration, !Task.isCancelled else { return }
        let fallbackLens = selectedLens ?? lenses.first
        let restoredLens: LensProfile? = restoredPayload.flatMap { payload in
            lensCatalog.first(where: { $0.id == payload.lensID })
                ?? lenses.first(where: { $0.id == payload.lensID })
        }
        let lensResolution = Self.resolvedImportLens(
            restoredLensID: restoredPayload?.lensID,
            restoredLens: restoredLens,
            fallbackLens: fallbackLens
        )
        let metadataLens = lensResolution.lens ?? lenses.first ?? lensCatalog.first
        guard let metadataLens else { return }
        let focal35 = restoredPayload?.targetFocalLengthMm
            ?? info.focalLength35mm
            ?? metadataLens.equivalentFocalLength35mm
        let aperture = restoredPayload?.aperture
            ?? lensResolution.lens?.defaultAperture
            ?? selectedLens?.defaultAperture
            ?? metadataLens.defaultAperture
        let resolvedFilmStockID = restoredPayload?.filmStockID
            ?? selectedFilmStock?.id
            ?? selectedFilmStockId
        let filmStockID = resolvedFilmStockID.isEmpty ? CameraNoneSelection.id : resolvedFilmStockID
        let shutter = CameraControlState.defaultShutterSeconds
        let iso = CameraControlState.defaultISO
        let baseMetadata = CaptureMetadata(
            lensID: lensResolution.lensID,
            lensEngraving: lensResolution.lens?.engravingLabel ?? CameraNoneSelection.displayName,
            exifFocalLength35mm: focal35,
            hardwareZoomFactor: 1.0,
            aperture: aperture,
            shutterSeconds: shutter,
            iso: iso,
            ev100: Self.ev100(aperture: aperture, shutterSeconds: shutter, iso: iso),
            focusMode: .auto,
            focusDistanceMeters: restoredPayload?.focusDistanceMeters,
            whiteBalanceKelvin: nil,
            whiteBalanceTint: nil,
            timestamp: Date()
        )
        do {
            let importOrientation = restoredPayload?.captureOrientation
                ?? (info.pixelWidth > info.pixelHeight ? .landscapeRight : .portrait)
            let record = try await sessionStore.importPhotoSession(
                imageData: data,
                metadata: baseMetadata,
                lensId: lensResolution.lensID,
                aperture: aperture,
                filmStockId: filmStockID,
                labTimingOverrides: restoredPayload?.filmLab.toOverrides() ?? LabTimingOverrides(),
                pipelineMode: restoredPayload?.pipelineMode ?? .cinemaFull,
                pixelWidth: info.pixelWidth,
                pixelHeight: info.pixelHeight,
                targetFocalLengthMm: restoredPayload?.targetFocalLengthMm ?? focal35,
                physicalCameraBaseFocalMm: restoredPayload?.physicalCameraBaseFocalMm ?? focal35,
                cropZoomFactor: restoredPayload?.cropZoomFactor ?? 1.0,
                aspectRatio: restoredPayload?.aspectRatio ?? .native,
                captureOrientation: importOrientation,
                focusPoint: restoredPayload?.focusPoint,
                captureMode: restoredPayload?.captureMode,
                cameraMode: (restoredPayload?.captureMode).map(CameraMode.init(legacyProcessingMode:)),
                hairMatteEnabled: restoredPayload?.hairMatteEnabled
                    ?? (ProOpticsSettings.load().hairMatteDefaultEnabled && lensResolution.lens != nil),
                mistDensity: restoredPayload?.mistDensity ?? 0.0,
                mistStartMeters: restoredPayload?.mistStartMeters ?? 2.0,
                mistWarmth: restoredPayload?.mistWarmth ?? 0.0,
                tiltStrength: restoredPayload?.tiltStrength ?? 0.0,
                tiltAxisDegrees: restoredPayload?.tiltAxisDegrees ?? 0.0,
                hdrGainMapEnabled: restoredPayload?.hdrGainMapEnabled ?? ProOpticsSettings.load().hdrGainMapEnabled
            )
            guard importGeneration == openGeneration, !Task.isCancelled else { return }
            if let assetIdentifier {
                _ = try? await sessionStore.setPhotosAssetIdentifier(id: record.id, assetIdentifier: assetIdentifier)
                guard importGeneration == openGeneration, !Task.isCancelled else { return }
            }
            await refreshLibrary()
            guard importGeneration == openGeneration, !Task.isCancelled else { return }
            let expectedAfterOpen = openGeneration + 1
            await openSession(
                id: record.id,
                photoAssetIdentifier: assetIdentifier,
                expectedGeneration: importGeneration
            )
            guard openGeneration == expectedAfterOpen, !Task.isCancelled else { return }
            if inspection != nil {
                logVaultLoad(
                    assetIdentifier: assetIdentifier,
                    restored: restoredPayload != nil,
                    sidecars: .none
                )
            }
        } catch {
            guard importGeneration == openGeneration, !Task.isCancelled else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Resolves the Lens selection for a Photos import / vault restore. An explicit `Lens: None`
    /// restore payload always stays None (never falls back to a real lens profile).
    nonisolated static func resolvedImportLens(
        restoredLensID: String?,
        restoredLens: LensProfile?,
        fallbackLens: LensProfile?
    ) -> (lensID: String, lens: LensProfile?) {
        if let restoredLensID {
            if CameraNoneSelection.isNone(restoredLensID) {
                return (CameraNoneSelection.id, nil)
            }
            if let restoredLens {
                return (restoredLens.id, restoredLens)
            }
        }
        if let fallbackLens {
            return (fallbackLens.id, fallbackLens)
        }
        return (CameraNoneSelection.id, nil)
    }

    /// Pure Lens/Film `None` bypass flags shared by Darkroom preview and export requests.
    nonisolated static func renderBypassFlags(
        lensID: String,
        filmStockID: String
    ) -> (applyOptical: Bool, applyFilm: Bool) {
        (!CameraNoneSelection.isNone(lensID), !CameraNoneSelection.isNone(filmStockID))
    }

    /// Vault lifecycle telemetry for `PHAdjustmentData` restore (`vault:load`).
    private func logVaultLoad(
        assetIdentifier: String?,
        restored: Bool,
        sidecars: CineGlassAdjustmentPayload.SidecarAvailability
    ) {
        AppSessionLogger.shared.log(
            .capture,
            "vault:load assetId=\(assetIdentifier ?? "none") restored=\(restored) sidecars=\(sidecars.rawValue)",
            flushImmediately: true
        )
    }

    /// Builds the compact `PHAdjustmentData` recipe for a Darkroom export (references the vault
    /// RAW / depth sidecars by `sessionID`; never embeds binaries).
    private func makeExportAdjustmentPayload(sessionID: UUID) -> CineGlassAdjustmentPayload {
        let sourceWidth = max(fullPixelWidth > 0 ? fullPixelWidth : (activeRecord?.pixelWidth ?? 1), 1)
        let sourceHeight = max(fullPixelHeight > 0 ? fullPixelHeight : (activeRecord?.pixelHeight ?? 1), 1)
        let geometry = FramingGeometry(
            sensorSize: FramingGeometry.PixelSize(width: sourceWidth, height: sourceHeight),
            deviceOrientation: exportOrientation,
            lensCropZoom: capturedCropZoomFactor,
            aspectRatio: selectedAspectRatio,
            lensNativeGuide: capturedLensNativeGuide
        )
        let targetFocal = activeRecord?.targetFocalLengthMm
            ?? launchSnapshot?.targetFocalLengthMm
            ?? selectedLens?.equivalentFocalLength35mm
            ?? 28
        let physicalBase = activeRecord?.physicalCameraBaseFocalMm
            ?? launchSnapshot?.physicalCameraBaseFocalMm
            ?? targetFocal
        let hasRaw = activeSourceFormat == .dng
        let hasDepth = baseDepthMap != nil || activeRecord?.depthSource != nil
        let sidecars: CineGlassAdjustmentPayload.SidecarAvailability = {
            switch (hasRaw, hasDepth) {
            case (true, true): return .rawAndDepth
            case (true, false): return .raw
            case (false, true): return .depth
            case (false, false): return .none
            }
        }()
        return CineGlassAdjustmentPayload(
            sessionID: sessionID.uuidString,
            captureMode: captureMode ?? .nativeFilm,
            lensID: selectedLensId,
            aperture: aperture,
            filmStockID: selectedFilmStockId,
            printEmulation: selectedFilmStock?.printStock.name,
            pipelineMode: pipelineMode,
            filmLab: effectiveLabSettings,
            framing: geometry,
            focusPoint: focusPoint,
            focusDistanceMeters: resolvedFocusDistanceMeters ?? focusDistanceMeters,
            aspectRatio: selectedAspectRatio,
            captureOrientation: exportOrientation,
            targetFocalLengthMm: targetFocal,
            physicalCameraBaseFocalMm: physicalBase,
            cropZoomFactor: capturedCropZoomFactor,
            sidecars: sidecars,
            capturedAt: activeRecord?.createdAt,
            hairMatteEnabled: hairMatteEnabled && selectedLens != nil,
            mistDensity: mistDensity,
            mistStartMeters: mistStartMeters,
            mistWarmth: mistWarmth,
            tiltStrength: tiltStrength,
            tiltAxisDegrees: tiltAxisDegrees,
            hdrGainMapEnabled: hdrGainMapEnabled
        )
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
              let source = previewSource else {
            return
        }
        // Drop a tagged cropped depth estimate that no longer matches the displayed crop BEFORE
        // rendering — the coordinator then estimates depth fresh on the new working frame in this
        // same pass (a mismatched cropped estimate is never consumed by the optical pipeline).
        refreshDerivedDepthView(scheduleReEstimate: false)
        // Lens: None / Film: None still renders — placeholder profiles carry the request ABI and
        // the explicit `applyOptical` / `applyFilm` flags skip the bypassed stages.
        guard let lens = selectedLens ?? lenses.first ?? lensCatalog.first,
              let stock = selectedFilmStock ?? filmStocks.first ?? filmCatalog.first else {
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
                // Always hand the IMMUTABLE base depth map to the coordinator — it derives the
                // cropped working view fresh for this render (never a chain-cropped map).
                depthMap: baseDepthMap,
                metadata: nil,
                request: request
            )
            // Generation-token safety: a newer edit or a closed session discards this result.
            guard generation == previewGeneration, !Task.isCancelled, activeSessionId == sessionId else {
                return
            }
            let telemetry = await currentDepthTelemetry(
                for: result.depthMap,
                reusingCachedDepth: baseDepthMap != nil
            )
            guard generation == previewGeneration, !Task.isCancelled, activeSessionId == sessionId else {
                return
            }
            renderedImage = UIImage(cgImage: result.cgImage)
            imageAspectRatio = CGFloat(result.width) / CGFloat(max(result.height, 1))
            previewRenderMilliseconds = result.totalMilliseconds
            lastRenderedGeneration = generation
            if let opticalFocus = result.optical?.focusDistanceMeters, opticalFocus.isFinite, opticalFocus > 0 {
                renderedFocusDistanceMeters = opticalFocus
            }
            if let refined = result.refinedDepthMap {
                refinedDepthPreview = refined
            }
            absorbDepth(result.depthMap, sessionId: sessionId, telemetry: telemetry)
            refreshDepthMapPreviewImage()
            await persistCurrentEdits(previewImage: renderedImage)
        } catch {
            guard generation == previewGeneration else { return }
            isEstimatingDepth = false
            previewErrorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Captures exact Depth Pro 2 tier / input resolution / inference-ms provenance for the map
    /// produced by the latest render so the Darkroom badge and `session.json` persist it.
    /// When a previously cached depth map is reused without a new CoreML pass, the session's
    /// persisted telemetry is preserved instead of being overwritten with an idle snapshot.
    private func currentDepthTelemetry(
        for map: MetricDepthMap?,
        reusingCachedDepth: Bool = false
    ) async -> DepthSessionTelemetry? {
        guard let map else { return recordedDepthTelemetry }
        switch map.source {
        case .depthPro2Global, .depthPro2Tiled:
            if reusingCachedDepth, let existing = recordedDepthTelemetry, existing.isDepthPro2 {
                return existing
            }
            let snapshot = await DepthPro2CoreMLEstimator.shared.runtimeSnapshot()
            return snapshot.recordedTelemetry(source: map.source)
                ?? DepthSessionTelemetry(
                    tier: recordedDepthTelemetry?.tier,
                    inputResolution: recordedDepthTelemetry?.inputResolution,
                    inferenceMs: recordedDepthTelemetry?.inferenceMs,
                    source: map.source
                )
        case .avDepthData, .heuristicFallback:
            return DepthSessionTelemetry(
                tier: nil,
                inputResolution: nil,
                inferenceMs: nil,
                source: map.source
            )
        }
    }

    /// Stores a freshly estimated depth map (first render of an imported photo) in memory, samples
    /// the focus distance readout, caches it on disk for every later edit, and unloads the resident
    /// Depth Pro 2 CoreML model as soon as the computed map is cached.
    ///
    /// `map` is the render's derived cropped view. It is adopted as the new immutable `baseDepthMap`
    /// ONLY when no base exists yet; a cropped view of an existing base is never written back over
    /// the base (Stage 10C Bug 1 — no recursive 1/cropZoom shrink). A freshly adopted estimate is
    /// tagged with the geometry it was estimated in (`baseDepthGeometry`), so an aspect/guide
    /// change re-estimates rather than mis-cropping the cropped estimate.
    func absorbDepth(
        _ map: MetricDepthMap?,
        sessionId: UUID,
        telemetry: DepthSessionTelemetry? = nil
    ) {
        isEstimatingDepth = false
        guard let map else {
            depthSourceLabel = baseDepthMap.map { Self.depthSourceLabel(for: $0.source) } ?? "Preparing…"
            return
        }
        depthSourceLabel = Self.depthSourceLabel(for: map.source)
        let previousTelemetry = recordedDepthTelemetry
        if let telemetry {
            recordedDepthTelemetry = telemetry
        }
        let telemetryChanged = telemetry != nil && telemetry != previousTelemetry
        let adoptedFreshBase = baseDepthMap == nil
        if adoptedFreshBase {
            baseDepthMap = map
            // A fresh estimate on a cropped working frame is tagged with its estimate geometry
            // (so an aspect/guide change drops + re-estimates); an estimate on the full upright
            // sensor frame is a full-frame base (`nil`) that can be re-cropped for any geometry.
            baseDepthGeometry = activeCropGeometry.flatMap { Self.isFullFrameCrop($0) ? nil : $0 }
        }
        let previousDerived = depthMap
        refreshDerivedDepthView()
        let derivedChanged = depthMap?.width != previousDerived?.width
            || depthMap?.height != previousDerived?.height
            || depthMap?.source != previousDerived?.source
        if adoptedFreshBase || derivedChanged {
            refreshFocusDistanceFromDepth()
        }
        guard adoptedFreshBase || telemetryChanged else { return }
        let telemetryToPersist = recordedDepthTelemetry
        let baseToPersist = baseDepthMap
        Task { [weak self] in
            guard let baseToPersist else { return }
            try? await self?.sessionStore.storeDepthMap(
                id: sessionId,
                depthMap: baseToPersist,
                telemetry: telemetryToPersist
            )
        }
        // Bug 4: the computed depth map is now cached for the open session — unload the resident
        // Depth Pro 2 CoreML model immediately (~820 MB RAM reclaimed; it reloads only if a new
        // photo without a cached depth map is opened).
        if adoptedFreshBase, let baseToPersist,
           baseToPersist.source == .depthPro2Global || baseToPersist.source == .depthPro2Tiled {
            let estimator = DepthPro2CoreMLEstimator.shared
            Task { [weak self] in
                await estimator.unloadModel()
                let snapshot = await estimator.runtimeSnapshot()
                guard let self else { return }
                self.depthRuntime = snapshot
            }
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
                previewJPEGData: previewData,
                aspectRatio: selectedAspectRatio,
                depthTelemetry: recordedDepthTelemetry,
                hairMatteEnabled: hairMatteEnabled && selectedLens != nil,
                mistDensity: mistDensity,
                mistStartMeters: mistStartMeters,
                mistWarmth: mistWarmth,
                tiltStrength: tiltStrength,
                tiltAxisDegrees: tiltAxisDegrees,
                hdrGainMapEnabled: hdrGainMapEnabled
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
                    hasDepth: sessions[index].hasDepth || baseDepthMap != nil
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
    /// streams `OpticalStageProgress` into `exportProgress` (→ Gallery Photo Mode utility strip), encodes the
    /// graded rendered frame as Display P3 HEIF/JPEG with full lens + film EXIF metadata, and
    /// saves it as the PRIMARY `.photo` resource in Photos.
    ///
    /// Stage 9B-Fix-1B: Darkroom export ALWAYS renders through `MasterRenderCoordinator` (active
    /// film stock, Film Lab printer lights/halation/grain, 23-stage optical bokeh, focal crop and
    /// working aspect crop). An ungraded DNG / Chromagraph sidecar can never override the
    /// rendered image and Darkroom export never attaches RAW bytes to Photos.
    func exportToPhotos() async {
        guard !isExporting else { return }
        guard let coordinator else {
            exportErrorMessage = MasterRenderError.metalUnavailable.errorDescription
            AppSessionLogger.shared.log(
                .export,
                level: .error,
                "export:rejected Metal unavailable — \(exportErrorMessage ?? "unknown")",
                flushImmediately: true
            )
            return
        }
        guard let sessionId = activeSessionId,
              let lens = selectedLens ?? lenses.first ?? lensCatalog.first,
              let stock = selectedFilmStock ?? filmStocks.first ?? filmCatalog.first,
              let payload = makePayload() else {
            exportErrorMessage = "Open a session before exporting."
            AppSessionLogger.shared.log(
                .export,
                level: .error,
                "export:rejected no active session / lens / stock / payload",
                flushImmediately: true
            )
            return
        }
        ActionBreadcrumb.write("export:prepare")
        // Drop a tagged cropped depth estimate that no longer matches the export crop BEFORE the
        // export render — the coordinator then estimates depth fresh for the export geometry (a
        // mismatched cropped estimate is never baked into the Photos export).
        refreshDerivedDepthView(scheduleReEstimate: false)
        let exportCap = MemoryBudgetMonitor.fullExportWorkingLongEdge(
            totalPhysicalBytes: MemoryBudgetMonitor.current().totalPhysicalBytes
        )
        let bypassFlags = Self.renderBypassFlags(lensID: selectedLensId, filmStockID: selectedFilmStockId)
        let activePipeline = MasterRenderCoordinator.resolvedPipelineTag(
            mode: pipelineMode,
            applyOptical: bypassFlags.applyOptical,
            applyFilm: bypassFlags.applyFilm,
            filmEngineVersion: FilmEngineVersion.current
        )
        AppSessionLogger.shared.log(
            .export,
            "export:start session=\(sessionId.uuidString) lens=\(lens.id) aperture=\(String(format: "f/%.1f", aperture)) stock=\(stock.id) source=\(fullPixelWidth)x\(fullPixelHeight) tier=fullCinemaExport cap=\(exportCap)px cachedDepth=\(baseDepthMap != nil) pipeline=\(activePipeline)",
            flushImmediately: true
        )
        // Upgrade a low-resolution preview depth cache to the export bucket when the user selected
        // a higher Depth Resolution preset (or Auto's export bucket exceeds the cached preview
        // bucket), instead of upsampling a 640×360 map 6×–10× to 10–48 MP.
        let upgradeDepthForExport = !isLensNoneSelected && shouldUpgradeDepthForExport()
        if upgradeDepthForExport {
            let cached = recordedDepthTelemetry?.inputResolution?.rawValue ?? "unknown"
            let desired = desiredExportDepthFunction().rawValue
            AppSessionLogger.shared.log(
                .export,
                "export:depth-upgrade cached=\(cached) export=\(desired)",
                flushImmediately: true
            )
        }
        // Claim the export generation BEFORE the pre-export Depth Pro 2 unload await so a
        // dismissal reset during that await invalidates this export instead of letting it save
        // after Photo Mode closed back to Grid.
        exportGeneration += 1
        let generation = exportGeneration
        // Free the resident CoreML Depth Pro 2 model BEFORE `.fullCinemaExport` allocates
        // full-resolution Metal textures when no depth re-estimate is needed: CoreML RAM never
        // overlaps the optical/film render heaps. When upgrading, the model stays loaded for the
        // coordinator's export-resolution pass and is unloaded right after the guided pass.
        if baseDepthMap != nil && !upgradeDepthForExport {
            let estimator = DepthPro2CoreMLEstimator.shared
            await estimator.unloadModel()
            depthRuntime = await estimator.runtimeSnapshot()
        }
        guard generation == exportGeneration, !Task.isCancelled else {
            ActionBreadcrumb.finish()
            return
        }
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
                // Always pass the immutable base map; the coordinator derives the export crop view.
                cachedDepthMap: upgradeDepthForExport ? nil : baseDepthMap,
                progress: { [weak self] event in
                    Task { @MainActor [weak self] in
                        self?.handleExportProgress(event, generation: generation)
                    }
                }
            )
            guard generation == exportGeneration else { return }
            exportPhaseTask?.cancel()
            AppSessionLogger.shared.log(
                .export,
                "export:rendered \(result.width)x\(result.height) depth=\(result.depthSource?.rawValue ?? "none") optical=\(Int(result.opticalMilliseconds.rounded()))ms film=\(Int(result.filmMilliseconds.rounded()))ms total=\(Int(result.totalMilliseconds.rounded()))ms pipeline=\(result.pipelineTag)",
                flushImmediately: true
            )
            // The export result's depth map is either a derived view of the cached base or a fresh
            // estimate (`upgradeDepthForExport` / no base yet). Adopt a fresh estimate as the new
            // immutable base; never overwrite the base with a derived cropped view.
            let wasFreshDepthEstimate = upgradeDepthForExport || baseDepthMap == nil
            if let map = result.depthMap, wasFreshDepthEstimate {
                baseDepthMap = map
                baseDepthGeometry = activeCropGeometry.flatMap { Self.isFullFrameCrop($0) ? nil : $0 }
                depthSourceLabel = Self.depthSourceLabel(for: map.source)
                if let telemetry = await currentDepthTelemetry(for: map, reusingCachedDepth: false) {
                    recordedDepthTelemetry = telemetry
                }
                refreshDerivedDepthView()
                refreshFocusDistanceFromDepth()
                refreshDepthMapPreviewImage()
                try? await sessionStore.storeDepthMap(
                    id: sessionId,
                    depthMap: map,
                    telemetry: recordedDepthTelemetry
                )
                // A freshly estimated / upgraded export depth map is now cached; drop CoreML RAM
                // before encoding / saving the 24 MP master.
                let estimator = DepthPro2CoreMLEstimator.shared
                await estimator.unloadModel()
                depthRuntime = await estimator.runtimeSnapshot()
            } else if result.depthMap != nil {
                refreshDerivedDepthView()
            }
            ActionBreadcrumb.write("export:encode")
            let printerLights = result.filmRender?.timing.printerLightsRGB
                ?? effectiveLabSettings.printerLights.map { SIMD3<Float>(Float($0.x), Float($0.y), Float($0.z)) }
                ?? SIMD3<Float>(25, 25, 25)
            let exportData = try Self.encodeExportData(
                from: result,
                metadata: resolvedMetadata(lens: lens),
                lens: lens,
                stock: stock,
                printerLights: printerLights,
                lensIdOverride: isLensNoneSelected ? CameraNoneSelection.id : nil,
                filmStockIdOverride: isFilmNoneSelected ? CameraNoneSelection.id : nil,
                printStockOverride: isFilmNoneSelected ? CameraNoneSelection.displayName : nil,
                gainMap: result.hdrGainMap
            )
            exportProgress = .savingPhase
            ActionBreadcrumb.write("export:save")
            // Darkroom export never attaches RAW/Chromagraph bytes: the graded rendered Display P3
            // image is the rendered `.photo` content written through `PHContentEditingOutput` with
            // a fresh `CineGlassAdjustmentPayload` (updates the linked Photos asset in place when
            // the session came from Photos, otherwise creates a new re-editable adjusted asset).
            let adjustment = makeExportAdjustmentPayload(sessionID: sessionId)
            // Base asset resources for the "asset missing from Photos" fallback: a real companion /
            // source image as `.photo` and (for RAW sessions) the DNG as `.alternatePhoto`.
            let fallbackBasePhoto: Data? = {
                if let companion = activeCompanionData, !companion.isEmpty,
                   PhotoKitSaver.encodedUniformTypeIdentifier(for: companion) != nil {
                    return companion
                }
                if let source = activeSourceData, !source.isEmpty,
                   PhotoKitSaver.encodedUniformTypeIdentifier(for: source) != nil {
                    return source
                }
                return exportData
            }()
            let fallbackRawDNG: Data? = {
                if let source = activeSourceData, PhotoKitSaver.isValidDNGContainer(source) {
                    return source
                }
                return nil
            }()
            var existingAsset = sourcePhotoAssetIdentifier
            // Immediate-open race: the capture's Photos save may have persisted the asset link on
            // the vault record just after this editor loaded it — pick it up before exporting so
            // the first re-export still edits the original asset instead of creating a duplicate.
            if existingAsset == nil, let refreshed = await sessionStore.photosAssetIdentifier(for: sessionId) {
                existingAsset = refreshed
                sourcePhotoAssetIdentifier = refreshed
            }
            let outcome = try await photoSaver.saveEdit(
                encodedData: exportData,
                originalBaseData: fallbackBasePhoto,
                rawDNGData: fallbackRawDNG,
                adjustment: adjustment,
                existingAssetIdentifier: existingAsset
            )
            sourcePhotoAssetIdentifier = outcome.assetIdentifier
            _ = try? await sessionStore.setPhotosAssetIdentifier(
                id: sessionId,
                assetIdentifier: outcome.assetIdentifier
            )
            guard generation == exportGeneration else { return }
            lastExportMilliseconds = result.totalMilliseconds
            lastExportPixelWidth = result.width
            lastExportPixelHeight = result.height
            let megapixels = Double(result.width * result.height) / 1_000_000.0
            let megapixelText = megapixels.formatted(.number.precision(.fractionLength(1)).grouping(.never))
            exportSuccessMessage = "Saved to Photos · \(result.width)×\(result.height) (\(megapixelText) MP) · Display P3 · \(Int(result.totalMilliseconds.rounded())) ms"
            AppSessionLogger.shared.log(
                .export,
                "export:saved \(result.width)x\(result.height) mp=\(megapixelText) displayP3 encoded=\(exportData.count)B total=\(Int(result.totalMilliseconds.rounded()))ms edited=\(outcome.editedExisting) assetId=\(outcome.assetIdentifier) mode=\(captureMode?.rawValue ?? "unknown")",
                flushImmediately: true
            )
            haptics.play(.lensDetent)
        } catch let error as PhotoKitSaveError {
            guard generation == exportGeneration else { return }
            exportErrorMessage = error.errorDescription ?? "Couldn't save to Photos."
            AppSessionLogger.shared.log(
                .export,
                level: .error,
                "export:save-failed \(error.errorDescription ?? "PhotoKitSaveError")",
                flushImmediately: true
            )
        } catch {
            guard generation == exportGeneration else { return }
            let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            exportErrorMessage = message
            AppSessionLogger.shared.log(
                .export,
                level: .error,
                "export:render-failed \(message)",
                flushImmediately: true
            )
        }
    }

    /// Encodes a rendered master result as a Display P3 HEIF/JPEG with rewritten CineGlass EXIF.
    /// Pure/static so tests can prove the exported bytes are the graded rendered image.
    nonisolated static func encodeExportData(
        from result: MasterRenderResult,
        metadata: CaptureMetadata,
        lens: LensProfile,
        stock: FilmStockProfile,
        printerLights: SIMD3<Float> = SIMD3<Float>(25, 25, 25),
        lensIdOverride: String? = nil,
        filmStockIdOverride: String? = nil,
        printStockOverride: String? = nil,
        gainMap: HDRGainMapBitmap? = nil
    ) throws -> Data {
        let tag = FilmExifTag(
            lensId: lensIdOverride ?? lens.id,
            filmStockId: filmStockIdOverride ?? stock.id,
            printStock: printStockOverride ?? stock.printStock.name,
            printerLightsRGB: [printerLights.x, printerLights.y, printerLights.z],
            pipeline: result.pipelineTag
        )
        // Darkroom export is written as a Display P3 JPEG: `PHContentEditingOutput.renderedContentURL`
        // only accepts JPEG (PhotoKit rejects HEIC with error 3300).
        if let p3 = PhotoKitSaver.makeDisplayP3Image(from: result.cgImage) {
            return try PhotoKitSaver.encodeJPEGWithMetadata(
                p3,
                metadata: metadata,
                filmTag: tag,
                gainMap: gainMap
            )
        }
        if let encoded = result.encodedData, !encoded.isEmpty {
            return encoded
        }
        throw MasterRenderError.encodingFailed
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

    // MARK: - Export depth resolution upgrade

    /// Export-resolution Depth Pro 2 bucket for this device/preference, including the live
    /// available-memory step-down applied by the estimator.
    private func desiredExportDepthFunction() -> DepthPro2ResolutionFunction {
        let root = ModelDownloader.defaultModelsRootDirectory()
        let preference = ModelDownloader.resolveInitialResolutionPreference(root: root)
        let tier = recordedDepthTelemetry?.tier
            ?? DepthPro2CoreMLEstimator.resolveModelSelection(root: root)?.tier
            ?? depthRuntime.lastTier
            ?? modelInstaller.selectedTier
        let memory = MemoryBudgetMonitor.current()
        return DepthPro2TierPolicy.resolvedFunction(
            tier: tier,
            qualityMode: .ultraExport,
            preference: preference,
            physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory,
            availableBytes: memory.availableBytes,
            memoryTier: memory.tier
        )
    }

    /// `true` when a cached Depth Pro 2 preview depth map was produced at a lower resolution bucket
    /// than the resolved export bucket (e.g. cached 640×360 preview → selected 896×512 / 1138×640
    /// export) and must be re-estimated during export instead of upsampled 6×–10×.
    private func shouldUpgradeDepthForExport() -> Bool {
        guard let map = baseDepthMap,
              map.source == .depthPro2Global || map.source == .depthPro2Tiled else {
            return false
        }
        let desired = desiredExportDepthFunction()
        if let cached = recordedDepthTelemetry?.inputResolution {
            return desired.resolutionRank > cached.resolutionRank
        }
        return desired != .res640x360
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
        let focusNormalized = focusPoint.map { SIMD2<Float>(Float($0.x), Float($0.y)) }
        let flags = Self.renderBypassFlags(lensID: selectedLensId, filmStockID: selectedFilmStockId)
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
            applyDistortion: true,
            cropZoomFactor: capturedCropZoomFactor,
            aspectRatioOption: selectedAspectRatio,
            lensNativeGuide: capturedLensNativeGuide,
            captureOrientation: exportOrientation,
            focusPointNormalized: focusNormalized,
            fullFrameFocalLength35mm: activeRecord?.physicalCameraBaseFocalMm,
            applyOptical: flags.applyOptical,
            applyFilm: flags.applyFilm,
            filmEngineVersion: FilmEngineVersion.current,
            hairMatteEnabled: hairMatteEnabled && flags.applyOptical,
            mistDensity: mistDensity,
            mistStartMeters: mistStartMeters,
            mistWarmth: mistWarmth,
            tiltStrength: flags.applyOptical ? tiltStrength : 0.0,
            tiltAxisDegrees: tiltAxisDegrees,
            hdrGainMapEnabled: hdrGainMapEnabled,
            hdrHeadroomStops: ProOpticsSettings.load().hdrHeadroomStops
        )
    }

    /// Canonical centered focal crop for the open session: the greater of the persisted
    /// `cropZoomFactor` and the canonical `max(1, targetFocal / physicalBase)` derivation from the
    /// record's persisted focal pair — a capture can never open uncropped (Stage 9B-Fix-1B2).
    private var capturedCropZoomFactor: Double {
        if let record = activeRecord {
            let canonical = AspectCropper.cropZoomFactor(
                targetFocalLengthMm: record.targetFocalLengthMm,
                physicalBaseFocalMm: record.physicalCameraBaseFocalMm
            )
            return max(max(1.0, record.cropZoomFactor), canonical)
        }
        guard let snapshot = launchSnapshot else { return 1.0 }
        let canonical = AspectCropper.cropZoomFactor(
            targetFocalLengthMm: snapshot.targetFocalLengthMm,
            physicalBaseFocalMm: snapshot.physicalCameraBaseFocalMm
        )
        return max(max(1.0, snapshot.cropZoomFactor), canonical)
    }

    /// Native aspect guide of the lens the session was CAPTURED with. `.native` working aspect
    /// resolves against this guide so retroactive lens swaps update the optical rendering without
    /// ever reframing the captured crop or its depth alignment.
    ///
    /// A capture with `Lens: None` (Normal mode default) uses the iPhone sensor-native 4:3 guide —
    /// it must never be re-cropped to a 3:2 lens guide when reopened in the Darkroom.
    private var capturedLensNativeGuide: String {
        let capturedID = activeRecord?.captureMetadata.lensID ?? activeBaseMetadata?.lensID
        if let capturedID, !CameraNoneSelection.isNone(capturedID),
           let lens = lensCatalog.first(where: { $0.id == capturedID })
            ?? lenses.first(where: { $0.id == capturedID }) {
            return lens.aspectRatioGuide
        }
        if let guide = launchSnapshot?.lensNativeGuide, !guide.isEmpty {
            return guide
        }
        // Captured with Lens: None (Normal default) / unknown / blank lens id → sensor-native 4:3
        // (a Normal 4:3 capture must never be re-cropped to a 3:2 lens guide).
        return "4:3"
    }

    /// Display aspect (width ÷ height) of the upright cropped working frame for the open session.
    private func croppedDisplayAspect(sourceWidth: Int, sourceHeight: Int) -> CGFloat {
        let guide = capturedLensNativeGuide
        let aspect = AspectCropper.resolvedLandscapeAspectRatio(
            option: selectedAspectRatio,
            lensNativeGuide: guide
        )
        let geometry = AspectCropper.captureCropGeometry(
            sourceWidth: sourceWidth,
            sourceHeight: sourceHeight,
            orientation: exportOrientation,
            aspectLandscapeRatio: aspect,
            lensNativeGuide: guide,
            cropZoomFactor: capturedCropZoomFactor
        )
        let value = Double(geometry.outputWidth) / Double(max(geometry.outputHeight, 1))
        guard value.isFinite, value > 0 else {
            return CGFloat(sourceWidth) / CGFloat(max(sourceHeight, 1))
        }
        return CGFloat(value)
    }

    /// Builds a `CapturedFramePayload` from the active session's original bytes with metadata
    /// rewritten for the currently selected lens, virtual aperture, and film stock.
    private func makePayload() -> CapturedFramePayload? {
        guard let data = activeSourceData,
              let lens = selectedLens ?? lenses.first ?? lensCatalog.first else {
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
        let resolvedLensID = selectedLensId.isEmpty
            ? lens.id
            : (CameraNoneSelection.isNone(selectedLensId) ? CameraNoneSelection.id : selectedLensId)
        let engraving = selectedLens?.engravingLabel
            ?? (CameraNoneSelection.isNone(resolvedLensID) ? CameraNoneSelection.displayName : lens.engravingLabel)
        return CaptureMetadata(
            lensID: resolvedLensID,
            lensEngraving: engraving,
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

    /// Full-sensor source crop geometry for the open session (focal + aspect + orientation).
    private var activeCropGeometry: CaptureCropGeometry? {
        guard let record = activeRecord else { return nil }
        let width = fullPixelWidth > 0 ? fullPixelWidth : record.pixelWidth
        let height = fullPixelHeight > 0 ? fullPixelHeight : record.pixelHeight
        guard width > 0, height > 0 else { return nil }
        let guide = capturedLensNativeGuide
        let aspect = AspectCropper.resolvedLandscapeAspectRatio(
            option: selectedAspectRatio,
            lensNativeGuide: guide
        )
        return AspectCropper.captureCropGeometry(
            sourceWidth: width,
            sourceHeight: height,
            orientation: exportOrientation,
            aspectLandscapeRatio: aspect,
            lensNativeGuide: guide,
            cropZoomFactor: capturedCropZoomFactor
        )
    }

    /// Maps a reticle point normalized in the rendered (cropped) image back into the full-sensor
    /// depth map's normalized coordinates (inverse of focal/aspect crop + orientation).
    private func depthSamplePoint(forRenderedPoint point: FocusPointRecord) -> (Double, Double) {
        guard let geometry = activeCropGeometry else { return (point.x, point.y) }
        // New depth maps are cached directly in the upright cropped working frame; only legacy
        // full-sensor maps need the inverse crop/rotation mapping.
        if let map = depthMap, map.matchesCroppedFrame(geometry) {
            return (point.x, point.y)
        }
        let rect = geometry.normalizedRect
        let displayU = Double(rect.origin.x) + point.x * Double(rect.width)
        let displayV = Double(rect.origin.y) + point.y * Double(rect.height)
        switch geometry.rotationSteps {
        case 1:
            return (displayV, 1.0 - displayU)
        case 2:
            return (1.0 - displayU, 1.0 - displayV)
        case 3:
            return (1.0 - displayV, displayU)
        default:
            return (displayU, displayV)
        }
    }

    /// Re-samples the cached depth map at `focusPoint` and publishes the metric distance readout.
    func refreshFocusDistanceFromDepth() {
        guard let point = focusPoint, let map = depthMap else {
            resolvedFocusDistanceMeters = focusPoint == nil ? nil : focusDistanceMeters
            return
        }
        let sample = depthSamplePoint(forRenderedPoint: point)
        if let distance = Self.sampleDepthMeters(map, normalizedX: sample.0, normalizedY: sample.1) {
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

    /// Live, actionable depth-engine chip copy for the Darkroom canvas. Always reflects the exact
    /// active Depth Pro 2 tier, input resolution and inference ms:
    /// `"Depth Pro 2 B · 1138×640 · 412 ms"` / `"Depth Pro 2 H+ · 1280×720 · 910 ms"` or
    /// `"AVDepthData"` / `"Fallback"`.
    var liveDepthStatusText: String {
        switch depthRuntime.loadState {
        case .loading(let tier, _), .inferring(let tier, _, _):
            return "Depth Pro 2 \(tier.shortName) · Running…"
        case .loaded(let tier, let function, _):
            if let ms = depthRuntime.lastInferenceMs, ms.isFinite, ms >= 0 {
                return DepthEngineRuntimeSnapshot.depthBadgeText(tier: tier, function: function, inferenceMs: ms)
            }
            return DepthEngineRuntimeSnapshot.depthBadgeText(tier: tier, function: function, inferenceMs: nil)
        case .failed:
            return baseDepthMap?.source == .avDepthData || depthRuntime.lastDepthSource == .avDepthData
                ? "AVDepthData"
                : "Fallback"
        case .unloaded:
            if isEstimatingDepth {
                return "Depth Pro 2 · Running…"
            }
            if let source = baseDepthMap?.source ?? depthRuntime.lastDepthSource {
                switch source {
                case .depthPro2Tiled, .depthPro2Global:
                    if let recorded = recordedDepthTelemetry, recorded.isDepthPro2 {
                        return recorded.badgeText
                    }
                    let tier = depthRuntime.lastTier
                    let function = depthRuntime.lastFunction
                    let ms = depthRuntime.lastInferenceMs
                    if tier != nil || function != nil || ms != nil {
                        return DepthEngineRuntimeSnapshot.depthBadgeText(
                            tier: tier,
                            function: function,
                            inferenceMs: ms
                        )
                    }
                    return "Depth Pro 2 · Ready"
                case .avDepthData:
                    return "AVDepthData"
                case .heuristicFallback:
                    return "Fallback"
                }
            }
            if let recorded = recordedDepthTelemetry, recorded.isDepthPro2 {
                return recorded.badgeText
            }
            if let recorded = recordedDepthTelemetry, recorded.source == .avDepthData {
                return "AVDepthData"
            }
            if let recorded = recordedDepthTelemetry, recorded.source == .heuristicFallback {
                return "Fallback"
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
