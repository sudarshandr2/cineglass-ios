import CoreML
import CoreVideo
import Foundation
import Metal
import Observation
import QuartzCore

/// Runtime status of the selected Live View Depth Experiment Lab approach.
enum LiveDepthRuntimeStatus: Equatable, Sendable {
    case off
    case starting
    case active
    case paused
    case blocked(LiveDepthBlockReason)
    case unavailable(String)

    var isActive: Bool { self == .active }
}

/// IMMUTABLE snapshot handed to `LivePreviewRenderer` each draw (MainActor only).
struct LiveDepthRenderSnapshot {
    let isEnabled: Bool
    let visualization: LiveDepthVisualization
    let texture: MTLTexture?
}

/// Output of one live neural depth prediction.
struct LiveDepthFrameResult: Sendable {
    let width: Int
    let height: Int
    let depthMeters: [Float]
    let inferenceMs: Double
}

/// Dedicated serial CoreML runner for the Live View Depth Experiment Lab.
///
/// Holds one loaded `MLModel` plus a **persistent** `MLState` (`w4` temporal window) across live
/// frames so consecutive inferences are temporally consistent. Every blocking CoreML call runs on
/// the existing `DepthPro2WorkerQueue` (documented serial CoreML queue). `resetState()` replaces
/// the state after a lens switch / camera resume; `unload()` drops the live model completely before
/// the Darkroom loads its high-res Tier B + Vision Matting stack.
final class LiveDepthNeuralRunner: @unchecked Sendable {
    private final class NeuralSession: @unchecked Sendable {
        var model: MLModel?
        var state: MLState?
        var inputWidth = DepthPro2CoreMLEstimator.modelInputWidth
        var inputHeight = DepthPro2CoreMLEstimator.modelInputHeight
        var loadedURL: URL?
    }

    private let session = NeuralSession()
    private let worker: DepthPro2WorkerQueue

    init(worker: DepthPro2WorkerQueue = .shared) {
        self.worker = worker
    }

    /// Loads the compiled model on the CoreML worker queue using the first function name that
    /// loads successfully (`nil` = package default function). Returns the resolved input size.
    @discardableResult
    func load(
        compiledURL: URL,
        preferredFunctionNames: [String?],
        fallbackWidth: Int,
        fallbackHeight: Int
    ) async throws -> (width: Int, height: Int, functionName: String) {
        let sessionBox = QueueConfinedBox(session)
        return try await worker.run {
            let target = sessionBox.value
            var lastError: Error?
            for functionName in preferredFunctionNames {
                do {
                    let configuration = DepthPro2CoreMLEstimator.makeConfiguration(functionName: functionName)
                    let model = try MLModel(contentsOf: compiledURL, configuration: configuration)
                    let dimensions = DepthPro2CoreMLEstimator.resolvedInputDimensions(
                        of: model,
                        fallbackWidth: fallbackWidth,
                        fallbackHeight: fallbackHeight
                    )
                    target.model = model
                    target.state = model.makeState()
                    target.inputWidth = dimensions.width
                    target.inputHeight = dimensions.height
                    target.loadedURL = compiledURL
                    return (dimensions.width, dimensions.height, functionName ?? "default")
                } catch {
                    lastError = error
                }
            }
            throw lastError ?? DepthEstimationError.inferenceFailed(
                "Could not load live depth model \(compiledURL.lastPathComponent)."
            )
        }
    }

    /// Replaces the persistent `MLState` with a fresh one (lens switch / camera resume).
    func resetState() async {
        let sessionBox = QueueConfinedBox(session)
        _ = try? await worker.run {
            let target = sessionBox.value
            if let model = target.model {
                target.state = model.makeState()
            }
            return true
        }
    }

    /// Drops the live `MLModel` and `MLState` from RAM (Darkroom open / mode off).
    func unload() async {
        let sessionBox = QueueConfinedBox(session)
        _ = try? await worker.run {
            let target = sessionBox.value
            target.state = nil
            target.model = nil
            target.loadedURL = nil
            return true
        }
    }

    /// Runs one prediction reusing the persistent `MLState`. Blocking CoreML work stays on the
    /// dedicated worker queue; only `Sendable` values cross the continuation.
    func predict(frame: LiveDepthInputFrame, focalLength35mm: Double) async throws -> LiveDepthFrameResult {
        let sessionBox = QueueConfinedBox(session)
        let rgb = frame.rgb
        return try await worker.run {
            let target = sessionBox.value
            guard let model = target.model else {
                throw DepthEstimationError.inferenceFailed("Live depth model is not loaded.")
            }
            let started = CACurrentMediaTime()
            let state: MLState?
            if let existing = target.state {
                state = existing
            } else {
                let fresh = model.makeState()
                target.state = fresh
                state = fresh
            }
            let depth = try Self.predictDepthMeters(
                model: model,
                state: state,
                rgb: rgb,
                sourceWidth: frame.width,
                sourceHeight: frame.height,
                inputWidth: target.inputWidth,
                inputHeight: target.inputHeight,
                focalLength35mm: focalLength35mm
            )
            let elapsed = (CACurrentMediaTime() - started) * 1000.0
            return LiveDepthFrameResult(
                width: depth.width,
                height: depth.height,
                depthMeters: depth.depthMeters,
                inferenceMs: elapsed
            )
        }
    }

    // MARK: - CoreML prediction (worker queue only)

    private struct DepthOutput: Sendable {
        let width: Int
        let height: Int
        let depthMeters: [Float]
    }

