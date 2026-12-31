import CoreGraphics
import CoreMedia
import Foundation
import ImageIO
import Observation
import os
import UIKit
import UniformTypeIdentifiers

/// MainActor coordinator for the CineGlass viewfinder.
///
/// Owns the lens roster, Auto / Manual control state, viewfinder UI state (floating glass panel,
/// frame guide, focus reticle, auto-zoom toast, film stock, flash, RAW, pipeline mode, Film Lab
/// look), live histogram bins, telemetry, and last capture summary, and bridges UI intent to the
/// non-`MainActor` `CameraActor`.
@MainActor
@Observable
final class AppState {
    let lenses: [LensProfile]
    /// Complete 30-lens catalog (6 legacy + 20 Surface & Stop patent + 4 Stage 11B cinema lenses) for the focal wheel
    /// and Lens & Aperture sheet.
    let lensCatalog: [LensProfile]
    /// Four real Stage 3 Film V2 profiles (`Resources/FilmStocks/*.json`) in deterministic roster order.
    let filmStocks: [FilmStockProfile]
    /// Stage 9B complete 23-stock calibrated catalog (4 legacy + 19 new) for discovery & selection.
    let filmCatalog: [FilmStockProfile]
    let camera: CameraActor
    let haptics: HapticsEngine
    let photoSaver: PhotoKitSaver
    /// Non-destructive Darkroom session store (`Application Support/DarkroomSessions`).
    let sessionStore: DarkroomSessionStore
    /// Live View Depth Experiment Lab coordinator (canonical owner of live depth modes).
    let liveDepth: LiveDepthCoordinator

    // MARK: Camera & control state

    var selectedLens: LensProfile?
    var controlState: CameraControlState
    var telemetry: CameraTelemetry
    var mapping: FocalMappingResult
    var geometry: HardwareCameraGeometry
    var isCameraAvailable = false
    var isCameraStarting = true
    var cameraError: CameraError?
    var isCapturing = false
    var lastCapture: CaptureSummary?
    /// Companion HEIF/JPEG bytes from the last capture (source for the thumbnail + inspector).
    var lastThumbnailData: Data?
    /// Darkroom session persisted for the last capture; the bottom-left thumbnail opens it.
    var lastCaptureSessionId: UUID?
    var captureError: String?
    /// Transient non-blocking PhotoKit notice (e.g. add-only Photos permission denied).
    var photoSaveNotice: String?

    // MARK: Stage 8 viewfinder state

    /// Floating glass panel / precision ruler currently presented above the deck (single source of truth).
    var activePanel: ViewfinderPanel?
    /// Compact horizontal film-canister swipe strip under the top Film pill (Stage 9B-Fix-1C).
    var isFilmStripPresented = false
    var selectedFrameGuide: FrameGuideMode = .lensNative
    var showsRuleOfThirds = false
    /// Stage 12A persisted preview-only assists (horizon level / focus peaking / zebras; all off).
    var assistSettings: ViewfinderAssistSettings = ViewfinderAssistSettings.load()
    /// Stage 13A persisted pro-optics defaults (HDR gain map + headroom + hair matte default).
    var proOpticsSettings: ProOpticsSettings = ProOpticsSettings.load()
    /// Stage 12A active film engine mirrored from UserDefaults for live Spectral LUT parity.
    var filmEngineVersion: FilmEngineVersion = FilmEngineVersion.current
    /// Stage 12A lifecycle-gated CoreMotion horizon level monitor.
    let horizonLevel = HorizonLevelMonitor()
    var focusReticle: FocusReticleState?
    /// Live View Depth Experiment Lab focus plane (meters): updated by tap-to-focus / manual
    /// focus and kept after the reticle fades so the live bokeh disc gather stays focused.
    var liveDepthFocusPlaneMeters: Double = 2.0
    /// Floating `HC 80 · 51mm AUTO` pill; token-based so rapid lens switches stay cancellation-safe.
    var autoZoomToast: AutoZoomToast?
    var selectedFilmStock: FilmStockOption = .default
    /// Stage 9B: full 23-stock catalog selection (overrides the legacy 4-stock enum when set).
    var selectedFilmStockID: String?
    /// Stage 9B: working aspect-ratio crop for the live viewfinder + export (`native` = uncropped).
    var selectedAspectRatio: AspectRatioOption = .native
    /// 64 normalized luminance bins (placeholder mountain curve on Simulator / before first frame).
    var liveHistogramBins: [Float] = LiveHistogramMath.placeholderBins()
    /// `AVCaptureConnection.videoRotationAngle` shared by the preview layer and photo output.
    var videoRotationAngle: CGFloat = 90
    /// Last resolved interface orientation.
    var interfaceOrientation: CameraInterfaceOrientation = .portrait
    var flashMode: CameraFlashMode = .off
    /// Capture render pipeline (`Cinema Full` / `Optical Only` / `Film Only`).
    /// (Slice 9D retired the standalone `RAW` badge toggle — the consolidated top-bar Format
    /// picker now owns format + resolution.)
    var pipelineMode: PipelineMode = .cinemaFull
    /// Slice 9D floating `A/M` manual overlay state: `false` = Auto (continuous AE/AWB/AF),
    /// `true` = Manual (overlay expanded above the shutter deck).
    var isManualModeEnabled = false
    /// Quick Film Lab look applied to captures (printer lights, halation, grain, fades, exposure offset).
    var filmLab = FilmLabSettings()

    // MARK: Stage 9A capture modes & universal physical hardware

    /// Two clean user-facing camera modes (`Film` / `Normal`). Internal `captureMode` below is
    /// derived from the active mode + Lens/Film selection (format/resolution stay decoupled).
    var cameraMode: CameraMode = .film
    /// Last chosen Lens / Film per mode (`"none"` = explicit None). `Normal` defaults to
    /// `None` + `None` on first launch; `Film` defaults to the active lens + first stock.
    @ObservationIgnored private var modeLensSelection: [CameraMode: String] = [:]
    @ObservationIgnored private var modeFilmSelection: [CameraMode: String] = [:]
    /// Four capture & processing modes (Process Zero / Native Film / ProRAW Max / Apple Max).
    var captureMode: CaptureProcessingMode = .nativeFilm
    /// Requested resolution class for the next capture (`12MP` / `24MP` / `48MP`), filtered per
    /// mode + active physical lens. Stage 9C strict default: always **12MP**; 24MP / 48MP only
    /// after an explicit selection in the resolution control.
    var selectedResolution: CaptureProcessingMode.Resolution = .mp12
    /// Stage 9C background capture queue telemetry for the thumbnail progress ring / badge.
    var captureQueuePendingCount = 0
    var captureQueueActiveJobCount = 0
    var captureQueueProgress: Double = 0
    /// Fast upright pre-framed preview of the latest capture (gallery + Darkroom handoff).
    var lastQuickPreviewJPEGData: Data?
    /// Bumped on every successful camera start / foreground resume so the live Metal renderer
    /// re-arms its first-drawable-presented deferred-start callback.
    var previewSessionGeneration = 0
    /// Physical rear camera lenses discovered on this iPhone (or the reference iPhone 17 Pro Max
    /// catalog while no camera is available, e.g. on the Simulator).
    var physicalLenses: [PhysicalLensDescriptor] = []
    /// Physical lens currently bound to the capture session.
    var activePhysicalLensID: String?

    @ObservationIgnored private var hasStarted = false
    /// True only while an actual camera start / resume task is in flight. Separate from the
    /// published `isCameraStarting` UI state (which also covers the brief pre-first-attempt
    /// warmup frame), so `start()` and Retry Camera can never be blocked by the initial value.
    @ObservationIgnored private var isStartInFlight = false
    @ObservationIgnored private var telemetryTask: Task<Void, Never>?
    @ObservationIgnored private var histogramTask: Task<Void, Never>?
    @ObservationIgnored private var autoZoomDismissTask: Task<Void, Never>?
    @ObservationIgnored private var focusLifecycleTask: Task<Void, Never>?
    @ObservationIgnored private var photoSaveNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var depthRuntimeTask: Task<Void, Never>?
    @ObservationIgnored private var cameraStopTask: Task<Void, Never>?
    /// In-flight foreground / cover-dismiss camera resume task (awaited before a background stop).
    @ObservationIgnored private var cameraResumeTask: Task<Void, Never>?
    @ObservationIgnored private var autoZoomToken = 0
    @ObservationIgnored private var focusToken = 0
    @ObservationIgnored private var lensSwitchGeneration = 0
    @ObservationIgnored private var isCameraSuspended = false
    /// Stage 9C background capture queue (max concurrency 1, disk-spilled payloads).
    @ObservationIgnored private let captureJobQueue = CaptureJobQueue()
    @ObservationIgnored private var didConfigureCaptureQueue = false
    /// True once any capture job has been pending/active; drives the `queue:done remaining=0`
    /// resume-live-depth + purge-idle-caches transition exactly once per busy span.
    @ObservationIgnored private var captureQueueWasActive = false
    @ObservationIgnored private var latestCaptureSequence = 0
    @ObservationIgnored private var lastCompletedCaptureSequence = 0
    @ObservationIgnored private var failedCaptureSequences: Set<Int> = []
    @ObservationIgnored private var completedCaptureSessions: [Int: UUID] = [:]
    /// Sequence whose quick preview currently populates `lastQuickPreviewJPEGData` (guards
    /// against pairing an in-flight capture with a stale preview from an earlier shot).
    @ObservationIgnored private var lastQuickPreviewSequence: Int?
    /// `true` while the full-screen Photo Grid Gallery is presented (camera session paused).
    @ObservationIgnored private var isGalleryPresented = false
    /// `true` while the Settings sheet is presented (camera session + Live Depth paused).
    @ObservationIgnored private var isSettingsPresented = false
    @ObservationIgnored private var shutterGeneration = 0
    @ObservationIgnored private var resolutionSwitchGeneration = 0
    /// `true` only after the user explicitly picked 24MP / 48MP through `setCaptureResolution`.
    /// Format / mode switches clear it so the strict 12MP default always wins.
    @ObservationIgnored private var hasExplicitResolutionSelection = false
    @ObservationIgnored private var captureBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var isAppInBackground = false
    /// `true` only while `scenePhase == .active` (cleared synchronously by `enterBackground()`).
    /// Every camera resume path is gated on this so closing Gallery/Darkroom or an in-flight
    /// resume never restarts `AVCaptureSession` (nor logs `camera:resumed`) while backgrounded.
    @ObservationIgnored private var isAppActive = true

    /// Live Depth Pro 2 engine runtime snapshot (load state, ms, source, memory estimate).
    var depthRuntime: DepthEngineRuntimeSnapshot = .idle

    init(
        camera: CameraActor = CameraActor(),
        bundle: Bundle = .main,
        haptics: HapticsEngine = .shared,
        photoSaver: PhotoKitSaver = .shared,
        sessionStore: DarkroomSessionStore = .shared
    ) {
        let loadedLenses = LensProfileLoader.loadAll(from: bundle)
        let loadedLensCatalog = LensProfileLoader.loadAllCatalog(from: bundle)
        let loadedFilmStocks = FilmStockLoader.loadAll(from: bundle)
        let loadedFilmCatalog = FilmStockLoader.loadCatalog(from: bundle)
        let initialLens = loadedLenses.first
        let initialControlState = initialLens.map { CameraControlState.auto(for: $0) } ?? .neutral
        let initialGeometry = HardwareCameraGeometry.iphoneProTriple
        let initialMapping = FocalLengthMapper(geometry: initialGeometry)
            .map(targetFocalLength35mm: initialControlState.targetFocalLength35mm)
        let initialTelemetry = CameraTelemetry(
            isRunning: false,
            achievedFocalMM: initialMapping.achievedHardwareFocalMM,
            zoomFactor: initialMapping.hardwareZoomFactor,
            ev100: ManualExposureController.ev100(
                iso: Double(initialControlState.iso),
                shutterSeconds: initialControlState.shutterSeconds,
                aperture: initialControlState.aperture
            ),
            iso: initialControlState.iso,
            shutterSeconds: initialControlState.shutterSeconds,
            rawAvailable: false,
            depthAvailable: false
        )

        self.camera = camera
        self.haptics = haptics
        self.photoSaver = photoSaver
        self.sessionStore = sessionStore
        self.liveDepth = LiveDepthCoordinator.shared
        self.lenses = loadedLenses
        self.lensCatalog = loadedLensCatalog
        self.filmStocks = loadedFilmStocks
        self.filmCatalog = loadedFilmCatalog
        let defaultStockID = loadedFilmCatalog.first?.id
            ?? loadedFilmStocks.first?.id
            ?? FilmStockOption.default.rawValue
        self.selectedFilmStockID = defaultStockID
        self.selectedFilmStock = FilmStockOption(rawValue: defaultStockID) ?? .default
        self.selectedLens = initialLens
        self.modeLensSelection = [
            .film: initialLens?.id ?? CameraNoneSelection.id,
            .normal: CameraNoneSelection.id
        ]
        self.modeFilmSelection = [
            .film: defaultStockID,
            .normal: CameraNoneSelection.id
        ]
        self.controlState = initialControlState
        self.geometry = initialGeometry
        self.mapping = initialMapping
        self.telemetry = initialTelemetry
        let reference = Self.referencePhysicalLenses()
        self.physicalLenses = reference
        self.activePhysicalLensID = HardwareLensCatalog.preferredDefaultLens(in: reference)?.id
        self.selectedResolution = CaptureProcessingMode.nativeFilm.defaultResolution(
            supported: reference.first?.photoResolutions ?? [],
            supportsBayerRAW: true,
            supportsAppleProRAW: true
        ) ?? .mp12
        installCaptureQueueHandlerIfNeeded()
    }

    // MARK: - Stage 9C background capture queue

    /// Installs the queue snapshot handler once so `activeJobCount` / `pendingCount` /
    /// `currentProgress` stay published to the viewfinder thumbnail on the MainActor.
    private func installCaptureQueueHandlerIfNeeded() {
        guard !didConfigureCaptureQueue else { return }
        didConfigureCaptureQueue = true
        let queue = captureJobQueue
        let handler: @Sendable (CaptureJobQueue.Snapshot) -> Void = { [weak self] snapshot in
            Task { @MainActor [weak self] in
                self?.applyCaptureQueueSnapshot(snapshot)
            }
        }
        Task {
            await queue.setSnapshotHandler(handler)
        }
    }

    private func applyCaptureQueueSnapshot(_ snapshot: CaptureJobQueue.Snapshot) {
        captureQueuePendingCount = snapshot.pendingCount
        captureQueueActiveJobCount = snapshot.activeJobCount
        captureQueueProgress = snapshot.currentProgress
        if snapshot.pendingCount > 0 {
            captureQueueWasActive = true
            beginCaptureBackgroundTaskIfNeeded()
        } else {
            if captureQueueWasActive {
                captureQueueWasActive = false
                // `queue:done remaining=0`: resume live neural-depth inference (paused while the
                // capture render owned the GPU/ANE) and release idle render caches so viewfinder
                // RAM returns to baseline instead of holding dead 48 MP Metal textures.
                liveDepth.resumeAfterCaptureRender()
                releaseIdleRenderResourcesAfterQueueDrain()
            }
            // If the queue drained while the app was backgrounded, start the Depth Pro 2 unload
            // task BEFORE releasing the background assertion (covers Process Zero / direct Apple
            // jobs that do not unload after a master render).
            if isAppInBackground {
                unloadDepthModelForBackgroundIfNeeded()
            }
            endCaptureBackgroundTaskIfNeeded()
        }
    }

    /// Releases idle Metal render caches (Film V2 / Spectral V3-V4 texture pools, Optical 23 PSF
    /// atlas + distortion LUT caches) after the capture queue drains (`queue:done remaining=0`)
    /// and logs the released texture/cache count with the process footprint.
    private func releaseIdleRenderResourcesAfterQueueDrain() {
        Task {
            let released = await MasterRenderCoordinator.shared?.purgeIdleRenderCaches() ?? 0
            AppSessionLogger.shared.log(
                .capture,
                "render:caches-purged released=\(released) ramMB=\(AppSessionLogger.currentPhysFootprintMB())",
                flushImmediately: true
            )
        }
    }

    private func unloadDepthModelForBackgroundIfNeeded() {
        let estimator = DepthPro2CoreMLEstimator.shared
        Task { [weak self] in
            await estimator.unloadModel()
            let snapshot = await estimator.runtimeSnapshot()
            guard let self else { return }
            self.depthRuntime = snapshot
        }
    }

