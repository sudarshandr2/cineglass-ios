import CoreGraphics
import CoreMedia
import Foundation
import Observation
import UIKit

/// MainActor coordinator for the CineGlass viewfinder.
///
/// Owns the lens roster, Auto / Manual control state, viewfinder UI state (popover, frame guide,
/// focus reticle, auto-zoom toast, film stock), telemetry, and last capture summary, and bridges
/// UI intent to the non-`MainActor` `CameraActor`.
@MainActor
@Observable
final class AppState {
    let lenses: [LensProfile]
    /// Four real Stage 3 Film V2 profiles (`Resources/FilmStocks/*.json`) in deterministic roster order.
    let filmStocks: [FilmStockProfile]
    let camera: CameraActor
    let haptics: HapticsEngine
    let photoSaver: PhotoKitSaver
    /// Non-destructive Darkroom session store (`Application Support/DarkroomSessions`).
    let sessionStore: DarkroomSessionStore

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

    // MARK: Stage 2 viewfinder UI state

    /// Non-`nil` while a `ManualScrubberPopover` is open above the thumb deck.
    var activePopover: ActiveParameterPopover?
    var selectedFrameGuide: FrameGuideMode = .lensNative
    var showsRuleOfThirds = false
    var focusReticle: FocusReticleState?
    /// Floating `51mm · AUTO ZOOM` pill; token-based so rapid lens switches stay cancellation-safe.
    var autoZoomToast: AutoZoomToast?
    var selectedFilmStock: FilmStockOption = .default

    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var telemetryTask: Task<Void, Never>?
    @ObservationIgnored private var autoZoomDismissTask: Task<Void, Never>?
    @ObservationIgnored private var focusLifecycleTask: Task<Void, Never>?
    @ObservationIgnored private var photoSaveNoticeTask: Task<Void, Never>?
    @ObservationIgnored private var autoZoomToken = 0
    @ObservationIgnored private var focusToken = 0
    @ObservationIgnored private var lensSwitchGeneration = 0

    init(
        camera: CameraActor = CameraActor(),
        bundle: Bundle = .main,
        haptics: HapticsEngine = .shared,
        photoSaver: PhotoKitSaver = .shared,
        sessionStore: DarkroomSessionStore = .shared
    ) {
        let loadedLenses = LensProfileLoader.loadAll(from: bundle)
        let loadedFilmStocks = FilmStockLoader.loadAll(from: bundle)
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
        self.lenses = loadedLenses
        self.filmStocks = loadedFilmStocks
        self.selectedLens = initialLens
        self.controlState = initialControlState
        self.geometry = initialGeometry
        self.mapping = initialMapping
        self.telemetry = initialTelemetry
    }

    // MARK: - Lifecycle

    /// Starts the capture session immediately (fast-first-frame) and begins telemetry polling.
    func start() async {
        guard !hasStarted else { return }
        hasStarted = true
        isCameraStarting = true
        defer { isCameraStarting = false }
        do {
            try await camera.prepareAndStart()
            isCameraAvailable = true
            cameraError = nil
            if let liveGeometry = await camera.currentGeometry() {
                geometry = liveGeometry
            }
            if let lens = selectedLens {
                mapping = FocalLengthMapper(geometry: geometry)
                    .map(targetFocalLength35mm: lens.equivalentFocalLength35mm)
                _ = try? await camera.selectLens(lens, autoZoom: true)
            }
            await refreshTelemetry()
            startTelemetryPolling()
        } catch {
            isCameraAvailable = false
            cameraError = (error as? CameraError) ?? .cameraUnavailable
            telemetry = simulatedTelemetry()
        }
    }

    func stop() async {
        telemetryTask?.cancel()
        telemetryTask = nil
        autoZoomDismissTask?.cancel()
        focusLifecycleTask?.cancel()
        photoSaveNoticeTask?.cancel()
        photoSaveNotice = nil
        hasStarted = false
        await camera.stop()
        isCameraAvailable = false
        telemetry = simulatedTelemetry()
    }

    // MARK: - Derived display state

    var hasManualOverrides: Bool { controlState.hasManualOverrides }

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

    /// Active Film V2 profile bound 1:1 to the Stage 2 `FilmStockOption` roster identifier.
    var selectedFilmStockProfile: FilmStockProfile? {
        FilmStockLoader.profile(for: selectedFilmStock, in: filmStocks) ?? filmStocks.first
    }

    // MARK: - Lens & focal length

