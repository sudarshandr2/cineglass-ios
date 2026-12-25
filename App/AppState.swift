import CoreGraphics
import CoreMedia
import Foundation
import Observation
import UIKit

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

    // MARK: Stage 8 viewfinder state

    /// Floating glass panel / precision ruler currently presented above the deck (single source of truth).
    var activePanel: ViewfinderPanel?
    var selectedFrameGuide: FrameGuideMode = .lensNative
    var showsRuleOfThirds = false
    var focusReticle: FocusReticleState?
    /// Floating `HC 80 · 51mm AUTO` pill; token-based so rapid lens switches stay cancellation-safe.
    var autoZoomToast: AutoZoomToast?
    var selectedFilmStock: FilmStockOption = .default
    /// 64 normalized luminance bins (placeholder mountain curve on Simulator / before first frame).
    var liveHistogramBins: [Float] = LiveHistogramMath.placeholderBins()
    /// `AVCaptureConnection.videoRotationAngle` shared by the preview layer and photo output.
    var videoRotationAngle: CGFloat = 90
    /// Last resolved interface orientation.
    var interfaceOrientation: CameraInterfaceOrientation = .portrait
    var flashMode: CameraFlashMode = .off
    /// User preference for RAW capture; tap the `RAW` badge to toggle RAW ↔ HEIF.
    var isRAWEnabled = true
    /// Capture render pipeline (`Cinema Full` / `Optical Only` / `Film Only`).
    var pipelineMode: PipelineMode = .cinemaFull
    /// Quick Film Lab look applied to captures (printer lights, halation, grain, fades, exposure offset).
    var filmLab = FilmLabSettings()

    @ObservationIgnored private var hasStarted = false
    @ObservationIgnored private var telemetryTask: Task<Void, Never>?
    @ObservationIgnored private var histogramTask: Task<Void, Never>?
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

    /// Starts the capture session immediately (fast-first-frame), applies the current rotation,
    /// and begins telemetry + live histogram consumption.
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
            await camera.setVideoRotationAngle(videoRotationAngle)
            await camera.setFlashMode(flashMode)
            if let lens = selectedLens {
                mapping = FocalLengthMapper(geometry: geometry)
                    .map(targetFocalLength35mm: lens.equivalentFocalLength35mm)
                _ = try? await camera.selectLens(lens, autoZoom: true)
            }
            await refreshTelemetry()
            startTelemetryPolling()
            startLiveHistogram()
        } catch {
            isCameraAvailable = false
            cameraError = (error as? CameraError) ?? .cameraUnavailable
            telemetry = simulatedTelemetry()
            liveHistogramBins = LiveHistogramMath.placeholderBins()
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
        hasStarted = false
        await camera.stop()
        isCameraAvailable = false
        telemetry = simulatedTelemetry()
        liveHistogramBins = LiveHistogramMath.placeholderBins()
    }

    // MARK: - Orientation, flash, RAW, pipeline

    /// Resolves the interface orientation (falling back to the preview aspect ratio) and
    /// propagates the matching `videoRotationAngle` to the photo output on `CameraActor`.
    func updateInterfaceOrientation(_ orientation: CameraInterfaceOrientation, previewSize: CGSize) {
        let resolved = CameraVideoRotation.resolvedOrientation(for: previewSize, reported: orientation)
        let angle = CameraVideoRotation.rotationAngle(for: resolved)
        interfaceOrientation = resolved
        guard angle != videoRotationAngle else { return }
        videoRotationAngle = angle
        Task { [camera, angle] in
            await camera.setVideoRotationAngle(angle)
        }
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

    /// Toggles RAW capture (ProRAW / Bayer DNG + companion HEIF) versus HEIF/JPEG only.
    func toggleRAW() {
        isRAWEnabled.toggle()
        haptics.play(.manualTick)
    }

    func setPipelineMode(_ mode: PipelineMode) {
        guard pipelineMode != mode else { return }
        pipelineMode = mode
        haptics.play(.manualTick)
    }

    // MARK: - Derived display state

    /// `true` when any lens/exposure/WB/focus/EV override is active (drives the amber Grid/Reset button).
    var hasManualOverrides: Bool {
        controlState.hasManualOverrides
            || controlState.focusMode == .manual
            || abs(controlState.exposureBiasEV) > 1e-6
    }

    /// `true` when the RAW badge should glow amber (RAW preference on and hardware RAW available).
    var isRAWActive: Bool {
        isRAWEnabled && telemetry.rawAvailable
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

    /// Active Film V2 profile bound 1:1 to the Stage 2 `FilmStockOption` roster identifier.
    var selectedFilmStockProfile: FilmStockProfile? {
        FilmStockLoader.profile(for: selectedFilmStock, in: filmStocks) ?? filmStocks.first
    }

    /// Lenses ordered by ascending 35mm-equivalent focal length (28, 31, 43, 51, 85, 93).
    var focalOrderedLenses: [LensProfile] {
        lenses.sorted { lhs, rhs in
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
        mapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: lens.equivalentFocalLength35mm)
        if activePanel != .lensAperture, activePanel != .optics {
            activePanel = nil
        }
        captureError = nil
        haptics.play(.lensDetent)
        showAutoZoomToast(
            focalLength35mm: lens.equivalentFocalLength35mm,
            lensName: lens.dialName
        )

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

    func resetApertureToAuto() {
        controlState.resetApertureToAuto(for: selectedLens)
        let value = controlState.aperture
        haptics.play(.resetAuto)
        syncApertureToCamera(value)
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
        if activePanel == .manualFocus {
            activePanel = nil
        }
        haptics.play(.resetAuto)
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

    /// Legacy scrubber accessor (Stage 2 tests / callers): the open `ActiveParameterPopover`, if any.
    var activePopover: ActiveParameterPopover? {
        if case .scrubber(let parameter) = activePanel { return parameter }
        return nil
    }

    var isAnyPanelPresented: Bool { activePanel != nil }

    func togglePanel(_ panel: ViewfinderPanel) {
        if activePanel == panel {
            activePanel = nil
        } else {
            activePanel = panel
            haptics.play(.manualTick)
        }
    }

    func openPanel(_ panel: ViewfinderPanel) {
        activePanel = panel
        haptics.play(.manualTick)
    }

    func dismissPanel() {
        activePanel = nil
    }

    func togglePopover(_ parameter: ActiveParameterPopover) {
        togglePanel(.scrubber(parameter))
    }

    func dismissPopover() {
        activePanel = nil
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
            syncApertureToCamera(controlState.aperture)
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

    // MARK: Unified scrubber API (parameter rulers + EV + manual focus)

    func scale(for panel: ViewfinderPanel) -> ParameterScale {
        switch panel {
        case .scrubber(let parameter): scale(for: parameter)
        case .exposureBias: .exposureBias
        case .manualFocus: .manualFocus
        case .filmStockPicker, .lensAperture, .optics, .filmLab: .focal
        }
    }

    func currentStepIndex(for panel: ViewfinderPanel) -> Int {
        switch panel {
        case .scrubber(let parameter):
            currentStepIndex(for: parameter)
        case .exposureBias:
            ParameterScale.exposureBias.index(nearestTo: controlState.exposureBiasEV)
        case .manualFocus:
            ParameterScale.manualFocus.index(nearestTo: Double(controlState.focusLensPosition ?? 0.5))
        case .filmStockPicker:
            selectedFilmStock.rosterIndex
        case .lensAperture, .optics, .filmLab:
            ParameterScale.aperture(for: selectedLens).index(nearestTo: controlState.aperture)
        }
    }

    func applyStep(_ stepIndex: Int, for panel: ViewfinderPanel) {
        switch panel {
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
        case .filmStockPicker:
            let options = FilmStockOption.allCases
            let index = min(max(stepIndex, 0), options.count - 1)
            if options.indices.contains(index), options[index] != selectedFilmStock {
                selectFilmStock(options[index])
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
        case .optics, .filmLab:
            break
        }
    }

    func resetPanel(_ panel: ViewfinderPanel) {
        switch panel {
        case .scrubber(let parameter):
            resetParameterToAuto(parameter)
        case .exposureBias:
            resetExposureBias()
        case .manualFocus:
            resetFocusToAuto()
        case .lensAperture:
            resetApertureToAuto()
            resetAutoFocal()
        case .filmStockPicker:
            selectFilmStock(.default)
        case .optics, .filmLab:
            break
        }
    }

    func isPanelManual(_ panel: ViewfinderPanel) -> Bool {
        switch panel {
        case .scrubber(let parameter):
            isParameterManual(parameter)
        case .exposureBias:
            abs(controlState.exposureBiasEV) > 1e-6
        case .manualFocus:
            controlState.focusMode == .manual
        case .lensAperture:
            controlState.isApertureManual || controlState.isFocalLengthManual
        case .filmStockPicker:
            selectedFilmStock != .default
        case .optics, .filmLab:
            false
        }
    }

    func readout(for panel: ViewfinderPanel) -> String {
        switch panel {
        case .scrubber(let parameter):
            switch parameter {
            case .aperture: ParameterScale.formatAperture(controlState.aperture)
            case .focal: ParameterScale.formatFocal(controlState.targetFocalLength35mm)
            case .shutter: ParameterScale.formatShutter(seconds: displayedShutterSeconds)
            case .iso: "ISO " + ParameterScale.formatISO(displayedISO)
            case .whiteBalance: ParameterScale.formatKelvin(controlState.whiteBalanceKelvin)
            case .filmStock: selectedFilmStock.shortName
            }
        case .exposureBias:
            ParameterScale.formatExposureBias(controlState.exposureBiasEV) + " EV"
        case .manualFocus:
            controlState.focusDistanceMeters.map { meters -> String in
                if meters >= 10 {
                    return meters.formatted(.number.precision(.fractionLength(0)).grouping(.never)) + " m"
                }
                return meters.formatted(.number.precision(.fractionLength(1)).grouping(.never)) + " m"
            } ?? "∞"
        case .filmStockPicker:
            selectedFilmStock.shortName
        case .lensAperture, .optics, .filmLab:
            ParameterScale.formatAperture(controlState.aperture)
        }
    }

    func panelStatusText(for panel: ViewfinderPanel) -> String {
        switch panel {
        case .manualFocus:
            controlState.focusMode == .manual ? "MANUAL" : "AUTO"
        case .scrubber(.filmStock), .filmStockPicker:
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
        activePanel = nil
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
                _ = try? await camera.resetAutoFocus()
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

    // MARK: - Film stock, film lab, frame guides & grid

    func selectFilmStock(_ option: FilmStockOption) {
        let didChange = selectedFilmStock != option
        selectedFilmStock = option
        if activePanel == .filmStockPicker {
            activePanel = nil
        }
        if didChange {
            haptics.play(.manualTick)
        }
    }

    func cycleFilmStock() {
        selectedFilmStock = selectedFilmStock.next
        haptics.play(.manualTick)
    }

    /// Quick Film Lab look helpers (bound by `FilmLabPopover`).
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

    /// Cycles the aspect frame guide `Native → 4:3 → 3:2 → 1.85:1 → 2.39:1 → Native`.
    func cycleFrameGuide() {
        let modes = FrameGuideMode.allCases
        guard let index = modes.firstIndex(of: selectedFrameGuide) else {
            selectFrameGuide(.lensNative)
            return
        }
        selectFrameGuide(modes[(index + 1) % modes.count])
    }

    func toggleRuleOfThirds() {
        showsRuleOfThirds.toggle()
        haptics.play(.manualTick)
    }

    /// Compact aspect caption (resolved lens-native ratio or explicit guide).
    var resolvedFrameGuideCaption: String {
        if let explicit = selectedFrameGuide.aspectRatio {
            return selectedFrameGuide.shortLabel
        }
        let guide = selectedLens?.aspectRatioGuide ?? "3:2"
        return guide.replacingOccurrences(of: ":1", with: "")
    }

    // MARK: - Focus & capture

    /// Stage 1 tap-to-focus entry point (normalized device point only).
    func focus(at devicePoint: CGPoint) {
        guard isCameraAvailable else { return }
        controlState.focusMode = .auto
        controlState.focusLensPosition = nil
        controlState.focusDistanceMeters = nil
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
        controlState.focusMode = .auto
        controlState.focusLensPosition = nil
        controlState.focusDistanceMeters = nil
        if activePanel == .manualFocus {
            activePanel = nil
        }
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
        activePanel = nil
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
                let payload = try await camera.capturePhoto(state: controlState, rawEnabled: isRAWEnabled)
                cameraError = nil
                if pipelineMode == .filmOnly {
                    await renderAndSaveFilmV2(payload: payload)
                } else {
                    await renderAndSaveMaster(payload: payload)
                }
                await refreshTelemetry()
            } catch {
                captureError = (error as? CameraError)?.errorDescription ?? error.localizedDescription
            }
        }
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
            mode: pipelineMode,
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
                pipelineMode: pipelineMode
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

    // MARK: - Telemetry & live histogram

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