    /// Keeps the app alive in the background until an in-flight capture finishes rendering and
    /// saving instead of dropping it.
    private func beginCaptureBackgroundTaskIfNeeded() {
        guard captureBackgroundTaskID == .invalid else { return }
        captureBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "CineGlass.CaptureQueue") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                AppSessionLogger.shared.log(
                    .capture,
                    level: .warning,
                    "queue:background-expired pending=\(self.captureQueuePendingCount)",
                    flushImmediately: true
                )
                self.endCaptureBackgroundTaskIfNeeded()
            }
        }
    }

    private func endCaptureBackgroundTaskIfNeeded() {
        guard captureBackgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(captureBackgroundTaskID)
        captureBackgroundTaskID = .invalid
    }

    /// Stage 9C: first Metal viewfinder drawable presented — logs the cold-start milestone and
    /// triggers the iOS 26 manual deferred photo-output start.
    func notifyFirstViewfinderFramePresented() {
        let camera = self.camera
        Task {
            await camera.notifyFirstPreviewFrame()
        }
    }

    /// Pauses the live camera while the unified Gallery (Grid + integrated Photo Mode) is presented.
    func suspendCameraForGallery() {
        guard !isGalleryPresented else { return }
        isGalleryPresented = true
        suspendCamera(reason: "gallery")
        syncHorizonLevelMonitor()
    }

    /// Pauses the live camera + Live Depth while the Settings sheet is presented (battery, heat & RAM).
    func suspendCameraForSettings() {
        guard !isSettingsPresented else { return }
        isSettingsPresented = true
        suspendCamera(reason: "settings")
        syncHorizonLevelMonitor()
    }

    private func suspendCamera(reason: String) {
        guard !isCameraSuspended else { return }
        telemetryTask?.cancel()
        telemetryTask = nil
        histogramTask?.cancel()
        histogramTask = nil
        if hasStarted {
            isCameraSuspended = true
        }
        syncHorizonLevelMonitor()
        let camera = self.camera
        cameraStopTask = Task { [weak self] in
            await camera.stop()
            guard let self else { return }
            AppSessionLogger.shared.log(.camera, "camera:paused reason=\(reason)", flushImmediately: true)
            await self.liveDepth.handleCameraPause(reason: reason)
            self.previewSessionGeneration &+= 1
        }
    }

    /// Resumes the capture session only when Gallery and Settings are all dismissed.
    func resumeCameraFromGallery() {
        guard isGalleryPresented else { return }
        isGalleryPresented = false
        resumeCameraIfNeeded()
        syncHorizonLevelMonitor()
    }

    /// Resumes the capture session when Settings closes (unless backgrounded or another cover is open).
    func resumeCameraFromSettings() {
        guard isSettingsPresented else { return }
        isSettingsPresented = false
        resumeCameraIfNeeded()
        syncHorizonLevelMonitor()
    }

    private func resumeCameraIfNeeded() {
        guard Self.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: isGalleryPresented,
            isCameraSuspended: isCameraSuspended,
            isAppInBackground: isAppInBackground,
            hasStarted: hasStarted,
            isStartInFlight: isStartInFlight,
            isAppActive: isAppActive,
            isSettingsPresented: isSettingsPresented
        ) else { return }
        isCameraSuspended = false
        isStartInFlight = true
        isCameraStarting = true
        let pendingStop = cameraStopTask
        cameraResumeTask = Task { [weak self] in
            _ = await pendingStop?.value
            await self?.resumeCameraAfterBackground()
        }
        syncHorizonLevelMonitor()
    }

    /// Pure lifecycle gate shared by the Darkroom-dismiss and foreground-resume paths: the camera
    /// must never be resumed (nor log `camera:resumed`) while the full-screen Darkroom is presented.
    nonisolated static func shouldLogCameraResumed(isDarkroomPresented: Bool) -> Bool {
        !isDarkroomPresented
    }

    /// Gallery + Settings pause gate (plus the legacy Darkroom gate kept for the static test
    /// contract): camera resumes only when all covers are dismissed AND the app is active
    /// (`scenePhase == .active`) — never while backgrounded.
    nonisolated static func shouldResumeCamera(
        isDarkroomPresented: Bool,
        isGalleryPresented: Bool,
        isCameraSuspended: Bool,
        isAppInBackground: Bool,
        hasStarted: Bool,
        isStartInFlight: Bool,
        isAppActive: Bool = true,
        isSettingsPresented: Bool = false
    ) -> Bool {
        !isDarkroomPresented
            && !isGalleryPresented
            && !isSettingsPresented
            && isCameraSuspended
            && !isAppInBackground
            && isAppActive
            && hasStarted
            && !isStartInFlight
    }

    /// Pure precondition for starting a capture-session resume from background. The legacy
    /// Darkroom-presented check remains a hard gate (no `camera:resumed` race).
    nonisolated static func shouldResumeCamera(
        isDarkroomPresented: Bool,
        isCameraSuspended: Bool,
        isAppInBackground: Bool,
        hasStarted: Bool,
        isStartInFlight: Bool,
        isAppActive: Bool = true,
        isSettingsPresented: Bool = false
    ) -> Bool {
        shouldResumeCamera(
            isDarkroomPresented: isDarkroomPresented,
            isGalleryPresented: false,
            isCameraSuspended: isCameraSuspended,
            isAppInBackground: isAppInBackground,
            hasStarted: hasStarted,
            isStartInFlight: isStartInFlight,
            isAppActive: isAppActive,
            isSettingsPresented: isSettingsPresented
        )
    }

    private func recordCompletedCaptureSession(sequence: Int, sessionId: UUID) {
        completedCaptureSessions[sequence] = sessionId
        if completedCaptureSessions.count > 64,
           let oldest = completedCaptureSessions.keys.min() {
            completedCaptureSessions.removeValue(forKey: oldest)
        }
        lastCaptureSessionId = sessionId
    }

    // MARK: - Lifecycle

    /// Starts the capture session immediately (fast-first-frame), applies the current rotation,
    /// and begins telemetry + live histogram consumption.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        startDepthRuntimeStream()
        guard !isStartInFlight else { return }
        isStartInFlight = true
        isCameraStarting = true
        await runCameraStart()
    }

    /// User-initiated retry from the "Retry Camera" button below "Camera Unavailable" or inside
    /// the capture failure notice. Guarded so rapid taps never start two concurrent startups.
    func retryCamera() {
        guard !isStartInFlight else { return }
        hasStarted = true
        isStartInFlight = true
        isCameraStarting = true
        isCameraAvailable = false
        cameraError = nil
        captureError = nil
        syncHorizonLevelMonitor()
        let pendingStop = cameraStopTask
        Task { [weak self] in
            _ = await pendingStop?.value
            await self?.runCameraStart()
        }
    }

    /// Shared startup body for first launch and Retry Camera. `isStartInFlight` /
    /// `isCameraStarting` are cleared on every exit path (including cancellation).
    ///
    /// Two-phase startup: `prepareAndStart()` returns as soon as the clean baseline session is
    /// verified running, so the HUD immediately leaves `"PREPARING OPTICS"` and shows the live
    /// preview; `applyStartupUpgrades()` then applies 48MP / ProRAW / depth / histogram upgrades
    /// on the running session with rollback, never blocking or tearing down the preview.
    private func runCameraStart() async {
        defer {
            isStartInFlight = false
            isCameraStarting = false
            // If the app returned to foreground (or the cover closed) while an abort branch was
            // awaiting `camera.stop()`, restart through the gate so the camera never stays stopped
            // in foreground until another lifecycle event.
            if isAppActive, !isAppInBackground, !isGalleryPresented, !isSettingsPresented, isCameraSuspended {
                resumeCameraIfNeeded()
            }
            syncHorizonLevelMonitor()
        }
        isCameraAvailable = false
        do {
            try await camera.prepareAndStart()
            // A Gallery / Settings cover opened (or the app backgrounded) while startup was in
            // flight: keep the session stopped and let the normal gate resume it later.
            if isGalleryPresented || isSettingsPresented || !isAppActive || isAppInBackground {
                isCameraAvailable = false
                isCameraStarting = false
                isCameraSuspended = hasStarted
                await camera.stop()
                return
            }
            isCameraAvailable = true
            isCameraStarting = false
            cameraError = nil
            captureError = nil
            await camera.applyStartupUpgrades()
            if isGalleryPresented || isSettingsPresented || !isAppActive || isAppInBackground {
                isCameraAvailable = false
                isCameraStarting = false
                isCameraSuspended = hasStarted
                await camera.stop()
                return
            }
            await refreshCameraHardwareSnapshot()
            if physicalLenses.isEmpty {
                installReferencePhysicalLenses()
            }
            await camera.setVideoRotationAngle(videoRotationAngle)
            await camera.setFlashMode(flashMode)
            syncResolutionForCaptureMode()
            if let lens = selectedLens {
                mapping = previewMapping(for: lens.equivalentFocalLength35mm)
                _ = try? await camera.selectLens(lens, autoZoom: true)
            }
            await reapplyCaptureModeResolution()
            await refreshCameraHardwareSnapshot()
            await refreshTelemetry()
            reapplyManualExposureLimits(reason: "resume")
            if isGalleryPresented || isSettingsPresented || !isAppActive || isAppInBackground {
                isCameraAvailable = false
                isCameraStarting = false
                isCameraSuspended = hasStarted
                await camera.stop()
                return
            }
            startTelemetryPolling()
            startLiveHistogram()
            previewSessionGeneration &+= 1
            liveDepth.attachCamera(
                camera,
                formatCompatible: HardwareDepthCompatibility.isFormatCompatible(
                    mode: captureMode,
                    resolution: selectedResolution
                )
            )
            AppSessionLogger.shared.log(
                .camera,
                "camera:started lens=\(activePhysicalLensSummary) mode=\(captureMode.rawValue) name=\(captureMode.displayName) requested=\(selectedResolution.label) effective=\(effectiveCaptureResolutionLabel) available=[\(availableResolutionsForCaptureMode.map(\.label).joined(separator: ","))]",
                flushImmediately: true
            )
        } catch {
            isCameraAvailable = false
            let typed = Self.typedCameraError(error)
            cameraError = typed
            installReferencePhysicalLenses()
            telemetry = simulatedTelemetry()
            liveHistogramBins = LiveHistogramMath.placeholderBins()
            AppSessionLogger.shared.log(
                .camera,
                level: .error,
                "camera:start-failed \(typed.errorDescription ?? error.localizedDescription)",
                flushImmediately: true
            )
        }
    }

    /// Preserves the exact failure: typed `CameraError` values pass through, anything else
    /// (e.g. a raw AVFoundation error) keeps its localized message instead of being flattened
    /// into a generic "camera unavailable".
    private static func typedCameraError(_ error: Error) -> CameraError {
        if let typed = error as? CameraError { return typed }
        return .configurationFailed(error.localizedDescription)
    }

    /// `scenePhase == .background`: stop the capture session cleanly on the camera session queue
    /// and unload the resident Depth Pro 2 `MLModel` so RAM is reclaimed immediately.
    func enterBackground() {
        isCameraSuspended = true
        isAppActive = false
        isAppInBackground = true
        syncHorizonLevelMonitor()
        telemetryTask?.cancel()
        telemetryTask = nil
        histogramTask?.cancel()
        histogramTask = nil
        let camera = self.camera
        let estimator = DepthPro2CoreMLEstimator.shared
        let pendingResume = cameraResumeTask
        cameraStopTask = Task {
            // Any in-flight resume aborts on `isAppActive == false`; wait for it to unwind before
            // stopping the session so a background stop can never race a foreground start.
            _ = await pendingResume?.value
            await camera.stop()
        }
        // While a background capture job is still rendering, keep Depth Pro 2 resident under
        // the beginBackgroundTask assertion (the render unloads it right after the guided pass).
        guard captureQueuePendingCount == 0 else { return }
        Task { [weak self] in
            await estimator.unloadModel()
            let snapshot = await estimator.runtimeSnapshot()
            guard let self else { return }
            self.depthRuntime = snapshot
        }
    }

    /// `scenePhase == .active`: guarded restart after a background stop. Never duplicates a
    /// concurrent startup; waits for any in-flight background stop first. While the unified
    /// Gallery or Settings is presented the capture session stays paused.
    func enterForeground() {
        isAppActive = true
        isAppInBackground = false
        syncHorizonLevelMonitor()
        guard Self.shouldResumeCamera(
            isDarkroomPresented: false,
            isGalleryPresented: isGalleryPresented,
            isCameraSuspended: isCameraSuspended,
            isAppInBackground: isAppInBackground,
            hasStarted: hasStarted,
            isStartInFlight: isStartInFlight,
            isAppActive: isAppActive,
            isSettingsPresented: isSettingsPresented
        ) else { return }
        isCameraSuspended = false
        isStartInFlight = true
        isCameraStarting = true
        let pendingStop = cameraStopTask
        cameraResumeTask = Task { [weak self] in
            _ = await pendingStop?.value
            await self?.resumeCameraAfterBackground()
        }
    }

    private func resumeCameraAfterBackground() async {
        defer {
            isStartInFlight = false
            isCameraStarting = false
            // If the app returned to foreground (or the cover closed) while this resume was
            // aborting, restart through the normal gate so the camera never stays stopped in
            // foreground until another lifecycle event.
            if isAppActive, !isAppInBackground, !isGalleryPresented, !isSettingsPresented, isCameraSuspended {
                resumeCameraIfNeeded()
            }
            syncHorizonLevelMonitor()
        }
        // A resume can race with the Gallery/Settings opening or the app backgrounding
        // (`lifecycle: enter background`): bail out before touching the session or publishing
        // `camera:resumed` unless the app is active and every cover is dismissed.
        let canResume = { [self] in
            !isGalleryPresented && !isSettingsPresented && isAppActive && !isAppInBackground
        }
        guard canResume() else {
            isCameraAvailable = false
            return
        }
        do {
            try await camera.prepareAndStart()
            if !canResume() {
                isCameraAvailable = false
                await camera.stop()
                return
            }
            isCameraAvailable = true
            isCameraStarting = false
            cameraError = nil
            await camera.applyStartupUpgrades()
            guard canResume() else {
                isCameraAvailable = false
                await camera.stop()
                return
            }
            await refreshCameraHardwareSnapshot()
            // Re-apply the capture mode / requested resolution after a lifecycle restart so the
            // strict 12MP default (or an explicit 24/48MP selection) survives the restart.
            await reapplyCaptureModeResolution()
            await refreshCameraHardwareSnapshot()
            await camera.setVideoRotationAngle(videoRotationAngle)
            await camera.setFlashMode(flashMode)
            await refreshTelemetry()
            reapplyManualExposureLimits(reason: "resume")
            guard canResume() else {
                isCameraAvailable = false
                await camera.stop()
                return
            }
            startTelemetryPolling()
            startLiveHistogram()
            previewSessionGeneration &+= 1
            liveDepth.handleCameraResumed(
                formatCompatible: HardwareDepthCompatibility.isFormatCompatible(
                    mode: captureMode,
                    resolution: selectedResolution
                )
            )
            AppSessionLogger.shared.log(
                .camera,
                "camera:resumed lens=\(activePhysicalLensSummary) mode=\(captureMode.rawValue) name=\(captureMode.displayName) requested=\(selectedResolution.label) effective=\(effectiveCaptureResolutionLabel) available=[\(availableResolutionsForCaptureMode.map(\.label).joined(separator: ","))]",
                flushImmediately: true
            )
        } catch {
            guard canResume() else { return }
            isCameraAvailable = false
            let typed = Self.typedCameraError(error)
            cameraError = typed
            AppSessionLogger.shared.log(
                .camera,
                level: .error,
                "camera:resume-failed \(typed.errorDescription ?? error.localizedDescription)",
                flushImmediately: true
            )
        }
    }

    /// `UIApplication.didReceiveMemoryWarningNotification`: drop the resident Depth Pro 2 model
    /// immediately. Downloaded weights stay on disk and reload lazily on the next depth pass.
    func handleMemoryWarning() {
        let estimator = DepthPro2CoreMLEstimator.shared
        LiveSpectralLUTTextureCache.shared.removeAll()
        Task { [weak self] in
            await estimator.unloadModel()
            let snapshot = await estimator.runtimeSnapshot()
            if let self {
                self.depthRuntime = snapshot
            }
            let released = await MasterRenderCoordinator.shared?.purgeIdleRenderCaches() ?? 0
            AppSessionLogger.shared.log(
                .capture,
                level: .warning,
                "render:caches-purged reason=memory-warning released=\(released) ramMB=\(AppSessionLogger.currentPhysFootprintMB())",
                flushImmediately: true
            )
        }
    }

    /// Subscribes to the shared estimator's live runtime telemetry stream once at launch.
    private func startDepthRuntimeStream() {
        depthRuntimeTask?.cancel()
        let estimator = DepthPro2CoreMLEstimator.shared
        depthRuntimeTask = Task { [weak self] in
            let stream = await estimator.runtimeStream()
            let current = await estimator.runtimeSnapshot()
            if let self {
                self.depthRuntime = current
            }
            for await snapshot in stream {
                guard !Task.isCancelled, let self else { return }
                self.depthRuntime = snapshot
            }
        }
    }

    func stop() async {
        telemetryTask?.cancel()
        telemetryTask = nil
        histogramTask?.cancel()
        histogramTask = nil
        autoZoomDismissTask?.cancel()
        focusLifecycleTask?.cancel()
        photoSaveNoticeTask?.cancel()
        photoSaveNotice = nil
        depthRuntimeTask?.cancel()
        depthRuntimeTask = nil
        isCameraSuspended = false
        hasStarted = false
        isStartInFlight = false
        isCameraStarting = false
        syncHorizonLevelMonitor()
        await camera.stop()
        isCameraAvailable = false
        telemetry = simulatedTelemetry()
        liveHistogramBins = LiveHistogramMath.placeholderBins()
    }

    // MARK: - Orientation, flash, RAW, pipeline

    /// Resolves the interface orientation (falling back to the preview aspect ratio) and
    /// propagates the matching `videoRotationAngle` to the photo output on `CameraActor`.
    /// Connection-only: never reconfigures the capture session.
    func updateInterfaceOrientation(_ orientation: CameraInterfaceOrientation, previewSize: CGSize) {
        let resolved = CameraVideoRotation.resolvedOrientation(for: previewSize, reported: orientation)
        applyResolvedOrientation(resolved)
    }

    /// Called by `PreviewLayerView` when the window scene rotation resolves a new preview angle
    /// from `layoutSubviews()`. Updates only the photo-output connection rotation.
    func previewResolvedRotationAngle(_ angle: CGFloat) {
        let normalized = CameraVideoRotation.normalizedAngle(angle)
        let resolved: CameraInterfaceOrientation
        switch normalized {
        case 0: resolved = .landscapeRight
        case 180: resolved = .landscapeLeft
        case 270: resolved = .portraitUpsideDown
        default: resolved = .portrait
        }
        applyResolvedOrientation(resolved)
    }

    private func applyResolvedOrientation(_ resolved: CameraInterfaceOrientation) {
        let angle = CameraVideoRotation.rotationAngle(for: resolved)
        let orientationChanged = interfaceOrientation != resolved
        interfaceOrientation = resolved
        if orientationChanged {
            syncHorizonLevelMonitor()
        }
        guard angle != videoRotationAngle else { return }
        videoRotationAngle = angle
        Task { [camera, angle] in
            await camera.setVideoRotationAngle(angle)
        }
    }

    /// Native aspect guide of the active lens, or the 4:3 iPhone sensor native aspect when the
    /// Lens picker is `None` — Normal mode / no-lens framing never inherits a lens guide.
    var activeLensNativeGuide: String {
        selectedLens?.aspectRatioGuide ?? "4:3"
    }

    /// Active viewfinder aspect ratio (landscape `width:height`) for the framed optical window.
    var resolvedViewfinderAspectRatio: Double {
        AspectCropper.resolvedLandscapeAspectRatio(
            option: selectedAspectRatio,
            lensNativeGuide: activeLensNativeGuide
        )
    }

    /// Cycles the working aspect-ratio crop `native → 4:3 → 3:2 → 16:9 → 1.85:1 → 2.39:1 → 1:1`.
    func cycleAspectRatio() {
        selectedAspectRatio = selectedAspectRatio.next
        selectedFrameGuide = selectedAspectRatio.guideModeForOverlay
        haptics.play(.manualTick)
    }

    /// Selects a specific working aspect ratio.
    func setAspectRatio(_ option: AspectRatioOption) {
        guard selectedAspectRatio != option else { return }
        selectedAspectRatio = option
        selectedFrameGuide = option.guideModeForOverlay
        haptics.play(.manualTick)
    }

    /// Current live Metal viewfinder configuration (active mode, lens, stock, focal crop, preview
    /// assists, film engine and aspect crop).
    var livePreviewConfiguration: LivePreviewConfiguration {
        let liveFocusMeters = controlState.focusDistanceMeters
            ?? focusReticle?.distanceMeters
            ?? liveDepthFocusPlaneMeters
        return LivePreviewConfiguration.make(
            processingMode: captureMode,
            rotationSteps: AspectCropper.rotationSteps(forVideoRotationAngle: videoRotationAngle),
            focusPeaking: assistSettings.focusPeakingEnabled,
            lens: selectedLens,
            aspectOption: selectedAspectRatio,
            orientation: interfaceOrientation == .unknown ? .portrait : interfaceOrientation,
            stock: selectedFilmStockProfile,
            targetFocalLength35mm: selectedLens == nil ? activePhysicalBaseFocalMm : controlState.targetFocalLength35mm,
            physicalCameraBaseFocalMm: activePhysicalBaseFocalMm,
            filmLab: filmLab,
            focusDistanceMeters: liveFocusMeters,
            aperture: controlState.aperture,
            filmEngine: filmEngineVersion,
            zebrasEnabled: assistSettings.zebrasEnabled,
            zebrasReduceMotion: UIAccessibility.isReduceMotionEnabled,
            filmNone: selectedFilmStockProfile == nil
        )
    }

    // MARK: - Stage 12A preview assists

    /// `true` while the live camera is running and no Gallery / Settings cover or background
    /// stop is active; the CoreMotion horizon monitor runs only when this is true AND the level
    /// assist is enabled.
    var shouldResumeCameraForAssists: Bool {
        hasStarted
            && isCameraAvailable
            && !isCameraSuspended
            && !isStartInFlight
            && isAppActive
            && !isAppInBackground
            && !isGalleryPresented
            && !isSettingsPresented
    }

    func setAssist(_ assist: ViewfinderAssistSettings.Assist, enabled: Bool) {
        guard assistSettings.isEnabled(assist) != enabled else { return }
        assistSettings.setEnabled(enabled, for: assist)
        ViewfinderAssistSettings.save(assistSettings)
        syncHorizonLevelMonitor()
    }

    func toggleAssist(_ assist: ViewfinderAssistSettings.Assist) {
        setAssist(assist, enabled: !assistSettings.isEnabled(assist))
    }

    // MARK: - Stage 13A pro optics settings (HDR gain map / hair matte default)

    func setHDRGainMapEnabled(_ enabled: Bool) {
        guard proOpticsSettings.hdrGainMapEnabled != enabled else { return }
        proOpticsSettings.hdrGainMapEnabled = enabled
        ProOpticsSettings.save(proOpticsSettings)
        haptics.play(.manualTick)
    }

    func toggleHDRGainMap() {
        setHDRGainMapEnabled(!proOpticsSettings.hdrGainMapEnabled)
    }

    func setHairMatteDefaultEnabled(_ enabled: Bool) {
        guard proOpticsSettings.hairMatteDefaultEnabled != enabled else { return }
        proOpticsSettings.hairMatteDefaultEnabled = enabled
        ProOpticsSettings.save(proOpticsSettings)
        haptics.play(.manualTick)
    }

    func toggleHairMatteDefaultEnabled() {
        setHairMatteDefaultEnabled(!proOpticsSettings.hairMatteDefaultEnabled)
    }

    func setHDRHeadroomStops(_ stops: Float) {
        let sanitized = ProOpticsSettings.sanitizedHeadroom(stops)
        guard proOpticsSettings.hdrHeadroomStops != sanitized else { return }
        proOpticsSettings.hdrHeadroomStops = sanitized
        ProOpticsSettings.save(proOpticsSettings)
        haptics.play(.manualTick)
    }

    /// Reloads persisted Settings / FormatPopover values after the Settings sheet closes so the
    /// live configuration (film engine + assists + pro optics) updates immediately.
    func reloadPersistedSettings() {
        assistSettings = ViewfinderAssistSettings.load()
        proOpticsSettings = ProOpticsSettings.load()
        filmEngineVersion = FilmEngineVersion.current
        syncHorizonLevelMonitor()
    }

    private func syncHorizonLevelMonitor() {
        horizonLevel.update(
            isLevelEnabled: assistSettings.levelEnabled,
            shouldResumeCamera: shouldResumeCameraForAssists,
            orientation: interfaceOrientation == .unknown ? .portrait : interfaceOrientation
        )
    }

    /// Clockwise rotation steps for the live frame tap-to-focus mapping.
    var livePreviewRotationSteps: Int {
        AspectCropper.rotationSteps(forVideoRotationAngle: videoRotationAngle)
    }

    /// Searches the 23-stock catalog with the Stage 9B weighted engine + facet filter.
    func searchFilmStocks(query: String, facet: FilmStockFacet = .all) -> [FilmStockSearchHit] {
        FilmStockSearchEngine.search(query, in: filmCatalog, facet: facet)
    }

    /// Light-aware recommendations for the live `(EV100, Kelvin)` scene.
    var recommendedFilmStocks: [FilmStockRecommendation] {
        let kelvin = controlState.whiteBalanceMode == .manual
            ? controlState.whiteBalanceKelvin
            : (controlState.whiteBalanceKelvin > 0 ? controlState.whiteBalanceKelvin : 5500)
        return FilmStockSearchEngine.recommend(
            for: FilmStockSceneContext(ev100: telemetry.ev100, kelvin: kelvin),
            in: filmCatalog,
            limit: 3
        )
    }

    /// Cycles the hardware flash `off → auto → on → off`.
    func cycleFlashMode() {
        flashMode = flashMode.next
        haptics.play(.manualTick)
        let mode = flashMode
        Task { [camera, mode] in
            await camera.setFlashMode(mode)
        }
    }

    /// Slice 9D: consolidated top-bar format derived from the active canonical capture mode.
    var captureFormat: CaptureFormatOption {
        CaptureFormatOption.format(for: captureMode)
    }

    /// VoiceOver value for the consolidated Format + Resolution picker.
    var captureFormatAccessibilityValue: String {
        "\(captureFormat.shortLabel) format, \(effectiveCaptureResolutionLabel), \(captureMode.displayName)"
    }

    func setPipelineMode(_ mode: PipelineMode) {
        guard pipelineMode != mode else { return }
        pipelineMode = mode
        haptics.play(.manualTick)
    }

    // MARK: - Stage 9A capture modes, resolutions & physical lenses

    /// Reference iPhone 17 Pro Max physical catalog used on Simulator / before discovery completes:
    /// 48MP Ultra Wide 13mm, 48MP Fusion Main 24mm (+ 28/35/48mm crops), 48MP Telephoto 100mm (+ 200mm).
    static func referencePhysicalLenses() -> [PhysicalLensDescriptor] {
        let capabilities = PhysicalLensCapabilities(
            supportsCustomExposure: true,
            supportsCustomWhiteBalance: true,
            supportsLockedFocus: true,
            supportsBayerRAW: true,
            supportsAppleProRAW: true,
            supportsDepthData: true
        )
        let resolutions = [
            PhotoDimensions(width: 8064, height: 6048),
            PhotoDimensions(width: 5712, height: 4284),
            PhotoDimensions(width: 4032, height: 3024)
        ]
        return [
            HardwareLensCatalog.makeDescriptor(
                id: "reference-17pro-ultrawide",
                kind: .ultraWide,
                nativeFocalLength35mm: 13,
                supportedMaxPhotoDimensions: resolutions,
                capabilities: capabilities
            ),
            HardwareLensCatalog.makeDescriptor(
                id: "reference-17pro-main",
                kind: .wide,
                nativeFocalLength35mm: 24,
                supportedMaxPhotoDimensions: resolutions,
                capabilities: capabilities
            ),
            HardwareLensCatalog.makeDescriptor(
                id: "reference-17pro-telephoto",
                kind: .telephoto,
                nativeFocalLength35mm: 100,
                supportedMaxPhotoDimensions: resolutions,
                capabilities: capabilities
            )
        ]
    }

    private func installReferencePhysicalLenses() {
        physicalLenses = Self.referencePhysicalLenses()
        activePhysicalLensID = HardwareLensCatalog.preferredDefaultLens(in: physicalLenses)?.id
        syncResolutionForCaptureMode()
    }

    /// The physical lens currently bound to the capture session (or the selected reference lens).
    var activePhysicalLens: PhysicalLensDescriptor? {
        if let activePhysicalLensID, let match = physicalLenses.first(where: { $0.id == activePhysicalLensID }) {
            return match
        }
        return physicalLenses.first
    }

    /// Native 35mm-equivalent base focal length of the active physical lens (`13` / `24` / `100`).
    var activePhysicalBaseFocalMm: Double {
        activePhysicalLens?.nativeFocalLength35mm ?? geometry.wideFocalLength35mm
    }

    /// Exact centered focal crop shared by Live View, Darkroom preview and export.
    /// Single canonical formula: `max(1, lens.equivalent35mmFocalLength / physicalCameraBaseFocalMm)`.
    var activeCropZoomFactor: Double {
        AspectCropper.cropZoomFactor(
            targetFocalLengthMm: controlState.targetFocalLength35mm,
            physicalBaseFocalMm: activePhysicalBaseFocalMm
        )
    }

    /// Immutable framing snapshot taken when the shutter fires: the exact focal target, physical
    /// lens base focal length, canonical `cropZoomFactor`, working aspect ratio and capture
    /// orientation. The SAME snapshot drives the capture `RenderRequest` and the persisted
    /// Darkroom session on every capture mode, so Live View, capture, Darkroom preview and final
    /// export can never disagree about framing (Stage 9B-Fix-1B2).
    struct CaptureFraming: Sendable, Equatable {
        let targetFocalLengthMm: Double
        let physicalBaseFocalMm: Double
        let cropZoomFactor: Double
        let aspectRatio: AspectRatioOption
        let orientation: CameraInterfaceOrientation
        let lensNativeGuide: String
    }

    /// Complete immutable snapshot of everything one background capture job needs to render,
    /// persist and save without reading live viewfinder state (the shutter has already unlocked
    /// for the next shot).
    private struct CaptureJobContext: Sendable {
        let sequence: Int
        let mode: CaptureProcessingMode
        let cameraMode: CameraMode
        let pipelineMode: PipelineMode
        let framing: CaptureFraming
        let lens: LensProfile?
        let stock: FilmStockProfile?
        let legacyStock: FilmStockOption
        let aperture: Double
        let isFocalLengthManual: Bool
        let manualFocusDistanceMeters: Double?
        let filmOverrides: LabTimingOverrides
        let filmEditSidecar: FilmEditSidecar
        let quickPreviewJPEGData: Data?
        let proOptics: ProOpticsSettings
    }

    /// Canonical `FramingGeometry` for a captured payload (single source of truth shared with the
    /// live viewfinder crop and the upright Darkroom preview).
    func framingGeometry(payload: CapturedFramePayload, framing: CaptureFraming) -> FramingGeometry {
        FramingGeometry(
            sensorSize: FramingGeometry.PixelSize(width: payload.pixelWidth, height: payload.pixelHeight),
            deviceOrientation: framing.orientation,
            lensCropZoom: framing.cropZoomFactor,
            aspectRatio: framing.aspectRatio,
            lensNativeGuide: framing.lensNativeGuide
        )
    }

    /// Snapshots the canonical framing for the shot about to be captured.
    ///
    /// When the Lens picker is `None` (Normal mode default), the framing must NOT inherit the
    /// previous lens's digital `cropZoom` / 3:2 lens guide: it captures native `1.0×` sensor
    /// framing (4:3) unless the user explicitly chose an aspect crop.
    func currentCaptureFraming() -> CaptureFraming {
        let base = activePhysicalBaseFocalMm
        let target = selectedLens == nil ? base : controlState.targetFocalLength35mm
        return CaptureFraming(
            targetFocalLengthMm: target,
            physicalBaseFocalMm: base,
            cropZoomFactor: AspectCropper.cropZoomFactor(targetFocalLengthMm: target, physicalBaseFocalMm: base),
            aspectRatio: selectedAspectRatio,
            orientation: resolvedCaptureOrientation,
            lensNativeGuide: activeLensNativeGuide
        )
    }

    /// Capture orientation resolved from the interface orientation / video rotation angle.
    var resolvedCaptureOrientation: CameraInterfaceOrientation {
        if interfaceOrientation != .unknown { return interfaceOrientation }
        switch AspectCropper.rotationSteps(forVideoRotationAngle: videoRotationAngle) {
        case 1: return .portrait
        case 2: return .landscapeLeft
        case 3: return .portraitUpsideDown
        default: return .landscapeRight
        }
    }

    private var currentSupportedDimensions: [PhotoDimensions] {
        if let lens = activePhysicalLens, !lens.photoResolutions.isEmpty {
            return lens.photoResolutions
        }
        return [PhotoDimensions(width: 4032, height: 3024)]
    }

    private var currentSupportsBayerRAW: Bool {
        activePhysicalLens?.capabilities.supportsBayerRAW ?? telemetry.rawAvailable
    }

    private var currentSupportsAppleProRAW: Bool {
        activePhysicalLens?.capabilities.supportsAppleProRAW ?? telemetry.rawAvailable
    }

    /// Resolution classes offered by the current capture mode on the active physical lens.
    var availableResolutionsForCaptureMode: [CaptureProcessingMode.Resolution] {
        captureMode.availableResolutions(
            supported: currentSupportedDimensions,
            supportsBayerRAW: currentSupportsBayerRAW,
            supportsAppleProRAW: currentSupportsAppleProRAW
        )
    }

    /// Resolution class that will actually be requested by the next capture. Stage 9C strict
    /// 12MP default: this is always the explicitly selected class (`.mp12` unless the user picked
    /// 24MP / 48MP), falling back only when the active lens / mode cannot offer it. No implicit
    /// 48MP upgrade ever runs, even on cropped Main-sensor lenses (28mm @ 1.17×, 35mm @ 1.46× …).
    var effectiveCaptureResolution: CaptureProcessingMode.Resolution {
        let available = availableResolutionsForCaptureMode
        if available.contains(selectedResolution) {
            return selectedResolution
        }
        if let fallback = captureMode.fallbackResolution(
            for: selectedResolution,
            supported: currentSupportedDimensions,
            supportsBayerRAW: currentSupportsBayerRAW,
            supportsAppleProRAW: currentSupportsAppleProRAW
        ), available.contains(fallback) {
            return fallback
        }
        return available.first ?? selectedResolution
    }

    var effectiveCaptureResolutionLabel: String {
        effectiveCaptureResolution.label
    }

    /// Compact descriptor of the active hardware lens + zoom for the temporary Stage 9A bar.
    var activePhysicalLensSummary: String {
        guard let lens = activePhysicalLens else { return "No lens" }
        let zoom = telemetry.zoomFactor > 0 ? telemetry.zoomFactor : 1.0
        let focal = lens.nativeFocalLength35mm * zoom
        let focalLabel = "\(Int(focal.rounded()))mm"
        return zoom > 1.05 ? "\(lens.kind.displayName) · \(focalLabel) @ \(zoom.formatted(.number.precision(.fractionLength(2)).grouping(.never)))×" : "\(lens.kind.displayName) · \(focalLabel)"
    }

    /// Pulls the latest physical geometry, focal mapping, lens catalog, and active lens from the actor.
    private func refreshCameraHardwareSnapshot() async {
        if let liveGeometry = await camera.currentGeometry() {
            geometry = liveGeometry
        }
        if let liveMapping = await camera.currentMapping() {
            mapping = liveMapping
        }
        let liveCatalog = await camera.physicalLensCatalog()
        mergePhysicalLensSnapshot(liveCatalog)
        if let activeID = await camera.activePhysicalLens()?.id {
            activePhysicalLensID = activeID
        }
        reapplyManualExposureLimits(reason: "hardware")
    }

    /// Merges a freshly probed hardware catalog into `physicalLenses` as a high-water snapshot:
    /// RAW / depth capabilities and high-resolution frame classes previously observed on a physical
    /// lens are never downgraded by a transient post-restart / reconfiguration probe (so explicit
    /// 24/48MP selection and the resolution menu stay stable across startup/resume).
    func mergePhysicalLensSnapshot(_ liveCatalog: [PhysicalLensDescriptor]) {
        guard !liveCatalog.isEmpty else { return }
        let previousByID = Dictionary(physicalLenses.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        physicalLenses = liveCatalog.map { live in
            guard let existing = previousByID[live.id] else { return live }
            let mergedCapabilities = live.capabilities.withPhotoOutputSupport(
                bayerRAW: live.capabilities.supportsBayerRAW || existing.capabilities.supportsBayerRAW,
                appleProRAW: live.capabilities.supportsAppleProRAW || existing.capabilities.supportsAppleProRAW,
                depthData: live.capabilities.supportsDepthData || existing.capabilities.supportsDepthData
            )
            let mergedResolutions = HardwareLensCatalog.normalizedResolutions(
                live.photoResolutions + existing.photoResolutions
            )
            return PhysicalLensDescriptor(
                id: live.id,
                kind: live.kind,
                nativeFocalLength35mm: live.nativeFocalLength35mm,
                opticalCropStops: live.opticalCropStops,
                photoResolutions: mergedResolutions.isEmpty ? live.photoResolutions : mergedResolutions,
                capabilities: mergedCapabilities
            )
        }
    }

    /// Focal mapping preview for a target focal using the best physical lens match (works before
    /// the actor replies and on Simulator with the reference catalog).
    private func previewMapping(for targetFocalLength35mm: Double) -> FocalMappingResult {
        if let match = HardwareLensCatalog.bestMatch(targetFocalLength35mm: targetFocalLength35mm, in: physicalLenses),
           let lens = physicalLenses.first(where: { $0.id == match.lensID }) {
            let physical = HardwareCameraGeometry(
                wideFocalLength35mm: lens.nativeFocalLength35mm,
                wideSwitchOverZoomFactor: 1.0,
                minZoomFactor: 1.0,
                maxOpticalZoomFactor: lens.cleanZoomLimit,
                maxZoomFactor: max(lens.cleanZoomLimit, match.zoomFactor)
            )
            return FocalLengthMapper(geometry: physical).map(targetFocalLength35mm: targetFocalLength35mm)
        }
        return FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: targetFocalLength35mm)
    }

    /// Re-applies the current capture mode + requested resolution to `CameraActor` on startup
    /// and foreground resume. The requested class is the user's explicit selection (12MP default,
    /// or 24MP / 48MP when chosen in the resolution control); nothing is auto-upgraded.
    @discardableResult
    func reapplyCaptureModeResolution() async -> CaptureProcessingMode.Resolution? {
        syncResolutionForCaptureMode(reason: "resume")
        resolutionSwitchGeneration += 1
        let requested = selectedResolution
        let resolved = await camera.setCaptureMode(
            captureMode,
            resolution: requested
        )
        if let resolved {
            selectedResolution = resolved
            hasExplicitResolutionSelection = resolved.rawValue > CaptureProcessingMode.Resolution.mp12.rawValue
        }
        return resolved
    }

    /// Keeps `selectedResolution` valid for the active mode + physical lens after mode/lens
    /// changes. Slice 9D strict 12MP invariant: without an explicit 24MP/48MP user selection the
    /// resolution is always the format's default (12MP whenever available); when an explicit
    /// high-resolution request cannot be honoured by the new lens/format it clamps gracefully and
    /// logs `format:clamped`.
    private func syncResolutionForCaptureMode(reason: String = "sync") {
        // Invalidate any in-flight mode/resolution task so a stale reply can never overwrite the
        // freshly clamped selection (e.g. lens switch while an earlier setCaptureResolution task runs).
        resolutionSwitchGeneration += 1
        let available = availableResolutionsForCaptureMode
        let previous = selectedResolution
        if hasExplicitResolutionSelection {
            guard !available.contains(selectedResolution) else { return }
            if let fallback = captureMode.fallbackResolution(
                for: selectedResolution,
                supported: currentSupportedDimensions,
                supportsBayerRAW: currentSupportsBayerRAW,
                supportsAppleProRAW: currentSupportsAppleProRAW
            ), available.contains(fallback) {
                selectedResolution = fallback
            } else if let defaultResolution = captureMode.defaultResolution(
                supported: currentSupportedDimensions,
                supportsBayerRAW: currentSupportsBayerRAW,
                supportsAppleProRAW: currentSupportsAppleProRAW
            ) {
                selectedResolution = defaultResolution
            }
            hasExplicitResolutionSelection = selectedResolution.rawValue > CaptureProcessingMode.Resolution.mp12.rawValue
        } else if let defaultResolution = captureMode.defaultResolution(
            supported: currentSupportedDimensions,
            supportsBayerRAW: currentSupportsBayerRAW,
            supportsAppleProRAW: currentSupportsAppleProRAW
        ) {
            selectedResolution = defaultResolution
        }
        if selectedResolution != previous {
            AppSessionLogger.shared.log(
                .camera,
                "format:clamped requested=\(previous.label) resolved=\(selectedResolution.label) reason=\(reason) format=\(captureFormat.rawValue) mode=\(captureMode.rawValue) available=[\(available.map(\.label).joined(separator: ","))]",
                flushImmediately: true
            )
        }
    }

    /// Switches between the four canonical capture modes (Process Zero / Native Film / ProRAW Max /
    /// Apple Max). A format / mode switch returns to the strict 12MP default (or the lowest class
    /// the lens offers) — it can never silently carry or raise a 24MP / 48MP readout — and logs
    /// `format:clamped` when an explicit high-resolution request is dropped.
    func setCaptureMode(_ mode: CaptureProcessingMode) {
        applyCaptureMode(mode, reason: "format-switch")
    }

    // MARK: - Two clean user-facing modes (Film / Normal)

    /// Internal processing mode derived from the active camera mode + Lens/Film selection.
    /// `Normal` with both Lens and Film set to `None` uses fast direct Apple HEIF capture; any
    /// Lens or Film effect routes through the CineGlass RAW pipeline (with per-stage bypass).
    func processingMode(for mode: CameraMode) -> CaptureProcessingMode {
        switch mode {
        case .film:
            return .nativeFilm
        case .normal:
            if selectedLens == nil, selectedFilmStockProfile == nil {
                return .appleMaxProcessed
            }
            return .nativeFilm
        }
    }

    /// Switches between `Film` and `Normal`, preserving each mode's last chosen Lens and Film
    /// (`Normal` starts with `None` + `None`; `Film` starts with active lens + stock).
    func setCameraMode(_ mode: CameraMode) {
        guard cameraMode != mode else { return }
        modeLensSelection[cameraMode] = selectedLens?.id ?? CameraNoneSelection.id
        modeFilmSelection[cameraMode] = selectedFilmStockID ?? CameraNoneSelection.id
        cameraMode = mode
        applyModeSelections(reason: "mode-switch")
        haptics.play(.manualTick)
        AppSessionLogger.shared.log(
            .camera,
            "camera:mode value=\(mode.rawValue) lens=\(selectedLens?.id ?? CameraNoneSelection.id) film=\(selectedFilmStockID ?? CameraNoneSelection.id) processing=\(captureMode.rawValue)",
            flushImmediately: true
        )
    }

    private func applyModeSelections(reason: String) {
        let lensID = modeLensSelection[cameraMode] ?? CameraNoneSelection.id
        if CameraNoneSelection.isNone(lensID) {
            selectedLens = nil
            controlState.lensID = CameraNoneSelection.id
            activePanel = nil
        } else if let lens = lensCatalog.first(where: { $0.id == lensID })
            ?? lenses.first(where: { $0.id == lensID }) {
            selectLens(lens)
        }
        let filmID = modeFilmSelection[cameraMode] ?? CameraNoneSelection.id
        if CameraNoneSelection.isNone(filmID) {
            selectedFilmStockID = nil
        } else if let profile = filmCatalog.first(where: { $0.id == filmID })
            ?? filmStocks.first(where: { $0.id == filmID }) {
            selectedFilmStockID = profile.id
            if let option = profile.option {
                selectedFilmStock = option
            }
        } else {
            selectedFilmStockID = nil
        }
        if selectedLens == nil {
            // Normal / Lens: None → native 1.0× framing; never inherit the previous lens's
            // digital crop zoom in the focal mapping / crop overlay.
            let base = activePhysicalBaseFocalMm
            controlState.targetFocalLength35mm = base
            controlState.isFocalLengthManual = false
            mapping = previewMapping(for: base)
        }
        syncLiveDepthHardwareContext()
        let effective = processingMode(for: cameraMode)
        if captureMode != effective {
            applyCaptureMode(effective, reason: reason)
        } else {
            syncResolutionForCaptureMode(reason: reason)
        }
    }

    /// Explicit `Lens: None` — disables simulated bokeh, optical vignette, swirl and CA, and
    /// resets framing to the physical lens's native `1.0×` focal (no inherited lens crop zoom).
    func selectLensNone() {
        let wasLensSelected = selectedLens != nil
        if wasLensSelected {
            selectedLens = nil
            controlState.lensID = CameraNoneSelection.id
            activePanel = nil
            haptics.play(.manualTick)
        }
        // Always reset framing to the physical base 1.0× (no inherited lens crop zoom), even when
        // the picker was already None (e.g. after a mode switch or a pinch in Normal mode).
        let base = activePhysicalBaseFocalMm
        controlState.targetFocalLength35mm = base
        controlState.isFocalLengthManual = false
        mapping = previewMapping(for: base)
        syncLiveDepthHardwareContext()
        let effective = processingMode(for: cameraMode)
        if captureMode != effective {
            applyCaptureMode(effective, reason: "lens-none")
        }
        if wasLensSelected {
            AppSessionLogger.shared.log(.camera, "camera:lens selection=none", flushImmediately: true)
        }
    }

    /// Explicit `Film: None` — disables film stock LUT/emulsion, grain and halation.
    func selectFilmStockNone() {
        guard selectedFilmStockProfile != nil || selectedFilmStockID != nil else { return }
        selectedFilmStockID = nil
        haptics.play(.manualTick)
        syncLiveDepthHardwareContext()
        let effective = processingMode(for: cameraMode)
        if captureMode != effective {
            applyCaptureMode(effective, reason: "film-none")
        }
        AppSessionLogger.shared.log(.camera, "camera:film selection=none", flushImmediately: true)
    }

    /// Consolidated top-bar Format picker entry point: selects the canonical capture mode for the
    /// tapped format with the strict 12MP default invariant.
    func selectCaptureFormat(_ format: CaptureFormatOption) {
        applyCaptureMode(format.mode, reason: "format-picker")
    }

    private func applyCaptureMode(_ mode: CaptureProcessingMode, reason: String) {
        guard captureMode != mode else { return }
        let previousResolution = selectedResolution
        let format = CaptureFormatOption.format(for: mode)
        // Format/mode switches drop any explicit 24/48MP upgrade back to the strict 12MP default.
        let transition = CaptureFormatTransition.resolve(
            format: format,
            previousResolution: previousResolution,
            explicitResolution: nil,
            supported: currentSupportedDimensions,
            supportsBayerRAW: currentSupportsBayerRAW,
            supportsAppleProRAW: currentSupportsAppleProRAW
        )
        captureMode = mode
        hasExplicitResolutionSelection = false
        if let resolved = transition.resolvedResolution {
            selectedResolution = resolved
        }
        syncLiveDepthHardwareContext()
        haptics.play(.manualTick)
        if let message = transition.clampedLogMessage(reason: reason) {
            AppSessionLogger.shared.log(.camera, message, flushImmediately: true)
        }
        let noticeModeName = mode == processingMode(for: cameraMode)
            ? cameraMode.displayName
            : mode.displayName
        showPhotoSaveNotice("\(noticeModeName) · \(effectiveCaptureResolutionLabel)")
        let resolution = selectedResolution
        resolutionSwitchGeneration += 1
        let generation = resolutionSwitchGeneration
        AppSessionLogger.shared.log(
            .camera,
            "camera:format format=\(format.rawValue) mode=\(mode.rawValue) name=\(mode.displayName) requested=\(previousResolution.label) resolved=\(resolution.label) effective=\(effectiveCaptureResolutionLabel) lens=\(activePhysicalLensSummary)",
            flushImmediately: true
        )
        Task {
            let resolved = await camera.setCaptureMode(mode, resolution: resolution)
            guard generation == resolutionSwitchGeneration else { return }
            if let resolved {
                selectedResolution = resolved
                hasExplicitResolutionSelection = resolved.rawValue > CaptureProcessingMode.Resolution.mp12.rawValue
            }
            await refreshCameraHardwareSnapshot()
            guard generation == resolutionSwitchGeneration else { return }
            AppSessionLogger.shared.log(
                .camera,
                "camera:mode-resolved mode=\(mode.rawValue) name=\(mode.displayName) resolved=\(resolved?.label ?? "unchanged") effective=\(effectiveCaptureResolutionLabel)"
            )
        }
    }

    /// Selects a dynamic resolution class (`12MP` / `24MP` / `48MP`) for the active mode.
    /// This is the ONLY path that can raise the capture resolution above the 12MP default.
    func setCaptureResolution(_ resolution: CaptureProcessingMode.Resolution) {
        let available = availableResolutionsForCaptureMode
        guard available.contains(resolution) else {
            AppSessionLogger.shared.log(
                .camera,
                level: .warning,
                "camera:resolution ignored=\(resolution.label) mode=\(captureMode.rawValue) name=\(captureMode.displayName) available=[\(available.map(\.label).joined(separator: ","))] effective=\(effectiveCaptureResolutionLabel) lens=\(activePhysicalLensSummary)",
                flushImmediately: true
            )
            return
        }
        // Re-selecting the already requested class is a logged no-op.
        guard resolution != selectedResolution else {
            AppSessionLogger.shared.log(
                .camera,
                "camera:resolution noop=\(resolution.label) mode=\(captureMode.rawValue) requested=\(selectedResolution.label) effective=\(effectiveCaptureResolutionLabel) lens=\(activePhysicalLensSummary)",
                flushImmediately: true
            )
            return
        }
        selectedResolution = resolution
        hasExplicitResolutionSelection = resolution.rawValue > CaptureProcessingMode.Resolution.mp12.rawValue
        syncLiveDepthHardwareContext()
        haptics.play(.manualTick)
        showPhotoSaveNotice("\(captureMode.displayName) · \(resolution.label)")
        AppSessionLogger.shared.log(
            .camera,
            "camera:resolution explicit=\(resolution.label) mode=\(captureMode.rawValue) name=\(captureMode.displayName) requested=\(selectedResolution.label) effective=\(effectiveCaptureResolutionLabel) lens=\(activePhysicalLensSummary)",
            flushImmediately: true
        )
        let mode = captureMode
        resolutionSwitchGeneration += 1
        let generation = resolutionSwitchGeneration
        Task {
            let resolved = await camera.setCaptureMode(mode, resolution: resolution)
            guard generation == resolutionSwitchGeneration else { return }
            if let resolved {
                selectedResolution = resolved
            }
            await refreshCameraHardwareSnapshot()
        }
    }

    /// Directly picks any discovered physical lens (13 / 24 / 100mm …) and optional optical crop
    /// stop (28 / 35 / 48 / 200mm …), independent of the mounted Cinema Glass profile.
    func selectPhysicalLens(_ descriptorID: String, cropFocalLength35mm: Double? = nil) {
        guard let descriptor = physicalLenses.first(where: { $0.id == descriptorID }) else { return }
        let stop: OpticalCropStop
        if let cropFocalLength35mm,
           let nearest = descriptor.opticalCropStops.min(by: {
               abs($0.focalLength35mm - cropFocalLength35mm) < abs($1.focalLength35mm - cropFocalLength35mm)
           }) {
            stop = nearest
        } else {
            stop = descriptor.nativeCropStop
        }
        if activePhysicalLensID != descriptorID {
            liveDepth.handleLensSwitch()
        }
        controlState.targetFocalLength35mm = stop.focalLength35mm
        controlState.isFocalLengthManual = false
        activePhysicalLensID = descriptorID
        haptics.play(.lensDetent)
        showAutoZoomToast(focalLength35mm: stop.focalLength35mm, lensName: descriptor.kind.displayName)

        guard isCameraAvailable else {
            mapping = previewMapping(for: stop.focalLength35mm)
            syncResolutionForCaptureMode(reason: "lens")
            telemetry = simulatedTelemetry()
            reapplyManualExposureLimits(reason: "lens")
            return
        }
        Task {
            do {
                telemetry = try await camera.selectPhysicalLens(descriptorID, cropFocalLength35mm: stop.focalLength35mm)
                cameraError = nil
                await refreshCameraHardwareSnapshot()
                syncResolutionForCaptureMode(reason: "lens")
                reapplyManualExposureLimits(reason: "lens")
            } catch {
                handle(error)
            }
        }
    }

    // MARK: - Derived display state

    /// `true` when any lens/exposure/WB/focus/EV override is active (drives the amber Grid/Reset button).
    var hasManualOverrides: Bool {
        controlState.hasManualOverrides
            || controlState.focusMode == .manual
            || abs(controlState.exposureBiasEV) > 1e-6
    }

    /// Shutter shown in the HUD: manual value when locked, otherwise live hardware AE.
    var displayedShutterSeconds: Double {
        let seconds = controlState.isExposureManual ? controlState.shutterSeconds : telemetry.shutterSeconds
        return seconds > 0 ? seconds : controlState.shutterSeconds
    }

    /// ISO shown in the HUD: manual value when locked, otherwise live hardware AE.
    var displayedISO: Float {
        let value = controlState.isExposureManual ? controlState.iso : telemetry.iso
        return value > 0 ? value : controlState.iso
    }

    /// Transient amber notice shown under the top bar (capture failure, live camera error, or save notice).
    var statusNoticeMessage: String? {
        if let captureError { return captureError }
        if isCameraAvailable, let cameraError { return cameraError.errorDescription }
        if let photoSaveNotice { return photoSaveNotice }
        return nil
    }

    /// Active Film stock profile bound directly by `FilmStockProfile.id` end-to-end (no silent
    /// legacy `vision3_500t_2383` fallback for catalog stocks 5–23). `nil` = explicit Film: None.
    var selectedFilmStockProfile: FilmStockProfile? {
        guard let selectedFilmStockID, !CameraNoneSelection.isNone(selectedFilmStockID) else {
            return nil
        }
        return filmCatalog.first(where: { $0.id == selectedFilmStockID })
            ?? filmStocks.first(where: { $0.id == selectedFilmStockID })
    }

    /// Compact stock pill label for any of the 23 catalog stocks (`Portra 400`, `800T`, …), or
    /// `None` when the Film picker is set to the explicit None bypass option.
    var selectedFilmStockPillLabel: String {
        if let profile = selectedFilmStockProfile {
            return profile.resolvedShortCode
        }
        return CameraNoneSelection.displayName
    }

    /// Full selected stock name for VoiceOver / Film Lab headers.
    var selectedFilmStockDisplayName: String {
        selectedFilmStockProfile?.displayName ?? CameraNoneSelection.displayName
    }

    /// Lenses ordered by ascending 35mm-equivalent focal length (widest lens first, all 30).
    var focalOrderedLenses: [LensProfile] {
        lensCatalog.sorted { lhs, rhs in
            if lhs.equivalentFocalLength35mm != rhs.equivalentFocalLength35mm {
                return lhs.equivalentFocalLength35mm < rhs.equivalentFocalLength35mm
            }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Lens & focal length

    func selectLens(_ lens: LensProfile) {
        selectedLens = lens
        controlState.lensID = lens.id
        controlState.aperture = lens.defaultAperture
        controlState.isApertureManual = false
        controlState.isFocalLengthManual = false
        controlState.targetFocalLength35mm = lens.equivalentFocalLength35mm
        // Automatically route the virtual glass to the best physical lens + clean zoom factor.
        mapping = previewMapping(for: lens.equivalentFocalLength35mm)
        if let match = HardwareLensCatalog.bestMatch(targetFocalLength35mm: lens.equivalentFocalLength35mm, in: physicalLenses) {
            activePhysicalLensID = match.lensID
        }
        if activePanel != .lensAperture, activePanel != .optics {
            activePanel = nil
        }
        captureError = nil
        haptics.play(.lensDetent)
        if cameraMode == .normal, captureMode == .appleMaxProcessed {
            applyCaptureMode(.nativeFilm, reason: "lens-on")
        }
        showAutoZoomToast(
            focalLength35mm: lens.equivalentFocalLength35mm,
            lensName: lens.dialName
        )

        lensSwitchGeneration += 1
        let generation = lensSwitchGeneration
        liveDepth.handleLensSwitch()
        guard isCameraAvailable else {
            syncResolutionForCaptureMode(reason: "lens")
            telemetry = simulatedTelemetry()
            reapplyManualExposureLimits(reason: "lens")
            return
        }
        Task {
            do {
                let result: CameraTelemetry
                if lens.prescription != nil {
                    result = try await camera.selectCinemaLens(lens, autoZoom: true)
                } else {
                    result = try await camera.selectLens(lens, autoZoom: true)
                }
                guard generation == lensSwitchGeneration else { return }
                telemetry = result
                cameraError = nil
                await refreshCameraHardwareSnapshot()
                syncResolutionForCaptureMode(reason: "lens")
                reapplyManualExposureLimits(reason: "lens")
            } catch {
                guard generation == lensSwitchGeneration else { return }
                handle(error)
            }
        }
    }

    /// Taps one of the six focal stops: a different lens auto-zooms hardware + loads its optical
    /// profile; tapping the already-active glowing stop opens the Lens & Aperture sheet.
    func tapFocalStop(_ lens: LensProfile) {
        if lens.id == selectedLens?.id {
            togglePanel(.lensAperture)
        } else {
            selectLens(lens)
        }
    }

    /// Two-way binding target for the manual focal slider (`13...120` mm).
    var manualFocalLength35mm: Double {
        get { controlState.targetFocalLength35mm }
        set { setManualFocalLength(newValue) }
    }

    func setManualFocalLength(_ focalLength35mm: Double) {
        let clamped = controlState.setManualFocal(focalLength35mm)
        mapping = previewMapping(for: clamped)
        if let match = HardwareLensCatalog.bestMatch(targetFocalLength35mm: clamped, in: physicalLenses) {
            activePhysicalLensID = match.lensID
        }

        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                telemetry = try await camera.setManualFocalLength(clamped)
                cameraError = nil
                await refreshCameraHardwareSnapshot()
            } catch {
                handle(error)
            }
        }
    }

    func resetAutoFocal() {
        controlState.resetFocalToAuto(for: selectedLens)
        guard let lens = selectedLens else {
            telemetry = simulatedTelemetry()
            return
        }
        mapping = previewMapping(for: lens.equivalentFocalLength35mm)

        lensSwitchGeneration += 1
        let generation = lensSwitchGeneration
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                let result: CameraTelemetry
                if lens.prescription != nil {
                    result = try await camera.selectCinemaLens(lens, autoZoom: true)
                } else {
                    result = try await camera.selectLens(lens, autoZoom: true)
                }
                guard generation == lensSwitchGeneration else { return }
                telemetry = result
                cameraError = nil
                await refreshCameraHardwareSnapshot()
            } catch {
                guard generation == lensSwitchGeneration else { return }
                handle(error)
            }
        }
    }

    // MARK: - Manual optical & exposure parameters

    func isParameterManual(_ parameter: ActiveParameterPopover) -> Bool {
        switch parameter {
        case .aperture: controlState.isApertureManual
        case .focal: controlState.isFocalLengthManual
        case .shutter, .iso: controlState.isExposureManual
        case .whiteBalance: controlState.whiteBalanceMode == .manual
        case .filmStock: false
        }
    }

    func setManualAperture(_ aperture: Double) {
        let applied = controlState.setManualAperture(aperture, for: selectedLens)
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            telemetry = await camera.setManualAperture(applied)
        }
    }

    func resetApertureToAuto() {
        controlState.resetApertureToAuto(for: selectedLens)
        let value = controlState.aperture
        haptics.play(.resetAuto)
        syncApertureToCamera(value)
    }

    // MARK: - Floating A/M manual overlay (Slice 9D)

    /// Active physical lens hardware exposure limits (live `activeFormat` on device, reference
    /// descriptor capabilities on Simulator).
    var manualExposureLimits: ManualExposureLimits {
        if isCameraAvailable, telemetry.isRunning {
            return telemetry.exposureLimits
        }
        return activePhysicalLens?.capabilities.exposureLimits ?? .fallback
    }

    /// `true` while any of exposure / white balance / focus is still locked manually.
    private var hasAnyManualCameraControl: Bool {
        controlState.isExposureManual
            || controlState.whiteBalanceMode == .manual
            || controlState.focusMode == .manual
    }

    func toggleManualMode() {
        setManualModeEnabled(!isManualModeEnabled)
    }

    /// Floating `A` ⇄ `M` transition. `A` unlocks exposure / white balance / focus back to
    /// continuous AE / AWB / AF on `CameraActor` and hides the overlay; `M` locks the current live
    /// hardware values (strictly clamped to the active format's ISO / exposure-duration limits) and
    /// expands the compact overlay above the shutter deck.
    func setManualModeEnabled(_ enabled: Bool) {
        guard enabled != isManualModeEnabled else { return }
        isManualModeEnabled = enabled
        activePanel = nil
        isFilmStripPresented = false
        haptics.play(enabled ? .manualTick : .resetAuto)
        if enabled {
            let limits = manualExposureLimits
            let liveISO = telemetry.iso > 0 ? telemetry.iso : controlState.iso
            let liveShutter = telemetry.shutterSeconds > 0 ? telemetry.shutterSeconds : controlState.shutterSeconds
            controlState.setManualExposure(
                shutterSeconds: limits.clampedShutterSeconds(liveShutter),
                iso: limits.clampedISO(liveISO)
            )
        } else {
            controlState.resetExposureToAuto()
            controlState.resetWhiteBalanceToAuto()
            controlState.focusMode = .auto
            controlState.focusLensPosition = nil
            controlState.focusDistanceMeters = nil
        }
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            logManualMode(enabled: enabled, telemetry: telemetry)
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let result: CameraTelemetry
                if enabled {
                    result = try await camera.enterManualMode()
                } else {
                    result = try await camera.releaseManualMode()
                }
                telemetry = result
                cameraError = nil
                if enabled {
                    let limits = result.exposureLimits
                    controlState.iso = limits.clampedISO(controlState.iso)
                    controlState.shutterSeconds = limits.clampedShutterSeconds(controlState.shutterSeconds)
                    if controlState.whiteBalanceMode != .manual {
                        controlState.whiteBalanceMode = .manual
                    }
                    if controlState.focusMode != .manual {
                        controlState.focusMode = .manual
                    }
                }
                logManualMode(enabled: enabled, telemetry: result)
            } catch {
                handle(error)
                logManualMode(enabled: enabled, telemetry: telemetry)
            }
        }
    }

    /// Re-clamps manual ISO / shutter to the active lens's hardware range (physical lens switch,
    /// hardware refresh or foreground resume while `M` is active).
    func reapplyManualExposureLimits(reason: String = "lens") {
        // Only clamp when exposure is actually locked manual — resetting ISO/shutter back to Auto
        // while WB/focus stay manual must never silently re-lock manual exposure on a lens switch.
        guard controlState.isExposureManual else { return }
        let limits = manualExposureLimits
        let previousISO = controlState.iso
        let previousShutter = controlState.shutterSeconds
        let iso = limits.clampedISO(previousISO)
        let shutter = limits.clampedShutterSeconds(previousShutter)
        guard iso != previousISO || shutter != previousShutter else { return }
        controlState.setManualExposure(shutterSeconds: shutter, iso: iso)
        AppSessionLogger.shared.log(
            .camera,
            "camera:manual-clamp reason=\(reason) iso=\(Int(previousISO.rounded()))->\(Int(iso.rounded())) shutter=\(String(format: "%.4f", previousShutter))->\(String(format: "%.4f", shutter))",
            flushImmediately: true
        )
        applyManualExposure(shutterSeconds: shutter, iso: iso)
    }

    /// After an individual parameter reset: if exposure, white balance and focus are all back to
    /// auto, drop out of Manual mode and record the `camera:manual-mode` line.
    private func syncManualModeFlagAfterReset() {
        if isManualModeEnabled, !hasAnyManualCameraControl {
            isManualModeEnabled = false
        }
        logManualMode(enabled: isManualModeEnabled, telemetry: telemetry)
    }

    private func logManualMode(enabled: Bool, telemetry: CameraTelemetry) {
        let iso = controlState.isExposureManual ? controlState.iso : telemetry.iso
        let shutter = controlState.isExposureManual ? controlState.shutterSeconds : telemetry.shutterSeconds
        let wb = controlState.whiteBalanceMode == .manual
            ? "\(Int(controlState.whiteBalanceKelvin.rounded()))K"
            : "auto"
        let focus = controlState.focusMode == .manual ? "manual" : "auto"
        AppSessionLogger.shared.log(
            .camera,
            "camera:manual-mode enabled=\(enabled) iso=\(Int((iso.isFinite ? iso : 100).rounded())) shutter=\(String(format: "%.4f", shutter.isFinite ? shutter : 1.0 / 125.0)) wb=\(wb) focus=\(focus)",
            flushImmediately: true
        )
    }

    func setManualShutterSeconds(_ seconds: Double) {
        let limits = manualExposureLimits
        let clamped = controlState.setManualShutterSeconds(limits.clampedShutterSeconds(seconds))
        let iso = limits.clampedISO(controlState.iso)
        controlState.iso = iso
        applyManualExposure(shutterSeconds: clamped, iso: iso)
    }

    func setManualISO(_ iso: Float) {
        let limits = manualExposureLimits
        let clamped = controlState.setManualISO(limits.clampedISO(iso))
        let shutter = limits.clampedShutterSeconds(controlState.shutterSeconds)
        controlState.shutterSeconds = shutter
        applyManualExposure(shutterSeconds: shutter, iso: clamped)
    }

    func setManualWhiteBalance(kelvin: Double) {
        let applied = controlState.setManualWhiteBalance(kelvin: kelvin, tint: controlState.whiteBalanceTint)
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                telemetry = try await camera.setManualWhiteBalance(kelvin: applied.kelvin, tint: applied.tint)
                cameraError = nil
            } catch {
                handle(error)
            }
        }
    }

    // MARK: - Exposure compensation (EV)

    /// Sets Auto-exposure compensation (`-3 ... +3 EV`).
    func setExposureBias(_ ev: Double) {
        let applied = controlState.setExposureBias(ev)
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                telemetry = try await camera.setExposureBias(applied)
                cameraError = nil
            } catch {
                handle(error)
            }
        }
    }

    func resetExposureBias() {
        setExposureBias(0)
        haptics.play(.resetAuto)
    }

    // MARK: - Focus mode (AF / MF)

    /// Toggles Autofocus ↔ Manual focus. Entering MF opens the focus-distance precision ruler.
    func toggleFocusMode() {
        if controlState.focusMode == .auto {
            let position = controlState.focusLensPosition ?? 0.5
            activePanel = .manualFocus
            haptics.play(.manualTick)
            setManualFocus(lensPosition: position)
        } else {
            resetFocusToAuto()
        }
    }

    func setManualFocus(lensPosition: Float) {
        let clamped = min(max(lensPosition, 0), 1)
        controlState.focusMode = .manual
        controlState.focusLensPosition = clamped
        controlState.focusDistanceMeters = ManualExposureController.approximateFocusDistanceMeters(lensPosition: clamped)
        if let meters = controlState.focusDistanceMeters {
            liveDepthFocusPlaneMeters = meters
        }
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                telemetry = try await camera.setManualFocus(lensPosition: clamped)
                cameraError = nil
            } catch {
                handle(error)
            }
        }
    }

    func resetFocusToAuto() {
        controlState.focusMode = .auto
        controlState.focusLensPosition = nil
        controlState.focusDistanceMeters = nil
        liveDepthFocusPlaneMeters = 2.0
        if activePanel == .manualFocus {
            activePanel = nil
        }
        haptics.play(.resetAuto)
        syncManualModeFlagAfterReset()
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                telemetry = try await camera.resetAutoFocus()
                cameraError = nil
            } catch {
                handle(error)
            }
        }
    }

    // MARK: - Floating glass panels & precision rulers

    func togglePanel(_ panel: ViewfinderPanel) {
        if activePanel == panel {
            activePanel = nil
        } else {
            activePanel = panel
            // Opening any floating panel auto-dismisses the film-canister swipe strip.
            isFilmStripPresented = false
            haptics.play(.manualTick)
        }
    }

    func dismissPanel() {
        activePanel = nil
    }

    /// Toggles the compact horizontal 23-stock film-canister swipe strip under the top Film pill.
    /// Keeps the live view open while swiping and previewing real-time 3D LUT film looks.
    func toggleFilmStrip() {
        if isFilmStripPresented {
            isFilmStripPresented = false
        } else {
            activePanel = nil
            isFilmStripPresented = true
            haptics.play(.manualTick)
        }
    }

    func dismissFilmStrip() {
        isFilmStripPresented = false
    }

    func scale(for parameter: ActiveParameterPopover) -> ParameterScale {
        ParameterScale.scale(for: parameter, lens: selectedLens)
    }

    func currentStepIndex(for parameter: ActiveParameterPopover) -> Int {
        switch parameter {
        case .aperture:
            ParameterScale.aperture(for: selectedLens).index(nearestTo: controlState.aperture)
        case .focal:
            ParameterScale.focal.index(nearestTo: controlState.targetFocalLength35mm)
        case .shutter:
            ParameterScale.shutter.index(nearestTo: displayedShutterSeconds)
        case .iso:
            ParameterScale.iso.index(nearestTo: Double(displayedISO))
        case .whiteBalance:
            ParameterScale.whiteBalance.index(nearestTo: controlState.whiteBalanceKelvin)
        case .filmStock:
            filmCatalog.firstIndex(where: { $0.id == selectedFilmStockProfile?.id }) ?? 0
        }
    }

    /// Applies a detent from the scrubber (or VoiceOver adjustable action) as a manual override.
    func applyStep(_ stepIndex: Int, for parameter: ActiveParameterPopover) {
        if case .filmStock = parameter {
            let previousIndex = currentStepIndex(for: parameter)
            guard !filmCatalog.isEmpty else { return }
            let index = min(max(stepIndex, 0), filmCatalog.count - 1)
            selectFilmStock(id: filmCatalog[index].id)
            if currentStepIndex(for: parameter) != previousIndex {
                haptics.play(.manualTick)
            }
            return
        }
        let previousIndex = currentStepIndex(for: parameter)
        let wasManual = isParameterManual(parameter)
        let activeScale = scale(for: parameter)
        let index = activeScale.clampedIndex(stepIndex)
        guard activeScale.values.indices.contains(index) else { return }
        let value = activeScale.values[index]

        switch parameter {
        case .aperture:
            setManualAperture(value)
        case .focal:
            setManualFocalLength(value)
        case .shutter:
            setManualShutterSeconds(value)
        case .iso:
            setManualISO(Float(value))
        case .whiteBalance:
            setManualWhiteBalance(kelvin: value)
        case .filmStock:
            break
        }

        let didChange = currentStepIndex(for: parameter) != previousIndex || wasManual != isParameterManual(parameter)
        if didChange {
            haptics.play(.manualTick)
        }
    }

    /// Resets one parameter back to Lens Auto (or the default stock) with `.resetAuto` feedback.
    func resetParameterToAuto(_ parameter: ActiveParameterPopover) {
        switch parameter {
        case .aperture:
            controlState.resetApertureToAuto(for: selectedLens)
            syncApertureToCamera(controlState.aperture)
        case .focal:
            resetAutoFocal()
        case .shutter, .iso:
            controlState.resetExposureToAuto()
            resetAutoExposureOnCamera()
            syncManualModeFlagAfterReset()
        case .whiteBalance:
            controlState.resetWhiteBalanceToAuto()
            resetAutoWhiteBalanceOnCamera()
            syncManualModeFlagAfterReset()
        case .filmStock:
            selectFilmStock(.default)
        }
        haptics.play(.resetAuto)
    }

    // MARK: Unified scrubber API (parameter rulers + EV + manual focus)

    func scale(for panel: ViewfinderPanel) -> ParameterScale {
        switch panel {
        case .format: .focal
        case .scrubber(let parameter): scale(for: parameter)
        case .exposureBias: .exposureBias
        case .manualFocus: .manualFocus
        case .lensAperture, .optics: .focal
        }
    }

    func currentStepIndex(for panel: ViewfinderPanel) -> Int {
        switch panel {
        case .format:
            0
        case .scrubber(let parameter):
            currentStepIndex(for: parameter)
        case .exposureBias:
            ParameterScale.exposureBias.index(nearestTo: controlState.exposureBiasEV)
        case .manualFocus:
            ParameterScale.manualFocus.index(nearestTo: Double(controlState.focusLensPosition ?? 0.5))
        case .lensAperture, .optics:
            ParameterScale.aperture(for: selectedLens).index(nearestTo: controlState.aperture)
        }
    }

    func applyStep(_ stepIndex: Int, for panel: ViewfinderPanel) {
        switch panel {
        case .format:
            break
        case .scrubber(let parameter):
            applyStep(stepIndex, for: parameter)
        case .exposureBias:
            let activeScale = ParameterScale.exposureBias
            let index = activeScale.clampedIndex(stepIndex)
            guard activeScale.values.indices.contains(index) else { return }
            let previous = currentStepIndex(for: panel)
            setExposureBias(activeScale.values[index])
            if currentStepIndex(for: panel) != previous {
                haptics.play(.manualTick)
            }
        case .manualFocus:
            let activeScale = ParameterScale.manualFocus
            let index = activeScale.clampedIndex(stepIndex)
            guard activeScale.values.indices.contains(index) else { return }
            if currentStepIndex(for: panel) != index {
                setManualFocus(lensPosition: Float(activeScale.values[index]))
                haptics.play(.manualTick)
            }
        case .lensAperture:
            let activeScale = ParameterScale.aperture(for: selectedLens)
            let index = activeScale.clampedIndex(stepIndex)
            guard activeScale.values.indices.contains(index) else { return }
            let previous = currentStepIndex(for: .optics)
            setManualAperture(activeScale.values[index])
            if currentStepIndex(for: .optics) != previous {
                haptics.play(.manualTick)
            }
        case .optics:
            break
        }
    }

    func resetPanel(_ panel: ViewfinderPanel) {
        switch panel {
        case .format:
            break
        case .scrubber(let parameter):
            resetParameterToAuto(parameter)
        case .exposureBias:
            resetExposureBias()
        case .manualFocus:
            resetFocusToAuto()
        case .lensAperture:
            resetApertureToAuto()
            resetAutoFocal()
        case .optics:
            break
        }
    }

    func isPanelManual(_ panel: ViewfinderPanel) -> Bool {
        switch panel {
        case .format:
            false
        case .scrubber(let parameter):
            isParameterManual(parameter)
        case .exposureBias:
            abs(controlState.exposureBiasEV) > 1e-6
        case .manualFocus:
            controlState.focusMode == .manual
        case .lensAperture:
            controlState.isApertureManual || controlState.isFocalLengthManual
        case .optics:
            false
        }
    }

    func readout(for panel: ViewfinderPanel) -> String {
        switch panel {
        case .format:
            return "\(effectiveCaptureResolutionLabel) · \(selectedAspectRatio.label)"
        case .scrubber(let parameter):
            switch parameter {
            case .aperture: return ParameterScale.formatAperture(controlState.aperture)
            case .focal: return ParameterScale.formatFocal(controlState.targetFocalLength35mm)
            case .shutter: return ParameterScale.formatShutter(seconds: displayedShutterSeconds)
            case .iso: return "ISO " + ParameterScale.formatISO(displayedISO)
            case .whiteBalance: return ParameterScale.formatKelvin(controlState.whiteBalanceKelvin)
            case .filmStock: return selectedFilmStockProfile?.resolvedShortCode ?? selectedFilmStock.shortName
            }
        case .exposureBias:
            return ParameterScale.formatExposureBias(controlState.exposureBiasEV) + " EV"
        case .manualFocus:
            return controlState.focusDistanceMeters.map { meters -> String in
                if meters >= 10 {
                    return meters.formatted(.number.precision(.fractionLength(0)).grouping(.never)) + " m"
                }
                return meters.formatted(.number.precision(.fractionLength(1)).grouping(.never)) + " m"
            } ?? "∞"
        case .lensAperture, .optics:
            return ParameterScale.formatAperture(controlState.aperture)
        }
    }

    func panelStatusText(for panel: ViewfinderPanel) -> String {
        switch panel {
        case .manualFocus:
            controlState.focusMode == .manual ? "MANUAL" : "AUTO"
        case .scrubber(.filmStock):
            "STOCK"
        case .exposureBias:
            abs(controlState.exposureBiasEV) > 1e-6 ? "MANUAL" : "ZERO"
        default:
            isPanelManual(panel) ? "MANUAL" : "AUTO"
        }
    }

    func panelScrubberHint(for panel: ViewfinderPanel) -> String {
        switch panel {
        case .manualFocus:
            "Swipe left or right to rack focus. Reset to Auto returns to continuous autofocus."
        case .exposureBias:
            "Swipe left or right to compensate exposure. Reset to Auto returns to zero EV."
        case .scrubber(.filmStock):
            "Swipe left or right to change film stock."
        default:
            isPanelManual(panel)
                ? "Swipe left or right to adjust. Reset to Auto returns to lens auto."
                : "Swipe left or right to override automatically."
        }
    }

    /// Resets every manual override (focal, aperture, exposure, white balance, focus, EV) to Auto.
    func resetAllToAuto() {
        guard let lens = selectedLens else { return }
        controlState.resetAllToAuto(for: lens)
        isManualModeEnabled = false
        activePanel = nil
        isFilmStripPresented = false
        mapping = previewMapping(for: lens.equivalentFocalLength35mm)

        lensSwitchGeneration += 1
        let generation = lensSwitchGeneration
        haptics.play(.resetAuto)
        guard isCameraAvailable else {
            syncResolutionForCaptureMode()
            telemetry = simulatedTelemetry()
            logManualMode(enabled: false, telemetry: telemetry)
            return
        }
        Task {
            do {
                _ = try await camera.selectLens(lens, autoZoom: true)
                _ = try? await camera.releaseManualMode()
                let snapshot = await camera.telemetrySnapshot()
                guard generation == lensSwitchGeneration else { return }
                telemetry = snapshot
                cameraError = nil
                await refreshCameraHardwareSnapshot()
                syncResolutionForCaptureMode()
                logManualMode(enabled: false, telemetry: snapshot)
            } catch {
                guard generation == lensSwitchGeneration else { return }
                handle(error)
            }
        }
    }

    // MARK: - Film stock, film lab, frame guides & grid

    func selectFilmStock(_ option: FilmStockOption) {
        let didChange = selectedFilmStock != option || selectedFilmStockID != option.rawValue
        selectedFilmStock = option
        selectedFilmStockID = option.rawValue
        if cameraMode == .normal, captureMode == .appleMaxProcessed {
            applyCaptureMode(.nativeFilm, reason: "film-on")
        }
        if didChange {
            haptics.play(.manualTick)
        }
    }

    /// Selects any of the 23 calibrated film stocks by catalog identifier (`"none"` clears it).
    func selectFilmStock(id: String) {
        if CameraNoneSelection.isNone(id) {
            selectFilmStockNone()
            return
        }
        guard let profile = filmCatalog.first(where: { $0.id == id }) else { return }
        let didChange = selectedFilmStockProfile?.id != profile.id
        selectedFilmStockID = profile.id
        if let option = profile.option {
            selectedFilmStock = option
        }
        if cameraMode == .normal, captureMode == .appleMaxProcessed {
            applyCaptureMode(.nativeFilm, reason: "film-on")
        }
        if didChange {
            haptics.play(.manualTick)
        }
    }

    /// Quick Film Lab look helpers (bound by `FilmStudioSheet` Film Lab).
    var printerLightsAreManual: Bool {
        get { filmLab.printerLights != nil }
        set { filmLab.printerLights = newValue ? (filmLab.printerLights ?? FilmLabSettings.neutralPrinterLights) : nil }
    }

    var printerLightRed: Double {
        get { filmLab.printerLights?.x ?? FilmLabSettings.neutralPrinterLights.x }
        set { updatePrinterLights(red: newValue) }
    }

    var printerLightGreen: Double {
        get { filmLab.printerLights?.y ?? FilmLabSettings.neutralPrinterLights.y }
        set { updatePrinterLights(green: newValue) }
    }

    var printerLightBlue: Double {
        get { filmLab.printerLights?.z ?? FilmLabSettings.neutralPrinterLights.z }
        set { updatePrinterLights(blue: newValue) }
    }

    var halationScale: Double {
        get { filmLab.halationScale }
        set {
            let clamped = min(max(newValue.isFinite ? newValue : 1, FilmLabSettings.effectScaleRange.lowerBound), FilmLabSettings.effectScaleRange.upperBound)
            filmLab.halationScale = clamped
        }
    }

    var grainScale: Double {
        get { filmLab.grainScale }
        set {
            let clamped = min(max(newValue.isFinite ? newValue : 1, FilmLabSettings.effectScaleRange.lowerBound), FilmLabSettings.effectScaleRange.upperBound)
            filmLab.grainScale = clamped
        }
    }

    var grainEnabled: Bool {
        get { filmLab.grainEnabled }
        set { filmLab.grainEnabled = newValue }
    }

    func resetPrinterLights() {
        filmLab.printerLights = FilmLabSettings.neutralPrinterLights
        haptics.play(.resetAuto)
    }

    func resetFilmLab() {
        filmLab.resetToAutomatic()
        haptics.play(.resetAuto)
    }

    private func updatePrinterLights(red: Double? = nil, green: Double? = nil, blue: Double? = nil) {
        let current = filmLab.printerLights ?? FilmLabSettings.neutralPrinterLights
        let range = FilmLabSettings.printerLightRange
        func clamp(_ value: Double, fallback: Double) -> Double {
            let finite = value.isFinite ? value : fallback
            return min(max(finite, range.lowerBound), range.upperBound)
        }
        filmLab.printerLights = SIMD3<Double>(
            clamp(red ?? current.x, fallback: current.x),
            clamp(green ?? current.y, fallback: current.y),
            clamp(blue ?? current.z, fallback: current.z)
        )
    }

    func selectFrameGuide(_ mode: FrameGuideMode) {
        guard selectedFrameGuide != mode else { return }
        selectedFrameGuide = mode
        haptics.play(.manualTick)
    }

    func toggleRuleOfThirds() {
        showsRuleOfThirds.toggle()
        haptics.play(.manualTick)
    }

    // MARK: - Focus & capture

    /// Stage 1 tap-to-focus entry point (normalized device point only).
    func focus(at devicePoint: CGPoint) {
        guard isCameraAvailable else { return }
        controlState.focusMode = .auto
        controlState.focusLensPosition = nil
        controlState.focusDistanceMeters = nil
        let normalized = ManualExposureController.clampedDevicePoint(devicePoint)
        liveDepthFocusPlaneMeters = Self.estimatedFocusDistance(normalizedY: Double(normalized.y))
        Task {
            do {
                telemetry = try await camera.setFocusPoint(devicePoint)
                cameraError = nil
            } catch {
                handle(error)
            }
        }
    }

    /// Stage 2 tap-to-focus: moves the hardware focus/exposure point of interest and presents the
    /// animated reticle at `viewPoint` (viewfinder coordinates).
    func focus(at devicePoint: CGPoint, viewPoint: CGPoint) {
        let normalized = ManualExposureController.clampedDevicePoint(devicePoint)
        controlState.focusMode = .auto
        controlState.focusLensPosition = nil
        controlState.focusDistanceMeters = nil
        let estimated = Self.estimatedFocusDistance(normalizedY: Double(normalized.y))
        liveDepthFocusPlaneMeters = estimated
        if activePanel == .manualFocus {
            activePanel = nil
        }
        presentFocusReticle(
            normalizedDevicePoint: normalized,
            viewPoint: viewPoint,
            distanceMeters: estimated
        )
        guard isCameraAvailable else { return }
        Task {
            do {
                telemetry = try await camera.setFocusPoint(normalized)
                cameraError = nil
            } catch {
                handle(error)
            }
        }
    }

    /// Live View tap-to-focus: consumes the exact view → AVFoundation device point + live depth UV
    /// mapping, samples the active live depth plane at that UV (when Live Depth is on), shifts live
    /// bokeh immediately, runs hardware `.autoFocus` / `.autoExpose`, and logs `camera:tap-focus`.
    func focus(at mapping: LiveTapFocusMapping, viewPoint: CGPoint, sampledLiveDepthMeters: Float?) {
        let normalized = ManualExposureController.clampedDevicePoint(mapping.deviceNormalized)
        controlState.focusMode = .auto
        controlState.focusLensPosition = nil
        controlState.focusDistanceMeters = nil
        let liveDepthActive = liveDepth.mode != .off
        let liveDepthMeters: Double?
        if liveDepthActive {
            let sampled = sampledLiveDepthMeters.map(Double.init)
                ?? liveDepth.sampleDepthMeters(atNormalizedSensorPoint: mapping.depthNormalizedPoint).map(Double.init)
            liveDepthFocusPlaneMeters = sampled ?? Self.estimatedFocusDistance(normalizedY: Double(normalized.y))
            liveDepthMeters = sampled
        } else {
            liveDepthFocusPlaneMeters = Self.estimatedFocusDistance(normalizedY: Double(normalized.y))
            liveDepthMeters = nil
        }
        if activePanel == .manualFocus {
            activePanel = nil
        }
        presentFocusReticle(
            normalizedDevicePoint: normalized,
            viewPoint: viewPoint,
            distanceMeters: liveDepthActive
                ? (liveDepthMeters ?? liveDepthFocusPlaneMeters)
                : nil
        )
        let viewText = String(format: "%.3f,%.3f", mapping.viewNormalized.x, mapping.viewNormalized.y)
        let deviceText = String(format: "%.3f,%.3f", normalized.x, normalized.y)
        let depthText = liveDepthMeters.map { String(format: "%.2f", $0) } ?? "none"
        guard isCameraAvailable else {
            AppSessionLogger.shared.log(
                .camera,
                "camera:tap-focus view=(\(viewText)) device=(\(deviceText)) afSupported=false liveDepthM=\(depthText)",
                flushImmediately: true
            )
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let outcome = try await camera.focusAndExpose(at: normalized)
                telemetry = outcome.telemetry
                cameraError = nil
                AppSessionLogger.shared.log(
                    .camera,
                    "camera:tap-focus view=(\(viewText)) device=(\(deviceText)) afSupported=\(outcome.afSupported) liveDepthM=\(depthText)",
                    flushImmediately: true
                )
            } catch {
                handle(error)
                AppSessionLogger.shared.log(
                    .camera,
                    level: .error,
                    "camera:tap-focus view=(\(viewText)) device=(\(deviceText)) afSupported=false liveDepthM=\(depthText) error=\(error.localizedDescription)",
                    flushImmediately: true
                )
            }
        }
    }

    func capture() {
        guard !isCapturing else { return }
        activePanel = nil
        captureError = nil
        photoSaveNotice = nil
        photoSaveNoticeTask?.cancel()
        guard isCameraAvailable else {
            #if targetEnvironment(simulator)
            if let cameraError, cameraError != .cameraUnavailable {
                captureError = cameraError.errorDescription ?? "The camera is unavailable."
            } else {
                captureError = "Simulator · no physical camera to capture from."
            }
            #else
            // Physical iPhones NEVER claim to be a Simulator: surface the exact real failure
            // (permission, stopped session, missing active device, or AVFoundation message).
            captureError = realDeviceCameraFailureMessage()
            #endif
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "capture:rejected camera unavailable — \(captureError ?? "unknown")",
                flushImmediately: true
            )
            return
        }
        installCaptureQueueHandlerIfNeeded()
        isCapturing = true
        shutterGeneration += 1
        let shutterGen = shutterGeneration
        let tapTime = ContinuousClock.now
        let proOpticsSnapshot = proOpticsSettings
        let flashSnapshot = flashMode
        let mode = captureMode
        let activeCameraMode = cameraMode
        let resolution = effectiveCaptureResolution
        // A newer shutter press supersedes the previous capture's quick preview until its own
        // upright pre-framed preview has been decoded below.
        lastQuickPreviewJPEGData = nil
        lastQuickPreviewSequence = nil
        // Snapshot the canonical framing ONCE for this shot: the render request and the persisted
        // Darkroom session share these exact values on every capture mode.
        let framing = currentCaptureFraming()
        let lensSnapshot = selectedLens
        let stockSnapshot = selectedFilmStockProfile
        let legacyStockSnapshot = selectedFilmStock
        let apertureSnapshot = controlState.aperture
        let manualFocalSnapshot = controlState.isFocalLengthManual
        let manualFocusSnapshot = controlState.focusMode == .manual ? controlState.focusDistanceMeters : nil
        let overridesSnapshot = filmTimingOverrides()
        let sidecarSnapshot = makeFilmEditSidecar()
        let pipelineModeSnapshot = pipelineMode
        latestCaptureSequence += 1
        let captureSequence = latestCaptureSequence
        ActionBreadcrumb.write("capture:prepare")
        // Active engine label for the log: mirrors the actual capture routing (Normal direct
        // Apple → Neutral, Process Zero, or the resolved Film engine with Lens/Film bypass).
        let activePipelineLabel: String
        switch mode {
        case .nativeFilm:
            activePipelineLabel = MasterRenderCoordinator.resolvedPipelineTag(
                mode: pipelineModeSnapshot,
                applyOptical: lensSnapshot != nil,
                applyFilm: stockSnapshot != nil,
                filmEngineVersion: FilmEngineVersion.current
            )
        case .appleMaxProcessed, .appleProRAW:
            activePipelineLabel = "Neutral"
        case .processZero:
            activePipelineLabel = CaptureProcessingMode.processZero.pipelineTag
        }
        AppSessionLogger.shared.log(
            .capture,
            "capture:begin mode=\(mode.rawValue) name=\(mode.displayName) resolution=\(resolution.label) requested=\(selectedResolution.label) effective=\(effectiveCaptureResolutionLabel) lens=\(activePhysicalLensSummary) framing=\(framing.targetFocalLengthMm)mm/\(framing.physicalBaseFocalMm)mm zoom=\(framing.cropZoomFactor) aspect=\(framing.aspectRatio.rawValue) pipeline=\(activePipelineLabel)",
            flushImmediately: true
        )
        Task { [weak self] in
            guard let self else { return }
            defer {
                // Stage 9C safety net: any error path still unlocks THIS shutter attempt, never
                // a newer capture that started after the early unlock.
                if shutterGeneration == shutterGen {
                    isCapturing = false
                    ActionBreadcrumb.finish()
                }
            }
            do {
                ActionBreadcrumb.write("capture:photo")
                let payload = try await camera.capturePhoto(
                    state: controlState,
                    mode: mode,
                    resolution: resolution,
                    flashMode: flashSnapshot
                )
                cameraError = nil
                AppSessionLogger.shared.log(
                    .capture,
                    "capture:photo-ok frame=\(payload.pixelWidth)x\(payload.pixelHeight) raw=\(payload.rawDNGData?.count ?? 0)B heif=\(payload.heifData?.count ?? 0)B depth=\(payload.depthMapData?.count ?? 0)B",
                    flushImmediately: true
                )
                // Stage 9C single-source-of-truth framing: the exact FramingGeometry shared by
                // the live viewfinder and the capture/export crop, logged for parity checks.
                let geometry = framingGeometry(payload: payload, framing: framing)
                Self.logCaptureFraming(
                    geometry: geometry,
                    liveAspect: camera.frameBroker.latestFrameLandscapeAspectRatio ?? geometry.sensorLandscapeAspectRatio
                )
                // Fast upright pre-framed preview thumbnail for the gallery button and Darkroom.
                let previewSource = payload.heifData ?? payload.rawDNGData
                var quickPreview: Data?
                if let previewSource {
                    if let framed = await ThumbnailDecoder.shared.makeFramedPreviewJPEGData(
                        from: previewSource,
                        framing: geometry,
                        maxPixelSize: 640
                    ) {
                        quickPreview = framed
                    } else {
                        quickPreview = await ThumbnailDecoder.shared.makeThumbnailJPEGData(
                            from: previewSource,
                            maxPixelSize: 320
                        )
                    }
                }
                if captureSequence == latestCaptureSequence {
                    lastCapture = CaptureSummary(payload: payload)
                    if let quickPreview {
                        lastThumbnailData = quickPreview
                        lastQuickPreviewJPEGData = quickPreview
                        lastQuickPreviewSequence = captureSequence
                    }
                }
                let context = CaptureJobContext(
                    sequence: captureSequence,
                    mode: mode,
                    cameraMode: activeCameraMode,
                    pipelineMode: pipelineModeSnapshot,
                    framing: framing,
                    lens: lensSnapshot,
                    stock: stockSnapshot,
                    legacyStock: legacyStockSnapshot,
                    aperture: apertureSnapshot,
                    isFocalLengthManual: manualFocalSnapshot,
                    manualFocusDistanceMeters: manualFocusSnapshot,
                    filmOverrides: overridesSnapshot,
                    filmEditSidecar: sidecarSnapshot,
                    quickPreviewJPEGData: quickPreview,
                    proOptics: proOpticsSnapshot
                )
                // Stage 9C: unlock the shutter immediately (< 250 ms after capture:photo-ok)
                // before spilling the payload to disk and enqueueing the background render.
                let unlockMs = Int(Self.milliseconds(from: tapTime, to: ContinuousClock.now).rounded())
                if shutterGeneration == shutterGen {
                    isCapturing = false
                    ActionBreadcrumb.write("capture:enqueue")
                }
                _ = try await captureJobQueue.enqueue(
                    payload: payload,
                    mode: mode,
                    framing: geometry,
                    unlockMs: unlockMs
                ) { [weak self] handle, progress in
                    do {
                        // Read the spilled RAW/HEIF/depth buffers off the MainActor (this closure
                        // runs on the CaptureJobQueue actor's executor) before hopping to render.
                        let payload = try handle.loadPayload()
                        guard let self else { return }
                        await self.processCaptureJob(payload: payload, context: context, progress: progress)
                    } catch {
                        await self?.handleCaptureJobFailure(error, context: context)
                        throw error
                    }
                }
                if shutterGeneration == shutterGen {
                    ActionBreadcrumb.write("capture:done")
                }
                await refreshTelemetry()
            } catch {
                failedCaptureSequences.insert(captureSequence)
                let message = (error as? CameraError)?.errorDescription ?? error.localizedDescription
                captureError = message
                AppSessionLogger.shared.log(
                    .capture,
                    level: .error,
                    "capture:failed mode=\(mode.rawValue) resolution=\(resolution.label) \(message)",
                    flushImmediately: true
                )
            }
        }
    }

    /// Logs the single-source-of-truth framing geometry used for this capture (viewfinder and
    /// export crop are the same normalized rect; `videoAspect` / `sensorAspect` confirm the live
    /// 4:3 video format and photo format share one field of view).
    private nonisolated static func logCaptureFraming(geometry: FramingGeometry, liveAspect: Double) {
        func rectText(_ rect: CGRect) -> String {
            String(format: "%.4f,%.4f,%.4f,%.4f", rect.origin.x, rect.origin.y, rect.size.width, rect.size.height)
        }
        AppSessionLogger.shared.log(
            .camera,
            "framing:capture viewfinderRect=\(rectText(geometry.viewfinderRect)) cropRect=\(rectText(geometry.normalizedCropRect)) orientation=\(geometry.deviceOrientation.rawValue) dims=\(geometry.outputWidth)x\(geometry.outputHeight) sensor=\(geometry.sensorSize.width)x\(geometry.sensorSize.height) zoom=\(String(format: "%.4f", geometry.lensCropZoom)) aspect=\(String(format: "%.4f", geometry.aspectRatio)) photoAspect=\(String(format: "%.4f", geometry.sensorLandscapeAspectRatio)) videoAspect=\(String(format: "%.4f", liveAspect))",
            flushImmediately: true
        )
    }

    /// Runs one spilled capture job strictly serially on `CaptureJobQueue` (max concurrency 1):
    /// reloads the payload from disk, dispatches through the active mode renderer and updates
    /// queue progress (0...1). The queue deletes the temp directory afterwards.
    private func processCaptureJob(
        payload: CapturedFramePayload,
        context: CaptureJobContext,
        progress: @escaping CaptureJobQueue.ProgressHandler
    ) async {
        ActionBreadcrumb.write(
            context.mode == .nativeFilm ? "capture:render-nativefilm" : "capture:render-\(context.mode.rawValue)"
        )
        // Pause live neural-depth inference while the capture render owns the GPU/ANE (Depth Pro 2
        // export depth + Optical23 + Spectral V3/V4); resumed on `queue:done remaining=0`. The last
        // depth texture stays displayed so the viewfinder never flickers.
        liveDepth.pauseForCaptureRender()
        await progress(0.04)
        switch context.mode {
        case .processZero:
            await captureProcessZero(payload: payload, context: context, progress: progress)
        case .nativeFilm:
            if context.pipelineMode == .filmOnly {
                await renderAndSaveFilmV2(payload: payload, context: context, progress: progress)
            } else {
                await renderAndSaveMaster(payload: payload, context: context, progress: progress)
            }
        case .appleProRAW, .appleMaxProcessed:
            await saveDirectAppleCapture(payload: payload, context: context, progress: progress)
        }
        await progress(1.0)
        ActionBreadcrumb.write("capture:done")
    }

    private func handleCaptureJobFailure(_ error: Error, context: CaptureJobContext) {
        failedCaptureSequences.insert(context.sequence)
        captureError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        AppSessionLogger.shared.log(
            .capture,
            level: .error,
            "capture:job-failed mode=\(context.mode.rawValue) \(error.localizedDescription)",
            flushImmediately: true
        )
    }

    /// Publishes a completed job's summary/thumbnail only when it still belongs to the newest
    /// shutter press, so a slower older job can never overwrite a newer capture's quick preview.
    private func publishCaptureCompletion(
        context: CaptureJobContext,
        summary: CaptureSummary,
        thumbnailData: Data?
    ) {
        guard context.sequence == latestCaptureSequence else { return }
        lastCapture = summary
        if let thumbnailData {
            lastThumbnailData = thumbnailData
        }
    }

    /// Exact, actionable capture failure for physical iPhones. NEVER mentions a Simulator:
    /// reports permission denial, a stopped capture session, a nil active physical device, or
    /// the real AVFoundation / configuration message, paired with the HUD's Retry Camera button.
    func realDeviceCameraFailureMessage() -> String {
        guard let cameraError else {
            return "Camera session not running · tap Retry Camera to restart the capture session."
        }
        switch cameraError {
        case .permissionDenied:
            return "Camera permission denied · enable Camera in Settings, then tap Retry Camera."
        case .cameraUnavailable:
            return activePhysicalLens == nil
                ? "No active camera device · tap Retry Camera to reconnect the back camera."
                : "Camera session not running · tap Retry Camera to restart the capture session."
        case let .configurationFailed(reason):
            return "Camera session not running · \(reason) Tap Retry Camera."
        case let .captureFailed(reason):
            return "Photo capture failed · \(reason)"
        case let .unsupportedManualControl(control):
            return "This camera does not support manual \(control)."
        }
    }

    /// Process Zero (Halide-style pure linear RAW): untouched 12-bit Bayer DNG + linear developed
    /// Process Zero HEIF are saved paired to Photos and persisted to the Darkroom session store.
    private func captureProcessZero(
        payload: CapturedFramePayload,
        context: CaptureJobContext,
        progress: @escaping CaptureJobQueue.ProgressHandler
    ) async {
        guard let pipeline = ProcessZeroPipeline.shared else {
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "capture:process-zero unavailable — Metal engine missing; saving RAW capture",
                flushImmediately: true
            )
            publishCaptureCompletion(
                context: context,
                summary: CaptureSummary(payload: payload, directMode: .processZero),
                thumbnailData: context.quickPreviewJPEGData
            )
            await persistCaptureSession(payload: payload, depthMap: nil, context: context)
            showPhotoSaveNotice("Process Zero Metal engine unavailable · saving RAW capture.")
            await progress(0.70)
            await saveCaptureToPhotos(
                encodedData: payload.heifData,
                rawDNGData: payload.rawDNGData,
                rawIsPrimary: payload.heifData == nil,
                missingDataNotice: "Process Zero capture contained no image data.",
                payload: payload,
                context: context
            )
            return
        }
        let render: ProcessZeroRenderOutput
        do {
            await progress(0.10)
            render = try await pipeline.render(payload: payload)
        } catch {
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "capture:process-zero render failed — \(error.localizedDescription); RAW capture saved",
                flushImmediately: true
            )
            publishCaptureCompletion(
                context: context,
                summary: CaptureSummary(payload: payload, directMode: .processZero),
                thumbnailData: context.quickPreviewJPEGData
            )
            await persistCaptureSession(payload: payload, depthMap: nil, context: context)
            showPhotoSaveNotice("Process Zero render failed · RAW capture saved.")
            await progress(0.70)
            await saveCaptureToPhotos(
                encodedData: payload.heifData,
                rawDNGData: payload.rawDNGData,
                rawIsPrimary: payload.heifData == nil,
                missingDataNotice: "Process Zero capture contained no image data.",
                payload: payload,
                context: context
            )
            return
        }
        await progress(0.72)
        publishCaptureCompletion(
            context: context,
            summary: CaptureSummary(payload: payload, processZero: render),
            thumbnailData: render.encodedData ?? context.quickPreviewJPEGData
        )
        await persistCaptureSession(payload: payload, depthMap: nil, context: context)
        await progress(0.86)
        await saveCaptureToPhotos(
            encodedData: render.encodedData ?? payload.heifData,
            rawDNGData: payload.rawDNGData,
            rawIsPrimary: render.encodedData == nil && payload.heifData == nil,
            missingDataNotice: "Process Zero rendered, but export encoding failed.",
            payload: payload,
            context: context
        )
    }

    /// Apple ProRAW Max / Apple Max Processed: saves Apple's own untouched DNG (up to 48MP) or
    /// processed 10-bit HEIF/JPEG directly to Photos and persists the session for the Darkroom.
    private func saveDirectAppleCapture(
        payload: CapturedFramePayload,
        context: CaptureJobContext,
        progress: @escaping CaptureJobQueue.ProgressHandler
    ) async {
        let mode = context.mode
        switch mode {
        case .appleProRAW:
            publishCaptureCompletion(
                context: context,
                summary: CaptureSummary(payload: payload, directMode: mode),
                thumbnailData: context.quickPreviewJPEGData
            )
            await progress(0.35)
            await persistCaptureSession(payload: payload, depthMap: nil, context: context)
            await progress(0.65)
            let hasRAW = payload.rawDNGData?.isEmpty == false
            await saveCaptureToPhotos(
                encodedData: payload.heifData,
                rawDNGData: payload.rawDNGData,
                rawIsPrimary: hasRAW,
                missingDataNotice: "ProRAW capture contained no image data.",
                payload: payload,
                context: context
            )
        case .appleMaxProcessed:
            publishCaptureCompletion(
                context: context,
                summary: CaptureSummary(payload: payload, directMode: mode),
                thumbnailData: context.quickPreviewJPEGData
            )
            await progress(0.35)
            await persistCaptureSession(payload: payload, depthMap: nil, context: context)
            await progress(0.65)
            await saveCaptureToPhotos(
                encodedData: payload.heifData,
                rawDNGData: nil,
                rawIsPrimary: false,
                missingDataNotice: "Apple capture returned no processed image data.",
                payload: payload,
                context: context
            )
        case .processZero, .nativeFilm:
            break
        }
    }

    /// Saves encoded render bytes (and optional untouched RAW DNG) through PhotoKit and maps
    /// `PhotoKitSaveError` onto the published notice. When the vault session for this capture is
    /// known, attaches a compact `CineGlassAdjustmentPayload` as `PHAdjustmentData` via
    /// `PHContentEditingOutput` so Apple Photos keeps the original ("Revert to Original") and the
    /// asset is re-editable by CineGlass later.
    private func saveCaptureToPhotos(
        encodedData: Data?,
        rawDNGData: Data?,
        rawIsPrimary: Bool,
        missingDataNotice: String,
        payload: CapturedFramePayload? = nil,
        context: CaptureJobContext? = nil
    ) async {
        let hasEncoded = encodedData?.isEmpty == false
        let hasRaw = rawDNGData?.isEmpty == false
        guard hasEncoded || hasRaw else {
            showPhotoSaveNotice(missingDataNotice)
            return
        }
        var adjustment: CineGlassAdjustmentPayload?
        if let context, let payload, let sessionID = completedCaptureSessions[context.sequence],
           Self.shouldAttachAdjustmentPayload(
               cameraMode: context.cameraMode,
               lensID: context.lens?.id,
               filmStockID: context.stock?.id,
               cropZoomFactor: context.framing.cropZoomFactor,
               aspectRatio: context.framing.aspectRatio
           ) {
            adjustment = await makeCaptureAdjustmentPayload(sessionID: sessionID, payload: payload, context: context)
        }
        let originalBase = payload?.heifData ?? payload?.rawDNGData
        do {
            let savedAssetID: String?
            if let adjustment, hasEncoded {
                savedAssetID = try await photoSaver.saveWithAdjustment(
                    encodedData: encodedData,
                    originalBaseData: originalBase,
                    rawDNGData: hasRaw ? rawDNGData : nil,
                    rawIsPrimary: rawIsPrimary && hasRaw,
                    adjustment: adjustment
                )
            } else {
                savedAssetID = try await photoSaver.save(
                    encodedData: hasEncoded ? encodedData : nil,
                    rawDNGData: hasRaw ? rawDNGData : nil,
                    rawIsPrimary: rawIsPrimary && hasRaw
                )
            }
            // Persist the real Photos asset id (never "unknown") so the Darkroom edits this exact
            // asset in place instead of creating a duplicate tile.
            if let savedAssetID {
                await recordPhotosAssetLink(
                    assetIdentifier: savedAssetID,
                    sequence: context?.sequence
                )
            }
        } catch let error as PhotoKitSaveError {
            switch error {
            case .permissionDenied:
                showPhotoSaveNotice("Photos permission denied — enable Photos access in Settings · render kept in CineGlass.")
            case .encodingFailed:
                showPhotoSaveNotice("Couldn't encode the render · kept in CineGlass.")
            case .saveFailed(let reason):
                showPhotoSaveNotice("Couldn't save to Photos · \(reason)")
            }
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "capture:photo-save-failed \(error.errorDescription ?? "PhotoKitSaveError")",
                flushImmediately: true
            )
        } catch {
            showPhotoSaveNotice("Couldn't save to Photos · \(error.localizedDescription)")
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "capture:photo-save-failed \(error.localizedDescription)",
                flushImmediately: true
            )
        }
    }

    /// Records the Photos asset identifier returned by PhotoKit for a capture: keeps the in-memory
    /// sequence lookup (for an immediate Darkroom launch) and persists it on the vault session
    /// record so a later thumbnail/Darkroom export re-edits the same Photos asset in place.
    private func recordPhotosAssetLink(assetIdentifier: String, sequence: Int?) async {
        let trimmed = assetIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.lowercased() != "unknown" else { return }
        // A sequence-tagged save may only write the session created for THAT sequence; never fall
        // back to `lastCaptureSessionId` (a persistence failure would overwrite the previous
        // session's linked Photos asset with this new capture's id).
        let sessionID: UUID?
        if let sequence {
            sessionID = completedCaptureSessions[sequence]
        } else {
            sessionID = lastCaptureSessionId
        }
        if let sessionID {
            _ = try? await sessionStore.setPhotosAssetIdentifier(id: sessionID, assetIdentifier: trimmed)
        }
    }

    /// `true` when a capture needs the non-destructive `PHAdjustmentData` edit round-trip.
    ///
    /// Normal mode with `Lens: None` + `Film: None` and native `1.0×` uncropped framing has no
    /// CineGlass edit to bake — it saves as a standard unadjusted base asset (`adjusted=false`),
    /// avoiding the `PHContentEditingOutput` round-trip entirely (device `PHPhotosErrorDomain`
    /// 3302 when the edit resource is rejected). Any lens/film/crop edit keeps the vault payload.
    nonisolated static func shouldAttachAdjustmentPayload(
        cameraMode: CameraMode,
        lensID: String?,
        filmStockID: String?,
        cropZoomFactor: Double,
        aspectRatio: AspectRatioOption
    ) -> Bool {
        let neutralNormal = cameraMode == .normal
            && CameraNoneSelection.isNone(lensID)
            && CameraNoneSelection.isNone(filmStockID)
            && cropZoomFactor.isFinite && cropZoomFactor <= 1.0 + 1e-6
            && aspectRatio == .native
        return !neutralNormal
    }

    /// Builds the compact `PHAdjustmentData` vault payload for a captured job (references the
    /// vault RAW/depth sidecars by `sessionID`, never embeds binaries).
    private func makeCaptureAdjustmentPayload(
        sessionID: UUID,
        payload: CapturedFramePayload,
        context: CaptureJobContext
    ) async -> CineGlassAdjustmentPayload {
        let framing = context.framing
        let geometry = framingGeometry(payload: payload, framing: framing)
        let stock = context.stock
        let sidecars = await sessionStore.sidecarAvailability(for: sessionID)
        return CineGlassAdjustmentPayload(
            sessionID: sessionID.uuidString,
            captureMode: context.mode,
            lensID: context.lens?.id ?? CameraNoneSelection.id,
            aperture: context.aperture,
            filmStockID: stock?.id ?? CameraNoneSelection.id,
            printEmulation: stock?.printStock.name,
            pipelineMode: context.pipelineMode,
            filmLab: FilmLabSettings(context.filmOverrides),
            framing: geometry,
            focusPoint: nil,
            focusDistanceMeters: context.manualFocusDistanceMeters,
            aspectRatio: framing.aspectRatio,
            captureOrientation: framing.orientation,
            targetFocalLengthMm: framing.targetFocalLengthMm,
            physicalCameraBaseFocalMm: framing.physicalBaseFocalMm,
            cropZoomFactor: framing.cropZoomFactor,
            sidecars: sidecars,
            capturedAt: payload.metadata.timestamp,
            hairMatteEnabled: context.lens != nil && context.proOptics.hairMatteDefaultEnabled,
            mistDensity: 0.0,
            mistStartMeters: 2.0,
            mistWarmth: 0.0,
            tiltStrength: 0.0,
            tiltAxisDegrees: 0.0,
            hdrGainMapEnabled: context.proOptics.hdrGainMapEnabled
        )
    }

    /// Quick Film Lab look + viewfinder overrides composed into one `LabTimingOverrides`:
    /// locked manual WB feeds the scene illuminant into CAT16; locked manual shutter/ISO is already
    /// baked into the RAW, so the virtual negative exposure is held at 0 EV unless the user set an
    /// explicit Film Lab negative exposure offset.
    private func filmTimingOverrides() -> LabTimingOverrides {
        var overrides = filmLab.toOverrides()
        if controlState.whiteBalanceMode == .manual {
            overrides.sceneIlluminantKelvinOverride = Float(controlState.whiteBalanceKelvin)
        }
        if controlState.isExposureManual, filmLab.negativeExposureEV == nil {
            overrides.negativeExposureEV = 0
        }
        return overrides
    }

    /// Runs the Stage 6 master radiometric pipeline (Film Steps 1–5 → Optical
    /// Stages 1–23 → Film Steps 6–15) off-MainActor via `MasterRenderCoordinator`,
    /// publishes the rendered preview and summary, then saves the encoded
    /// HEIC/JPEG + custom EXIF (`"pipeline": "Optical23+FilmV2"`) through PhotoKit.
    /// Falls back to the Stage 4 Film-only path when the master pipeline is unavailable.
    private func renderAndSaveMaster(
        payload: CapturedFramePayload,
        context: CaptureJobContext,
        progress jobProgress: @escaping CaptureJobQueue.ProgressHandler
    ) async {
        let framing = context.framing
        // Lens: None / Film: None bypass — the request carries explicit `applyOptical` /
        // `applyFilm` flags and placeholder profiles so the coordinator can route a clean
        // neutral export without running Optical23 depth/bokeh or Film V2 emulsion stages.
        let applyOptical = context.lens != nil
        let applyFilm = context.stock != nil
        guard
            let coordinator = MasterRenderCoordinator.shared,
            let lens = context.lens ?? lensCatalog.first ?? lenses.first,
            let stock = context.stock ?? filmCatalog.first ?? filmStocks.first
        else {
            AppSessionLogger.shared.log(
                .capture,
                level: .warning,
                "capture:render-fallback master coordinator/stock/lens unavailable — using Film V2 path",
                flushImmediately: true
            )
            await renderAndSaveFilmV2(payload: payload, context: context, progress: jobProgress)
            return
        }
        let tracker = CaptureStageTracker()
        let breadcrumb: @Sendable (String) -> Void = { stage in tracker.mark(stage) }
        // `OpticalPipeline` emits Stage 6 only after the guided depth pass finishes, so the
        // first Stage 6 progress event is the exact moment the 23-stage optical graph begins.
        let progress: @Sendable (OpticalStageProgress) -> Void = { event in
            if event.stage == 6 { tracker.mark("optical") }
            let mapped = 0.10 + 0.65 * (Double(min(max(event.stage, 1), 23)) / 23.0)
            Task { await jobProgress(mapped) }
        }
        let request = RenderRequest(
            mode: context.pipelineMode,
            stock: stock,
            lens: lens,
            aperture: context.aperture,
            manualFocalLengthMM: context.isFocalLengthManual ? framing.targetFocalLengthMm : nil,
            manualFocusDistanceMeters: context.manualFocusDistanceMeters,
            focusTapX: nil,
            focusTapY: nil,
            overrides: context.filmOverrides,
            qualityTier: .fullCinemaExport,
            applyGlare: true,
            applyDistortion: true,
            cropZoomFactor: framing.cropZoomFactor,
            aspectRatioOption: framing.aspectRatio,
            lensNativeGuide: framing.lensNativeGuide,
            captureOrientation: framing.orientation,
            focusPointNormalized: nil,
            fullFrameFocalLength35mm: framing.physicalBaseFocalMm,
            applyOptical: applyOptical,
            applyFilm: applyFilm,
            filmEngineVersion: FilmEngineVersion.current,
            hairMatteEnabled: applyOptical && context.proOptics.hairMatteDefaultEnabled,
            mistDensity: 0.0,
            mistStartMeters: 2.0,
            mistWarmth: 0.0,
            tiltStrength: 0.0,
            tiltAxisDegrees: 0.0,
            hdrGainMapEnabled: context.proOptics.hdrGainMapEnabled,
            hdrHeadroomStops: context.proOptics.hdrHeadroomStops
        )
        // Scope the full-resolution render result inside this block so its 48 MP Metal textures
        // (rgba32 linear + rgba16 display ≈ 765 MB) are released before the session persist and
        // PhotoKit save instead of lingering across the rest of the job.
        var encodedData: Data?
        var depthMap: MetricDepthMap?
        var renderedPreview: Data?
        do {
            let result = try await coordinator.render(
                payload: payload,
                request: request,
                progress: progress,
                breadcrumb: breadcrumb
            )
            await jobProgress(0.80)
            // Depth is now baked into the result: drop CoreML's resident model before PhotoKit
            // encoding / session persistence so peak RAM stays under the jetsam budget.
            let estimator = DepthPro2CoreMLEstimator.shared
            await estimator.unloadModel()
            depthRuntime = await estimator.runtimeSnapshot()
            publishCaptureCompletion(
                context: context,
                summary: CaptureSummary(payload: payload, filmStock: context.stock, master: result),
                thumbnailData: result.encodedData ?? context.quickPreviewJPEGData
            )
            tracker.mark("save")
            // Persist the GRADED render as the session preview (not the ungraded `.speed` companion
            // quick preview) so reopening the Darkroom opens on the exact film look.
            renderedPreview = Self.previewJPEGData(from: result.cgImage)
            encodedData = result.encodedData
            depthMap = result.depthMap
        } catch {
            // Never swallow a Metal / depth / film failure: surface it in the viewfinder banner
            // and still fall back to Film V2 so the capture produces an image.
            captureError = "Optical render failed · \(error.localizedDescription)"
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "capture:render-failed master pipeline mode=\(context.pipelineMode.pipelineTag) — \(error.localizedDescription); falling back to Film V2",
                flushImmediately: true
            )
            await renderAndSaveFilmV2(payload: payload, context: context, progress: jobProgress, stage: tracker)
            return
        }
        await persistCaptureSession(
            payload: payload,
            depthMap: depthMap,
            context: context,
            renderedPreviewJPEGData: renderedPreview
        )
        await jobProgress(0.90)
        await saveCaptureToPhotos(
            encodedData: encodedData,
            rawDNGData: payload.rawDNGData,
            rawIsPrimary: false,
            missingDataNotice: "Optical + film render finished, but export encoding failed.",
            payload: payload,
            context: context
        )
    }

    /// Legacy Stage 9B sidecar builder (kept only for backward-compatible `session.json`
    /// provenance; Darkroom export never reads it and always renders through `MasterRenderCoordinator`).
    private func makeFilmEditSidecar() -> FilmEditSidecar {
        let exposure = Float(filmLab.negativeExposureEV ?? 0.0)
        let temperature: Float = controlState.whiteBalanceMode == .manual
            ? Float(min(max((controlState.whiteBalanceKelvin - 5500.0) / 3000.0, -1.0), 1.0))
            : 0.0
        let tint: Float = controlState.whiteBalanceMode == .manual
            ? Float(min(max(controlState.whiteBalanceTint / 150.0, -1.0), 1.0))
            : 0.0
        let contrast = Float(filmLab.printContrast ?? 1.0)
        let halation = Float(min(max(0.35 * filmLab.halationScale, 0.0), 1.5))
        let grain = filmLab.grainEnabled ? Float(min(max(0.035 * filmLab.grainScale, 0.0), 0.2)) : 0.0
        return FilmEditSidecar.from(
            exposureEV: exposure,
            temperatureShift: temperature,
            tintShift: tint,
            logContrast: contrast,
            halationStrength: halation,
            grainAmplitude: grain
        )
    }

    /// Downscales a rendered `CGImage` into a compact sRGB JPEG for the Darkroom session preview
    /// (`preview.jpg`) — the graded film look that opens the editor.
    nonisolated static func previewJPEGData(
        from image: CGImage,
        maxPixelSize: CGFloat = 2048,
        quality: CGFloat = 0.82
    ) -> Data? {
        let sourceWidth = max(image.width, 1)
        let sourceHeight = max(image.height, 1)
        let longEdge = CGFloat(max(sourceWidth, sourceHeight))
        let scale = longEdge > maxPixelSize ? maxPixelSize / longEdge : 1.0
        let targetWidth = max(Int((CGFloat(sourceWidth) * scale).rounded()), 1)
        let targetHeight = max(Int((CGFloat(sourceHeight) * scale).rounded()), 1)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 255, count: targetWidth * targetHeight * 4)
        let info = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        let drew: Bool = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: targetWidth,
                      height: targetHeight,
                      bitsPerComponent: 8,
                      bytesPerRow: targetWidth * 4,
                      space: space,
                      bitmapInfo: info.rawValue
                  ) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: targetWidth, height: targetHeight))
            return true
        }
        guard drew,
              let provider = CGDataProvider(data: Data(bytes) as CFData),
              let scaled = CGImage(
                  width: targetWidth,
                  height: targetHeight,
                  bitsPerComponent: 8,
                  bitsPerPixel: 32,
                  bytesPerRow: targetWidth * 4,
                  space: space,
                  bitmapInfo: info,
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: true,
                  intent: .defaultIntent
              ) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else { return nil }
        CGImageDestinationAddImage(
            destination,
            scaled,
            [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }

    /// Persists the capture into the non-destructive Darkroom session store (RAW DNG / companion
    /// HEIF, cached `MetricDepthMap`, rendered preview, and active lens / film parameters) so the
    /// viewfinder's bottom-left thumbnail opens the unified Gallery where the photo appears with
    /// the integrated Photo Mode editor controls.
    ///
    /// If the first attempt fails (e.g. an over-sized / malformed preview payload), retries once
    /// with only the RAW / companion source bytes so every capture is still listed.
    private func persistCaptureSession(
        payload: CapturedFramePayload,
        depthMap: MetricDepthMap?,
        context: CaptureJobContext,
        renderedPreviewJPEGData: Data? = nil
    ) async {
        defer {
            lastCompletedCaptureSequence = max(lastCompletedCaptureSequence, context.sequence)
        }
        let framing = context.framing
        let lensID = context.lens?.id ?? CameraNoneSelection.id
        let stockID = context.stock?.id ?? CameraNoneSelection.id
        let overrides = context.filmOverrides
        let previewData = renderedPreviewJPEGData ?? context.quickPreviewJPEGData
        let focusMeters = context.manualFocusDistanceMeters
        let depthTelemetry: DepthSessionTelemetry?
        if let depthMap {
            let snapshot = await DepthPro2CoreMLEstimator.shared.runtimeSnapshot()
            depthTelemetry = snapshot.recordedTelemetry(source: depthMap.source)
        } else {
            depthTelemetry = nil
        }
        do {
            let record = try await sessionStore.saveCaptureSession(
                payload: payload,
                depthMap: depthMap,
                previewJPEGData: previewData,
                lensId: lensID,
                aperture: context.aperture,
                focusPoint: nil,
                focusDistanceMeters: focusMeters,
                filmStockId: stockID,
                labTimingOverrides: overrides,
                pipelineMode: context.pipelineMode,
                filmEditSidecar: context.filmEditSidecar,
                depthTelemetry: depthTelemetry,
                targetFocalLengthMm: framing.targetFocalLengthMm,
                physicalCameraBaseFocalMm: framing.physicalBaseFocalMm,
                cropZoomFactor: framing.cropZoomFactor,
                aspectRatio: framing.aspectRatio,
                captureOrientation: framing.orientation,
                captureMode: context.mode,
                cameraMode: context.cameraMode,
                hairMatteEnabled: lensID != CameraNoneSelection.id && context.proOptics.hairMatteDefaultEnabled,
                mistDensity: 0.0,
                mistStartMeters: 2.0,
                mistWarmth: 0.0,
                tiltStrength: 0.0,
                tiltAxisDegrees: 0.0,
                hdrGainMapEnabled: context.proOptics.hdrGainMapEnabled
            )
            recordCompletedCaptureSession(sequence: context.sequence, sessionId: record.id)
        } catch {
            do {
                let record = try await sessionStore.saveCaptureSession(
                    payload: payload,
                    depthMap: nil,
                    previewJPEGData: nil,
                    lensId: lensID,
                    aperture: context.aperture,
                    focusPoint: nil,
                    focusDistanceMeters: focusMeters,
                    filmStockId: stockID,
                    labTimingOverrides: overrides,
                    pipelineMode: context.pipelineMode,
                    filmEditSidecar: context.filmEditSidecar,
                    targetFocalLengthMm: framing.targetFocalLengthMm,
                    physicalCameraBaseFocalMm: framing.physicalBaseFocalMm,
                    cropZoomFactor: framing.cropZoomFactor,
                    aspectRatio: framing.aspectRatio,
                    captureOrientation: framing.orientation,
                    captureMode: context.mode,
                    cameraMode: context.cameraMode,
                    hairMatteEnabled: lensID != CameraNoneSelection.id && context.proOptics.hairMatteDefaultEnabled,
                    mistDensity: 0.0,
                    mistStartMeters: 2.0,
                    mistWarmth: 0.0,
                    tiltStrength: 0.0,
                    tiltAxisDegrees: 0.0,
                    hdrGainMapEnabled: context.proOptics.hdrGainMapEnabled
                )
                recordCompletedCaptureSession(sequence: context.sequence, sessionId: record.id)
            } catch {
                // Session caching is best-effort; the capture is still rendered and saved to Photos.
                failedCaptureSequences.insert(context.sequence)
            }
        }
    }

    /// Runs the 15-step Film V2 Metal pipeline off-MainActor, publishes the rendered preview and
    /// summary, persists the session (always, including render-failure paths), then saves the
    /// rendered HEIC/JPEG + untouched RAW DNG + custom EXIF through PhotoKit. A Film V2 or Photos
    /// failure never drops the captured preview.
    private func renderAndSaveFilmV2(
        payload: CapturedFramePayload,
        context: CaptureJobContext,
        progress: @escaping CaptureJobQueue.ProgressHandler,
        stage existingTracker: CaptureStageTracker? = nil
    ) async {
        let framing = context.framing
        let tracker = existingTracker ?? CaptureStageTracker()
        let breadcrumb: @Sendable (String) -> Void = { stage in tracker.mark(stage) }
        guard let stock = context.stock, let pipeline = FilmPipeline.shared else {
            captureError = "Film V2 Metal engine unavailable · showing RAW preview."
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "capture:film-v2 unavailable (stock=\(context.stock != nil) pipeline=\(FilmPipeline.shared != nil)) — showing RAW preview",
                flushImmediately: true
            )
            publishCaptureCompletion(
                context: context,
                summary: CaptureSummary(payload: payload),
                thumbnailData: context.quickPreviewJPEGData
            )
            await persistCaptureSession(payload: payload, depthMap: nil, context: context)
            showPhotoSaveNotice("Film V2 Metal engine unavailable · showing RAW preview.")
            await progress(0.70)
            await saveCaptureToPhotos(
                encodedData: payload.heifData,
                rawDNGData: payload.rawDNGData,
                rawIsPrimary: false,
                missingDataNotice: "Film V2 engine unavailable and the capture contained no image data.",
                payload: payload,
                context: context
            )
            return
        }
        let overrides = context.filmOverrides
        // Route `.filmOnly` through the master coordinator when available so the exact centered
        // focal + aspect crop persisted with the session is applied identically to Darkroom/export.
        if let coordinator = MasterRenderCoordinator.shared, let lens = context.lens {
            let request = RenderRequest(
                mode: .filmOnly,
                stock: stock,
                lens: lens,
                aperture: context.aperture,
                manualFocalLengthMM: context.isFocalLengthManual ? framing.targetFocalLengthMm : nil,
                manualFocusDistanceMeters: context.manualFocusDistanceMeters,
                focusTapX: nil,
                focusTapY: nil,
                overrides: overrides,
                qualityTier: .fullCinemaExport,
                applyGlare: true,
                applyDistortion: true,
                cropZoomFactor: framing.cropZoomFactor,
                aspectRatioOption: framing.aspectRatio,
                lensNativeGuide: framing.lensNativeGuide,
                captureOrientation: framing.orientation,
                focusPointNormalized: nil,
                fullFrameFocalLength35mm: framing.physicalBaseFocalMm,
                hairMatteEnabled: false,
                mistDensity: 0.0,
                mistStartMeters: 2.0,
                mistWarmth: 0.0,
                tiltStrength: 0.0,
                tiltAxisDegrees: 0.0,
                hdrGainMapEnabled: context.proOptics.hdrGainMapEnabled,
                hdrHeadroomStops: context.proOptics.hdrHeadroomStops
            )
            // Scope the render result so its full-resolution Metal textures are released before
            // session persistence and the PhotoKit save.
            var coordinatorImage = false
            var coordinatorEncodedData: Data?
            do {
                await progress(0.12)
                let result = try await coordinator.render(
                    payload: payload,
                    request: request,
                    breadcrumb: breadcrumb
                )
                if let film = result.filmRender {
                    coordinatorImage = true
                    await progress(0.78)
                    publishCaptureCompletion(
                        context: context,
                        summary: CaptureSummary(payload: payload, filmStock: stock, render: film),
                        thumbnailData: film.encodedData ?? context.quickPreviewJPEGData
                    )
                    coordinatorEncodedData = film.encodedData
                } else {
                    captureError = "Film V2 render returned no image."
                    AppSessionLogger.shared.log(
                        .capture,
                        level: .error,
                        "capture:film-v2 coordinator returned no image",
                        flushImmediately: true
                    )
                }
            } catch {
                captureError = "Film V2 render failed · \(error.localizedDescription)"
                AppSessionLogger.shared.log(
                    .capture,
                    level: .error,
                    "capture:film-v2 coordinator render failed — \(error.localizedDescription)",
                    flushImmediately: true
                )
            }
            if coordinatorImage {
                tracker.mark("save")
                await persistCaptureSession(payload: payload, depthMap: nil, context: context)
                await progress(0.90)
                await saveCaptureToPhotos(
                    encodedData: coordinatorEncodedData,
                    rawDNGData: payload.rawDNGData,
                    rawIsPrimary: false,
                    missingDataNotice: "Film V2 rendered, but export encoding failed.",
                    payload: payload,
                    context: context
                )
                return
            }
        }
        var filmEncodedData: Data?
        do {
            await progress(0.12)
            let render = try await pipeline.render(
                payload: payload,
                stock: stock,
                overrides: overrides,
                onPhase: breadcrumb
            )
            await progress(0.78)
            publishCaptureCompletion(
                context: context,
                summary: CaptureSummary(payload: payload, filmStock: stock, render: render),
                thumbnailData: render.encodedData ?? context.quickPreviewJPEGData
            )
            filmEncodedData = render.encodedData
        } catch {
            captureError = "Film V2 render failed · \(error.localizedDescription)"
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "capture:film-v2 render failed — \(error.localizedDescription)",
                flushImmediately: true
            )
            publishCaptureCompletion(
                context: context,
                summary: CaptureSummary(payload: payload),
                thumbnailData: context.quickPreviewJPEGData
            )
            await persistCaptureSession(payload: payload, depthMap: nil, context: context)
            showPhotoSaveNotice("Film V2 render failed · showing RAW preview.")
            await progress(0.70)
            await saveCaptureToPhotos(
                encodedData: payload.heifData,
                rawDNGData: payload.rawDNGData,
                rawIsPrimary: false,
                missingDataNotice: "Film V2 render failed and the capture contained no image data.",
                payload: payload,
                context: context
            )
            return
        }
        tracker.mark("save")
        await persistCaptureSession(payload: payload, depthMap: nil, context: context)
        await progress(0.90)
        await saveCaptureToPhotos(
            encodedData: filmEncodedData,
            rawDNGData: payload.rawDNGData,
            rawIsPrimary: false,
            missingDataNotice: "Film V2 rendered, but export encoding failed.",
            payload: payload,
            context: context
        )
    }

    private static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let components = start.duration(to: end).components
        let seconds = Double(components.seconds) * 1_000.0
        let attoseconds = Double(components.attoseconds) / 1_000_000_000_000_000.0
        return seconds + attoseconds
    }

    private func showPhotoSaveNotice(_ message: String) {
        photoSaveNotice = message
        photoSaveNoticeTask?.cancel()
        photoSaveNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(3600))
            guard !Task.isCancelled, let self, self.photoSaveNotice == message else { return }
            self.photoSaveNotice = nil
        }
    }

    /// Weighted mechanical snap fired on shutter button press-down.
    func shutterPressFeedback() {
        haptics.play(.shutterPress)
    }

    // MARK: - Telemetry & live histogram

    func refreshTelemetry() async {
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        telemetry = await camera.telemetrySnapshot()
        // Live View Depth Experiment Lab Approach 3: keep the hardware-format gate synced
        // (processed HEIF 12MP only; other formats show the sharp-preview HUD banner).
        syncLiveDepthHardwareContext()
    }

    /// Synchronously pushes the active capture format compatibility to the live-depth
    /// coordinator (called on format/resolution changes and telemetry polls).
    func syncLiveDepthHardwareContext() {
        liveDepth.updateHardwareContext(
            deviceAvailable: CameraActor.hardwareDepthDeviceAvailable(),
            formatCompatible: HardwareDepthCompatibility.isFormatCompatible(
                mode: captureMode,
                resolution: selectedResolution
            )
        )
    }

    // MARK: - Private helpers

    /// Stage 2 placeholder focus-distance estimate until Stage 5 depth supplies metric distance:
    /// nearer at the bottom of the frame, approaching the horizon at the top.
    static func estimatedFocusDistance(normalizedY: Double) -> Double {
        let clamped = min(max(normalizedY, 0), 1)
        let remaining = 1.0 - clamped
        return 0.45 + remaining * remaining * 12.0
    }

    private func presentFocusReticle(
        normalizedDevicePoint: CGPoint,
        viewPoint: CGPoint,
        distanceMeters: Double?
    ) {
        focusToken += 1
        let token = focusToken
        let liveEV = controlState.isExposureManual
            ? ManualExposureController.ev100(
                iso: Double(controlState.iso),
                shutterSeconds: controlState.shutterSeconds,
                aperture: controlState.aperture
            )
            : telemetry.ev100
        focusReticle = FocusReticleState(
            token: token,
            location: viewPoint,
            distanceMeters: distanceMeters,
            ev100: liveEV,
            isLocked: false
        )

        focusLifecycleTask?.cancel()
        focusLifecycleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self, self.focusReticle?.token == token else { return }
            self.focusReticle?.isLocked = true
            self.announceFocusLockIfNeeded(for: token)
            try? await Task.sleep(for: .milliseconds(1700))
            guard !Task.isCancelled, self.focusReticle?.token == token else { return }
            self.focusReticle = nil
        }
    }

    /// Spoken confirmation for VoiceOver users, since the reticle readout is visual only.
    private func announceFocusLockIfNeeded(for token: Int) {
        guard UIAccessibility.isVoiceOverRunning, let reticle = focusReticle, reticle.token == token else { return }
        let distanceText: String
        if let distance = reticle.distanceMeters {
            distanceText = ", approximately " + distance.formatted(.number.precision(.fractionLength(1)).grouping(.never)) + " meters"
        } else {
            distanceText = ""
        }
        let evText = reticle.ev100.formatted(.number.precision(.fractionLength(1)).grouping(.never))
        UIAccessibility.post(
            notification: .announcement,
            argument: "Focus locked\(distanceText). EV \(evText)."
        )
    }

    private func showAutoZoomToast(focalLength35mm: Double, lensName: String? = nil) {
        autoZoomToken += 1
        let token = autoZoomToken
        autoZoomToast = AutoZoomToast(token: token, focalLength35mm: focalLength35mm, lensName: lensName)
        autoZoomDismissTask?.cancel()
        autoZoomDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled, let self, self.autoZoomToken == token else { return }
            self.autoZoomToast = nil
        }
    }

    private func applyManualExposure(shutterSeconds: Double, iso: Float) {
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        let duration = CMTime(seconds: shutterSeconds, preferredTimescale: 1_000_000_000)
        Task {
            do {
                telemetry = try await camera.setManualExposure(duration: duration, iso: iso)
                cameraError = nil
            } catch {
                handle(error)
            }
        }
    }

    private func syncApertureToCamera(_ value: Double) {
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            telemetry = await camera.setManualAperture(value)
        }
    }

    private func resetAutoExposureOnCamera() {
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                telemetry = try await camera.resetAutoExposure()
                cameraError = nil
            } catch {
                handle(error)
            }
        }
    }

    private func resetAutoWhiteBalanceOnCamera() {
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                telemetry = try await camera.resetAutoWhiteBalance()
                cameraError = nil
            } catch {
                handle(error)
            }
        }
    }

    private func startTelemetryPolling() {
        telemetryTask?.cancel()
        telemetryTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
                await self?.refreshTelemetry()
            }
        }
    }

    /// Consumes the actor's ~6 fps 64-bin luminance stream; updates stop cleanly on `stop()`.
    private func startLiveHistogram() {
        histogramTask?.cancel()
        let stream = camera.liveHistogramStream()
        histogramTask = Task { [weak self] in
            for await bins in stream {
                guard !Task.isCancelled else { return }
                self?.liveHistogramBins = bins
            }
        }
    }

    private func simulatedTelemetry() -> CameraTelemetry {
        CameraTelemetry(
            isRunning: false,
            achievedFocalMM: mapping.achievedHardwareFocalMM,
            zoomFactor: mapping.hardwareZoomFactor,
            ev100: ManualExposureController.ev100(
                iso: Double(controlState.iso),
                shutterSeconds: controlState.shutterSeconds,
                aperture: controlState.aperture
            ),
            iso: controlState.iso,
            shutterSeconds: controlState.shutterSeconds,
            rawAvailable: false,
            depthAvailable: false,
            exposureLimits: activePhysicalLens?.capabilities.exposureLimits ?? .fallback
        )
    }

    private func handle(_ error: Error) {
        if let typedError = error as? CameraError {
            cameraError = typedError
        } else {
            cameraError = .configurationFailed(error.localizedDescription)
        }
    }
}