    private static func predictDepthMeters(
        model: MLModel,
        state: MLState?,
        rgb: [Float16],
        sourceWidth: Int,
        sourceHeight: Int,
        inputWidth: Int,
        inputHeight: Int,
        focalLength35mm: Double
    ) throws -> DepthOutput {
        _ = inputWidth
        _ = inputHeight
        let description = model.modelDescription
        let inputName: String
        let inputDescription: MLFeatureDescription
        if let frame = description.inputDescriptionsByName["frame"] {
            inputName = "frame"
            inputDescription = frame
        } else if let first = description.inputDescriptionsByName.first {
            inputName = first.key
            inputDescription = first.value
        } else {
            throw DepthEstimationError.inferenceFailed("Live depth model has no input feature.")
        }
        guard let arrayConstraint = inputDescription.multiArrayConstraint else {
            throw DepthEstimationError.inferenceFailed("Live depth model must expose a multi-array frame input.")
        }
        let shape = arrayConstraint.shape.map { $0.intValue }
        guard shape.count == 4, shape[1] == 3, shape[2] > 0, shape[3] > 0 else {
            throw DepthEstimationError.inferenceFailed("Live depth model expects a (1, 3, H, W) frame input.")
        }
        let targetHeight = shape[2]
        let targetWidth = shape[3]
        let dataType: MLMultiArrayDataType = arrayConstraint.dataType == .float16 ? .float16 : .float32
        let array = try MLMultiArray(shape: shape.map { NSNumber(value: $0) }, dataType: dataType)
        let strides = array.strides.map { $0.intValue }
        guard strides.count == 4 else {
            throw DepthEstimationError.inferenceFailed("Live depth model has unexpected input strides.")
        }
        let channelStride = strides[1]
        let rowStride = strides[2]
        let columnStride = strides[3]
        let clampedSourceW = max(sourceWidth, 1)
        let clampedSourceH = max(sourceHeight, 1)
        if dataType == .float16 {
            let pointer = array.dataPointer.assumingMemoryBound(to: Float16.self)
            for channel in 0..<3 {
                for y in 0..<targetHeight {
                    let sourceY = min(Int(Double(y) * Double(clampedSourceH) / Double(targetHeight)), clampedSourceH - 1)
                    let destinationRow = channel * channelStride + y * rowStride
                    for x in 0..<targetWidth {
                        let sourceX = min(Int(Double(x) * Double(clampedSourceW) / Double(targetWidth)), clampedSourceW - 1)
                        let sourceIndex = (sourceY * clampedSourceW + sourceX) * 3 + channel
                        let value: Float16 = sourceIndex < rgb.count ? rgb[sourceIndex] : 0
                        pointer[destinationRow + x * columnStride] = value
                    }
                }
            }
        } else {
            let pointer = array.dataPointer.assumingMemoryBound(to: Float32.self)
            for channel in 0..<3 {
                for y in 0..<targetHeight {
                    let sourceY = min(Int(Double(y) * Double(clampedSourceH) / Double(targetHeight)), clampedSourceH - 1)
                    let destinationRow = channel * channelStride + y * rowStride
                    for x in 0..<targetWidth {
                        let sourceX = min(Int(Double(x) * Double(clampedSourceW) / Double(targetWidth)), clampedSourceW - 1)
                        let sourceIndex = (sourceY * clampedSourceW + sourceX) * 3 + channel
                        let value: Float = sourceIndex < rgb.count ? Float(rgb[sourceIndex]) : 0
                        pointer[destinationRow + x * columnStride] = value
                    }
                }
            }
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(multiArray: array)])
        let prediction: MLFeatureProvider
        if let state {
            prediction = try model.prediction(from: provider, using: state)
        } else {
            prediction = try model.prediction(from: provider)
        }
        let outputName: String
        if description.outputDescriptionsByName["inverse_depth"] != nil {
            outputName = "inverse_depth"
        } else if let first = description.outputDescriptionsByName.first {
            outputName = first.key
        } else {
            throw DepthEstimationError.inferenceFailed("Live depth model has no output feature.")
        }
        guard let feature = prediction.featureValue(for: outputName),
              let output = feature.multiArrayValue else {
            throw DepthEstimationError.inferenceFailed("Live depth model omitted its multi-array depth output.")
        }
        let outShape = output.shape.map { $0.intValue }
        guard outShape.count >= 2 else {
            throw DepthEstimationError.inferenceFailed("Live depth output rank is invalid.")
        }
        let outHeight = outShape[outShape.count - 2]
        let outWidth = outShape[outShape.count - 1]
        guard outWidth > 0, outHeight > 0 else {
            throw DepthEstimationError.inferenceFailed("Live depth output dimensions are zero.")
        }
        let focalLengthPxModel = max(focalLength35mm / 36.0, 0.1) * Double(outWidth)
        let outStrides = output.strides.map { $0.intValue }
        var depth = [Float](repeating: 0, count: outWidth * outHeight)
        if outStrides.count >= 2, output.dataType == .float16 {
            let strideH = outStrides[outStrides.count - 2]
            let strideW = outStrides[outStrides.count - 1]
            let pointer = output.dataPointer.assumingMemoryBound(to: Float16.self)
            for y in 0..<outHeight {
                let row = y * strideH
                for x in 0..<outWidth {
                    let normalized = Double(Float(pointer[row + x * strideW]))
                    let meters = DepthPro2CoreMLEstimator.metricDepthMeters(
                        normalizedInverseDepth: Float(normalized),
                        modelWidth: outWidth,
                        focalLengthPx: focalLengthPxModel
                    )
                    depth[y * outWidth + x] = Float(meters)
                }
            }
        } else if outStrides.count >= 2, output.dataType == .float32 {
            let strideH = outStrides[outStrides.count - 2]
            let strideW = outStrides[outStrides.count - 1]
            let pointer = output.dataPointer.assumingMemoryBound(to: Float32.self)
            for y in 0..<outHeight {
                let row = y * strideH
                for x in 0..<outWidth {
                    let normalized = pointer[row + x * strideW]
                    let meters = DepthPro2CoreMLEstimator.metricDepthMeters(
                        normalizedInverseDepth: normalized,
                        modelWidth: outWidth,
                        focalLengthPx: focalLengthPxModel
                    )
                    depth[y * outWidth + x] = Float(meters)
                }
            }
        } else {
            throw DepthEstimationError.inferenceFailed("Unsupported live depth output data type.")
        }
        return DepthOutput(width: outWidth, height: outHeight, depthMeters: depth)
    }
}

