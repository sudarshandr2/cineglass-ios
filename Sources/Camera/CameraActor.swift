import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation

/// Dedicated non-`MainActor` serial actor that exclusively owns the AVFoundation capture stack.
///
/// The actor's serial executor is the dedicated serial session queue required by
/// `AVCaptureSession` — no GCD queues are used. Zero `AVCaptureSession` / device / output calls
/// happen on `MainActor`; the only MainActor touch point is attaching `AVCaptureVideoPreviewLayer`
/// through `PreviewSessionBox`.
actor CameraActor {
    /// Thread-safe box holding the actor-owned session for the preview layer.
    nonisolated let preview: PreviewSessionBox
    /// Low-resolution ~6 fps luminance tap feeding the live histogram (attached during configuration).
    nonisolated let histogramTap = LiveHistogramTap()

    private let session: AVCaptureSession
    private let pipeline = CapturePipeline()
    private var device: AVCaptureDevice?
    private var deviceInput: AVCaptureDeviceInput?
    private var geometry: HardwareCameraGeometry?
    private var activeLens: LensProfile?
    private var controlState: CameraControlState = .neutral
    private var lastMapping: FocalMappingResult?
    private var videoRotationAngle: CGFloat = 90
    private var flashMode: CameraFlashMode = .off
    private var isConfigured = false
    private var isRunning = false

    init() {
        let session = AVCaptureSession()
        self.session = session
        self.preview = PreviewSessionBox(session: session)
    }

    // MARK: - Lifecycle

    /// Requests camera authorization, configures the session once, and starts it immediately.
    /// Call as early as possible at app launch to hit the < 400 ms first-frame budget.
    func prepareAndStart() async throws {
        if isRunning { return }
        if !isConfigured {
            // Check hardware presence first so the Simulator fails fast with `.cameraUnavailable`
            // instead of prompting for camera permission it cannot use.
            guard Self.selectBackCamera() != nil else { throw CameraError.cameraUnavailable }
            try await ensureAuthorization()
            try configureSession()
        }
        guard let device else { throw CameraError.cameraUnavailable }

        session.startRunning()
        isRunning = session.isRunning
        guard isRunning else {
            throw CameraError.configurationFailed("The capture session failed to start.")
        }

        applyCurrentStateToHardware(on: device)
    }

    /// Stops the capture session (keeps the configured session for reuse).
    func stop() {
        histogramTap.finishStreams()
        guard session.isRunning else {
            isRunning = false
            return
        }
        session.stopRunning()
        isRunning = false
    }

    // MARK: - Orientation, flash & live histogram

    /// Updates the photo-output rotation for the active interface orientation
    /// (Portrait `90°`, Landscape Left `180°`, Landscape Right `0°`). The preview layer applies
    /// the same angle on MainActor; no pixels are rotated on the histogram stream.
    func setVideoRotationAngle(_ angle: CGFloat) {
        videoRotationAngle = pipeline.updateVideoRotationAngle(angle)
    }

    /// Stores the hardware flash preference (`off` / `auto` / `on`) for the next capture.
    func setFlashMode(_ mode: CameraFlashMode) {
        flashMode = mode
    }

    /// Stream of 64 normalized luminance bins (~6 fps max) sampled off the preview path.
    nonisolated func liveHistogramStream() -> AsyncStream<[Float]> {
        histogramTap.makeStream()
    }

    // MARK: - Lens & focal length

    @discardableResult
    func selectLens(_ lens: LensProfile, autoZoom: Bool = true) throws -> CameraTelemetry {
        activeLens = lens
        controlState.lensID = lens.id
        controlState.aperture = lens.defaultAperture
        controlState.isFocalLengthManual = false
        controlState.targetFocalLength35mm = lens.equivalentFocalLength35mm

        if let device, let geometry {
            let mapping = FocalLengthMapper(geometry: geometry)
                .map(targetFocalLength35mm: lens.equivalentFocalLength35mm)
            lastMapping = mapping
            if autoZoom {
                try ManualExposureController.rampZoom(on: device, to: CGFloat(mapping.hardwareZoomFactor))
            } else {
                try ManualExposureController.setZoomImmediately(on: device, to: CGFloat(mapping.hardwareZoomFactor))
            }
        }
        return makeTelemetry()
    }

    @discardableResult
    func setManualFocalLength(_ focalLength35mm: Double) throws -> CameraTelemetry {
        let clamped = FocalLengthMapper.clampFocalLength35mm(focalLength35mm)
        controlState.isFocalLengthManual = true
        controlState.targetFocalLength35mm = clamped
        if let device, let geometry {
            let mapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: clamped)
            lastMapping = mapping
            try ManualExposureController.setZoomImmediately(on: device, to: CGFloat(mapping.hardwareZoomFactor))
        }
        return makeTelemetry()
    }

    /// Keeps the actor's optical aperture state in sync with the UI (consumed by EV100 telemetry,
    /// capture metadata, and the Stage 4+ optical engine; the iPhone lens iris itself is fixed).
    @discardableResult
    func setManualAperture(_ aperture: Double) -> CameraTelemetry {
        controlState.aperture = ManualExposureController.clampedAperture(aperture, for: activeLens)
        return makeTelemetry()
    }

    // MARK: - Exposure, focus, white balance

    @discardableResult
    func setManualExposure(duration: CMTime, iso: Float) throws -> CameraTelemetry {
        guard let device else { throw CameraError.cameraUnavailable }
        let applied = try ManualExposureController.configureManualExposure(on: device, duration: duration, iso: iso)
        controlState.isExposureManual = true
        controlState.shutterSeconds = applied.seconds
        controlState.iso = applied.iso
        return makeTelemetry()
    }

    @discardableResult
    func resetAutoExposure() throws -> CameraTelemetry {
        guard let device else { throw CameraError.cameraUnavailable }
        try ManualExposureController.configureAutoExposure(on: device, biasEV: controlState.exposureBiasEV)
        controlState.isExposureManual = false
        return makeTelemetry()
    }

    @discardableResult
    func setFocusPoint(_ devicePoint: CGPoint) throws -> CameraTelemetry {
        guard let device else { throw CameraError.cameraUnavailable }
        try ManualExposureController.focusAndExpose(on: device, at: devicePoint)
        controlState.focusMode = .auto
        controlState.focusLensPosition = nil
        controlState.focusDistanceMeters = nil
        return makeTelemetry()
    }

    /// Returns to continuous autofocus at the frame center (AF mode).
    @discardableResult
    func resetAutoFocus() throws -> CameraTelemetry {
        guard let device else { throw CameraError.cameraUnavailable }
        try ManualExposureController.focusAndExpose(on: device, at: CGPoint(x: 0.5, y: 0.5))
        controlState.focusMode = .auto
        controlState.focusLensPosition = nil
        controlState.focusDistanceMeters = nil
        return makeTelemetry()
    }

    /// Sets exposure compensation (`-3 ... +3 EV`). In Auto exposure the device bias is applied
    /// immediately; in Manual exposure the value is stored for when Auto resumes.
    @discardableResult
    func setExposureBias(_ biasEV: Double) throws -> CameraTelemetry {
        let clamped = controlState.setExposureBias(biasEV)
        if let device, !controlState.isExposureManual {
            try ManualExposureController.configureAutoExposure(on: device, biasEV: clamped)
        }
        return makeTelemetry()
    }

    @discardableResult
    func setManualFocus(lensPosition: Float) throws -> CameraTelemetry {
        guard let device else { throw CameraError.cameraUnavailable }
        let applied = try ManualExposureController.lockFocus(on: device, lensPosition: lensPosition)
        controlState.focusMode = .manual
        controlState.focusLensPosition = applied
        controlState.focusDistanceMeters = ManualExposureController.approximateFocusDistanceMeters(lensPosition: applied)
        return makeTelemetry()
    }

    @discardableResult
    func setManualWhiteBalance(kelvin: Double, tint: Double) throws -> CameraTelemetry {
        guard let device else { throw CameraError.cameraUnavailable }
        let applied = try ManualExposureController.configureManualWhiteBalance(on: device, kelvin: kelvin, tint: tint)
        controlState.whiteBalanceMode = .manual
        controlState.whiteBalanceKelvin = applied.kelvin
        controlState.whiteBalanceTint = applied.tint
        return makeTelemetry()
    }

    @discardableResult
    func resetAutoWhiteBalance() throws -> CameraTelemetry {
        guard let device else { throw CameraError.cameraUnavailable }
        try ManualExposureController.configureAutoWhiteBalance(on: device)
        controlState.whiteBalanceMode = .auto
        return makeTelemetry()
    }

    // MARK: - Capture

    /// Captures a still frame: RAW DNG (ProRAW or Bayer, when `rawEnabled` is `true`) + companion
    /// HEIF + native depth when available, rotated upright for the current interface orientation.
    func capturePhoto(state: CameraControlState, rawEnabled: Bool = true) async throws -> CapturedFramePayload {
        guard let device, isConfigured, isRunning else {
            throw CameraError.cameraUnavailable
        }
        controlState = state

        let clampedTarget = FocalLengthMapper.clampFocalLength35mm(state.targetFocalLength35mm)
        if let geometry {
            let mapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: clampedTarget)
            lastMapping = mapping
            try ManualExposureController.setZoomImmediately(on: device, to: CGFloat(mapping.hardwareZoomFactor))
        }

        let zoomFactor = Double(device.videoZoomFactor)
        let shutterSeconds = CMTimeGetSeconds(device.exposureDuration)
        let iso = device.iso
        let aperture = ManualExposureController.clampedAperture(state.aperture, for: activeLens)
        let ev100 = ManualExposureController.ev100(iso: Double(iso), shutterSeconds: shutterSeconds, aperture: aperture)

        let metadata = CaptureMetadata(
            lensID: state.lensID.isEmpty ? (activeLens?.id ?? "unknown") : state.lensID,
            lensEngraving: activeLens?.engravingLabel ?? state.lensID,
            exifFocalLength35mm: clampedTarget,
            hardwareZoomFactor: zoomFactor,
            aperture: aperture,
            shutterSeconds: shutterSeconds,
            iso: iso,
            ev100: ev100,
            focusMode: state.focusMode,
            focusDistanceMeters: state.focusDistanceMeters,
            whiteBalanceKelvin: state.whiteBalanceMode == .manual ? state.whiteBalanceKelvin : nil,
            whiteBalanceTint: state.whiteBalanceMode == .manual ? state.whiteBalanceTint : nil,
            timestamp: Date()
        )

        return try await runCapture(metadata: metadata, rawEnabled: rawEnabled)
    }

    // MARK: - Telemetry

    func telemetrySnapshot() -> CameraTelemetry {
        makeTelemetry()
    }

    func currentGeometry() -> HardwareCameraGeometry? {
        geometry
    }

    func currentControlState() -> CameraControlState {
        controlState
    }

    func currentMapping() -> FocalMappingResult? {
        lastMapping
    }

    // MARK: - Private

    private func ensureAuthorization() async throws {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            guard granted else { throw CameraError.permissionDenied }
        case .denied, .restricted:
            throw CameraError.permissionDenied
        @unknown default:
            throw CameraError.permissionDenied
        }
    }

    private static func selectBackCamera() -> AVCaptureDevice? {
        let deviceTypes: [AVCaptureDevice.DeviceType] = [
            .builtInTripleCamera,
            .builtInDualWideCamera,
            .builtInDualCamera,
            .builtInWideAngleCamera
        ]
        let discoverySession = AVCaptureDevice.DiscoverySession(
            deviceTypes: deviceTypes,
            mediaType: .video,
            position: .back
        )
        for deviceType in deviceTypes {
            if let match = discoverySession.devices.first(where: { $0.deviceType == deviceType }) {
                return match
            }
        }
        return discoverySession.devices.first
    }

    private func configureSession() throws {
        guard let selectedDevice = Self.selectBackCamera() else {
            throw CameraError.cameraUnavailable
        }

        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: selectedDevice)
        } catch {
            throw CameraError.configurationFailed("Unable to open the back camera input.")
        }

        session.beginConfiguration()
        defer { session.commitConfiguration() }

        if session.canSetSessionPreset(.photo) {
            session.sessionPreset = .photo
        }
        guard session.canAddInput(input) else {
            throw CameraError.configurationFailed("The capture session rejected the camera input.")
        }
        session.addInput(input)

        try pipeline.configure(with: session)
        pipeline.updateVideoRotationAngle(videoRotationAngle)
        histogramTap.configure(with: session)

        let resolvedGeometry = HardwareCameraGeometry.geometry(for: selectedDevice)
        device = selectedDevice
        deviceInput = input
        geometry = resolvedGeometry
        isConfigured = true
    }

    private func applyCurrentStateToHardware(on device: AVCaptureDevice) {
        guard let geometry else { return }
        let mapping = FocalLengthMapper(geometry: geometry)
            .map(targetFocalLength35mm: controlState.targetFocalLength35mm)
        lastMapping = mapping
        try? ManualExposureController.setZoomImmediately(on: device, to: CGFloat(mapping.hardwareZoomFactor))

        if controlState.focusMode == .manual, let lensPosition = controlState.focusLensPosition {
            _ = try? ManualExposureController.lockFocus(on: device, lensPosition: lensPosition)
        }
        if controlState.whiteBalanceMode == .manual {
            _ = try? ManualExposureController.configureManualWhiteBalance(
                on: device,
                kelvin: controlState.whiteBalanceKelvin,
                tint: controlState.whiteBalanceTint
            )
        }
        if !controlState.isExposureManual {
            _ = try? ManualExposureController.configureAutoExposure(
                on: device,
                biasEV: controlState.exposureBiasEV
            )
        }
    }

    private func runCapture(metadata: CaptureMetadata, rawEnabled: Bool) async throws -> CapturedFramePayload {
        let settings = pipeline.makeSettings(rawEnabled: rawEnabled, flashMode: flashMode)
        let captureID = settings.uniqueID
        defer { pipeline.releaseDelegate(for: captureID) }

        return try await withCheckedThrowingContinuation { continuation in
            pipeline.startCapture(settings: settings, metadata: metadata, continuation: continuation)
        }
    }

    private func makeTelemetry() -> CameraTelemetry {
        guard let device else {
            return CameraTelemetry(
                isRunning: false,
                achievedFocalMM: controlState.targetFocalLength35mm,
                zoomFactor: 1.0,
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

        let zoomFactor = Double(device.videoZoomFactor)
        let achievedFocalMM: Double
        if let geometry {
            achievedFocalMM = FocalLengthMapper.focalLength35mm(forZoomFactor: zoomFactor, geometry: geometry)
        } else {
            achievedFocalMM = controlState.targetFocalLength35mm
        }
        let shutterSeconds = CMTimeGetSeconds(device.exposureDuration)
        let iso = device.iso
        let ev100 = ManualExposureController.ev100(
            iso: Double(iso),
            shutterSeconds: shutterSeconds,
            aperture: controlState.aperture
        )

        return CameraTelemetry(
            isRunning: isRunning,
            achievedFocalMM: achievedFocalMM,
            zoomFactor: zoomFactor,
            ev100: ev100,
            iso: iso,
            shutterSeconds: shutterSeconds,
            rawAvailable: pipeline.hasRawSupport,
            depthAvailable: pipeline.isDepthEnabled
        )
    }
}