/// Granular, synchronous per-stage breadcrumb + `os.Logger` timing for the Native Film capture
/// render (`capture:render-nativefilm:*`, visible in wireless `syslog`). Each `mark` overwrites
/// `last_action_breadcrumb.txt` BEFORE the stage starts, so a device that dies, jetsams or stalls
/// mid-render leaves the exact stage (e.g. `capture:render-nativefilm:guided`) behind.
final class CaptureStageTracker: @unchecked Sendable {
    static let logger = Logger(subsystem: "com.cineglass.app", category: "CineGlassCapture")

    private let lock = NSLock()
    private let start = ContinuousClock.now
    private var lastMark = ContinuousClock.now

    func mark(_ stage: String) {
        let now = ContinuousClock.now
        lock.lock()
        let stageMS = Self.milliseconds(from: lastMark, to: now)
        let totalMS = Self.milliseconds(from: start, to: now)
        lastMark = now
        lock.unlock()
        let marker = "capture:render-nativefilm:\(stage)"
        ActionBreadcrumb.write(marker)
        Self.logger.notice(
            "\(marker, privacy: .public) +\(Int(stageMS))ms total \(Int(totalMS))ms"
        )
        AppSessionLogger.shared.log(
            .capture,
            "\(marker) +\(Int(stageMS))ms total \(Int(totalMS))ms",
            flushImmediately: true
        )
    }

