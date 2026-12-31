import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import QuartzCore

/// Dedicated non-`MainActor` serial actor that exclusively owns the AVFoundation capture stack.
///
/// Stage 9C fast-launch camera core on physical iPhones:
/// * **Explicit authorization first.** `AVCaptureDevice.authorizationStatus(for: .video)` /
///   `requestAccess(for: .video)` is resolved (and the app gates on Camera → Photos upfront)
///   BEFORE any `AVCaptureSession` mutation.
/// * **ONE off-main configuration pass.** `configureBaselineSession` attaches the default Main
///   Wide camera, applies the best 4:3 photo format, `AVCapturePhotoOutput` + exact-member
///   `maxPhotoDimensions`, responsive capture (when supported), depth delivery (when supported),
///   the non-deferred `AVCaptureVideoDataOutput` live preview output and iOS 26 manual deferred
///   photo start inside a single `beginConfiguration()` / `commitConfiguration()` pair before
///   `startRunning()`. `applyStartupUpgrades()` is post-start bookkeeping only.
/// * **Deferred start after first presented Metal frame.** `notifyFirstPreviewFrame()` logs
///   `camera:first-frame` and calls `runDeferredStartWhenNeeded()` off-main; the delegate logs
///   `camera:deferred-start-done` and pre-warms capture settings. A 650 ms fallback and early
///   shutter taps (with a ≤400 ms wait) guarantee captures never hang on the deferred output.
/// * **Dedicated camera session queue.** Every blocking `AVCaptureSession` mutation
///   (`beginConfiguration()`, `commitConfiguration()`, `startRunning()`, `stopRunning()`) runs on
///   `CameraSessionQueue` (`com.cineglass.camera.session`) bridged through checked continuations,
///   so Swift's cooperative pool and the MainActor are never starved while the camera starts or
///   stops.
/// * **Automatic safe fallback.** If `startRunning()` still fails, the actor rolls back inside a
///   guaranteed `beginConfiguration()` / `commitConfiguration()` pair to `sessionPreset =
///   .photo` + the default Main Wide camera, detaches the video-data tap, disables deferred
///   start/ProRAW/depth, and retries once.
/// * **Guarded lifecycle.** `isStarting` rejects duplicate concurrent startups; background and
///   foreground stop/restart reuse the already-configured session.
actor CameraActor {
    /// Thread-safe box holding the actor-owned session for the preview layer.
    nonisolated let preview: PreviewSessionBox
    /// Stage 9B unified live frame broker: ONE `AVCaptureVideoDataOutput` supplying both the
    /// 60 fps zero-copy Metal live viewfinder frames and the throttled ~6 fps luminance histogram.
    nonisolated let frameBroker = LiveFrameBroker()

    private let sessionBox: QueueConfinedBox<AVCaptureSession>
    private var session: AVCaptureSession { sessionBox.value }
    private let sessionQueue = CameraSessionQueue.shared
    private let pipeline = CapturePipeline()
    private var device: AVCaptureDevice?
    private var deviceInput: AVCaptureDeviceInput?
    private var geometry: HardwareCameraGeometry?
    private var activeLens: LensProfile?
    private var controlState: CameraControlState = .neutral
    private var lastMapping: FocalMappingResult?
    private var videoRotationAngle: CGFloat = 90
    private var flashMode: CameraFlashMode = .off
    /// Stage 9B: effective 35mm-equivalent focal length achieved by the `HardwareFocalMatcher`
    /// (passed into Depth Pro 2 capture metadata as `exifFocalLength35mm`).
    private(set) var effectiveFocalLength35mm: Double?
    private var isConfigured = false
    private var isRunning = false
    private var isStarting = false
    /// `true` while one capture transaction is in flight: blocks lens / zoom / ProRAW mode
    /// reconfiguration from interleaving with validated photo settings until the shot finishes.
    private var isCaptureInFlight = false
    /// `true` when the session rolled back to `.photo` + built-in wide after an aggressive failure.
    private(set) var didUseSafeFallback = false

    // MARK: Live View Depth Experiment Lab Approach 3 (hardware depth)

    private var hardwareDepthExperimentEnabled = false
    private(set) var hardwareDepthAvailability: HardwareDepthAvailability = .disabled
    /// Physical device active before we switched to the depth-capable virtual device, restored on
    /// disable.
    private var deviceBeforeHardwareDepth: AVCaptureDevice?
    private var activePhysicalLensIDBeforeHardwareDepth: String?

    // MARK: Stage 9A physical hardware state

    private var devicesByID: [String: AVCaptureDevice] = [:]
    private(set) var catalog: [PhysicalLensDescriptor] = []
    private(set) var activePhysicalLensID: String?
    private(set) var captureMode: CaptureProcessingMode = .nativeFilm
    private(set) var captureResolution: CaptureProcessingMode.Resolution?

    // MARK: Stage 9C fast startup (deferred photo output start + responsive capture)

    /// Cold-start stopwatch (set when `prepareAndStart()` begins) used by the
    /// `camera:first-frame` / `camera:deferred-start-done` milestone logs.
    private var startupBeganAt: CFTimeInterval = 0
    private var didLogFirstPreviewFrame = false
    /// `true` when the active session was configured with manual deferred start (iOS 26+):
    /// the video-data preview output is kept non-deferred and the photo output starts only after
    /// the first Metal viewfinder drawable presents (or a short fallback / early shutter tap).
    private var deferredStartEnabled = false
    private var deferredStartArmed = false
    private var didTriggerDeferredStart = false
    private var deferredStartCompleted = false
    private var deferredStartFallbackTask: Task<Void, Never>?
    private let deferredStartObserver = DeferredStartObserver()

    init() {
        let session = AVCaptureSession()
        self.sessionBox = QueueConfinedBox(session)
        self.preview = PreviewSessionBox(session: session)
        deferredStartObserver.setDidRun { [weak self] in
            Task { await self?.handleDeferredStartDidRun() }
        }
    }

    // MARK: - Lifecycle

    /// Requests camera authorization, performs the single off-main launch configuration pass
    /// (input, best 4:3 format, photo output, max dimensions, responsive capture, non-deferred
    /// video-data preview output, iOS 26 deferred photo start), calls `startRunning()`, verifies
    /// `session.isRunning == true`, and returns immediately so the viewfinder leaves
    /// `"PREPARING OPTICS"` within a few hundred milliseconds.
    func prepareAndStart() async throws {
        if isRunning { return }
        guard !isStarting else {
            throw CameraError.configurationFailed("Camera startup is already in progress.")
        }
        isStarting = true
        defer { isStarting = false }
        startupBeganAt = CACurrentMediaTime()
        didLogFirstPreviewFrame = false
        if !deferredStartCompleted {
            didTriggerDeferredStart = false
        }
        deferredStartFallbackTask?.cancel()
        deferredStartFallbackTask = nil

        // Hardware presence is checked before authorization so the Simulator fails fast with
        // `.cameraUnavailable` instead of prompting for camera permission it cannot use.
        let discovered = HardwareLensCatalog.discoverBackPhysicalDevices()
        guard let baselineDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            ?? discovered.first(where: { HardwareLensCatalog.kind(for: $0) == .wide })
            ?? discovered.first else {
            throw CameraError.cameraUnavailable
        }

        // Explicitly check / request camera authorization BEFORE touching the AVCaptureSession.
        try await ensureAuthorization()

        if !isConfigured {
            try await configureBaselineSession(baselineDevice: baselineDevice, discovered: discovered)
        }
        guard device != nil else { throw CameraError.cameraUnavailable }

        do {
            try await startRunningOnSessionQueue()
        } catch {
            // One clean recovery pass: re-attach the safe `.photo` + Main Wide baseline and retry.
            try await recoverAfterFailedStart(discovered: discovered)
            armDeferredStartFallbackIfNeeded()
            return
        }
        isRunning = true
        armDeferredStartFallbackIfNeeded()
    }

    /// Stage 9C fast startup: the complete session (device input, highest-quality 4:3 photo
    /// format, photo output, exact-member `maxPhotoDimensions`, depth delivery, responsive
    /// capture, non-deferred video-data preview output and the deferred photo-output start
    /// configuration) is applied in the single off-main `beginConfiguration()` /
    /// `commitConfiguration()` pass inside `configureBaselineSession`. Post-start bookkeeping is
    /// therefore session-mutation free — no duplicate session reconfigurations at launch.
    func applyStartupUpgrades() async {
        guard isRunning, isConfigured, let activeDevice = device else { return }
        let pipelineBox = QueueConfinedBox(pipeline)
        // Post-commit bookkeeping only: the single launch configuration pass already applied
        // input, format, photo output, maxPhotoDimensions, responsive capture, depth delivery
        // (when supported), the non-deferred video output and deferred photo start.
        _ = try? await sessionQueue.run {
            _ = pipelineBox.value.refreshCapabilities()
            return true
        }
        updateActiveDescriptorCapabilities()
        geometry = makePhysicalGeometry(for: activePhysicalLens(), device: activeDevice)
        await applyCurrentStateToHardware(on: activeDevice)
    }

    /// Schedules the short deferred-start fallback used when the first Metal drawable never
    /// calls back (e.g. preview hidden/inactive) so photo output initialization cannot stall.
    private func armDeferredStartFallbackIfNeeded() {
        guard deferredStartEnabled, !deferredStartCompleted, isRunning else {
            deferredStartArmed = false
            return
        }
        deferredStartArmed = true
        deferredStartFallbackTask?.cancel()
        let fallbackMilliseconds = 650
        deferredStartFallbackTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(fallbackMilliseconds))
            guard !Task.isCancelled else { return }
            await self?.triggerDeferredStart(reason: "fallback")
        }
    }

    /// Called once per session start when the first Metal viewfinder drawable has presented:
    /// logs `camera:first-frame` and (iOS 26+) runs `runDeferredStartWhenNeeded()` off-main.
    func notifyFirstPreviewFrame() async {
        guard isRunning, !didLogFirstPreviewFrame else { return }
        didLogFirstPreviewFrame = true
        AppSessionLogger.shared.log(
            .camera,
            "camera:first-frame elapsedMs=\(startupElapsedMilliseconds())",
            flushImmediately: true
        )
        await triggerDeferredStart(reason: "first-frame")
    }

    /// Triggers manual deferred start once per session start (`first-frame`, early shutter tap or
    /// the short fallback). Runs on the dedicated camera session queue.
    private func triggerDeferredStart(reason: String) async {
        guard deferredStartArmed, !didTriggerDeferredStart, !deferredStartCompleted, isRunning else { return }
        didTriggerDeferredStart = true
        deferredStartFallbackTask?.cancel()
        deferredStartFallbackTask = nil
        let sessionBox = self.sessionBox
        _ = try? await sessionQueue.run {
            if #available(iOS 26.0, *) {
                sessionBox.value.runDeferredStartWhenNeeded()
                return true
            }
            return false
        }
        AppSessionLogger.shared.log(
            .camera,
            "camera:deferred-start-requested reason=\(reason) elapsedMs=\(startupElapsedMilliseconds())"
        )
    }

    private func handleDeferredStartDidRun() async {
        guard isRunning, !deferredStartCompleted else { return }
        deferredStartCompleted = true
        deferredStartArmed = false
        AppSessionLogger.shared.log(
            .camera,
            "camera:deferred-start-done elapsedMs=\(startupElapsedMilliseconds())",
            flushImmediately: true
        )
        await warmPreparedPhotoSettings()
    }

    private func startupElapsedMilliseconds() -> Int {
        guard startupBeganAt > 0 else { return 0 }
        return Int(((CACurrentMediaTime() - startupBeganAt) * 1000).rounded())
    }

    /// Pre-warms the next capture settings on the photo output after deferred start completes
    /// so an immediate shutter tap responds without settings construction overhead.
    private func warmPreparedPhotoSettings() async {
        guard isConfigured, isRunning, let descriptor = activePhysicalLens(), let activeDevice = device else {
            return
        }
        let sessionBox = self.sessionBox
        let pipelineBox = QueueConfinedBox(pipeline)
        let deviceBox = QueueConfinedBox(activeDevice)
        let descriptorBox = QueueConfinedBox(descriptor)
        let mode = captureMode
        let resolution = captureResolution ?? .mp12
        let flash = flashMode
        _ = try? await sessionQueue.run {
            let session = sessionBox.value
            let pipeline = pipelineBox.value
            let target = deviceBox.value
            guard session.isRunning,
                  let connection = pipeline.photoOutput.connection(with: .video),
                  connection.isActive else { return false }
            _ = pipeline.refreshCapabilities()
            let supported = Self.photoDimensions(from: target.activeFormat.supportedMaxPhotoDimensions)
            let context = CaptureOutputContext(
                isSessionRunning: session.isRunning,
                isVideoConnectionActive: connection.isActive,
                activeFormatMaxPhotoDimensions: supported,
                videoZoomFactor: Double(target.videoZoomFactor),
                deviceHasFlash: target.hasFlash,
                deviceFlashAvailable: target.isFlashAvailable,
                deviceExposureModeRawValue: target.exposureMode.rawValue,
                deviceTorchModeRawValue: target.torchMode.rawValue
            )
            let request = CapturePipelineRequest(
                mode: mode,
                resolution: resolution,
                flashMode: flash,
                lensSupportsDepthData: descriptorBox.value.capabilities.supportsDepthData
            )
            guard let settings = try? pipeline.makeSettings(
                for: request,
                lens: descriptorBox.value,
                context: context
            ) else { return false }
            pipeline.preparePhotoSettings(settings)
            return true
        }
    }

    /// Automatic safe fallback: `.photo` preset + default Main Wide (`.builtInWideAngleCamera`).
    private func recoverAfterFailedStart(discovered: [AVCaptureDevice]) async throws {
        do {
            try await recoverWithSafeSession(discovered: discovered)
            try await startRunningOnSessionQueue()
            isRunning = true
        } catch {
            isRunning = false
            throw (error as? CameraError) ?? CameraError.configurationFailed(error.localizedDescription)
        }
    }

    /// Runs the blocking `startRunning()` call on the dedicated camera session queue.
    private func startRunningOnSessionQueue() async throws {
        let sessionBox = self.sessionBox
        let running: Bool = try await sessionQueue.run {
            let session = sessionBox.value
            if !session.isRunning {
                session.startRunning()
            }
            return session.isRunning
        }
        guard running else {
            throw CameraError.configurationFailed(
                "AVCaptureSession.startRunning() returned with the session not running."
            )
        }
    }

    /// Stops the capture session on the camera session queue (keeps the configured session for reuse).
    func stop() async {
        deferredStartFallbackTask?.cancel()
        deferredStartFallbackTask = nil
        deferredStartArmed = false
        if !deferredStartCompleted {
            didTriggerDeferredStart = false
        }
        didLogFirstPreviewFrame = false
        frameBroker.finishStreams()
        let sessionBox = self.sessionBox
        let wasActive = isRunning || session.isRunning
        if wasActive {
            _ = try? await sessionQueue.run {
                let session = sessionBox.value
                if session.isRunning {
                    session.stopRunning()
                }
                return session.isRunning
            }
        }
        isRunning = false
    }

    // MARK: - Orientation, flash, live histogram, hardware catalog

    /// Updates the photo-output rotation for the active interface orientation
    /// (Portrait `90°`, Landscape Left `180°`, Landscape Right `0°`). This only touches the
    /// `AVCapturePhotoOutput` connection — it never reconfigures the capture session.
    func setVideoRotationAngle(_ angle: CGFloat) {
        videoRotationAngle = pipeline.updateVideoRotationAngle(angle)
    }

    /// Stores the hardware flash preference (`off` / `auto` / `on`) for the next capture and
    /// re-warms the prepared photo settings with the new flash mode.
    func setFlashMode(_ mode: CameraFlashMode) async {
        guard flashMode != mode else { return }
        flashMode = mode
        await warmPreparedPhotoSettings()
    }

    // MARK: - Live View Depth Experiment Lab Approach 3 (AVCaptureDepthDataOutput)

    /// `true` when the current device exposes a depth-capable virtual rear camera.
    nonisolated static func hardwareDepthDeviceAvailable() -> Bool {
        preferredHardwareDepthDevice() != nil
    }

    /// Picks the best depth-capable virtual rear device (`LiDAR` → `Triple` → `DualWide`).
    /// Never falls back to a plain wide camera (which cannot feed `AVCaptureDepthDataOutput`).
    nonisolated static func preferredHardwareDepthDevice() -> AVCaptureDevice? {
        let candidates: [AVCaptureDevice.DeviceType] = [
            .builtInLiDARDepthCamera,
            .builtInTripleCamera,
            .builtInDualWideCamera
        ]
        for type in candidates {
            if let device = AVCaptureDevice.default(type, for: .video, position: .back) {
                return device
            }
        }
        return nil
    }

    /// Enables or disables Approach 3. Enabling switches the capture session to a depth-capable
    /// virtual device and attaches `AVCaptureDepthDataOutput` inside one configuration block.
    /// Every failure is returned as a typed availability state — the actor never substitutes a
    /// different depth source.
    @discardableResult
    func setHardwareDepthExperimentEnabled(_ enabled: Bool) async -> HardwareDepthAvailability {
        if !enabled {
            hardwareDepthExperimentEnabled = false
            let sessionBox = self.sessionBox
            let frameBroker = self.frameBroker
            _ = try? await sessionQueue.run {
                let session = sessionBox.value
                if frameBroker.depthAttached {
                    session.beginConfiguration()
                    frameBroker.detachDepth(from: session)
                    session.commitConfiguration()
                }
                return true
            }
            let previous = deviceBeforeHardwareDepth
            let previousID = activePhysicalLensIDBeforeHardwareDepth
            deviceBeforeHardwareDepth = nil
            activePhysicalLensIDBeforeHardwareDepth = nil
            var restoreFailure: String?
            if let previous, let current = device, current.uniqueID != previous.uniqueID {
                do {
                    try await activatePhysicalDevice(previous)
                } catch {
                    restoreFailure = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
            }
            if let restoreFailure {
                hardwareDepthAvailability = .unsupportedFormat("physical camera restore failed: \(restoreFailure)")
                return hardwareDepthAvailability
            }
            if let previousID {
                activePhysicalLensID = previousID
            }
            // Re-apply the user's capture mode / resolution (strict 12MP, RAW, HEIF, 24/48MP)
            // and manual controls to the restored physical device.
            let mode = captureMode
            let resolution = captureResolution ?? .mp12
            await ensureRawPipeline(
                prefersProRAW: prefersProRAW(
                    mode: mode,
                    resolution: resolution,
                    zoomFactor: Double(device?.videoZoomFactor ?? 1.0)
                )
            )
            _ = await ensureCaptureFormat(
                for: resolution,
                mode: mode,
                descriptor: activePhysicalLens()
            )
            if let activeDevice = device {
                applyDeviceControls(on: activeDevice)
            }
            updateActiveDescriptorCapabilities()
            await warmPreparedPhotoSettings()
            hardwareDepthAvailability = .disabled
            return .disabled
        }
        let activeMode = captureMode
        let activeResolution = captureResolution ?? .mp12
        let formatCompatible = Self.hardwareDepthFormatCompatible(
            mode: activeMode,
            resolution: activeResolution
        )
        if hardwareDepthExperimentEnabled, hardwareDepthAvailability.isReady, let activeDevice = device,
           activeDevice.uniqueID == Self.preferredHardwareDepthDevice()?.uniqueID || frameBroker.depthAttached {
            guard formatCompatible else {
                hardwareDepthAvailability = .unsupportedFormat("hardware depth requires processed HEIF 12MP")
                return hardwareDepthAvailability
            }
            return .ready
        }
        // Single source of truth for the hardware-depth format gate: `HardwareDepthCompatibility`
        // (processed HEIF 12MP only). Enabling from an incompatible capture mode/resolution must
        // not switch to the depth-capable virtual device or attach `AVCaptureDepthDataOutput`
        // (previously the camera logged `camera:depth-output enabled ... format=heif-12mp` while
        // LiveDepthCoordinator blocked with `format-incompatible` on its own stale flag).
        guard formatCompatible else {
            hardwareDepthAvailability = .unsupportedFormat("hardware depth requires processed HEIF 12MP")
            AppSessionLogger.shared.log(
                .camera,
                level: .warning,
                "camera:depth-output unavailable reason=format-incompatible mode=\(activeMode.rawValue) resolution=\(activeResolution.label)",
                flushImmediately: true
            )
            return hardwareDepthAvailability
        }
        guard let virtualDevice = Self.preferredHardwareDepthDevice() else {
            hardwareDepthAvailability = .unsupportedDevice
            AppSessionLogger.shared.log(
                .camera,
                level: .warning,
                "camera:depth-output unavailable reason=no-depth-device",
                flushImmediately: true
            )
            return .unsupportedDevice
        }
        guard isConfigured else {
            hardwareDepthAvailability = .unsupportedDevice
            return .unsupportedDevice
        }
        if device?.uniqueID != virtualDevice.uniqueID {
            deviceBeforeHardwareDepth = device
            activePhysicalLensIDBeforeHardwareDepth = activePhysicalLensID
        }
        let sessionBox = self.sessionBox
        let pipelineBox = QueueConfinedBox(pipeline)
        let frameBroker = self.frameBroker
        let targetBox = QueueConfinedBox(virtualDevice)
        let previousInputBox = deviceInput.map { QueueConfinedBox($0) }
        let rotation = videoRotationAngle

        struct HardwareDepthConfigResult: Sendable {
            let attached: Bool
            let input: QueueConfinedBox<AVCaptureDeviceInput>
        }
        let result: HardwareDepthConfigResult
        do {
            result = try await sessionQueue.run {
                let session = sessionBox.value
                let pipeline = pipelineBox.value
                let target = targetBox.value
                let previousInput = previousInputBox?.value
                let input: AVCaptureDeviceInput
                do {
                    input = try AVCaptureDeviceInput(device: target)
                } catch {
                    throw CameraError.configurationFailed(
                        "Unable to open the depth-capable camera input: \(error.localizedDescription)"
                    )
                }
                session.beginConfiguration()
                let previousPreset = session.sessionPreset
                var configurationError: CameraError?
                var attached = false
                func restorePreviousInputIfNeeded() {
                    if let previousInput, !session.inputs.contains(previousInput), session.canAddInput(previousInput) {
                        session.addInput(previousInput)
                    }
                    if session.canSetSessionPreset(previousPreset) {
                        session.sessionPreset = previousPreset
                    }
                }
                do {
                    if session.canSetSessionPreset(.inputPriority) {
                        session.sessionPreset = .inputPriority
                    }
                    if let previousInput, session.inputs.contains(previousInput) {
                        session.removeInput(previousInput)
                    }
                    guard session.canAddInput(input) else {
                        restorePreviousInputIfNeeded()
                        throw CameraError.configurationFailed(
                            "The capture session rejected the depth-capable camera input."
                        )
                    }
                    session.addInput(input)
                    Self.applyBestDepthPhotoFormat(on: target)
                    if let clamped = Self.clampedPhotoDimensions(of: target) {
                        pipeline.prepareForActiveFormat(
                            maxPhotoDimensions: clamped,
                            activeFormatSupported: Self.photoDimensions(from: target.activeFormat.supportedMaxPhotoDimensions)
                        )
                    }
                    pipeline.updateVideoRotationAngle(rotation)
                    attached = frameBroker.configureDepth(with: session)
                    if !attached {
                        session.removeInput(input)
                        restorePreviousInputIfNeeded()
                    }
                } catch let error as CameraError {
                    restorePreviousInputIfNeeded()
                    configurationError = error
                } catch {
                    restorePreviousInputIfNeeded()
                    configurationError = CameraError.configurationFailed(error.localizedDescription)
                }
                session.commitConfiguration()
                if let configurationError { throw configurationError }
                return HardwareDepthConfigResult(attached: attached, input: QueueConfinedBox(input))
            }
        } catch {
            await rollbackFailedHardwareDepthEnable()
            hardwareDepthAvailability = .unsupportedFormat(error.localizedDescription)
            AppSessionLogger.shared.log(
                .camera,
                level: .warning,
                "camera:depth-output unavailable reason=\(error.localizedDescription)",
                flushImmediately: true
            )
            return hardwareDepthAvailability
        }
        guard result.attached else {
            await rollbackFailedHardwareDepthEnable()
            hardwareDepthAvailability = .unsupportedFormat("AVCaptureDepthDataOutput was rejected by the session")
            AppSessionLogger.shared.log(
                .camera,
                level: .warning,
                "camera:depth-output unavailable reason=session-rejected-output",
                flushImmediately: true
            )
            return hardwareDepthAvailability
        }
        device = virtualDevice
        deviceInput = result.input.value
        hardwareDepthExperimentEnabled = true
        hardwareDepthAvailability = .ready
        _ = try? await sessionQueue.run {
            _ = pipelineBox.value.refreshCapabilities()
            return true
        }
        updateActiveDescriptorCapabilities()
        AppSessionLogger.shared.log(
            .camera,
            "camera:depth-output enabled device=\(virtualDevice.deviceType.rawValue) filtered=true format=heif-12mp mode=\(activeMode.rawValue) resolution=\(activeResolution.label)",
            flushImmediately: true
        )
        return .ready
    }

    /// Shared hardware-depth format gate (`HardwareDepthCompatibility`: processed HEIF 12MP only).
    nonisolated static func hardwareDepthFormatCompatible(
        mode: CaptureProcessingMode,
        resolution: CaptureProcessingMode.Resolution
    ) -> Bool {
        HardwareDepthCompatibility.isFormatCompatible(mode: mode, resolution: resolution)
    }

    /// Authoritative hardware-depth format compatibility for the actor's current capture
    /// mode/resolution (queried by `LiveDepthCoordinator` so both sides share one gate).
    func hardwareDepthFormatCompatible() -> Bool {
        Self.hardwareDepthFormatCompatible(mode: captureMode, resolution: captureResolution ?? .mp12)
    }

    /// Rolls back actor + pipeline state after a failed Approach 3 enable: the previous input was
    /// already restored inside the configuration block; reset bookkeeping and re-advertise the
    /// previous device's photo capabilities.
    private func rollbackFailedHardwareDepthEnable() async {
        deviceBeforeHardwareDepth = nil
        activePhysicalLensIDBeforeHardwareDepth = nil
        hardwareDepthExperimentEnabled = false
        let previousDevice = device
        let sessionBox = self.sessionBox
        let pipelineBox = QueueConfinedBox(pipeline)
        let previousDeviceBox = previousDevice.map { QueueConfinedBox($0) }
        _ = try? await sessionQueue.run {
            let pipeline = pipelineBox.value
            if let previousDevice = previousDeviceBox?.value,
               let clamped = Self.clampedPhotoDimensions(of: previousDevice) {
                pipeline.prepareForActiveFormat(
                    maxPhotoDimensions: clamped,
                    activeFormatSupported: Self.photoDimensions(from: previousDevice.activeFormat.supportedMaxPhotoDimensions)
                )
            }
            _ = pipeline.refreshCapabilities()
            _ = sessionBox.value
            return true
        }
        updateActiveDescriptorCapabilities()
        if let previousDevice {
            applyDeviceControls(on: previousDevice)
        }
    }

    /// Applies the highest-resolution photo format that still supports depth data on a virtual
    /// depth device, and selects its first depth data format.
    private static func applyBestDepthPhotoFormat(on target: AVCaptureDevice) {
        let depthCapable = target.formats.filter { !$0.supportedDepthDataFormats.isEmpty }
        let pool = depthCapable.isEmpty ? target.formats : depthCapable
        guard let best = pool.max(by: { formatPixelCount($0) < formatPixelCount($1) }) else { return }
        do {
            try target.lockForConfiguration()
            target.activeFormat = best
            if let depthFormat = best.supportedDepthDataFormats.first {
                target.activeDepthDataFormat = depthFormat
            }
            target.unlockForConfiguration()
        } catch {
            // Keep the device's current format; the session still validates the depth output.
        }
    }

    /// Stream of 64 normalized luminance bins (~6 fps max) sampled off the preview path
    /// (produced by the same `LiveFrameBroker` callback that feeds the 60 fps Metal frames).
    nonisolated func liveHistogramStream() -> AsyncStream<[Float]> {
        frameBroker.histogramStream()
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
    /// resolution that will actually be requested on the active physical lens. Stage 9C strict
    /// 12MP default: no implicit 48MP upgrades ever run; 24MP/48MP only when requested.
    @discardableResult
    func setCaptureMode(
        _ mode: CaptureProcessingMode,
        resolution: CaptureProcessingMode.Resolution? = nil
    ) async -> CaptureProcessingMode.Resolution? {
        captureMode = mode
        let resolved = resolvedCaptureResolution(
            requested: resolution,
            mode: mode
        )
        captureResolution = resolved
        if isConfigured, !isCaptureInFlight {
            // Pre-warm the RAW pipeline at mode selection so the shutter press does not pay the
            // Apple ProRAW ↔ Bayer RAW reconfiguration cost.
            await ensureRawPipeline(
                prefersProRAW: prefersProRAW(
                    mode: mode,
                    resolution: resolved,
                    zoomFactor: Double(device?.videoZoomFactor ?? 1.0)
                )
            )
            // Explicit 24MP / 48MP must switch to a format whose supportedMaxPhotoDimensions
            // actually contains the target (and turn responsive capture off) before any capture.
            let formatChanged = await ensureCaptureFormat(
                for: resolved,
                mode: mode,
                descriptor: activePhysicalLens()
            )
            if formatChanged, let activeDevice = device {
                updateActiveDescriptorCapabilities()
                applyDeviceControls(on: activeDevice)
            }
            if mode == .appleMaxProcessed {
                await ensureDepthDeliveryIfSupported()
            }
            await warmPreparedPhotoSettings()
        }
        return resolved
    }

    /// Enables native `AVDepthData` delivery once when the active format supports it (used when
    /// switching to Apple Max processed captures without adding work to the launch path).
    private func ensureDepthDeliveryIfSupported() async {
        let sessionBox = self.sessionBox
        let pipelineBox = QueueConfinedBox(pipeline)
        _ = try? await sessionQueue.run {
            let pipeline = pipelineBox.value
            let caps = pipeline.refreshCapabilities()
            guard caps.isDepthDataDeliverySupported, !pipeline.isOutputDepthDeliveryEnabled else {
                return true
            }
            let session = sessionBox.value
            session.beginConfiguration()
            pipeline.setOutputDepthDeliveryEnabled(true)
            session.commitConfiguration()
            _ = pipeline.refreshCapabilities()
            return true
        }
        updateActiveDescriptorCapabilities()
    }

    /// `true` when the requested mode / resolution (or the current hardware zoom) needs Apple
    /// ProRAW formats: 24MP+ Native Film, ProRAW Max, or any RAW request while the camera is
    /// zoomed (Bayer RAW is only legal at strictly 1.0x hardware zoom).
    private func prefersProRAW(
        mode: CaptureProcessingMode,
        resolution: CaptureProcessingMode.Resolution?,
        zoomFactor: Double = 1.0
    ) -> Bool {
        let isZoomed = zoomFactor.isFinite && zoomFactor > 1.0 + 1e-3
        switch mode {
        case .appleProRAW: return true
        case .nativeFilm: return isZoomed || (resolution?.rawValue ?? 12) > CaptureProcessingMode.Resolution.mp12.rawValue
        case .processZero: return isZoomed
        case .appleMaxProcessed: return false
        }
    }

    /// Toggles `AVCapturePhotoOutput.isAppleProRAWEnabled` when the physical lens only exposes
    /// Bayer RAW formats while ProRAW is disabled (or vice versa), inside a configuration block
    /// executed on the dedicated camera session queue.
    private func ensureRawPipeline(prefersProRAW: Bool) async {
        let wantsProRAW = prefersProRAW && pipeline.isAppleProRAWSupportedByOutput
        if wantsProRAW {
            if !pipeline.capabilities.isAppleProRAWEnabled {
                await setAppleProRAWEnabledOnSession(true)
            }
            return
        }
        // Stage 9B Bayer-preferred path (Process Zero / 12MP Native Film): explicitly keep
        // `isAppleProRAWEnabled == false` so AVFoundation exposes the pure 14-bit Bayer CFA
        // formats (RGGB/BGGR) and never applies multi-frame Apple ISP fusion. Capabilities are
        // refreshed inside `setAppleProRAWEnabledOnSession` after the configuration commits.
        let hadProRAW = pipeline.isAppleProRAWSupportedByOutput
        if hadProRAW, pipeline.capabilities.isAppleProRAWEnabled {
            await setAppleProRAWEnabledOnSession(false)
        }
        if !pipeline.capabilities.supportsBayerRAW, hadProRAW, !pipeline.capabilities.isAppleProRAWEnabled {
            // This lens/format exposes no Bayer RAW at all: restore ProRAW so RAW capture still works.
            await setAppleProRAWEnabledOnSession(true)
        }
    }

    private func setAppleProRAWEnabledOnSession(_ enabled: Bool) async {
        let sessionBox = self.sessionBox
        let pipelineBox = QueueConfinedBox(pipeline)
        _ = try? await sessionQueue.run {
            let session = sessionBox.value
            let pipeline = pipelineBox.value
            session.beginConfiguration()
            defer { session.commitConfiguration() }
            _ = pipeline.setAppleProRAWEnabled(enabled)
            return true
        }
        _ = try? await sessionQueue.run {
            _ = pipelineBox.value.refreshCapabilities()
            return true
        }
        updateActiveDescriptorCapabilities()
    }

    // MARK: - Cinema Glass profile & focal length (auto hardware routing)

    /// Mounts a Virtual Cinema Glass profile: automatically picks the best matching physical lens
    /// and clean zoom factor for `lens.equivalentFocalLength35mm` (e.g. `HC 80` 51mm → Main 24mm
    /// @ 2.125×, `Q 28` → Main 24mm @ 1.17×, `HC 150` 93mm → Main 24mm @ 3.875×).
    @discardableResult
    func selectLens(_ lens: LensProfile, autoZoom: Bool = true) async throws -> CameraTelemetry {
        guard !isCaptureInFlight else { return makeTelemetry() }
        // Stage 9B: patent-prescription lenses route through the optimal physical camera + zoom
        // selector (`HardwareFocalMatcher`) instead of the legacy focal-length mapper.
        if lens.prescription != nil {
            return try await selectCinemaLens(lens, autoZoom: autoZoom)
        }
        effectiveFocalLength35mm = lens.equivalentFocalLength35mm
        activeLens = lens
        controlState.lensID = lens.id
        controlState.aperture = lens.defaultAperture
        controlState.isFocalLengthManual = false
        controlState.targetFocalLength35mm = lens.equivalentFocalLength35mm

        if isConfigured, device != nil {
            try await aimHardware(
                atFocalLength35mm: lens.equivalentFocalLength35mm,
                autoZoom: autoZoom,
                preferredLensID: nil,
                preferredZoom: nil
            )
        }
        return makeTelemetry()
    }

    /// Stage 9B: mounts a virtual cinema lens and selects the optimal physical rear camera +
    /// zoom factor via `HardwareFocalMatcher` (48MP-class 2× optical-crop sweet spot, clean
    /// aperture weighting, 1.04× tele ceiling, wide-limited fallback). The chosen zoom is applied
    /// on `CameraSessionQueue` through `ManualExposureController`, and the achieved
    /// `effectiveFocalLength35mm` is retained for Depth Pro 2 capture metadata.
    @discardableResult
    func selectCinemaLens(_ lens: LensProfile, autoZoom: Bool = true) async throws -> CameraTelemetry {
        guard !isCaptureInFlight else { return makeTelemetry() }
        activeLens = lens
        controlState.lensID = lens.id
        controlState.aperture = lens.defaultAperture
        controlState.isApertureManual = false
        controlState.isFocalLengthManual = false
        let target = HardwareFocalMatcher.targetFocalLength35mm(for: lens)
        controlState.targetFocalLength35mm = target
        effectiveFocalLength35mm = target

        guard isConfigured else { return makeTelemetry() }
        guard let match = HardwareFocalMatcher.match(lens: lens, in: catalog),
              let targetDevice = devicesByID[match.descriptorID] else {
            // No catalog (unexpected): fall back to the legacy mapper on the active device.
            if let activeDevice = self.device {
                let geometryForTarget: HardwareCameraGeometry
                if let existing = self.geometry {
                    geometryForTarget = existing
                } else {
                    geometryForTarget = makePhysicalGeometry(for: activePhysicalLens(), device: activeDevice)
                }
                let mapping = FocalLengthMapper(geometry: geometryForTarget).map(targetFocalLength35mm: target)
                lastMapping = mapping
                try? ManualExposureController.setZoomImmediately(on: activeDevice, to: 1.0)
            }
            return makeTelemetry()
        }

        try await activatePhysicalDevice(targetDevice)
        let activeDevice: AVCaptureDevice? = self.device
        if let activeDevice {
            // Stage 9B-Fix-1B: focal length is achieved by the exact centered software crop
            // (target / physicalBase) shared by Live View, Darkroom preview and export. Keep the
            // physical sensor at 1.0× so RAW captures never disagree with preview framing.
            try? ManualExposureController.setZoomImmediately(on: activeDevice, to: 1.0)
        }
        geometry = makePhysicalGeometry(for: activePhysicalLens(), device: activeDevice)
        if let geometry {
            lastMapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: target)
        }
        effectiveFocalLength35mm = match.effectiveFocalLength35mm
        return makeTelemetry()
    }

    /// Manual focal override (`13...120mm`): routes to the best physical lens for the target and
    /// applies the exact zoom instantly for zero-latency scrubbing.
    @discardableResult
    func setManualFocalLength(_ focalLength35mm: Double) async throws -> CameraTelemetry {
        guard !isCaptureInFlight else { return makeTelemetry() }
        let clamped = FocalLengthMapper.clampFocalLength35mm(focalLength35mm)
        controlState.isFocalLengthManual = true
        controlState.targetFocalLength35mm = clamped
        effectiveFocalLength35mm = nil
        if isConfigured, device != nil {
            try await aimHardware(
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
    ) async throws -> CameraTelemetry {
        guard !isCaptureInFlight else { return makeTelemetry() }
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
        effectiveFocalLength35mm = nil
        if isConfigured {
            try await activatePhysicalDevice(targetDevice)
            if let device {
                try ManualExposureController.setZoomImmediately(on: device, to: 1.0)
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

    /// Result of a hardware tap-to-focus request (`afSupported` feeds `camera:tap-focus` logs).
    struct FocusExposeOutcome: Sendable {
        let telemetry: CameraTelemetry
        let afSupported: Bool
        let aeSupported: Bool
    }

    /// Tap-to-focus + tap-to-expose at an AVFoundation normalized device point.
    @discardableResult
    func focusAndExpose(at devicePoint: CGPoint) throws -> FocusExposeOutcome {
        guard let device else { throw CameraError.cameraUnavailable }
        let outcome = try ManualExposureController.focusAndExpose(on: device, at: devicePoint)
        controlState.focusMode = .auto
        controlState.focusLensPosition = nil
        controlState.focusDistanceMeters = nil
        return FocusExposeOutcome(
            telemetry: makeTelemetry(),
            afSupported: outcome.afSupported,
            aeSupported: outcome.aeSupported
        )
    }

    @discardableResult
    func setFocusPoint(_ devicePoint: CGPoint) throws -> CameraTelemetry {
        try focusAndExpose(at: devicePoint).telemetry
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

    // MARK: - Floating A/M manual mode (Slice 9D)

    /// Enters Manual mode from the floating A/M toggle: locks exposure, white balance and focus to
    /// the current live hardware state, strictly clamped to the active format's supported ISO and
    /// exposure-duration limits so `setExposureModeCustom` can never throw.
    @discardableResult
    func enterManualMode() throws -> CameraTelemetry {
        guard let device else { throw CameraError.cameraUnavailable }
        let limits = Self.exposureLimits(for: device)
        let liveShutter = CMTimeGetSeconds(device.exposureDuration)
        let liveISO = device.iso
        let clampedISO = limits.clampedISO(liveISO > 0 ? liveISO : controlState.iso)
        let clampedShutter = limits.clampedShutterSeconds(liveShutter > 0 ? liveShutter : controlState.shutterSeconds)
        let duration = CMTime(seconds: clampedShutter, preferredTimescale: 1_000_000_000)
        let applied = try ManualExposureController.configureManualExposure(
            on: device,
            duration: duration,
            iso: clampedISO
        )
        controlState.isExposureManual = true
        controlState.iso = applied.iso
        controlState.shutterSeconds = applied.seconds
        if device.isWhiteBalanceModeSupported(.locked) {
            let gains = device.deviceWhiteBalanceGains
            try? ManualExposureController.lockWhiteBalanceGains(on: device, gains: gains)
            let temperature = device.temperatureAndTintValues(for: gains)
            controlState.whiteBalanceMode = .manual
            controlState.whiteBalanceKelvin = Double(min(max(temperature.temperature, 2000), 10000))
            controlState.whiteBalanceTint = Double(min(max(temperature.tint, -150), 150))
        }
        if device.isFocusModeSupported(.locked) {
            let livePosition = ManualExposureController.clampedLensPosition(device.lensPosition)
            _ = try? ManualExposureController.lockFocus(on: device, lensPosition: livePosition)
            controlState.focusMode = .manual
            controlState.focusLensPosition = livePosition
            controlState.focusDistanceMeters = ManualExposureController.approximateFocusDistanceMeters(
                lensPosition: livePosition
            )
        }
        return makeTelemetry()
    }

    /// Releases Manual mode back to continuous AE (with EV bias), continuous AWB and continuous AF.
    @discardableResult
    func releaseManualMode() throws -> CameraTelemetry {
        guard let device else { throw CameraError.cameraUnavailable }
        try ManualExposureController.configureAutoExposure(on: device, biasEV: controlState.exposureBiasEV)
        try? ManualExposureController.configureAutoWhiteBalance(on: device)
        _ = try? ManualExposureController.focusAndExpose(on: device, at: CGPoint(x: 0.5, y: 0.5))
        controlState.isExposureManual = false
        controlState.whiteBalanceMode = .auto
        controlState.focusMode = .auto
        controlState.focusLensPosition = nil
        controlState.focusDistanceMeters = nil
        return makeTelemetry()
    }

    /// Active `AVCaptureDevice.activeFormat` exposure limits (or the reference descriptor's
    /// capabilities before a device is bound).
    private static func exposureLimits(for device: AVCaptureDevice) -> ManualExposureLimits {
        let format = device.activeFormat
        return ManualExposureLimits(
            minISO: format.minISO,
            maxISO: format.maxISO,
            minShutterSeconds: CMTimeGetSeconds(format.minExposureDuration),
            maxShutterSeconds: CMTimeGetSeconds(format.maxExposureDuration)
        )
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
        resolution: CaptureProcessingMode.Resolution? = nil,
        flashMode: CameraFlashMode? = nil
    ) async throws -> CapturedFramePayload {
        guard let device, let descriptor = activePhysicalLens(), isConfigured, isRunning else {
            throw CameraError.cameraUnavailable
        }
        controlState = state
        captureMode = mode
        let requestedFlash = flashMode ?? self.flashMode
        self.flashMode = requestedFlash
        isCaptureInFlight = true
        defer { isCaptureInFlight = false }
        // Early shutter tap before the first Metal drawable presented: run the deferred photo
        // output start immediately and wait briefly (≤ 400 ms) for the output to initialize so
        // the RAW pixel formats / settings are fully available; responsive capture buffers the
        // shot if the tap arrives before deferred start finishes.
        if deferredStartEnabled, !deferredStartCompleted {
            await triggerDeferredStart(reason: "capture-tap")
            let deadline = ContinuousClock.now + .milliseconds(400)
            while !deferredStartCompleted, ContinuousClock.now < deadline, isRunning {
                try? await Task.sleep(for: .milliseconds(10))
            }
        }
        let resolvedResolution = resolvedCaptureResolution(
            requested: resolution,
            mode: mode
        )
        captureResolution = resolvedResolution
        let activeDescriptor = activePhysicalLens() ?? descriptor

        let clampedTarget = FocalLengthMapper.clampFocalLength35mm(state.targetFocalLength35mm)
        if let geometry {
            // Stage 9B-Fix-1B: never apply hardware focal zoom for capture — Bayer RAW and Apple
            // ProRAW always record the full sensor, and processed captures use the same software
            // crop in MasterRenderCoordinator so Live View / Darkroom / Photos all share 1:1 framing.
            lastMapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: clampedTarget)
        }
        try? ManualExposureController.setZoomImmediately(on: device, to: 1.0)
        let zoomFactor = 1.0
        // Decide RAW flavour AFTER the capture-time zoom adjustment: Bayer RAW is only legal at
        // strictly 1.0x, so zoomed Process Zero / 12MP Native Film must enable Apple ProRAW first.
        await ensureRawPipeline(
            prefersProRAW: prefersProRAW(
                mode: mode,
                resolution: resolvedResolution,
                zoomFactor: zoomFactor
            )
        )
        // Re-validate after the ensureRawPipeline suspension: a lens/format switch could have
        // interleaved while awaiting; never build settings against a stale device snapshot.
        guard let liveDevice = self.device,
              liveDevice.uniqueID == device.uniqueID,
              isConfigured, isRunning else {
            throw CameraError.captureFailed("The camera changed during capture; tap the shutter again.")
        }
        // Explicit 24MP / 48MP: guarantee the active format contains the target frame and that
        // responsive capture is disabled before building settings (12MP default stays fast).
        let formatChanged = await ensureCaptureFormat(
            for: resolvedResolution,
            mode: mode,
            descriptor: activeDescriptor
        )
        if formatChanged {
            updateActiveDescriptorCapabilities()
            applyDeviceControls(on: liveDevice)
        }
        let shutterSeconds = CMTimeGetSeconds(device.exposureDuration)
        let iso = device.iso
        let aperture = ManualExposureController.clampedAperture(state.aperture, for: activeLens)
        let ev100 = ManualExposureController.ev100(iso: Double(iso), shutterSeconds: shutterSeconds, aperture: aperture)

        // Stage 9B: Depth Pro 2 metadata uses the HardwareFocalMatcher's achieved effective focal
        // length for patent cinema lenses; legacy profiles keep the virtual 35mm target.
        let depthEffectiveFocal = activeLens?.prescription != nil
            ? (effectiveFocalLength35mm ?? clampedTarget)
            : clampedTarget
        let metadata = CaptureMetadata(
            lensID: state.lensID.isEmpty ? (activeLens?.id ?? "unknown") : state.lensID,
            lensEngraving: activeLens?.engravingLabel ?? state.lensID,
            exifFocalLength35mm: depthEffectiveFocal,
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
            flashMode: requestedFlash,
            lensSupportsDepthData: activeDescriptor.capabilities.supportsDepthData
        )
        return try await captureValidated(
            request: request,
            descriptor: activeDescriptor,
            on: device,
            metadata: metadata
        )
    }

    /// Atomic capture transaction on `CameraSessionQueue`: verifies `session.isRunning` + photo
    /// output video connection, synchronizes `photoOutput.maxPhotoDimensions` to an exact active
    /// format member, refreshes capabilities, builds validated settings AND invokes
    /// `capturePhoto(with:delegate:)` inside ONE serial-queue closure. No actor reentrancy or
    /// concurrent session reconfiguration can interleave between validation and capture.
    private func captureValidated(
        request: CapturePipelineRequest,
        descriptor: PhysicalLensDescriptor,
        on device: AVCaptureDevice,
        metadata: CaptureMetadata
    ) async throws -> CapturedFramePayload {
        let sessionBox = self.sessionBox
        let pipelineBox = QueueConfinedBox(pipeline)
        let deviceBox = QueueConfinedBox(device)
        let descriptorBox = QueueConfinedBox(descriptor)
        let requestBox = QueueConfinedBox(request)
        let metadataBox = QueueConfinedBox(metadata)
        let sessionQueue = self.sessionQueue
        let captureIDBox = CaptureIDBox()

        do {
            let payload: CapturedFramePayload = try await withCheckedThrowingContinuation { continuation in
                Task {
                    do {
                        _ = try await sessionQueue.run {
                            let session = sessionBox.value
                            let pipeline = pipelineBox.value
                            let target = deviceBox.value
                            guard session.isRunning else {
                                throw CameraError.captureFailed("The capture session is not running.")
                            }
                            guard let connection = pipeline.photoOutput.connection(with: .video),
                                  connection.isActive else {
                                throw CameraError.captureFailed("The photo output video connection is inactive.")
                            }
                            // Resolve the LIVE physical device from the session input: if a lens
                            // switch interleaved before this serial-queue transaction, fail with a
                            // catchable error BEFORE touching photoOutput with stale format data.
                            let liveDevice = session.inputs
                                .compactMap { ($0 as? AVCaptureDeviceInput)?.device }
                                .first
                            guard let liveDevice,
                                  liveDevice.uniqueID == target.uniqueID else {
                                throw CameraError.captureFailed("The active lens changed before capture; tap the shutter again.")
                            }
                            // Hardware flash: an active torch suppresses the strobe. Force torch off
                            // before resolving/validating flash for this capture.
                            let requestedFlash = requestBox.value.flashMode
                            if requestedFlash != .off,
                               liveDevice.hasTorch,
                               liveDevice.torchMode != .off,
                               liveDevice.isTorchModeSupported(.off) {
                                _ = try? ManualExposureController.withLockedConfiguration(on: liveDevice) {
                                    liveDevice.torchMode = .off
                                }
                            }
                            // Resolve flash against the live device/output. Disable responsive capture
                            // when a strobe will fire so iOS cannot buffer/suppress the flash capture.
                            let preliminaryFlash = CaptureFlashResolver.resolve(
                                requested: requestedFlash,
                                supported: pipeline.photoOutput.supportedFlashModes,
                                hasFlash: liveDevice.hasFlash,
                                isAvailable: liveDevice.isFlashAvailable,
                                exposureMode: liveDevice.exposureMode,
                                torchMode: liveDevice.torchMode
                            )
                            if preliminaryFlash.applied != .off,
                               pipeline.photoOutput.isResponsiveCaptureEnabled {
                                session.beginConfiguration()
                                pipeline.setResponsiveCaptureEnabled(false)
                                session.commitConfiguration()
                                _ = pipeline.refreshCapabilities()
                            }
                            let supported = Self.photoDimensions(from: liveDevice.activeFormat.supportedMaxPhotoDimensions)
                            let desired = Self.targetPhotoDimensions(
                                for: requestBox.value.resolution,
                                supported: supported
                            ) ?? CameraSessionPolicy.clampedPhotoDimensions(nil, supported: supported)
                            if let desired {
                                let current = pipeline.photoOutput.maxPhotoDimensions
                                let isExactMember = supported.contains {
                                    $0.width == Int(current.width) && $0.height == Int(current.height)
                                }
                                if !isExactMember
                                    || current.width != Int32(clamping: desired.width)
                                    || current.height != Int32(clamping: desired.height) {
                                    session.beginConfiguration()
                                    _ = pipeline.syncMaxPhotoDimensions(desired, activeFormatSupported: supported)
                                    session.commitConfiguration()
                                }
                            }
                            _ = pipeline.refreshCapabilities()
                            let context = CaptureOutputContext(
                                isSessionRunning: session.isRunning,
                                isVideoConnectionActive: connection.isActive,
                                activeFormatMaxPhotoDimensions: supported,
                                videoZoomFactor: Double(liveDevice.videoZoomFactor),
                                deviceHasFlash: liveDevice.hasFlash,
                                deviceFlashAvailable: liveDevice.isFlashAvailable,
                                deviceExposureModeRawValue: liveDevice.exposureMode.rawValue,
                                deviceTorchModeRawValue: liveDevice.torchMode.rawValue
                            )
                            let settings = try pipeline.makeSettings(
                                for: requestBox.value,
                                lens: descriptorBox.value,
                                context: context
                            )
                            let activeMax = Self.largestPhotoDimension(of: liveDevice.activeFormat)
                            let outputMax = pipeline.photoOutput.maxPhotoDimensions
                            let settingsMax = settings.maxPhotoDimensions
                            AppSessionLogger.shared.log(
                                .camera,
                                "camera:photo-dims activeFormatMax=\(activeMax.width)x\(activeMax.height) outputMax=\(Int(outputMax.width))x\(Int(outputMax.height)) settingsMax=\(Int(settingsMax.width))x\(Int(settingsMax.height)) mode=\(requestBox.value.mode.rawValue) resolution=\(requestBox.value.resolution?.label ?? "none")",
                                flushImmediately: true
                            )
                            if let requested = requestBox.value.resolution,
                               requested == .mp24 || requested == .mp48 {
                                let target = Self.targetPhotoDimensions(for: requested, supported: supported)
                                let reached = target.map {
                                    Int(settingsMax.width) >= $0.width && Int(settingsMax.height) >= $0.height
                                } ?? false
                                if !reached {
                                    AppSessionLogger.shared.log(
                                        .camera,
                                        level: .error,
                                        "camera:photo-dims-mismatch requested=\(requested.label) target=\(target.map { "\($0.width)x\($0.height)" } ?? "unavailable") activeFormatMax=\(activeMax.width)x\(activeMax.height) outputMax=\(Int(outputMax.width))x\(Int(outputMax.height)) settingsMax=\(Int(settingsMax.width))x\(Int(settingsMax.height)) — explicit high-resolution capture did not reach the requested frame",
                                        flushImmediately: true
                                    )
                                }
                            }
                            let flashDecision = CaptureFlashResolver.resolve(
                                requested: requestBox.value.flashMode,
                                supported: pipeline.photoOutput.supportedFlashModes,
                                hasFlash: liveDevice.hasFlash,
                                isAvailable: liveDevice.isFlashAvailable,
                                exposureMode: liveDevice.exposureMode,
                                torchMode: liveDevice.torchMode
                            )
                            let supportedFlashList = flashDecision.supported
                                .map(\.rawValue)
                                .joined(separator: ",")
                            let flashReason = flashDecision.fallbackReason.map { " reason=\($0)" } ?? ""
                            AppSessionLogger.shared.log(
                                .capture,
                                "capture:flash requested=\(flashDecision.requested.rawValue) applied=\(flashDecision.applied.rawValue) supported=[\(supportedFlashList)] hasFlash=\(flashDecision.hasFlash) available=\(flashDecision.isAvailable) exposureMode=\(Self.exposureModeLabel(liveDevice.exposureMode)) torch=\(Self.torchModeLabel(liveDevice.torchMode)) mode=\(requestBox.value.mode.rawValue) mp=\(requestBox.value.resolution?.label ?? "default")\(flashReason)",
                                flushImmediately: true
                            )
                            captureIDBox.set(settings.uniqueID)
                            pipeline.startCapture(
                                settings: settings,
                                metadata: metadataBox.value,
                                continuation: continuation
                            )
                            return true
                        }
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
            if let captureID = captureIDBox.get() {
                pipeline.releaseDelegate(for: captureID)
            }
            return payload
        } catch {
            if let captureID = captureIDBox.get() {
                pipeline.releaseDelegate(for: captureID)
            }
            if let typed = error as? CameraError { throw typed }
            throw CameraError.captureFailed(error.localizedDescription)
        }
    }

    // MARK: - Telemetry

    func telemetrySnapshot() -> CameraTelemetry {
        makeTelemetry()
    }

    func currentGeometry() -> HardwareCameraGeometry? {
        geometry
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

    // MARK: - Session configuration (always on CameraSessionQueue)

    private struct ConfiguredSessionResult: Sendable {
        let input: QueueConfinedBox<AVCaptureDeviceInput>
        let deferredStartConfigured: Bool
    }

    /// Stage 9C fast-launch session: the device input, highest-quality 4:3 photo format,
    /// `AVCapturePhotoOutput`, exact-member `maxPhotoDimensions`, responsive capture, the
    /// non-deferred `AVCaptureVideoDataOutput` preview output and (iOS 26+) manual deferred start
    /// for the photo output are all applied in **ONE** off-main `beginConfiguration()` /
    /// `commitConfiguration()` pass before `startRunning()`.
    private func configureBaselineSession(
        baselineDevice: AVCaptureDevice,
        discovered: [AVCaptureDevice]
    ) async throws {
        let sessionBox = self.sessionBox
        let pipelineBox = QueueConfinedBox(pipeline)
        let frameBroker = self.frameBroker
        let observer = deferredStartObserver
        let rotation = videoRotationAngle
        let baselineBox = QueueConfinedBox(baselineDevice)

        let result: ConfiguredSessionResult
        do {
            result = try await sessionQueue.run {
                let session = sessionBox.value
                let pipeline = pipelineBox.value
                let target = baselineBox.value
                let input: AVCaptureDeviceInput
                do {
                    input = try AVCaptureDeviceInput(device: target)
                } catch {
                    throw CameraError.configurationFailed(
                        "Unable to open the Main Wide camera input: \(error.localizedDescription)"
                    )
                }

                session.beginConfiguration()
                var deferredStartConfigured = false
                var configFailure: CameraError?
                do {
                    if session.canSetSessionPreset(.inputPriority) {
                        session.sessionPreset = .inputPriority
                    } else if session.canSetSessionPreset(.photo) {
                        session.sessionPreset = .photo
                    }
                    guard session.canAddInput(input) else {
                        throw CameraError.configurationFailed("The capture session rejected the Main Wide camera input.")
                    }
                    session.addInput(input)
                    Self.applyBestPhotoFormat(on: target)
                    do {
                        try pipeline.attach(to: session)
                    } catch {
                        session.removeInput(input)
                        throw (error as? CameraError)
                            ?? CameraError.configurationFailed(error.localizedDescription)
                    }
                    if let clamped = Self.clampedPhotoDimensions(of: target) {
                        _ = pipeline.syncMaxPhotoDimensions(
                            clamped,
                            activeFormatSupported: Self.photoDimensions(from: target.activeFormat.supportedMaxPhotoDimensions)
                        )
                    }
                    pipeline.updateVideoRotationAngle(rotation)
                    pipeline.enableResponsiveCaptureIfSupported()
                    if pipeline.photoOutput.isDepthDataDeliverySupported {
                        pipeline.setOutputDepthDeliveryEnabled(true)
                    }
                    // Non-deferred live preview output: Metal frames start immediately.
                    frameBroker.configure(with: session)
                    if #available(iOS 26.0, *) {
                        if session.isManualDeferredStartSupported {
                            session.automaticallyRunsDeferredStart = false
                            if pipeline.photoOutput.isDeferredStartSupported {
                                pipeline.photoOutput.isDeferredStartEnabled = true
                                deferredStartConfigured = true
                            }
                            session.setDeferredStartDelegate(
                                observer.makeSessionDelegate(),
                                deferredStartDelegateCallbackQueue: CameraSessionQueue.shared.callbackQueue
                            )
                        }
                    }
                } catch let error as CameraError {
                    configFailure = error
                } catch {
                    configFailure = CameraError.configurationFailed(error.localizedDescription)
                }
                session.commitConfiguration()
                if let configFailure { throw configFailure }
                return ConfiguredSessionResult(
                    input: QueueConfinedBox(input),
                    deferredStartConfigured: deferredStartConfigured
                )
            }
        } catch let error as CameraError {
            throw error
        } catch {
            throw CameraError.configurationFailed(error.localizedDescription)
        }

        device = baselineDevice
        deviceInput = result.input.value
        activePhysicalLensID = baselineDevice.uniqueID
        didUseSafeFallback = false
        deferredStartEnabled = result.deferredStartConfigured
        deferredStartArmed = false
        didTriggerDeferredStart = false
        deferredStartCompleted = !result.deferredStartConfigured
        buildCatalog(discovered: discovered, activeDevice: baselineDevice)
        isConfigured = true
    }

    /// Automatic safe fallback: `sessionPreset = .photo` + default Main Wide
    /// (`.builtInWideAngleCamera`), ProRAW/depth reset, video-data histogram tap detached.
    private func recoverWithSafeSession(discovered: [AVCaptureDevice]) async throws {
        guard let fallbackDevice = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back)
            ?? discovered.first(where: { HardwareLensCatalog.kind(for: $0) == .wide })
            ?? discovered.first else {
            throw CameraError.cameraUnavailable
        }
        let sessionBox = self.sessionBox
        let pipelineBox = QueueConfinedBox(pipeline)
        let frameBroker = self.frameBroker
        let rotation = videoRotationAngle
        let fallbackBox = QueueConfinedBox(fallbackDevice)

        let result: ConfiguredSessionResult
        do {
            result = try await sessionQueue.run {
                let session = sessionBox.value
                let pipeline = pipelineBox.value
                let target = fallbackBox.value
                let input: AVCaptureDeviceInput
                do {
                    input = try AVCaptureDeviceInput(device: target)
                } catch {
                    throw CameraError.configurationFailed(
                        "Unable to open the default Main Wide camera: \(error.localizedDescription)"
                    )
                }

                session.beginConfiguration()
                defer { session.commitConfiguration() }
                // Safe rollback preset: `.photo` lets AVFoundation pick a compatible format.
                if session.canSetSessionPreset(.photo) {
                    session.sessionPreset = .photo
                }
                // Detach the aggressive unified video-data output and drop every previous input.
                frameBroker.detach(from: session)
                for existing in session.inputs {
                    session.removeInput(existing)
                }
                session.outputs.forEach { output in
                    if output !== pipeline.photoOutput {
                        session.removeOutput(output)
                    }
                }
                if !session.outputs.contains(pipeline.photoOutput) {
                    do {
                        try pipeline.attach(to: session)
                    } catch {
                        throw CameraError.configurationFailed("The safe photo output was rejected by the capture session.")
                    }
                }
                pipeline.prepareForSafeFallback()
                guard session.canAddInput(input) else {
                    throw CameraError.configurationFailed("The fallback Main Wide camera was rejected by the capture session.")
                }
                session.addInput(input)
                pipeline.updateVideoRotationAngle(rotation)
                if #available(iOS 26.0, *) {
                    // Safe recovery is a fresh configuration: leave deferred start off and let
                    // the session manage output startup automatically so captures never wait on
                    // a deferred output with no pending trigger.
                    if session.isManualDeferredStartSupported {
                        session.automaticallyRunsDeferredStart = true
                    }
                    if pipeline.photoOutput.isDeferredStartSupported {
                        pipeline.photoOutput.isDeferredStartEnabled = false
                    }
                    session.setDeferredStartDelegate(nil, deferredStartDelegateCallbackQueue: nil)
                }
                frameBroker.configure(with: session)
                return ConfiguredSessionResult(input: QueueConfinedBox(input), deferredStartConfigured: false)
            }
        } catch let error as CameraError {
            throw error
        } catch {
            throw CameraError.configurationFailed(error.localizedDescription)
        }

        device = fallbackDevice
        deviceInput = result.input.value
        activePhysicalLensID = fallbackDevice.uniqueID
        hardwareDepthExperimentEnabled = false
        hardwareDepthAvailability = .disabled
        deviceBeforeHardwareDepth = nil
        activePhysicalLensIDBeforeHardwareDepth = nil
        didUseSafeFallback = true
        deferredStartEnabled = false
        deferredStartArmed = false
        didTriggerDeferredStart = false
        deferredStartCompleted = true
        buildCatalog(discovered: discovered, activeDevice: fallbackDevice)
        isConfigured = true
    }

    /// Derives `devicesByID`, `catalog`, `geometry` and photo-output capabilities for the
    /// active physical lens after a baseline configuration / safe recovery commit.
    private func buildCatalog(discovered: [AVCaptureDevice], activeDevice: AVCaptureDevice) {
        var map: [String: AVCaptureDevice] = [:]
        var descriptors: [PhysicalLensDescriptor] = []
        for candidate in discovered {
            map[candidate.uniqueID] = candidate
            descriptors.append(HardwareLensCatalog.inspect(candidate))
        }
        if map[activeDevice.uniqueID] == nil {
            map[activeDevice.uniqueID] = activeDevice
            descriptors.append(HardwareLensCatalog.inspect(activeDevice))
        }
        devicesByID = map
        catalog = descriptors
        sortCatalog()
        updateActiveDescriptorCapabilities()
        geometry = makePhysicalGeometry(for: activePhysicalLens(), device: activeDevice)
    }

    /// Highest photo-quality **full-sensor 4:3 photo format** on the device (48MP-class 4:3 on
    /// modern Pro iPhones), never a pre-cropped 16:9 video format. 4:3 is the sensor's native
    /// still-photo field of view, so 24mm (1×) framing matches Apple's Camera FOV exactly.
    private static func bestPhotoFormat(for target: AVCaptureDevice) -> AVCaptureDevice.Format? {
        let currentDim = largestPhotoDimension(of: target.activeFormat)
        let currentCount = max(currentDim.pixelCount, formatPixelCount(target.activeFormat))
        let currentIs43 = isFullSensor4By3(target.activeFormat)
        let highestQuality = target.formats.filter(\.isHighestPhotoQualitySupported)
        let fourThreeHighest = highestQuality.filter(isFullSensor4By3)
        let fourThreeAll = target.formats.filter(isFullSensor4By3)
        let candidates: [AVCaptureDevice.Format]
        if !fourThreeHighest.isEmpty {
            candidates = fourThreeHighest
        } else if !fourThreeAll.isEmpty {
            candidates = fourThreeAll
        } else {
            candidates = highestQuality
        }
        guard let best = candidates.max(by: {
            let lhs = max(largestPhotoDimension(of: $0).pixelCount, formatPixelCount($0))
            let rhs = max(largestPhotoDimension(of: $1).pixelCount, formatPixelCount($1))
            if lhs != rhs { return lhs < rhs }
            return !$0.isHighestPhotoQualitySupported && $1.isHighestPhotoQualitySupported
        }) else { return nil }
        let bestDim = largestPhotoDimension(of: best)
        let bestCount = max(bestDim.pixelCount, formatPixelCount(best))
        let bestIs43 = isFullSensor4By3(best)
        guard bestDim.isValid || bestCount > 0 else { return nil }
        let isBetter = bestCount > currentCount
            || (!target.activeFormat.isHighestPhotoQualitySupported && bestCount >= currentCount)
            || (!currentIs43 && bestIs43 && bestCount >= currentCount)
        guard isBetter, best != target.activeFormat else { return nil }
        return best
    }

    /// `true` when the format's frame is the sensor's native 4:3 still aspect.
    private static func isFullSensor4By3(_ format: AVCaptureDevice.Format) -> Bool {
        let dimension = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        guard dimension.width > 0, dimension.height > 0 else { return false }
        let long = Double(max(dimension.width, dimension.height))
        let short = Double(min(dimension.width, dimension.height))
        return abs(long / short - 4.0 / 3.0) <= 0.06
    }

    private static func formatPixelCount(_ format: AVCaptureDevice.Format) -> Int {
        let dimension = CMVideoFormatDescriptionGetDimensions(format.formatDescription)
        return max(Int(dimension.width), 0) * max(Int(dimension.height), 0)
    }

    /// Chooses the highest photo-quality format (48MP-capable on modern Pro iPhones) from the
    /// device's format list when it offers more resolution than the current format.
    /// Called with `sessionPreset == .inputPriority` so the format assignment is legal.
    private static func applyBestPhotoFormat(on target: AVCaptureDevice) {
        guard let best = bestPhotoFormat(for: target) else { return }
        do {
            try target.lockForConfiguration()
            target.activeFormat = best
            target.unlockForConfiguration()
        } catch {
            // Keep the active format if the device rejects the switch; the session still starts.
        }
    }

    /// Every valid frame size advertised by a format, as pure `PhotoDimensions`.
    private static func photoDimensions(from dimensions: [CMVideoDimensions]) -> [PhotoDimensions] {
        dimensions.compactMap { dimension in
            let width = Int(dimension.width)
            let height = Int(dimension.height)
            return width > 0 && height > 0 ? PhotoDimensions(width: width, height: height) : nil
        }
    }

    private static func largestPhotoDimension(of format: AVCaptureDevice.Format) -> PhotoDimensions {
        let supported = photoDimensions(from: format.supportedMaxPhotoDimensions)
        var best = PhotoDimensions(width: 0, height: 0)
        for candidate in supported where candidate.isValid && candidate.pixelCount > best.pixelCount {
            best = candidate
        }
        return best
    }

    /// Clamps the largest supported photo frame to an exact member of
    /// `device.activeFormat.supportedMaxPhotoDimensions` via `CameraSessionPolicy`.
    private static func clampedPhotoDimensions(of device: AVCaptureDevice) -> PhotoDimensions? {
        let supported = photoDimensions(from: device.activeFormat.supportedMaxPhotoDimensions)
        return CameraSessionPolicy.clampedPhotoDimensions(nil, supported: supported)
    }

    /// Minimum full photo frame size required to honour each explicit resolution class
    /// (48MP ≥ `8064×6048`, 24MP ≥ `5712×4284`, 12MP ≥ ~12MP class).
    nonisolated static func minimumPhotoDimensions(
        for resolution: CaptureProcessingMode.Resolution
    ) -> PhotoDimensions {
        switch resolution {
        case .mp12: PhotoDimensions(width: 4000, height: 3000)
        case .mp24: PhotoDimensions(width: 5712, height: 4284)
        case .mp48: PhotoDimensions(width: 8064, height: 6048)
        }
    }

    /// Resolves the exact `PhotoDimensions` (later `CMVideoDimensions`) that must be set on
    /// `photoOutput.maxPhotoDimensions` and `photoSettings.maxPhotoDimensions` for `resolution`.
    /// Returns `nil` when `supported` has no frame large enough for the requested class.
    nonisolated static func targetPhotoDimensions(
        for resolution: CaptureProcessingMode.Resolution?,
        supported: [PhotoDimensions]
    ) -> PhotoDimensions? {
        let valid = supported.filter(\.isValid)
        guard !valid.isEmpty else { return nil }
        guard let resolution else {
            return CameraSessionPolicy.clampedPhotoDimensions(nil, supported: valid)
        }
        let minimum = minimumPhotoDimensions(for: resolution)
        let candidates = valid.filter { $0.width >= minimum.width && $0.height >= minimum.height }
        guard !candidates.isEmpty else { return nil }
        return candidates.sorted { lhs, rhs in
            let lhsExact = lhs.resolutionClass == resolution
            let rhsExact = rhs.resolutionClass == resolution
            if lhsExact != rhsExact { return lhsExact }
            let lhsRatio = Double(lhs.longEdge) / Double(max(lhs.shortEdge, 1))
            let rhsRatio = Double(rhs.longEdge) / Double(max(rhs.shortEdge, 1))
            let lhs43 = abs(lhsRatio - 4.0 / 3.0) < 0.08
            let rhs43 = abs(rhsRatio - 4.0 / 3.0) < 0.08
            if lhs43 != rhs43 { return lhs43 }
            if lhs.pixelCount != rhs.pixelCount { return lhs.pixelCount < rhs.pixelCount }
            return lhs.id < rhs.id
        }.first
    }

    /// Exact `CMVideoDimensions` mirror of `targetPhotoDimensions(for:supported:)` for
    /// `photoOutput.maxPhotoDimensions` / `photoSettings.maxPhotoDimensions`.
    nonisolated static func targetCMVideoDimensions(
        for resolution: CaptureProcessingMode.Resolution?,
        supported: [PhotoDimensions]
    ) -> CMVideoDimensions? {
        guard let dims = targetPhotoDimensions(for: resolution, supported: supported) else {
            return nil
        }
        return CMVideoDimensions(
            width: Int32(clamping: dims.width),
            height: Int32(clamping: dims.height)
        )
    }

    /// Best device format whose `supportedMaxPhotoDimensions` actually contains a frame for
    /// `resolution`. Prefers highest-photo-quality, full-sensor 4:3 formats with the exact class.
    private static func bestPhotoFormat(
        on device: AVCaptureDevice,
        supporting resolution: CaptureProcessingMode.Resolution
    ) -> AVCaptureDevice.Format? {
        let candidates = device.formats.filter { format in
            let supported = photoDimensions(from: format.supportedMaxPhotoDimensions)
            return targetPhotoDimensions(for: resolution, supported: supported) != nil
        }
        func score(_ format: AVCaptureDevice.Format) -> (Int, Int, Int, Int, Int) {
            let supported = photoDimensions(from: format.supportedMaxPhotoDimensions)
            let target = targetPhotoDimensions(for: resolution, supported: supported)
            let exact = target?.resolutionClass == resolution ? 1 : 0
            return (
                format.isHighestPhotoQualitySupported ? 1 : 0,
                isFullSensor4By3(format) ? 1 : 0,
                exact,
                largestPhotoDimension(of: format).pixelCount,
                formatPixelCount(format)
            )
        }
        return candidates.max { lhs, rhs in
            let l = score(lhs)
            let r = score(rhs)
            if l.0 != r.0 { return l.0 < r.0 }
            if l.1 != r.1 { return l.1 < r.1 }
            if l.2 != r.2 { return l.2 < r.2 }
            if l.3 != r.3 { return l.3 < r.3 }
            return l.4 < r.4
        }
    }

    private struct FormatChangeOutcome: Sendable {
        let changed: Bool
        let detachedDepth: Bool
        let reattachedDepth: Bool
    }

    /// Picks the best photo format that supports both `resolution` and `AVCaptureDepthDataOutput`.
    private static func bestDepthFormat(
        on device: AVCaptureDevice,
        supporting resolution: CaptureProcessingMode.Resolution
    ) -> AVCaptureDevice.Format? {
        let candidates = device.formats.filter { format in
            guard !format.supportedDepthDataFormats.isEmpty else { return false }
            let supported = photoDimensions(from: format.supportedMaxPhotoDimensions)
            return targetPhotoDimensions(for: resolution, supported: supported) != nil
        }
        return candidates.max { lhs, rhs in
            let l = max(largestPhotoDimension(of: lhs).pixelCount, formatPixelCount(lhs))
            let r = max(largestPhotoDimension(of: rhs).pixelCount, formatPixelCount(rhs))
            if l != r { return l < r }
            return !lhs.isHighestPhotoQualitySupported && rhs.isHighestPhotoQualitySupported
        }
    }

    /// Ensures `device.activeFormat` + `photoOutput.maxPhotoDimensions` + responsive capture and
    /// prepared settings match the requested `12MP` / `24MP` / `48MP` class. Explicit 24MP / 48MP
    /// switches `activeFormat` (inside `beginConfiguration()/commitConfiguration()`) to a format
    /// whose `supportedMaxPhotoDimensions` contains the target, disables responsive capture (iOS
    /// can silently downgrade high-resolution requests to 12MP otherwise), and syncs
    /// `photoOutput.maxPhotoDimensions` to the exact supported frame. When Approach 3 hardware
    /// depth is active, the depth output is detached before any `activeFormat` mutation (avoids
    /// the uncatchable Obj-C `NSInvalidArgumentException`) and reattached only for processed HEIF
    /// 12MP depth-capable formats. Returns `true` when the active format changed so the caller can
    /// re-clamp manual exposure to the new format limits.
    private func ensureCaptureFormat(
        for resolution: CaptureProcessingMode.Resolution?,
        mode: CaptureProcessingMode,
        descriptor: PhysicalLensDescriptor?
    ) async -> Bool {
        let target = resolution ?? .mp12
        let sessionBox = self.sessionBox
        let pipelineBox = QueueConfinedBox(pipeline)
        let descriptorBox = QueueConfinedBox(descriptor)
        let frameBroker = self.frameBroker
        let hardwareDepthActive = hardwareDepthExperimentEnabled
        let hardwareCompatible = HardwareDepthCompatibility.isFormatCompatible(mode: mode, resolution: target)
        let flash = flashMode
        let outcome: FormatChangeOutcome? = try? await sessionQueue.run {
            let session = sessionBox.value
            let pipeline = pipelineBox.value
            guard session.isRunning,
                  let liveDevice = session.inputs
                      .compactMap({ ($0 as? AVCaptureDeviceInput)?.device })
                      .first,
                  let connection = pipeline.photoOutput.connection(with: .video),
                  connection.isActive else {
                return FormatChangeOutcome(changed: false, detachedDepth: false, reattachedDepth: false)
            }
            let currentFormat = liveDevice.activeFormat
            let currentSupported = Self.photoDimensions(from: currentFormat.supportedMaxPhotoDimensions)
            let currentTarget = Self.targetPhotoDimensions(for: target, supported: currentSupported)
            let currentFormatSupportsDepth = !currentFormat.supportedDepthDataFormats.isEmpty
            var candidateFormat: AVCaptureDevice.Format? = currentTarget == nil
                ? Self.bestPhotoFormat(on: liveDevice, supporting: target)
                : nil
            if hardwareDepthActive, hardwareCompatible,
               currentTarget == nil || !currentFormatSupportsDepth {
                if let depthFormat = Self.bestDepthFormat(on: liveDevice, supporting: target) {
                    candidateFormat = depthFormat
                }
            }
            let nextFormat = candidateFormat ?? currentFormat
            let formatWillChange = candidateFormat != nil && candidateFormat != currentFormat
            let depthAttached = frameBroker.depthAttached
            let nextFormatSupportsDepth = !nextFormat.supportedDepthDataFormats.isEmpty
            let willDetachDepth = depthAttached
                && (formatWillChange || !hardwareDepthActive || !hardwareCompatible)
            let willAttachDepth = hardwareDepthActive
                && hardwareCompatible
                && nextFormatSupportsDepth
                && (!depthAttached || willDetachDepth)
            let isHighResolution = target == .mp24 || target == .mp48
            // Strobe flash captures keep responsive capture off so iOS never buffers/suppresses the
            // flash frame; non-flash 12MP keeps the fast responsive path.
            let wantsResponsive = !isHighResolution && flash == .off
            let responsiveNeedsChange = pipeline.photoOutput.isResponsiveCaptureSupported
                && pipeline.photoOutput.isResponsiveCaptureEnabled != wantsResponsive
            let resultingSupported = Self.photoDimensions(
                from: nextFormat.supportedMaxPhotoDimensions
            )
            let desiredDimensions = currentTarget
                ?? Self.targetPhotoDimensions(for: target, supported: resultingSupported)
            let outputDims = pipeline.photoOutput.maxPhotoDimensions
            let dimsNeedSync = desiredDimensions.map {
                Int(outputDims.width) != $0.width || Int(outputDims.height) != $0.height
            } ?? false
            guard formatWillChange || responsiveNeedsChange || dimsNeedSync || willDetachDepth || willAttachDepth else {
                return FormatChangeOutcome(changed: false, detachedDepth: false, reattachedDepth: false)
            }

            session.beginConfiguration()
            var detachedDepth = false
            var reattachedDepth = false
            if willDetachDepth, frameBroker.depthAttached {
                frameBroker.detachDepth(from: session)
                detachedDepth = true
            }
            if formatWillChange, let newFormat = candidateFormat {
                if session.canSetSessionPreset(.inputPriority) {
                    session.sessionPreset = .inputPriority
                }
                do {
                    try liveDevice.lockForConfiguration()
                    liveDevice.activeFormat = newFormat
                    if let depthFormat = newFormat.supportedDepthDataFormats.first {
                        liveDevice.activeDepthDataFormat = depthFormat
                    }
                    liveDevice.unlockForConfiguration()
                } catch {
                    // Keep the active format if the device rejects the switch; telemetry below
                    // surfaces the resulting dimensions, and a loud error records the failure.
                    AppSessionLogger.shared.log(
                        .camera,
                        level: .error,
                        "camera:photo-format-failed target=\(target.label) reason=\(error.localizedDescription)",
                        flushImmediately: true
                    )
                }
            }
            let finalFormat = liveDevice.activeFormat
            if hardwareDepthActive, hardwareCompatible, !frameBroker.depthAttached,
               !finalFormat.supportedDepthDataFormats.isEmpty {
                if let depthFormat = finalFormat.supportedDepthDataFormats.first {
                    try? liveDevice.lockForConfiguration()
                    liveDevice.activeDepthDataFormat = depthFormat
                    liveDevice.unlockForConfiguration()
                }
                reattachedDepth = frameBroker.configureDepth(with: session)
            }
            if responsiveNeedsChange {
                pipeline.setResponsiveCaptureEnabled(wantsResponsive)
            }
            let finalSupported = Self.photoDimensions(from: liveDevice.activeFormat.supportedMaxPhotoDimensions)
            let finalTarget = Self.targetPhotoDimensions(for: target, supported: finalSupported)
            if let finalTarget {
                _ = pipeline.syncMaxPhotoDimensions(finalTarget, activeFormatSupported: finalSupported)
            }
            session.commitConfiguration()
            _ = pipeline.refreshCapabilities()
            let didChangeFormat = liveDevice.activeFormat != currentFormat
            if let descriptor = descriptorBox.value {
                let context = CaptureOutputContext(
                    isSessionRunning: session.isRunning,
                    isVideoConnectionActive: connection.isActive,
                    activeFormatMaxPhotoDimensions: finalSupported,
                    videoZoomFactor: Double(liveDevice.videoZoomFactor),
                    deviceHasFlash: liveDevice.hasFlash,
                    deviceFlashAvailable: liveDevice.isFlashAvailable,
                    deviceExposureModeRawValue: liveDevice.exposureMode.rawValue,
                    deviceTorchModeRawValue: liveDevice.torchMode.rawValue
                )
                let request = CapturePipelineRequest(
                    mode: mode,
                    resolution: target,
                    flashMode: flash,
                    lensSupportsDepthData: descriptor.capabilities.supportsDepthData
                )
                if let settings = try? pipeline.makeSettings(
                    for: request,
                    lens: descriptor,
                    context: context
                ) {
                    pipeline.preparePhotoSettings(settings)
                } else {
                    pipeline.clearPreparedPhotoSettings()
                }
            }
            let activeMax = Self.largestPhotoDimension(of: liveDevice.activeFormat)
            let syncedOutput = pipeline.photoOutput.maxPhotoDimensions
            AppSessionLogger.shared.log(
                .camera,
                "camera:photo-format target=\(target.label) formatChanged=\(didChangeFormat) activeFormatMax=\(activeMax.width)x\(activeMax.height) outputMax=\(Int(syncedOutput.width))x\(Int(syncedOutput.height)) responsive=\(pipeline.photoOutput.isResponsiveCaptureEnabled) mode=\(mode.rawValue)",
                flushImmediately: true
            )
            return FormatChangeOutcome(
                changed: didChangeFormat,
                detachedDepth: detachedDepth,
                reattachedDepth: reattachedDepth
            )
        }
        guard let outcome else { return false }
        if outcome.detachedDepth, !outcome.reattachedDepth {
            hardwareDepthAvailability = .unsupportedFormat("depth output detached for incompatible capture format")
        } else if outcome.reattachedDepth {
            hardwareDepthAvailability = .ready
        }
        return outcome.changed
    }

    private struct DeviceActivationResult: Sendable {
        let input: QueueConfinedBox<AVCaptureDeviceInput>
        let inspected: PhysicalLensDescriptor
    }

    /// Switches the capture session to another physical lens on the camera session queue.
    private func activatePhysicalDevice(_ target: AVCaptureDevice) async throws {
        if target.uniqueID == device?.uniqueID {
            return
        }
        guard !isCaptureInFlight else {
            throw CameraError.captureFailed("A capture is in progress; try again.")
        }
        let sessionBox = self.sessionBox
        let pipelineBox = QueueConfinedBox(pipeline)
        let targetBox = QueueConfinedBox(target)
        let previousInputBox = deviceInput.map { QueueConfinedBox($0) }
        let rotation = videoRotationAngle
        let frameBroker = self.frameBroker
        let shouldDetachHardwareDepth = hardwareDepthExperimentEnabled

        let result: DeviceActivationResult
        do {
            result = try await sessionQueue.run {
                let session = sessionBox.value
                let pipeline = pipelineBox.value
                let newDevice = targetBox.value
                let previousInput = previousInputBox?.value
                let newInput: AVCaptureDeviceInput
                do {
                    newInput = try AVCaptureDeviceInput(device: newDevice)
                } catch {
                    throw CameraError.configurationFailed(
                        "Unable to open the \(HardwareLensCatalog.kind(for: newDevice).displayName) camera input."
                    )
                }

                session.beginConfiguration()
                defer { session.commitConfiguration() }
                // `.inputPriority` before assigning the new physical lens's activeFormat.
                if session.canSetSessionPreset(.inputPriority) {
                    session.sessionPreset = .inputPriority
                }
                if shouldDetachHardwareDepth, frameBroker.depthAttached {
                    frameBroker.detachDepth(from: session)
                }
                if let previousInput, session.inputs.contains(previousInput) {
                    session.removeInput(previousInput)
                }
                guard session.canAddInput(newInput) else {
                    if let previousInput, !session.inputs.contains(previousInput), session.canAddInput(previousInput) {
                        session.addInput(previousInput)
                    }
                    throw CameraError.configurationFailed(
                        "The capture session rejected the \(HardwareLensCatalog.kind(for: newDevice).displayName) camera input."
                    )
                }
                session.addInput(newInput)
                Self.applyBestPhotoFormat(on: newDevice)
                if let clamped = Self.clampedPhotoDimensions(of: newDevice) {
                    pipeline.prepareForActiveFormat(
                        maxPhotoDimensions: clamped,
                        activeFormatSupported: Self.photoDimensions(from: newDevice.activeFormat.supportedMaxPhotoDimensions)
                    )
                }
                pipeline.updateVideoRotationAngle(rotation)
                let inspected = HardwareLensCatalog.inspect(newDevice)
                return DeviceActivationResult(
                    input: QueueConfinedBox(newInput),
                    inspected: inspected
                )
            }
        } catch let error as CameraError {
            throw error
        } catch {
            throw CameraError.configurationFailed(error.localizedDescription)
        }

        device = target
        deviceInput = result.input.value
        activePhysicalLensID = target.uniqueID
        if shouldDetachHardwareDepth {
            hardwareDepthExperimentEnabled = false
            hardwareDepthAvailability = .lensUnsupported(LiveDepthBlockReason.hardwareFormatIncompatible.message)
            deviceBeforeHardwareDepth = nil
            activePhysicalLensIDBeforeHardwareDepth = nil
        }
        pipeline.updateVideoRotationAngle(videoRotationAngle)

        // Post-commit: probe RAW / depth capabilities for the new input + format and toggle
        // native depth delivery inside its own guaranteed configuration block.
        let depthSessionBox = self.sessionBox
        let depthPipelineBox = QueueConfinedBox(pipeline)
        _ = try? await sessionQueue.run {
            let session = depthSessionBox.value
            let pipeline = depthPipelineBox.value
            let caps = pipeline.refreshCapabilities()
            if caps.isDepthDataDeliverySupported != pipeline.isOutputDepthDeliveryEnabled {
                session.beginConfiguration()
                defer { session.commitConfiguration() }
                pipeline.setOutputDepthDeliveryEnabled(caps.isDepthDataDeliverySupported)
            }
            _ = pipeline.refreshCapabilities()
            return true
        }

        // Re-inspect the now-active lens (its active format is authoritative for resolutions) and
        // refresh RAW / depth capabilities for the new physical input.
        let refreshed = result.inspected
        if let index = catalog.firstIndex(where: { $0.id == target.uniqueID }) {
            // `inspect` starts RAW/depth capabilities at `false` and only sees the currently
            // active format's frame classes; preserve previously observed capabilities AND
            // high-resolution frame classes instead of downgrading during a lens switch/restart.
            let prior = catalog[index]
            let mergedResolutions = HardwareLensCatalog.normalizedResolutions(
                prior.photoResolutions + refreshed.photoResolutions
            )
            catalog[index] = PhysicalLensDescriptor(
                id: refreshed.id,
                kind: refreshed.kind,
                nativeFocalLength35mm: refreshed.nativeFocalLength35mm,
                opticalCropStops: refreshed.opticalCropStops,
                photoResolutions: mergedResolutions.isEmpty ? refreshed.photoResolutions : mergedResolutions,
                capabilities: refreshed.capabilities.withPhotoOutputSupport(
                    bayerRAW: refreshed.capabilities.supportsBayerRAW || prior.capabilities.supportsBayerRAW,
                    appleProRAW: refreshed.capabilities.supportsAppleProRAW || prior.capabilities.supportsAppleProRAW,
                    depthData: refreshed.capabilities.supportsDepthData || prior.capabilities.supportsDepthData
                )
            )
        } else {
            catalog.append(refreshed)
        }
        devicesByID[target.uniqueID] = target
        sortCatalog()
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
    ) async throws {
        let match = HardwareLensCatalog.bestMatch(targetFocalLength35mm: target, in: catalog)
        guard let lensID = preferredLensID ?? match?.lensID,
              let targetDevice = devicesByID[lensID] else {
            // No catalog information (should not happen on device): apply zoom on the active lens.
            if let device, let geometry {
                let mapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: target)
                lastMapping = mapping
                try? ManualExposureController.setZoomImmediately(on: device, to: 1.0)
            }
            return
        }

        try await activatePhysicalDevice(targetDevice)
        guard let activeDescriptor = activePhysicalLens() else { return }
        // Focal length is applied as the exact centered software crop shared by live view and
        // render; the physical device stays at native 1.0× so RAW sensor data is never cropped.
        if let device {
            try? ManualExposureController.setZoomImmediately(on: device, to: 1.0)
        }
        geometry = makePhysicalGeometry(for: activeDescriptor, device: device)
        if let geometry {
            lastMapping = FocalLengthMapper(geometry: geometry).map(targetFocalLength35mm: target)
        }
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
        let available = mode.availableResolutions(
            supported: descriptor.photoResolutions,
            supportsBayerRAW: supportsBayer,
            supportsAppleProRAW: supportsProRAW
        )
        let requestedOrDefault = requested ?? mode.defaultResolution(
            supported: descriptor.photoResolutions,
            supportsBayerRAW: supportsBayer,
            supportsAppleProRAW: supportsProRAW
        )
        let resolved: CaptureProcessingMode.Resolution?
        if let requestedOrDefault, available.contains(requestedOrDefault) {
            resolved = requestedOrDefault
        } else if let requestedOrDefault,
                  let fallback = mode.fallbackResolution(
                      for: requestedOrDefault,
                      supported: descriptor.photoResolutions,
                      supportsBayerRAW: supportsBayer,
                      supportsAppleProRAW: supportsProRAW
                  ) {
            resolved = fallback
        } else {
            resolved = available.first ?? requested
        }
        captureResolution = resolved
        return resolved
    }

    private func updateActiveDescriptorCapabilities() {
        // Note: `pipeline.isAppleProRAWSupportedByOutput` reflects hardware capability even while
        // Apple ProRAW is disabled for the default 12MP Bayer RAW path.
        guard let activePhysicalLensID,
              let index = catalog.firstIndex(where: { $0.id == activePhysicalLensID }) else { return }
        let caps = pipeline.capabilities
        let existing = catalog[index]
        // Keep a high-water view of the photo output's advertised frame classes and RAW / depth
        // capabilities (ProRAW support is read from the photo output so a default Bayer/12MP
        // state does not hide the explicit 24/48MP ProRAW options).
        var observed: [PhotoDimensions] = []
        if caps.maxPhotoWidth > 0, caps.maxPhotoHeight > 0 {
            observed.append(PhotoDimensions(width: caps.maxPhotoWidth, height: caps.maxPhotoHeight))
        }
        if let device {
            observed.append(contentsOf: Self.photoDimensions(from: device.activeFormat.supportedMaxPhotoDimensions))
        }
        let mergedResolutions = HardwareLensCatalog.normalizedResolutions(
            existing.photoResolutions + observed
        )
        catalog[index] = PhysicalLensDescriptor(
            id: existing.id,
            kind: existing.kind,
            nativeFocalLength35mm: existing.nativeFocalLength35mm,
            opticalCropStops: existing.opticalCropStops,
            photoResolutions: mergedResolutions.isEmpty ? existing.photoResolutions : mergedResolutions,
            capabilities: existing.capabilities.withPhotoOutputSupport(
                bayerRAW: caps.supportsBayerRAW || existing.capabilities.supportsBayerRAW,
                appleProRAW: caps.supportsAppleProRAW
                    || pipeline.isAppleProRAWSupportedByOutput
                    || existing.capabilities.supportsAppleProRAW,
                depthData: caps.isDepthDataDeliverySupported || existing.capabilities.supportsDepthData
            )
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

    private func applyCurrentStateToHardware(on device: AVCaptureDevice) async {
        if isConfigured {
            try? await aimHardware(
                atFocalLength35mm: controlState.targetFocalLength35mm,
                autoZoom: false,
                preferredLensID: nil,
                preferredZoom: nil
            )
        } else if let geometry {
            let mapping = FocalLengthMapper(geometry: geometry)
                .map(targetFocalLength35mm: controlState.targetFocalLength35mm)
            lastMapping = mapping
            // Focal length is always the software crop (1.0× hardware zoom); never double-zoom.
            try? ManualExposureController.setZoomImmediately(on: device, to: 1.0)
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
            // Lens switch / hardware restart: re-clamp ISO and shutter to the NEW active format's
            // supported range so `setExposureModeCustom` never throws on a narrower lens.
            let limits = Self.exposureLimits(for: device)
            let clamped = limits.clamp(iso: controlState.iso, shutterSeconds: controlState.shutterSeconds)
            controlState.iso = clamped.iso
            controlState.shutterSeconds = clamped.shutterSeconds
            let duration = CMTime(seconds: clamped.shutterSeconds, preferredTimescale: 1_000_000_000)
            if let applied = try? ManualExposureController.configureManualExposure(
                on: device,
                duration: duration,
                iso: clamped.iso
            ) {
                controlState.iso = applied.iso
                controlState.shutterSeconds = applied.seconds
            }
        } else {
            _ = try? ManualExposureController.configureAutoExposure(
                on: device,
                biasEV: controlState.exposureBiasEV
            )
        }
    }

    private nonisolated static func exposureModeLabel(_ mode: AVCaptureDevice.ExposureMode) -> String {
        switch mode {
        case .locked: "locked"
        case .autoExpose: "autoExpose"
        case .continuousAutoExposure: "continuousAutoExposure"
        case .custom: "custom"
        @unknown default: "unknown"
        }
    }

    private nonisolated static func torchModeLabel(_ mode: AVCaptureDevice.TorchMode) -> String {
        switch mode {
        case .off: "off"
        case .on: "on"
        case .auto: "auto"
        @unknown default: "unknown"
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
                depthAvailable: false,
                exposureLimits: activePhysicalLens()?.capabilities.exposureLimits ?? .fallback
            )
        }

        let nativeBase = activePhysicalLens()?.nativeFocalLength35mm
            ?? geometry?.wideFocalLength35mm
            ?? 24.0
        let zoomFactor = max(1.0, controlState.targetFocalLength35mm / max(nativeBase, 1.0))
        let achievedFocalMM = controlState.targetFocalLength35mm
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
            depthAvailable: pipeline.isDepthEnabled,
            exposureLimits: Self.exposureLimits(for: device)
        )
    }
}

/// Lock-protected capture-settings unique ID handoff from the atomic session-queue capture
/// transaction back to the `CameraActor` delegate-release cleanup.
private final class CaptureIDBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int64?

    func set(_ id: Int64) {
        lock.lock()
        value = id
        lock.unlock()
    }

    func get() -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}