/// Canonical coordinator for the Live View Depth Experiment Lab (Settings → Live View Depth).
///
/// * Strict no-fallback: every request goes through `LiveDepthSelectionPolicy`; a missing model
///   or incompatible hardware format is logged and blocked — never silently substituted.
/// * Approaches 1 & 2 run on the dedicated `LiveDepthNeuralRunner` with **latest-frame-wins**
///   frame dropping (`LatestFrameGate`) so the 60 fps viewfinder never stalls, reusing a
///   persistent `w4` `MLState` that resets on lens switch / camera resume.
/// * Approach 3 consumes `LiveFrameBroker.depthStream()` (`AVCaptureDepthDataOutput` → `r32Float`
///   Metal texture) and never falls back to a neural model.
/// * `handleCameraPause(reason:)` unloads the live neural model when a full-screen cover
///   fires, freeing RAM for Edit/Export Depth Pro 2 + Vision Matting + Optical23.
@MainActor
@Observable
final class LiveDepthCoordinator {
    static let shared = LiveDepthCoordinator()

    private(set) var mode: LiveDepthApproach
    private(set) var visualization: LiveDepthVisualization
    private(set) var showsTelemetryPill: Bool
    private(set) var status: LiveDepthRuntimeStatus = .off
    private(set) var statusMessage: String?
    private(set) var hardwareNotice: String?
    private(set) var hardwareDeviceAvailable: Bool = false
    private(set) var hardwareFormatCompatible: Bool = true
    private(set) var depthTexture: MTLTexture?
    private(set) var depthAvailable = false
    private(set) var telemetry = LiveDepthTelemetrySnapshot.idle
    private(set) var lastBlockedReason: LiveDepthBlockReason?
    /// `true` while a background capture render owns the GPU/ANE (Depth Pro 2 export depth,
    /// Optical23, Spectral V3/V4): live neural inference is paused and the last depth texture
    /// stays displayed so the viewfinder never flickers.
    private(set) var isPausedForCaptureRender = false