    private static func milliseconds(
        from start: ContinuousClock.Instant,
        to end: ContinuousClock.Instant
    ) -> Double {
        let components = start.duration(to: end).components
        let seconds = Double(components.seconds) * 1_000.0
        let attoseconds = Double(components.attoseconds) / 1_000_000_000_000_000.0
        let value = seconds + attoseconds
        return value.isFinite ? max(value, 0) : 0
    }
}

/// Tiny synchronous crash breadcrumb persisted at `Application Support/last_action_breadcrumb.txt`
/// across `capture:*` and `export:*` stages. A process killed mid-render leaves a non-`complete`
/// marker that Settings (`ModelDownloadSheet`) surfaces on the next launch.
enum ActionBreadcrumb {
    static let fileName = "last_action_breadcrumb.txt"
    static let completeMarker = "complete"

    private static let storage = ActionBreadcrumbStorage()

    private static var fileURL: URL? {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent(fileName)
    }

    /// Overwrites the breadcrumb with the stage currently executing (synchronous, tiny file).
    /// Preserves an unresolved previous-run crash marker in memory the first time a new action
    /// starts, so Settings still reports the crash even if a newer capture/export overwrites the
    /// file before the user opens Settings.
    static func write(_ stage: String) {
        let isStage = stage != completeMarker
        if isStage, storage.needsInspection() {
            storage.archivePreviousIfNeeded(readFileStage())
        }
        writeFile(stage)
    }

