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
///
/// Stage 9A — **Universal physical hardware discovery**:
/// * The session binds directly to **physical** back cameras (Ultra Wide, Main Wide, Telephoto)
///   discovered by `HardwareLensCatalog` — never the virtual multi-camera device — so
///   `isExposureModeSupported(.custom)` is `true` and manual shutter / ISO / focus / WB work.
/// * Switching between physical lenses swaps the `AVCaptureDeviceInput` cleanly inside
///   `beginConfiguration()` / `commitConfiguration()` and refreshes RAW / depth capabilities.
/// * Selecting a Virtual Cinema Glass profile (`HC 50`, `Q 28`, …) automatically selects the best
///   matching physical lens + clean zoom factor; direct physical lens / crop selection is also
///   supported at any time.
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

    // MARK: Stage 9A physical hardware state

    private var devicesByID: [String: AVCaptureDevice] = [:]
    private(set) var catalog: [PhysicalLensDescriptor] = []
    private(set) var activePhysicalLensID: String?
    private(set) var captureMode: CaptureProcessingMode = .nativeFilm
    private(set) var captureResolution: CaptureProcessingMode.Resolution?

    init() {
        let session = AVCaptureSession()
        self.session = session
        self.preview = PreviewSessionBox(session: session)
    }

    // MARK: - Lifecycle

    /// Requests camera authorization, configures the session once on the default Main 24mm
    /// physical lens, and starts it immediately. Call as early as possible at app launch to hit
    /// the < 400 ms first-frame budget.
    func prepareAndStart() async throws {
        if isRunning { return }
        let discovered = HardwareLensCatalog.discoverBackPhysicalDevices()
        // Check hardware presence first so the Simulator fails fast with `.cameraUnavailable`
        // instead of prompting for camera permission it cannot use.
        guard let initialDevice = discovered.first(where: { HardwareLensCatalog.kind(for: $0) == .wide }) ?? discovered.first else {
            throw CameraError.cameraUnavailable
        }
        if !isConfigured {
            try await ensureAuthorization()
            try configureSession(initialDevice: initialDevice, discovered: discovered)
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

    // MARK: - Orientation, flash, live histogram, hardware catalog

    /// Updates the photo-output rotation for the active interface orientation
    /// (Portrait `90°`, Landscape Left `180°`, Landscape Right `0°`).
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

    /// Every discovered physical rear lens with its crops, resolutions, and capabilities.
    func physicalLensCatalog() -> [PhysicalLensDescriptor] {
        catalog
    }

    /// The physical lens currently bound to the capture session.
    func activePhysicalLens() -> PhysicalLensDescriptor? {
        guard let activePhysicalLensID else { return catalog.first }
        return catalog.first(where: { $0.id == activePhysicalLensID }) ?? catalog.first
    }

    /// Resolution classes offered by `mode` on the active (or specified) physical lens.
    func availableResolutions(
        for mode: CaptureProcessingMode,
        lensID: String? = nil
    ) -> [CaptureProcessingMode.Resolution] {
        guard let descriptor = descriptor(for: lensID) else { return [] }
        return mode.availableResolutions(
            supported: descriptor.photoResolutions,
            supportsBayerRAW: descriptor.capabilities.supportsBayerRAW,
            supportsAppleProRAW: descriptor.capabilities.supportsAppleProRAW
        )
    }

    /// Stores the capture mode / requested resolution for the next capture and returns the
    /// resolution that will actually be requested on the active physical lens.
    @discardableResult
    func setCaptureMode(
        _ mode: CaptureProcessingMode,
        resolution: CaptureProcessingMode.Resolution? = nil
    ) -> CaptureProcessingMode.Resolution? {
        captureMode = mode
        let resolved = resolvedCaptureResolution(requested: resolution, mode: mode)
        captureResolution = resolved
        if isConfigured {
            // Pre-warm the RAW pipeline at mode selection so the shutter press does not pay the
            // Apple ProRAW ↔ Bayer RAW reconfiguration cost.
            ensureRawPipeline(prefersProRAW: prefersProRAW(mode: mode, resolution: resolved))
        }
        return resolved
    }

    /// `true` when the requested mode / resolution needs Apple ProRAW formats (24MP+ Native Film
    /// or ProRAW Max); Process Zero and 12MP Native Film prefer true single-frame Bayer RAW.
    private func prefersProRAW(mode: CaptureProcessingMode, resolution: CaptureProcessingMode.Resolution?) -> Bool {
        switch mode {
        case .appleProRAW: true
        case .nativeFilm: (resolution?.rawValue ?? 12) > CaptureProcessingMode.Resolution.mp12.rawValue
        case .processZero, .appleMaxProcessed: false
        }
    }

    /// Toggles `AVCapturePhotoOutput.isAppleProRAWEnabled` when the physical lens only exposes
    /// Bayer RAW formats while ProRAW is disabled (or vice versa), inside a configuration block.
    private func ensureRawPipeline(prefersProRAW: Bool) {
        let wantsProRAW = prefersProRAW && pipeline.isAppleProRAWSupportedByOutput
        if wantsProRAW {
            guard !pipeline.capabilities.isAppleProRAWEnabled else { return }
            session.beginConfiguration()
            _ = pipeline.setAppleProRAWEnabled(true)
            session.commitConfiguration()
            _ = pipeline.refreshCapabilities()
            updateActiveDescriptorCapabilities()
            return
        }
        // Bayer-preferred path: if a Bayer RAW format is already offered, nothing to do.
        if pipeline.capabilities.supportsBayerRAW { return }
        guard pipeline.isAppleProRAWSupportedByOutput, pipeline.capabilities.isAppleProRAWEnabled else { return }
        session.beginConfiguration()
        _ = pipeline.setAppleProRAWEnabled(false)
        session.commitConfiguration()
        _ = pipeline.refreshCapabilities()
        if !pipeline.capabilities.supportsBayerRAW {
            // This lens / format has no Bayer RAW at all: restore ProRAW so capture still gets RAW.
            session.beginConfiguration()
            _ = pipeline.setAppleProRAWEnabled(true)
            session.commitConfiguration()
            _ = pipeline.refreshCapabilities()
        }
        updateActiveDescriptorCapabilities()
    }

    // MARK: - Cinema Glass profile & focal length (auto hardware routing)

    /// Mounts a Virtual Cinema Glass profile: automatically picks the best matching physical lens
    /// and clean zoom factor for `lens.equivalentFocalLength35mm` (e.g. `HC 80` 51mm → Main 24mm
    /// @ 2.125×, `Q 28` → Main 24mm @ 1.17×, `HC 150` 93mm → Main 24mm @ 3.875×).
    @discardableResult
    func selectLens(_ lens: LensProfile, autoZoom: Bool = true) throws -> CameraTelemetry {
        activeLens = lens
        controlState.lensID = lens.id
        controlState.aperture = lens.defaultAperture
        controlState.isFocalLengthManual = false
        controlState.targetFocalLength35mm = lens.equivalentFocalLength35mm

        if isConfigured, device != nil {
            try aimHardware(
                atFocalLength35mm: lens.equivalentFocalLength35mm,
                autoZoom: autoZoom,
                preferredLensID: nil,
                preferredZoom: nil
            )
        }
        return makeTelemetry()
    }

    /// Manual focal override (`13...120mm`): routes to the best physical lens for the target and
    /// applies the exact zoom instantly for zero-latency scrubbing.
    @discardableResult
    func setManualFocalLength(_ focalLength35mm: Double) throws -> CameraTelemetry {
        let clamped = FocalLengthMapper.clampFocalLength35mm(focalLength35mm)
        controlState.isFocalLengthManual = true
        controlState.targetFocalLength35mm = clamped
        if isConfigured, device != nil {
            try aimHardware(
                atFocalLength35mm: clamped,
                autoZoom: false,
                preferredLensID: nil,
                preferredZoom: nil
            )
        }
        return makeTelemetry()
    }

    /// Directly selects any discovered physical lens (and optional optical crop stop such as
    /// 28mm / 35mm / 48mm on Main or 200mm on Telephoto) independent of the virtual glass profile.
    @discardableResult
    func selectPhysicalLens(
        _ descriptorID: String,
        cropFocalLength35mm: Double? = nil
    ) throws -> CameraTelemetry {
        guard let descriptor = catalog.first(where: { $0.id == descriptorID }),
              let targetDevice = devicesByID[descriptorID] else {
            throw CameraError.configurationFailed("That physical lens is not available on this device.")
        }
        let stop: OpticalCropStop
        if let cropFocalLength35mm,
           let nearest = descriptor.opticalCropStops.min(by: {
               abs($0.focalLength35mm - cropFocalLength35mm) < abs($1.focalLength35mm - cropFocalLength35mm)
           }) {
            stop = nearest
        } else {
            stop = descriptor.nativeCropStop
        }
        controlState.targetFocalLength35mm = stop.focalLength35mm
        controlState.isFocalLengthManual = false
        if isConfigured {
            try activatePhysicalDevice(targetDevice)
            if let device {
                try ManualExposureController.setZoomImmediately(on: device, to: CGFloat(stop.zoomFactor))
            }
            if let geometry {
                lastMapping = FocalLengthMapper(geometry: geometry)
                    .map(targetFocalLength35mm: stop.focalLength35mm)
            }
        }
        return makeTelemetry()
    }

    /// Keeps the actor's optical aperture state in sync with the UI.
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

    /// Sets exposure compensation (`-3 ... +3 EV`) on the physical lens.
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

    /// Captures one still frame for `mode` at `resolution` from the active physical lens.
    ///
    /// The settings builder selects Bayer RAW / Apple ProRAW / processed HEIF per mode, requests
    /// the chosen 12 / 24 / 48MP `maxPhotoDimensions`, applies the mode's quality prioritization,
    /// and never combines RAW with depth delivery.
    func capturePhoto(
        state: CameraControlState,
        mode: CaptureProcessingMode,
        resolution: CaptureProcessingMode.Resolution? = nil
    ) async throws -> CapturedFramePayload {
        guard let device, let descriptor = activePhysicalLens(), isConfigured, isRunning else {
            throw CameraError.cameraUnavailable
        }
        controlState = state
        captureMode = mode
        let resolvedResolution = resolvedCaptureResolution(requested: resolution, mode: mode)
        captureResolution = resolvedResolution
        ensureRawPipeline(prefersProRAW: prefersProRAW(mode: mode, resolution: resolvedResolution))
        let activeDescriptor = activePhysicalLens() ?? descriptor

        let clampedTarget = FocalLengthMapper.clampFocalLength35mm(state.targetFocalLength35mm)
        if let geometry {
            // Zoom the *active* physical lens toward the requested focal (never swap lenses at the
            // shutter): relative zoom = target / physical native focal, bounded by the lens's clean
            // optical ceiling. Residual reach becomes the rangefinder digital crop factor.
            let relativeZoom = clampedTarget / max(geometry.wideFocalLength35mm, 1.0)
            let boundedZoom = min(max(relativeZoom, 1.0), geometry.maxOpticalZoomFactor)
            lastMapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: clampedTarget)
            try? ManualExposureController.setZoomImmediately(on: device, to: CGFloat(boundedZoom))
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

        let request = CapturePipelineRequest(
            mode: mode,
            resolution: resolvedResolution,
            flashMode: flashMode,
            lensSupportsDepthData: activeDescriptor.capabilities.supportsDepthData
        )
        let settings = pipeline.makeSettings(for: request, lens: activeDescriptor)
        return try await runCapture(settings: settings, metadata: metadata)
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

    // MARK: - Authorization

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

    // MARK: - Session configuration

    private func configureSession(initialDevice: AVCaptureDevice, discovered: [AVCaptureDevice]) throws {
        let input: AVCaptureDeviceInput
        do {
            input = try AVCaptureDeviceInput(device: initialDevice)
        } catch {
            throw CameraError.configurationFailed("Unable to open the back camera input.")
        }

        session.beginConfiguration()
        if session.canSetSessionPreset(.photo) {
            session.sessionPreset = .photo
        }
        guard session.canAddInput(input) else {
            session.commitConfiguration()
            throw CameraError.configurationFailed("The capture session rejected the camera input.")
        }
        session.addInput(input)

        do {
            try pipeline.attach(to: session)
        } catch {
            session.commitConfiguration()
            throw error
        }
        Self.applyBestPhotoFormat(on: initialDevice)
        pipeline.prepareForActiveFormat(maxPhotoDimensions: Self.largestPhotoDimension(of: initialDevice.activeFormat))
        pipeline.updateVideoRotationAngle(videoRotationAngle)
        histogramTap.configure(with: session)
        session.commitConfiguration()

        device = initialDevice
        deviceInput = input
        activePhysicalLensID = initialDevice.uniqueID

        // Build the physical catalog after the active format is known.
        var map: [String: AVCaptureDevice] = [:]
        var descriptors: [PhysicalLensDescriptor] = []
        for candidate in discovered {
            map[candidate.uniqueID] = candidate
            descriptors.append(HardwareLensCatalog.inspect(candidate))
        }
        devicesByID = map
        catalog = descriptors

        // Probe RAW / depth capabilities for the initial physical lens and enable output depth
        // delivery inside a configuration block when the hardware reports support.
        var caps = pipeline.refreshCapabilities()
        if caps.isDepthDataDeliverySupported, !pipeline.isOutputDepthDeliveryEnabled {
            session.beginConfiguration()
            pipeline.setOutputDepthDeliveryEnabled(true)
            session.commitConfiguration()
            caps = pipeline.refreshCapabilities()
        }
        updateActiveDescriptorCapabilities()
        let descriptor = activePhysicalLens()
        geometry = makePhysicalGeometry(for: descriptor, device: initialDevice)
        isConfigured = true
    }

    /// Chooses the highest photo-quality format (48MP-capable on modern Pro iPhones) from the
    /// device's format list when it offers more resolution than the preset-selected format.
    private static func applyBestPhotoFormat(on target: AVCaptureDevice) {
        let currentDim = largestPhotoDimension(of: target.activeFormat)
        let candidates = target.formats.filter(\.isHighestPhotoQualitySupported)
        guard let best = candidates.max(by: {
            largestPhotoDimension(of: $0).pixelCount < largestPhotoDimension(of: $1).pixelCount
        }) else { return }
        let bestDim = largestPhotoDimension(of: best)
        guard bestDim.isValid else { return }
        let isBetter = bestDim.pixelCount > currentDim.pixelCount
            || (!target.activeFormat.isHighestPhotoQualitySupported && bestDim.pixelCount >= currentDim.pixelCount)
        guard isBetter, best != target.activeFormat else { return }
        do {
            try target.lockForConfiguration()
            target.activeFormat = best
            target.unlockForConfiguration()
        } catch {
            // Keep the session preset's active format if the device rejects the switch.
        }
    }

    private static func largestPhotoDimension(of format: AVCaptureDevice.Format) -> PhotoDimensions {
        var best = PhotoDimensions(width: 0, height: 0)
        for dimension in format.supportedMaxPhotoDimensions {
            let candidate = PhotoDimensions(width: Int(dimension.width), height: Int(dimension.height))
            if candidate.isValid, candidate.pixelCount > best.pixelCount {
                best = candidate
            }
        }
        return best
    }

    /// Switches the capture session to another physical lens inside a single configuration block.
    private func activatePhysicalDevice(_ target: AVCaptureDevice) throws {
        if target.uniqueID == device?.uniqueID {
            return
        }
        let newInput: AVCaptureDeviceInput
        do {
            newInput = try AVCaptureDeviceInput(device: target)
        } catch {
            throw CameraError.configurationFailed(
                "Unable to open the \(HardwareLensCatalog.kind(for: target).displayName) camera input."
            )
        }
        let previousInput = deviceInput
        session.beginConfiguration()
        if let previousInput, session.inputs.contains(previousInput) {
            session.removeInput(previousInput)
        }
        if session.canSetSessionPreset(.photo) {
            session.sessionPreset = .photo
        }
        guard session.canAddInput(newInput) else {
            if let previousInput, session.canAddInput(previousInput) {
                session.addInput(previousInput)
            }
            session.commitConfiguration()
            throw CameraError.configurationFailed(
                "The capture session rejected the \(HardwareLensCatalog.kind(for: target).displayName) camera input."
            )
        }
        session.addInput(newInput)
        Self.applyBestPhotoFormat(on: target)
        pipeline.prepareForActiveFormat(maxPhotoDimensions: Self.largestPhotoDimension(of: target.activeFormat))
        session.commitConfiguration()

        device = target
        deviceInput = newInput
        activePhysicalLensID = target.uniqueID
        pipeline.updateVideoRotationAngle(videoRotationAngle)

        // Re-inspect the now-active lens (its active format is authoritative for resolutions) and
        // refresh RAW / depth capabilities for the new physical input.
        let refreshed = HardwareLensCatalog.inspect(target)
        if let index = catalog.firstIndex(where: { $0.id == target.uniqueID }) {
            catalog[index] = refreshed
        } else {
            catalog.append(refreshed)
        }
        devicesByID[target.uniqueID] = target
        sortCatalog()

        let caps = pipeline.refreshCapabilities()
        if caps.isDepthDataDeliverySupported != pipeline.isOutputDepthDeliveryEnabled {
            session.beginConfiguration()
            pipeline.setOutputDepthDeliveryEnabled(caps.isDepthDataDeliverySupported)
            session.commitConfiguration()
            _ = pipeline.refreshCapabilities()
        }
        updateActiveDescriptorCapabilities()
        geometry = makePhysicalGeometry(for: activePhysicalLens(), device: target)
        // Manual exposure / focus / white balance are per-device: carry the actor's state over.
        applyDeviceControls(on: target)
    }

    /// Routes a 35mm-equivalent target onto the best physical lens + zoom (or an explicit lens).
    private func aimHardware(
        atFocalLength35mm target: Double,
        autoZoom: Bool,
        preferredLensID: String?,
        preferredZoom: Double?
    ) throws {
        let match = HardwareLensCatalog.bestMatch(targetFocalLength35mm: target, in: catalog)
        guard let lensID = preferredLensID ?? match?.lensID,
              let targetDevice = devicesByID[lensID] else {
            // No catalog information (should not happen on device): apply zoom on the active lens.
            if let device, let geometry {
                let mapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: target)
                lastMapping = mapping
                let zoom = CGFloat(mapping.hardwareZoomFactor)
                if autoZoom {
                    try ManualExposureController.rampZoom(on: device, to: zoom)
                } else {
                    try ManualExposureController.setZoomImmediately(on: device, to: zoom)
                }
            }
            return
        }

        try activatePhysicalDevice(targetDevice)
        guard let activeDescriptor = activePhysicalLens() else { return }
        let desiredZoom: Double
        if let preferredZoom {
            desiredZoom = preferredZoom
        } else if lensID == match?.lensID, let match {
            desiredZoom = match.zoomFactor
        } else {
            let native = max(activeDescriptor.nativeFocalLength35mm, 1.0)
            desiredZoom = target / native
        }
        let snappedZoom = snappedToOpticalStop(zoom: desiredZoom, on: activeDescriptor)
        let boundedZoom = min(max(snappedZoom, 1.0), max(activeDescriptor.cleanZoomLimit, 1.0))
        if let device {
            if autoZoom {
                try ManualExposureController.rampZoom(on: device, to: CGFloat(boundedZoom))
            } else {
                try ManualExposureController.setZoomImmediately(on: device, to: CGFloat(boundedZoom))
            }
        }
        geometry = makePhysicalGeometry(for: activeDescriptor, device: device)
        if let geometry {
            lastMapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: target)
        }
    }

    /// When a target focal lands within 1.5 % of a 48MP-class optical crop stop (e.g. a Cinema
    /// Glass profile or scrub near 28 / 35 / 48 / 200mm), snap to the exact sensor-crop zoom so
    /// the hardware uses its cleanest optical-quality framing.
    private func snappedToOpticalStop(
        zoom: Double,
        on lens: PhysicalLensDescriptor
    ) -> Double {
        guard lens.hasHighResolutionSensor, lens.opticalCropStops.count > 1 else { return zoom }
        let desiredFocal = lens.nativeFocalLength35mm * zoom
        if let crop = lens.opticalCropStops.first(where: { abs($0.focalLength35mm - desiredFocal) <= 0.015 * $0.focalLength35mm }) {
            return crop.zoomFactor
        }
        return zoom
    }

    private func descriptor(for lensID: String?) -> PhysicalLensDescriptor? {
        if let lensID, let match = catalog.first(where: { $0.id == lensID }) {
            return match
        }
        return activePhysicalLens()
    }

    private func resolvedCaptureResolution(
        requested: CaptureProcessingMode.Resolution?,
        mode: CaptureProcessingMode
    ) -> CaptureProcessingMode.Resolution? {
        guard let descriptor = activePhysicalLens() else { return requested }
        let supportsBayer = descriptor.capabilities.supportsBayerRAW
            || pipeline.capabilities.supportsBayerRAW
        let supportsProRAW = descriptor.capabilities.supportsAppleProRAW
            || pipeline.capabilities.supportsAppleProRAW
        let requestedClass = requested
            ?? mode.defaultResolution(
                supported: descriptor.photoResolutions,
                supportsBayerRAW: supportsBayer,
                supportsAppleProRAW: supportsProRAW
            )
            ?? .mp12
        let fallback = mode.fallbackResolution(
            for: requestedClass,
            supported: descriptor.photoResolutions,
            supportsBayerRAW: supportsBayer,
            supportsAppleProRAW: supportsProRAW
        )
        captureResolution = fallback
        return fallback
    }

    private func updateActiveDescriptorCapabilities() {
        guard let activePhysicalLensID,
              let index = catalog.firstIndex(where: { $0.id == activePhysicalLensID }) else { return }
        let caps = pipeline.capabilities
        let existing = catalog[index].capabilities
        catalog[index] = catalog[index].withPhotoOutputSupport(
            bayerRAW: caps.supportsBayerRAW || existing.supportsBayerRAW,
            appleProRAW: caps.supportsAppleProRAW || existing.supportsAppleProRAW,
            depthData: caps.isDepthDataDeliverySupported
        )
    }

    private func sortCatalog() {
        catalog.sort { lhs, rhs in
            if lhs.kind.sortRank != rhs.kind.sortRank { return lhs.kind.sortRank < rhs.kind.sortRank }
            if lhs.nativeFocalLength35mm != rhs.nativeFocalLength35mm {
                return lhs.nativeFocalLength35mm < rhs.nativeFocalLength35mm
            }
            return lhs.id < rhs.id
        }
    }

    private func makePhysicalGeometry(
        for descriptor: PhysicalLensDescriptor?,
        device: AVCaptureDevice?
    ) -> HardwareCameraGeometry {
        let native = descriptor?.nativeFocalLength35mm ?? geometry?.wideFocalLength35mm ?? 24.0
        let cleanLimit = descriptor?.cleanZoomLimit ?? 4.0
        let deviceMax = device.map { Double($0.maxAvailableVideoZoomFactor) } ?? cleanLimit
        return HardwareCameraGeometry(
            wideFocalLength35mm: native,
            wideSwitchOverZoomFactor: 1.0,
            minZoomFactor: 1.0,
            maxOpticalZoomFactor: cleanLimit,
            maxZoomFactor: max(deviceMax, cleanLimit)
        )
    }

    private func applyCurrentStateToHardware(on device: AVCaptureDevice) {
        if isConfigured {
            try? aimHardware(
                atFocalLength35mm: controlState.targetFocalLength35mm,
                autoZoom: false,
                preferredLensID: nil,
                preferredZoom: nil
            )
        } else if let geometry {
            let mapping = FocalLengthMapper(geometry: geometry)
                .map(targetFocalLength35mm: controlState.targetFocalLength35mm)
            lastMapping = mapping
            try? ManualExposureController.setZoomImmediately(on: device, to: CGFloat(mapping.hardwareZoomFactor))
        }

        applyDeviceControls(on: device)
    }

    /// Applies the actor's manual / automatic focus, white-balance, and exposure state to `device`.
    private func applyDeviceControls(on device: AVCaptureDevice) {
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
        if controlState.isExposureManual {
            let duration = CMTime(seconds: controlState.shutterSeconds, preferredTimescale: 1_000_000_000)
            _ = try? ManualExposureController.configureManualExposure(
                on: device,
                duration: duration,
                iso: controlState.iso
            )
        } else {
            _ = try? ManualExposureController.configureAutoExposure(
                on: device,
                biasEV: controlState.exposureBiasEV
            )
        }
    }

    private func runCapture(settings: AVCapturePhotoSettings, metadata: CaptureMetadata) async throws -> CapturedFramePayload {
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