    @ObservationIgnored private var camera: CameraActor?
    @ObservationIgnored private var broker: LiveFrameBroker?
    @ObservationIgnored private let runner = LiveDepthNeuralRunner()
    @ObservationIgnored private let device: MTLDevice?
    @ObservationIgnored private var modeController: LiveDepthModeController
    @ObservationIgnored private var activationTask: Task<Void, Never>?
    @ObservationIgnored private var frameTask: Task<Void, Never>?
    @ObservationIgnored private var hardwareTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var inferenceGate = LatestFrameGate()
    @ObservationIgnored private var sessionState = LiveDepthSessionState()
    @ObservationIgnored private var pendingFrame: LiveDepthInputFrame?
    @ObservationIgnored private var lastResultTimestamp: TimeInterval?
    @ObservationIgnored private var smoothedFPS: Double = 0
    @ObservationIgnored private var lastFrameLogTime: TimeInterval = 0
    @ObservationIgnored private var lastThermalPausedLogged = false
    @ObservationIgnored private var hardwareConfigured = false
    @ObservationIgnored private var hardwareDeviceUnsupported = false
    @ObservationIgnored private var hardwareAutoEnableAttempted = false
    /// Bumped on every capture-render pause/resume so a prediction started before the pause can
    /// never overwrite the display or touch the `LatestFrameGate` owned by post-resume inference.
    @ObservationIgnored private var inferencePauseEpoch = 0
    @ObservationIgnored private var hardwareDisableTask: Task<Void, Never>?
    @ObservationIgnored private var retainedHardwareDepthImage: CVMetalTexture?
    @ObservationIgnored private var currentFocalLengthMm: Double = 24.0
    /// Latest neural depth buffer (meters) kept on the MainActor so tap-to-focus can sample the
    /// exact live focus plane at the mapped preview UV without reading back the GPU texture.
    @ObservationIgnored private var lastNeuralDepth: (width: Int, height: Int, depthMeters: [Float])?
    /// Settings suite backing every persisted mode / visualization / telemetry-pill write.
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let persistedMode = LiveDepthExperimentSettings.loadMode(from: defaults)
        self.mode = persistedMode
        self.visualization = LiveDepthExperimentSettings.loadVisualization(from: defaults)
        self.showsTelemetryPill = LiveDepthExperimentSettings.loadTelemetryPill(from: defaults)
        self.device = MTLCreateSystemDefaultDevice()
        self.modeController = LiveDepthModeController(mode: persistedMode)
        self.telemetry = LiveDepthTelemetrySnapshot(approach: persistedMode)
        if persistedMode != .off {
            self.status = .paused
        }
    }

    // MARK: - Binding

    /// Binds the running camera / frame broker and (re)activates the persisted approach after
    /// launch or camera resume.
    func attachCamera(_ camera: CameraActor, formatCompatible: Bool) {
        self.camera = camera
        self.broker = camera.frameBroker
        self.hardwareDeviceAvailable = CameraActor.hardwareDepthDeviceAvailable()
        self.hardwareFormatCompatible = formatCompatible
        guard mode != .off else { return }
        activate(mode, resetTemporalState: true)
    }

    /// Camera resumed after background / Darkroom dismissal: reset temporal state and reactivate.
    func handleCameraResumed(formatCompatible: Bool) {
        self.hardwareFormatCompatible = formatCompatible
        self.hardwareDeviceAvailable = CameraActor.hardwareDepthDeviceAvailable()
        guard mode != .off else { return }
        if mode.isNeural, sessionState.resetTemporalState(reason: "camera-resume") {
            AppSessionLogger.shared.log(
                .depth,
                "live-depth:state-reset mode=\(mode.logName) reason=camera-resume",
                flushImmediately: true
            )
        }
        activate(mode, resetTemporalState: true)
    }

    // MARK: - Selection (strict no-fallback)

    /// Requests one live-depth approach. Returns the strict policy decision; a blocked request
    /// records the reason and logs `live-depth:blocked mode=... reason=...` without activating any
    /// substitute model/source.
    @discardableResult
    func requestMode(
        _ requested: LiveDepthApproach,
        isSInstalled: Bool,
        isCompactInstalled: Bool,
        hardwareDeviceAvailable: Bool,
        hardwareFormatCompatible: Bool
    ) -> LiveDepthDecision {
        self.hardwareDeviceAvailable = hardwareDeviceAvailable
        self.hardwareFormatCompatible = hardwareFormatCompatible
        let decision = modeController.request(
            requested,
            isSInstalled: isSInstalled,
            isCompactInstalled: isCompactInstalled,
            hardwareDepthDeviceAvailable: hardwareDeviceAvailable,
            hardwareDepthFormatCompatible: hardwareFormatCompatible
        )
        switch decision {
        case .off:
            lastBlockedReason = nil
            statusMessage = nil
            mode = .off
            LiveDepthExperimentSettings.saveMode(.off, to: defaults)
            stopCurrent(reason: "off")
            status = .off
            telemetry = LiveDepthTelemetrySnapshot(approach: .off)
        case .blocked(let approach, let reason):
            lastBlockedReason = reason
            AppSessionLogger.shared.log(
                .depth,
                level: .warning,
                "live-depth:blocked mode=\(approach.logName) reason=\(reason.logToken)",
                flushImmediately: true
            )
            statusMessage = reason.message
            if approach == .hardwareDepth, reason == .hardwareFormatIncompatible {
                // Approach 3 still selects hardware depth and configures the depth-capable virtual
                // device + AVCaptureDepthDataOutput, but renders sharp preview with the HUD banner
                // until the capture format is HEIF 12MP. Zero neural fallback.
                mode = .hardwareDepth
                LiveDepthExperimentSettings.saveMode(.hardwareDepth, to: defaults)
                activate(.hardwareDepth, resetTemporalState: true)
            }
            // Missing-model / no-hardware blocks keep the previous mode and its live status
            // untouched: Cancel must revert cleanly to whatever was already running.
        case .activate(let approach):
            lastBlockedReason = nil
            statusMessage = nil
            hardwareNotice = nil
            hardwareAutoEnableAttempted = false
            if approach == .hardwareDepth, mode == .hardwareDepth, hardwareConfigured, hardwareFormatCompatible {
                status = .active
                return decision
            }
            mode = modeController.mode
            LiveDepthExperimentSettings.saveMode(approach, to: defaults)
            activate(approach, resetTemporalState: true)
        }
        return decision
    }

    /// Clears the current blocked prompt when the user taps Cancel (selection reverts because the
    /// coordinator never mutated `mode` for a blocked request).
    func dismissBlockedPrompt() {
        modeController.cancelPending()
        lastBlockedReason = nil
        statusMessage = nil
    }

    /// Keeps the neural depth metric scale aligned with the physical base focal of the uncropped
    /// raw sensor feed (the display crop is applied downstream, never double-counted).
    func updateOpticalContext(focalLength35mm: Double) {
        guard focalLength35mm.isFinite, focalLength35mm > 1 else { return }
        currentFocalLengthMm = focalLength35mm
    }

    // MARK: - Tap-to-focus depth sampling

    /// Samples the active live depth map at the mapped preview UV (raw-sensor normalized) and
    /// returns metric meters, or `nil` when no valid depth is available at that point.
    func sampleDepthMeters(atNormalizedSensorPoint point: CGPoint) -> Float? {
        let u = min(max(Float(point.x.isFinite ? point.x : 0.5), 0), 1)
        let v = min(max(Float(point.y.isFinite ? point.y : 0.5), 0), 1)
        if mode.isNeural,
           let sample = lastNeuralDepth,
           sample.width > 0, sample.height > 0,
           sample.depthMeters.count >= sample.width * sample.height {
            return Self.bilinearDepth(
                sample.depthMeters,
                width: sample.width,
                height: sample.height,
                u: u,
                v: v
            )
        }
        if mode == .hardwareDepth,
           let texture = depthTexture,
           texture.storageMode != .private,
           texture.width > 0, texture.height > 0 {
            let x = min(max(Int((u * Float(max(texture.width - 1, 0))).rounded()), 0), max(texture.width - 1, 0))
            let y = min(max(Int((v * Float(max(texture.height - 1, 0))).rounded()), 0), max(texture.height - 1, 0))
            let region = MTLRegionMake2D(x, y, 1, 1)
            if texture.pixelFormat == .r32Float {
                var value: Float = 0
                texture.getBytes(
                    &value,
                    bytesPerRow: MemoryLayout<Float>.stride,
                    from: region,
                    mipmapLevel: 0
                )
                return Self.sanitizedDepth(value)
            }
            if texture.pixelFormat == .r16Float {
                var bits: UInt16 = 0
                texture.getBytes(
                    &bits,
                    bytesPerRow: MemoryLayout<UInt16>.stride,
                    from: region,
                    mipmapLevel: 0
                )
                return Self.sanitizedDepth(Float(Float16(bitPattern: bits)))
            }
        }
        return nil
    }

    private static func sanitizedDepth(_ value: Float) -> Float? {
        guard value.isFinite, value > 0.05, value < 10_000 else { return nil }
        return value
    }

    private static func bilinearDepth(
        _ depth: [Float],
        width: Int,
        height: Int,
        u: Float,
        v: Float
    ) -> Float? {
        let px = min(max(u, 0), 1) * Float(max(width - 1, 0))
        let py = min(max(v, 0), 1) * Float(max(height - 1, 0))
        let x0 = Int(px)
        let y0 = Int(py)
        let x1 = min(x0 + 1, width - 1)
        let y1 = min(y0 + 1, height - 1)
        let fx = px - Float(x0)
        let fy = py - Float(y0)
        let v00 = depth[y0 * width + x0]
        let v10 = depth[y0 * width + x1]
        let v01 = depth[y1 * width + x0]
        let v11 = depth[y1 * width + x1]
        // Bilinear in inverse depth (harmonic in meters) matches FocusDepthSampler / OpticalPipeline.
        func inv(_ z: Float) -> Float {
            (z.isFinite && z > 0.01) ? 1.0 / z : 0
        }
        let top = inv(v00) * (1 - fx) + inv(v10) * fx
        let bottom = inv(v01) * (1 - fx) + inv(v11) * fx
        let sampledInverse = top * (1 - fy) + bottom * fy
        guard sampledInverse.isFinite, sampledInverse > 1e-6 else { return nil }
        return Self.sanitizedDepth(1.0 / sampledInverse)
    }

    func setVisualization(_ value: LiveDepthVisualization) {
        guard visualization != value else { return }
        visualization = value
        LiveDepthExperimentSettings.saveVisualization(value, to: defaults)
    }

    func setShowsTelemetryPill(_ enabled: Bool) {
        guard showsTelemetryPill != enabled else { return }
        showsTelemetryPill = enabled
        LiveDepthExperimentSettings.saveTelemetryPill(enabled, to: defaults)
    }

    // MARK: - Hardware context

    /// Updates whether a hardware depth device exists and whether the active capture format is
    /// compatible with `AVCaptureDepthDataOutput` (processed HEIF 12MP only). Never falls back to
    /// neural depth; incompatible formats force the sharp preview + HUD banner.
    func updateHardwareContext(deviceAvailable: Bool, formatCompatible: Bool) {
        let wasFormatCompatible = hardwareFormatCompatible
        hardwareDeviceAvailable = deviceAvailable
        hardwareFormatCompatible = formatCompatible
        guard mode == .hardwareDepth else {
            hardwareNotice = nil
            return
        }
        // Activation is in flight: never flash a false format/device banner while awaiting the
        // camera configuration result.
        if status == .starting { return }
        if !deviceAvailable {
            hardwareConfigured = false
            hardwareDeviceUnsupported = true
            hardwareTask?.cancel()
            hardwareTask = nil
            setHardwareUnavailable(message: LiveDepthBlockReason.hardwareDeviceUnavailable.message)
            return
        }
        if !formatCompatible {
            hardwareAutoEnableAttempted = false
            setHardwareUnavailable(message: LiveDepthBlockReason.hardwareFormatIncompatible.message)
            return
        }
        if !hardwareConfigured {
            // Format is now compatible (processed HEIF 12MP) but the camera has not attached the
            // depth output yet (e.g. the initial enable was requested from an incompatible format
            // and the camera's shared gate refused it): enable it once for this compatible span.
            if !wasFormatCompatible, !hardwareAutoEnableAttempted, !hardwareDeviceUnsupported {
                hardwareAutoEnableAttempted = true
                startHardwareDepth(formatCompatible: true)
            } else {
                setHardwareUnavailable(
                    message: hardwareDeviceUnsupported
                        ? LiveDepthBlockReason.hardwareDeviceUnavailable.message
                        : LiveDepthBlockReason.hardwareFormatIncompatible.message
                )
            }
            return
        }
        hardwareNotice = nil
        statusMessage = nil
        if status != .active {
            status = .active
            lastResultTimestamp = nil
            startHardwareLoop(generation: generation)
            AppSessionLogger.shared.log(
                .depth,
                "live-depth:start mode=hardwareDepth source=capture-depth-output",
                flushImmediately: true
            )
        }
    }

    private func setHardwareUnavailable(message: String) {
        hardwareNotice = message
        statusMessage = message
        status = .unavailable(message)
        depthAvailable = false
        depthTexture = nil
        retainedHardwareDepthImage = nil
        telemetry.isPaused = true
    }

    // MARK: - Capture-render pause

    /// Pauses live neural-depth inference while a background capture render is active (Depth Pro 2
    /// export depth, Optical23 and Spectral V3/V4 need the GPU/ANE and RAM). The last depth texture
    /// stays displayed (no viewfinder flicker); hardware depth output is zero-cost and keeps
    /// streaming. Returns `true` when this call transitioned into the paused state (logged once).
    @discardableResult
    func pauseForCaptureRender() -> Bool {
        guard mode.isNeural, !isPausedForCaptureRender else { return false }
        isPausedForCaptureRender = true
        inferencePauseEpoch &+= 1
        inferenceGate.reset()
        pendingFrame = nil
        telemetry.isPaused = true
        AppSessionLogger.shared.log(
            .depth,
            "live-depth:paused mode=\(mode.logName) reason=capture-render",
            flushImmediately: true
        )
        return true
    }

    /// Resumes live neural-depth inference after the capture queue drains
    /// (`queue:done remaining=0`). The existing frame loop keeps running, so the next viewfinder
    /// frame resumes inference immediately. Returns `true` when this call resumed a pause.
    @discardableResult
    func resumeAfterCaptureRender() -> Bool {
        guard isPausedForCaptureRender else { return false }
        isPausedForCaptureRender = false
        inferencePauseEpoch &+= 1
        inferenceGate.reset()
        pendingFrame = nil
        if mode.isNeural {
            telemetry.isPaused = false
        }
        AppSessionLogger.shared.log(
            .depth,
            "live-depth:resumed mode=\(mode.logName) reason=capture-render",
            flushImmediately: true
        )
        return true
    }

    // MARK: - Lifecycle hooks

    /// Lens switch: neural approaches replace the persistent `MLState`; hardware depth detaches
    /// and shows the sharp-preview banner (no neural fallback).
    func handleLensSwitch() {
        switch mode {
        case .off:
            return
        case .depthPro2S, .compactDepthPro2S:
            if sessionState.resetTemporalState(reason: "lens-switch") {
                AppSessionLogger.shared.log(
                    .depth,
                    "live-depth:state-reset mode=\(mode.logName) reason=lens-switch",
                    flushImmediately: true
                )
            }
            Task { await runner.resetState() }
        case .hardwareDepth:
            hardwareConfigured = false
            hardwareDeviceUnsupported = false
            hardwareTask?.cancel()
            hardwareTask = nil
            retainedHardwareDepthImage = nil
            hardwareNotice = LiveDepthBlockReason.hardwareFormatIncompatible.message
            status = .unavailable(LiveDepthBlockReason.hardwareFormatIncompatible.message)
            depthAvailable = false
            depthTexture = nil
            telemetry.isPaused = true
            AppSessionLogger.shared.log(
                .depth,
                level: .warning,
                "live-depth:blocked mode=hardwareDepth reason=format-incompatible",
                flushImmediately: true
            )
        }
    }

    /// Called when the camera pauses for any full-screen cover (`darkroom` or `gallery`): cancels
    /// inference, awaits unloading the live neural model and releasing the hardware depth output
    /// before Edit/Export Depth Pro 2 runs (the awaits ensure RAM release before the caller resumes).
    func handleCameraPause(reason: String) async {
        guard mode != .off else { return }
        generation &+= 1
        isPausedForCaptureRender = false
        frameTask?.cancel()
        frameTask = nil
        hardwareTask?.cancel()
        hardwareTask = nil
        activationTask?.cancel()
        activationTask = nil
        inferenceGate.reset()
        pendingFrame = nil
        lastResultTimestamp = nil
        smoothedFPS = 0
        depthTexture = nil
        depthAvailable = false
        retainedHardwareDepthImage = nil
        lastNeuralDepth = nil
        telemetry = LiveDepthTelemetrySnapshot(approach: mode, isPaused: true)
        status = .paused
        broker?.configureLiveDepthInput(width: nil, height: nil)
        sessionState.unload(reason: reason)
        let wasHardware = mode == .hardwareDepth
        hardwareConfigured = false
        hardwareDeviceUnsupported = false
        await hardwareDisableTask?.value
        hardwareDisableTask = nil
        let runner = self.runner
        await runner.unload()
        if wasHardware {
            let camera = self.camera
            _ = await camera?.setHardwareDepthExperimentEnabled(false)
        }
        AppSessionLogger.shared.log(
            .depth,
            "live-depth:unloaded reason=\(reason)",
            flushImmediately: true
        )
    }

    // MARK: - Activation

    private func activate(_ approach: LiveDepthApproach, resetTemporalState: Bool) {
        generation &+= 1
        let currentGeneration = generation
        cancelActiveWork(disableHardware: approach != .hardwareDepth)
        isPausedForCaptureRender = false
        hardwareAutoEnableAttempted = false
        inferenceGate.reset()
        pendingFrame = nil
        lastResultTimestamp = nil
        smoothedFPS = 0
        lastThermalPausedLogged = false
        depthTexture = nil
        depthAvailable = false
        lastNeuralDepth = nil
        telemetry = LiveDepthTelemetrySnapshot(approach: approach)
        switch approach {
        case .off:
            status = .off
        case .depthPro2S:
            startNeural(
                approach: .depthPro2S,
                manifest: .depthPro2(for: .s),
                fallbackWidth: 640,
                fallbackHeight: 360,
                functionNames: ["res_640x360", nil],
                generation: currentGeneration
            )
        case .compactDepthPro2S:
            startNeural(
                approach: .compactDepthPro2S,
                manifest: .depthPro2Compact,
                fallbackWidth: LiveDepthCompactModel.shared.inputWidth,
                fallbackHeight: LiveDepthCompactModel.shared.inputHeight,
                functionNames: [nil, "res_288x384", "res_640x360"],
                generation: currentGeneration
            )
        case .hardwareDepth:
            // Hardware mode never keeps a neural model resident.
            let runner = self.runner
            Task { await runner.unload() }
            startHardwareDepth(formatCompatible: hardwareFormatCompatible)
        }
    }

    private func startNeural(
        approach: LiveDepthApproach,
        manifest: ModelManifest,
        fallbackWidth: Int,
        fallbackHeight: Int,
        functionNames: [String?],
        generation currentGeneration: Int
    ) {
        guard let broker else {
            status = .unavailable("Camera is not ready.")
            return
        }
        let root = ModelDownloader.defaultModelsRootDirectory()
        let compiledURL = ModelDownloader.compiledModelURL(in: root, manifest: manifest)
        guard FileManager.default.fileExists(atPath: compiledURL.path) else {
            let reason: LiveDepthBlockReason = approach == .depthPro2S ? .modelMissingS : .modelMissingCompact
            lastBlockedReason = reason
            status = .blocked(reason)
            statusMessage = reason.message
            AppSessionLogger.shared.log(
                .depth,
                level: .warning,
                "live-depth:blocked mode=\(approach.logName) reason=\(reason.logToken)",
                flushImmediately: true
            )
            return
        }
        broker.configureLiveDepthInput(width: fallbackWidth, height: fallbackHeight)
        status = .starting
        let runner = self.runner
        activationTask = Task { @MainActor [weak self] in
            do {
                let dims = try await runner.load(
                    compiledURL: compiledURL,
                    preferredFunctionNames: functionNames,
                    fallbackWidth: fallbackWidth,
                    fallbackHeight: fallbackHeight
                )
                guard let self, self.generation == currentGeneration else { return }
                if approach == .compactDepthPro2S,
                   (dims.width != LiveDepthCompactModel.shared.inputWidth
                    || dims.height != LiveDepthCompactModel.shared.inputHeight) {
                    await runner.unload()
                    throw DepthEstimationError.inferenceFailed(
                        "Compact Live Model must expose a \(LiveDepthCompactModel.shared.inputWidth)×\(LiveDepthCompactModel.shared.inputHeight) input; got \(dims.width)×\(dims.height)."
                    )
                }
                self.broker?.configureLiveDepthInput(width: dims.width, height: dims.height)
                self.sessionState.markLoaded(manifest.modelID)
                self.status = .active
                self.statusMessage = nil
                self.startNeuralLoop(generation: currentGeneration)
                AppSessionLogger.shared.log(
                    .depth,
                    "live-depth:start mode=\(approach.logName) model=\(manifest.modelID) function=\(dims.functionName) input=\(dims.width)x\(dims.height)",
                    flushImmediately: true
                )
            } catch {
                guard let self, self.generation == currentGeneration else { return }
                self.broker?.configureLiveDepthInput(width: nil, height: nil)
                self.status = .unavailable(error.localizedDescription)
                self.statusMessage = error.localizedDescription
                self.telemetry.isPaused = true
                AppSessionLogger.shared.log(
                    .depth,
                    level: .error,
                    "live-depth:start-failed mode=\(approach.logName) reason=\(error.localizedDescription)",
                    flushImmediately: true
                )
            }
        }
    }

    private func startHardwareDepth(formatCompatible: Bool) {
        let currentGeneration = generation
        activationTask?.cancel()
        frameTask?.cancel()
        frameTask = nil
        hardwareTask?.cancel()
        hardwareTask = nil
        inferenceGate.reset()
        pendingFrame = nil
        broker?.configureLiveDepthInput(width: nil, height: nil)
        depthTexture = nil
        depthAvailable = false
        retainedHardwareDepthImage = nil
        telemetry = LiveDepthTelemetrySnapshot(approach: .hardwareDepth)
        status = .starting
        hardwareDeviceUnsupported = false
        let camera = self.camera
        let pendingDisable = hardwareDisableTask
        activationTask = Task { @MainActor [weak self] in
            // Serialize after any previous hardware disable before enabling again.
            await pendingDisable?.value
            let availability: HardwareDepthAvailability
            if let camera {
                availability = await camera.setHardwareDepthExperimentEnabled(true)
            } else {
                availability = .unsupportedDevice
            }
            guard let self, self.generation == currentGeneration else { return }
            self.hardwareDisableTask = nil
            self.hardwareConfigured = availability.isReady
            self.hardwareDeviceUnsupported = availability == .unsupportedDevice
            // The camera owns the authoritative hardware-depth format gate
            // (`HardwareDepthCompatibility`: processed HEIF 12MP only). Refresh the coordinator's
            // cached format flag from the camera so CameraActor and LiveDepthCoordinator can never
            // disagree (previously the camera enabled depth output while the coordinator blocked
            // with `format-incompatible` on a stale flag).
            let liveFormatCompatible = await camera?.hardwareDepthFormatCompatible() ?? formatCompatible
            self.hardwareFormatCompatible = liveFormatCompatible
            if availability.isReady, liveFormatCompatible {
                self.hardwareNotice = nil
                self.status = .active
                self.statusMessage = nil
                self.lastResultTimestamp = nil
                self.startHardwareLoop(generation: currentGeneration)
                AppSessionLogger.shared.log(
                    .depth,
                    "live-depth:start mode=hardwareDepth source=capture-depth-output",
                    flushImmediately: true
                )
            } else if availability.isReady {
                self.setHardwareUnavailable(message: LiveDepthBlockReason.hardwareFormatIncompatible.message)
                AppSessionLogger.shared.log(
                    .depth,
                    level: .warning,
                    "live-depth:blocked mode=hardwareDepth reason=format-incompatible",
                    flushImmediately: true
                )
            } else {
                self.hardwareConfigured = false
                let message = availability.notice ?? LiveDepthBlockReason.hardwareDeviceUnavailable.message
                self.setHardwareUnavailable(message: message)
                AppSessionLogger.shared.log(
                    .depth,
                    level: .warning,
                    "live-depth:blocked mode=hardwareDepth reason=\(availability == .unsupportedDevice ? "hardware-unavailable" : "format-incompatible")",
                    flushImmediately: true
                )
            }
        }
    }

    private func cancelActiveWork(disableHardware: Bool = true) {
        activationTask?.cancel()
        activationTask = nil
        frameTask?.cancel()
        frameTask = nil
        hardwareTask?.cancel()
        hardwareTask = nil
        retainedHardwareDepthImage = nil
        if disableHardware, hardwareConfigured {
            hardwareConfigured = false
            hardwareDeviceUnsupported = false
            let camera = self.camera
            hardwareDisableTask = Task { _ = await camera?.setHardwareDepthExperimentEnabled(false) }
        }
        broker?.configureLiveDepthInput(width: nil, height: nil)
    }

    private func stopCurrent(reason: String) {
        generation &+= 1
        cancelActiveWork(disableHardware: true)
        isPausedForCaptureRender = false
        hardwareAutoEnableAttempted = false
        inferenceGate.reset()
        pendingFrame = nil
        lastResultTimestamp = nil
        smoothedFPS = 0
        depthTexture = nil
        depthAvailable = false
        retainedHardwareDepthImage = nil
        lastNeuralDepth = nil
        hardwareConfigured = false
        hardwareDeviceUnsupported = false
        hardwareNotice = nil
        sessionState.unload(reason: reason)
        let runner = self.runner
        Task { await runner.unload() }
    }

    // MARK: - Neural frame loop (latest-frame-wins)

    private func startNeuralLoop(generation currentGeneration: Int) {
        guard let broker else { return }
        let stream = broker.liveDepthInputs()
        frameTask?.cancel()
        frameTask = Task { @MainActor [weak self] in
            for await frame in stream {
                guard !Task.isCancelled, let self, self.generation == currentGeneration else { break }
                self.receiveNeuralFrame(frame, generation: currentGeneration)
            }
        }
    }

    private func receiveNeuralFrame(_ frame: LiveDepthInputFrame, generation currentGeneration: Int) {
        guard mode.isNeural, status.isActive, generation == currentGeneration,
              !isPausedForCaptureRender else { return }
        if isThermalThrottled() {
            if !lastThermalPausedLogged {
                lastThermalPausedLogged = true
                telemetry.isPaused = true
                AppSessionLogger.shared.log(
                    .depth,
                    level: .warning,
                    "live-depth:paused mode=\(mode.logName) reason=thermal",
                    flushImmediately: true
                )
            }
            return
        }
        lastThermalPausedLogged = false
        telemetry.isPaused = false
        switch inferenceGate.offer(frameIndex: frame.frameIndex) {
        case .queued:
            // Latest frame wins: overwrite the single pending slot; the 60 fps viewfinder never waits.
            pendingFrame = frame
        case .start:
            pendingFrame = frame
            startInference(frame, generation: currentGeneration)
        }
    }

    private func startInference(_ frame: LiveDepthInputFrame, generation currentGeneration: Int) {
        let runner = self.runner
        let approach = mode
        let focalLengthMm = currentFocalLengthMm
        let pauseEpoch = inferencePauseEpoch
        Task { @MainActor [weak self] in
            do {
                let result = try await runner.predict(frame: frame, focalLength35mm: focalLengthMm)
                guard let self, self.generation == currentGeneration, self.mode == approach,
                      self.inferencePauseEpoch == pauseEpoch else { return }
                // While a capture render owns the GPU/ANE keep the last depth texture displayed
                // and drop this late result; inference resumes on the next frame after queue:done.
                if !self.isPausedForCaptureRender {
                    self.handleNeuralResult(result)
                }
            } catch {
                guard let self, self.generation == currentGeneration,
                      self.inferencePauseEpoch == pauseEpoch else { return }
                self.telemetry.isPaused = true
                AppSessionLogger.shared.log(
                    .depth,
                    level: .error,
                    "live-depth:infer-failed mode=\(approach.logName) reason=\(error.localizedDescription)"
                )
            }
            // A pause/resume bumped the epoch and reset the gate; a stale task must not touch the
            // gate owned by post-resume inference.
            guard let self, self.generation == currentGeneration,
                  self.inferencePauseEpoch == pauseEpoch else { return }
            if !self.isPausedForCaptureRender,
               let nextIndex = self.inferenceGate.finishInference(),
               let pending = self.pendingFrame,
               pending.frameIndex == nextIndex {
                self.pendingFrame = nil
                self.startInference(pending, generation: currentGeneration)
            } else {
                self.inferenceGate.reset()
                self.pendingFrame = nil
            }
        }
    }

    private func handleNeuralResult(_ result: LiveDepthFrameResult) {
        lastNeuralDepth = (result.width, result.height, result.depthMeters)
        uploadDepthTexture(width: result.width, height: result.height, depthMeters: result.depthMeters)
        let now = CACurrentMediaTime()
        if let previous = lastResultTimestamp, now > previous {
            let instant = 1.0 / (now - previous)
            smoothedFPS = smoothedFPS <= 0 ? instant : smoothedFPS * 0.8 + instant * 0.2
        }
        lastResultTimestamp = now
        telemetry = LiveDepthTelemetrySnapshot(
            approach: mode,
            inferMilliseconds: result.inferenceMs,
            fps: smoothedFPS,
            isPaused: false
        )
        depthAvailable = true
        logFrameIfNeeded()
    }

    private func uploadDepthTexture(width: Int, height: Int, depthMeters: [Float]) {
        guard width > 0, height > 0, depthMeters.count >= width * height, let device else { return }
        if depthTexture == nil || depthTexture?.width != width || depthTexture?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .r32Float,
                width: width,
                height: height,
                mipmapped: false
            )
            descriptor.usage = [.shaderRead]
            descriptor.storageMode = .shared
            depthTexture = device.makeTexture(descriptor: descriptor)
        }
        guard let texture = depthTexture else { return }
        depthMeters.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: width * MemoryLayout<Float>.stride
            )
        }
    }

    // MARK: - Hardware frame loop (Approach 3)

    private func startHardwareLoop(generation currentGeneration: Int) {
        guard let broker else { return }
        let stream = broker.depthStream()
        hardwareTask?.cancel()
        hardwareTask = Task { @MainActor [weak self] in
            for await textures in stream {
                guard !Task.isCancelled, let self, self.generation == currentGeneration else { break }
                self.receiveHardwareDepth(textures, generation: currentGeneration)
            }
        }
    }

    private func receiveHardwareDepth(_ textures: LiveDepthTextures, generation currentGeneration: Int) {
        guard mode == .hardwareDepth, status.isActive, generation == currentGeneration,
              hardwareFormatCompatible, hardwareConfigured else {
            return
        }
        if isThermalThrottled() {
            if !lastThermalPausedLogged {
                lastThermalPausedLogged = true
                telemetry.isPaused = true
                AppSessionLogger.shared.log(
                    .depth,
                    level: .warning,
                    "live-depth:paused mode=\(mode.logName) reason=thermal",
                    flushImmediately: true
                )
            }
            return
        }
        lastThermalPausedLogged = false
        telemetry.isPaused = false
        // Keep the CVMetalTexture wrapper alive alongside the MTLTexture so the zero-copy
        // CVPixelBuffer backing cannot be recycled while the renderer samples the depth map.
        retainedHardwareDepthImage = textures.depthImage
        depthTexture = textures.texture
        depthAvailable = true
        let now = CACurrentMediaTime()
        if let previous = lastResultTimestamp, now > previous {
            let instant = 1.0 / (now - previous)
            smoothedFPS = smoothedFPS <= 0 ? instant : smoothedFPS * 0.8 + instant * 0.2
        }
        lastResultTimestamp = now
        telemetry = LiveDepthTelemetrySnapshot(
            approach: .hardwareDepth,
            inferMilliseconds: 0,
            fps: smoothedFPS,
            isPaused: false
        )
        logFrameIfNeeded()
    }

    private func logFrameIfNeeded() {
        let now = CACurrentMediaTime()
        guard now - lastFrameLogTime >= 0.5 else { return }
        lastFrameLogTime = now
        AppSessionLogger.shared.log(
            .depth,
            "live-depth:frame mode=\(mode.logName) inferMs=\(String(format: "%.1f", telemetry.inferMilliseconds)) fps=\(String(format: "%.1f", telemetry.fps))",
            flushImmediately: true
        )
    }

    // MARK: - Renderer snapshot

    func renderSnapshot() -> LiveDepthRenderSnapshot {
        let active: Bool
        switch mode {
        case .off:
            active = false
        case .hardwareDepth:
            active = depthAvailable && hardwareFormatCompatible && hardwareConfigured
        case .depthPro2S, .compactDepthPro2S:
            active = depthAvailable
        }
        return LiveDepthRenderSnapshot(
            isEnabled: active && depthTexture != nil,
            visualization: visualization,
            texture: depthTexture
        )
    }

    private func isThermalThrottled() -> Bool {
        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical:
            return true
        case .nominal, .fair:
            return false
        @unknown default:
            return false
        }
    }
}