    /// Marks the last action as cleanly finished so the next launch shows no crash notice.
    static func finish() {
        write(completeMarker)
    }

    /// Returns the stage of an unclean previous run, or `nil` when the last action completed.
    static func incomplete() -> String? {
        if let archived = storage.archivedPrevious() {
            return archived
        }
        return readFileStage()
    }

    /// Raw last breadcrumb line stored on disk (including a completed `complete` marker), used
    /// by `AppSessionLogger`'s environment header on launch.
    static func lastRecorded() -> String? {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        let first = text
            .split(separator: "\n")
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return first.isEmpty ? nil : first
    }

    /// Clears the stored breadcrumb after the user acknowledges the Settings notice.
    static func clear() {
        storage.clearArchived()
        guard let url = fileURL else { return }
        try? FileManager.default.removeItem(at: url)
    }

    private static func readFileStage() -> String? {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        let first = text
            .split(separator: "\n")
            .first
            .map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !first.isEmpty, !first.hasPrefix(completeMarker) else { return nil }
        return first.components(separatedBy: " @").first ?? first
    }

    private static func writeFile(_ stage: String) {
        guard let url = fileURL else { return }
        let directory = url.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let line = "\(stage) @\(Int(Date().timeIntervalSince1970))\n"
        try? Data(line.utf8).write(to: url, options: .atomic)
    }
}

/// Lock-protected in-memory archive of an unresolved previous-run breadcrumb.
private final class ActionBreadcrumbStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var archived: String?
    private var didInspectProcess = false

    func needsInspection() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !didInspectProcess
    }

    func archivePreviousIfNeeded(_ previous: String?) {
        lock.lock()
        defer { lock.unlock() }
        guard !didInspectProcess else { return }
        didInspectProcess = true
        if let previous, !previous.isEmpty {
            archived = previous
        }
    }

    func archivedPrevious() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return archived
    }

    func clearArchived() {
        lock.lock()
        archived = nil
        lock.unlock()
    }
}