    func selectLens(_ lens: LensProfile) {
        selectedLens = lens
        controlState.lensID = lens.id
        controlState.aperture = lens.defaultAperture
        controlState.isApertureManual = false
        controlState.isFocalLengthManual = false
        controlState.targetFocalLength35mm = lens.equivalentFocalLength35mm
        mapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: lens.equivalentFocalLength35mm)
        activePopover = nil
        captureError = nil
        showAutoZoomToast(focalLength35mm: lens.equivalentFocalLength35mm)

        lensSwitchGeneration += 1
        let generation = lensSwitchGeneration
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                let result = try await camera.selectLens(lens, autoZoom: true)
                guard generation == lensSwitchGeneration else { return }
                telemetry = result
                cameraError = nil
            } catch {
                guard generation == lensSwitchGeneration else { return }
                handle(error)
            }
        }
    }

    /// Two-way binding target for the manual focal slider (`13...120` mm).
    var manualFocalLength35mm: Double {
        get { controlState.targetFocalLength35mm }
        set { setManualFocalLength(newValue) }
    }

    func setManualFocalLength(_ focalLength35mm: Double) {
        let clamped = controlState.setManualFocal(focalLength35mm)
        mapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: clamped)

        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                telemetry = try await camera.setManualFocalLength(clamped)
                cameraError = nil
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
        mapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: lens.equivalentFocalLength35mm)

        lensSwitchGeneration += 1
        let generation = lensSwitchGeneration
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                let result = try await camera.selectLens(lens, autoZoom: true)
                guard generation == lensSwitchGeneration else { return }
                telemetry = result
                cameraError = nil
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

    func setManualShutterSeconds(_ seconds: Double) {
        let clamped = controlState.setManualShutterSeconds(seconds)
        applyManualExposure(shutterSeconds: clamped, iso: controlState.iso)
    }

    func setManualISO(_ iso: Float) {
        let clamped = controlState.setManualISO(iso)
        applyManualExposure(shutterSeconds: controlState.shutterSeconds, iso: clamped)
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

    // MARK: - Thumb-deck popover & precision scrubber

    func togglePopover(_ parameter: ActiveParameterPopover) {
        if activePopover == parameter {
            activePopover = nil
        } else {
            activePopover = parameter
            haptics.play(.manualTick)
        }
    }

    func dismissPopover() {
        activePopover = nil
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
            selectedFilmStock.rosterIndex
        }
    }

    /// Applies a detent from the scrubber (or VoiceOver adjustable action) as a manual override.
    func applyStep(_ stepIndex: Int, for parameter: ActiveParameterPopover) {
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
            let options = FilmStockOption.allCases
            guard options.indices.contains(index) else { return }
            selectedFilmStock = options[index]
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
            let value = controlState.aperture
            syncApertureToCamera(value)
        case .focal:
            resetAutoFocal()
        case .shutter, .iso:
            controlState.resetExposureToAuto()
            resetAutoExposureOnCamera()
        case .whiteBalance:
            controlState.resetWhiteBalanceToAuto()
            resetAutoWhiteBalanceOnCamera()
        case .filmStock:
            selectedFilmStock = .default
        }
        haptics.play(.resetAuto)
    }

    /// Resets every manual override (focal, aperture, exposure, white balance, focus) to Auto.
    func resetAllToAuto() {
        guard let lens = selectedLens else { return }
        controlState.resetAllToAuto(for: lens)
        activePopover = nil
        mapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: lens.equivalentFocalLength35mm)

        lensSwitchGeneration += 1
        let generation = lensSwitchGeneration
        haptics.play(.resetAuto)
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        Task {
            do {
                _ = try await camera.selectLens(lens, autoZoom: true)
                _ = try? await camera.resetAutoExposure()
                _ = try? await camera.resetAutoWhiteBalance()
                let snapshot = await camera.telemetrySnapshot()
                guard generation == lensSwitchGeneration else { return }
                telemetry = snapshot
                cameraError = nil
            } catch {
                guard generation == lensSwitchGeneration else { return }
                handle(error)
            }
        }
    }

    // MARK: - Film stock, frame guides & grid

    func cycleFilmStock() {
        selectedFilmStock = selectedFilmStock.next
        haptics.play(.manualTick)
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
    /// animated reticle at `viewPoint` (full-screen viewfinder coordinates).
    func focus(at devicePoint: CGPoint, viewPoint: CGPoint) {
        let normalized = ManualExposureController.clampedDevicePoint(devicePoint)
        presentFocusReticle(normalizedDevicePoint: normalized, viewPoint: viewPoint)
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

    func capture() {
        guard !isCapturing else { return }
        activePopover = nil
        captureError = nil
        photoSaveNotice = nil
        photoSaveNoticeTask?.cancel()
        guard isCameraAvailable else {
            if let cameraError, cameraError != .cameraUnavailable {
                captureError = cameraError.errorDescription ?? "The camera is unavailable."
            } else {
                captureError = "Simulator · no physical camera to capture from."
            }
            return
        }
        isCapturing = true
        Task {
            defer { isCapturing = false }
            do {
                let payload = try await camera.capturePhoto(state: controlState)
                cameraError = nil
                await renderAndSaveMaster(payload: payload)
                await refreshTelemetry()
            } catch {
                captureError = (error as? CameraError)?.errorDescription ?? error.localizedDescription
            }
        }
    }

    /// Manual Film Lab state derived from active viewfinder overrides: locked manual WB feeds the
    /// scene illuminant into CAT16; locked manual shutter/ISO is already baked into the RAW, so the
    /// virtual negative exposure is held at 0 EV instead of applying automatic key compensation.
    private func filmTimingOverrides() -> LabTimingOverrides {
        var overrides = LabTimingOverrides()
        if controlState.whiteBalanceMode == .manual {
            overrides.sceneIlluminantKelvinOverride = Float(controlState.whiteBalanceKelvin)
        }
        if controlState.isExposureManual {
            overrides.negativeExposureEV = 0
        }
        return overrides
    }

    /// Runs the Stage 6 master radiometric pipeline (Film Steps 1–5 → Optical
    /// Stages 1–23 → Film Steps 6–15) off-MainActor via `MasterRenderCoordinator`,
    /// publishes the rendered preview and summary, then saves the encoded
    /// HEIC/JPEG + custom EXIF (`"pipeline": "Optical23+FilmV2"`) through PhotoKit.
    /// Falls back to the Stage 4 Film-only path when the master pipeline is unavailable.
    private func renderAndSaveMaster(payload: CapturedFramePayload) async {
        guard
            let stock = selectedFilmStockProfile,
            let lens = selectedLens,
            let coordinator = MasterRenderCoordinator.shared
        else {
            await renderAndSaveFilmV2(payload: payload)
            return
        }
        let request = RenderRequest(
            mode: .cinemaFull,
            stock: stock,
            lens: lens,
            aperture: controlState.aperture,
            manualFocalLengthMM: controlState.isFocalLengthManual ? controlState.targetFocalLength35mm : nil,
            manualFocusDistanceMeters: controlState.focusMode == .manual ? controlState.focusDistanceMeters : nil,
            focusTapX: nil,
            focusTapY: nil,
            overrides: filmTimingOverrides(),
            qualityTier: .fullCinemaExport,
            applyGlare: true,
            applyDistortion: true
        )
        let result: MasterRenderResult
        do {
            result = try await coordinator.render(payload: payload, request: request)
        } catch {
            await renderAndSaveFilmV2(payload: payload)
            return
        }
        lastCapture = CaptureSummary(payload: payload, filmStock: stock, master: result)
        lastThumbnailData = result.encodedData ?? payload.heifData
        await persistCaptureSession(payload: payload, depthMap: result.depthMap)
        guard let encodedData = result.encodedData else {
            lastCapture?.photoSaveStatus = .failed
            showPhotoSaveNotice("Optical + film render finished, but export encoding failed.")
            return
        }
        do {
            try await photoSaver.save(encodedData: encodedData)
            lastCapture?.photoSaveStatus = .saved
        } catch let error as PhotoKitSaveError {
            switch error {
            case .permissionDenied:
                lastCapture?.photoSaveStatus = .permissionDenied
                showPhotoSaveNotice("Photos access denied · render kept in CineGlass.")
            case .encodingFailed, .saveFailed:
                lastCapture?.photoSaveStatus = .failed
                showPhotoSaveNotice("Couldn't save to Photos · render kept in CineGlass.")
            }
        } catch {
            lastCapture?.photoSaveStatus = .failed
            showPhotoSaveNotice("Couldn't save to Photos · render kept in CineGlass.")
        }
    }

    /// Persists the capture into the non-destructive Darkroom session store (RAW DNG / companion
    /// HEIF, cached `MetricDepthMap`, rendered preview, and active lens / film parameters) so the
    /// viewfinder's bottom-left thumbnail opens it in `DarkroomEditorView` ready for retroactive
    /// lens swapping and tap-to-focus. Best-effort: failures never affect the Photos save.
    private func persistCaptureSession(payload: CapturedFramePayload, depthMap: MetricDepthMap?) async {
        guard let lens = selectedLens, let stock = selectedFilmStockProfile else { return }
        do {
            let record = try await sessionStore.saveCaptureSession(
                payload: payload,
                depthMap: depthMap,
                previewJPEGData: lastThumbnailData,
                lensId: lens.id,
                aperture: controlState.aperture,
                focusPoint: nil,
                focusDistanceMeters: controlState.focusMode == .manual ? controlState.focusDistanceMeters : nil,
                filmStockId: stock.id,
                labTimingOverrides: filmTimingOverrides(),
                pipelineMode: .cinemaFull
            )
            lastCaptureSessionId = record.id
        } catch {
            // Session caching is best-effort; the capture is still rendered and saved to Photos.
        }
    }

    /// Runs the 15-step Film V2 Metal pipeline off-MainActor, publishes the rendered preview and
    /// summary, then saves the rendered HEIC/JPEG + custom EXIF through PhotoKit. A Film V2 or
    /// Photos failure never drops the captured preview.
    private func renderAndSaveFilmV2(payload: CapturedFramePayload) async {
        guard let stock = selectedFilmStockProfile, let pipeline = FilmPipeline.shared else {
            lastCapture = CaptureSummary(payload: payload)
            lastThumbnailData = payload.heifData
            await persistCaptureSession(payload: payload, depthMap: nil)
            showPhotoSaveNotice("Film V2 Metal engine unavailable · showing RAW preview.")
            return
        }
        let overrides = filmTimingOverrides()
        let render: FilmRenderOutput
        do {
            render = try await pipeline.render(payload: payload, stock: stock, overrides: overrides)
        } catch {
            lastCapture = CaptureSummary(payload: payload)
            lastThumbnailData = payload.heifData
            showPhotoSaveNotice("Film V2 render failed · showing RAW preview.")
            return
        }

        lastCapture = CaptureSummary(payload: payload, filmStock: stock, render: render)
        lastThumbnailData = render.encodedData ?? payload.heifData
        await persistCaptureSession(payload: payload, depthMap: nil)
        guard let encodedData = render.encodedData else {
            lastCapture?.photoSaveStatus = .failed
            showPhotoSaveNotice("Film V2 rendered, but export encoding failed.")
            return
        }

        do {
            try await photoSaver.save(encodedData: encodedData)
            lastCapture?.photoSaveStatus = .saved
        } catch let error as PhotoKitSaveError {
            switch error {
            case .permissionDenied:
                lastCapture?.photoSaveStatus = .permissionDenied
                showPhotoSaveNotice("Photos access denied · film render kept in CineGlass.")
            case .encodingFailed, .saveFailed:
                lastCapture?.photoSaveStatus = .failed
                showPhotoSaveNotice("Couldn't save to Photos · film render kept in CineGlass.")
            }
        } catch {
            lastCapture?.photoSaveStatus = .failed
            showPhotoSaveNotice("Couldn't save to Photos · film render kept in CineGlass.")
        }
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

    // MARK: - Telemetry

    func refreshTelemetry() async {
        guard isCameraAvailable else {
            telemetry = simulatedTelemetry()
            return
        }
        telemetry = await camera.telemetrySnapshot()
    }

    // MARK: - Private helpers

    /// Stage 2 placeholder focus-distance estimate until Stage 5 depth supplies metric distance:
    /// nearer at the bottom of the frame, approaching the horizon at the top.
    static func estimatedFocusDistance(normalizedY: Double) -> Double {
        let clamped = min(max(normalizedY, 0), 1)
        let remaining = 1.0 - clamped
        return 0.45 + remaining * remaining * 12.0
    }

    private func presentFocusReticle(normalizedDevicePoint: CGPoint, viewPoint: CGPoint) {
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
            distanceMeters: Self.estimatedFocusDistance(normalizedY: Double(normalizedDevicePoint.y)),
            ev100: liveEV,
            isLocked: false
        )

        focusLifecycleTask?.cancel()
        focusLifecycleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self, self.focusReticle?.token == token else { return }
            self.focusReticle?.isLocked = true
            self.announceFocusLockIfNeeded(for: token)
            try? await Task.sleep(for: .milliseconds(2200))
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

    private func showAutoZoomToast(focalLength35mm: Double) {
        autoZoomToken += 1
        let token = autoZoomToken
        autoZoomToast = AutoZoomToast(token: token, focalLength35mm: focalLength35mm)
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
            depthAvailable: false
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
