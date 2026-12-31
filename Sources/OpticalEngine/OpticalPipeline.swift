import Foundation
import Metal

/// Errors raised by the Stage 6 23-stage optical pipeline.
enum OpticalPipelineError: Error, LocalizedError, Sendable, Equatable {
    case metalUnavailable
    case libraryUnavailable
    case commandQueueUnavailable
    case functionMissing(String)
    case pipelineCreationFailed(String)
    case textureAllocationFailed
    case bufferAllocationFailed
    case encoderUnavailable
    case commandBufferFailed(String)
    case invalidInput(String)
    case depthEstimationFailed(String)
    case readbackFailed

    var errorDescription: String? {
        switch self {
        case .metalUnavailable: "Metal is unavailable on this device."
        case .libraryUnavailable: "The default Metal shader library could not be loaded."
        case .commandQueueUnavailable: "Metal could not create a command queue."
        case .functionMissing(let name): "Metal shader function '\(name)' was not found in default.metallib."
        case .pipelineCreationFailed(let detail): "Optical compute pipeline creation failed: \(detail)"
        case .textureAllocationFailed: "Metal could not allocate an optical working texture."
        case .bufferAllocationFailed: "Metal could not allocate an optical working buffer."
        case .encoderUnavailable: "Metal could not create a compute/blit command encoder."
        case .commandBufferFailed(let detail): "Optical command buffer failed: \(detail)"
        case .invalidInput(let detail): "Invalid optical input: \(detail)"
        case .depthEstimationFailed(let detail): "Depth estimation failed: \(detail)"
        case .readbackFailed: "Unable to read back a GPU texture."
        }
    }
}

/// Progress event emitted for each optical stage (1...23), ready for Stage 7's HUD.
struct OpticalStageProgress: Sendable, Equatable {
    let stage: Int
    let total: Int
    let label: String
}

/// Every compute kernel name declared in the Stage 6 Metal shader files.
enum OpticalKernelName {
    // PullPushInpaint.metal
    static let inpaintMask = "inpaintMaskKernel"
    static let inpaintAlphaHole = "inpaintAlphaHoleKernel"
    static let inpaintCoverage = "inpaintCoverageKernel"
    static let inpaintPullLevel = "inpaintPullLevelKernel"
    static let inpaintCoarsestFill = "inpaintCoarsestFillKernel"
    static let inpaintPushLevel = "inpaintPushLevelKernel"
    static let inpaintGaussianH = "inpaintGaussianH"
    static let inpaintGaussianV = "inpaintGaussianV"
    static let inpaintLuma = "inpaintLumaKernel"
    static let inpaintRangePartials = "inpaintRangePartialsKernel"
    static let inpaintRangeFinalize = "inpaintRangeFinalizeKernel"
    static let inpaintTensorRaw = "inpaintTensorRawKernel"
    static let inpaintTensorCombine = "inpaintTensorCombineKernel"
    static let inpaintOrientation = "inpaintOrientationKernel"
    static let inpaintTrace = "inpaintTraceKernel"
    // SpecularExtract.metal
    static let specularLuma = "specularLumaKernel"
    static let specularGaussianH = "specularGaussianH"
    static let specularGaussianV = "specularGaussianV"
    static let specularDetect = "specularDetectKernel"
    static let specularMaskStamp = "specularMaskStampKernel"
    static let specularMaskPack = "specularMaskPackKernel"
    static let specularFillComposite = "specularFillCompositeKernel"
    // OcclusionLayers.metal
    static let mipDownsample = "mipDownsampleKernel"
    static let layerStatsHistogram = "layerStatsHistogramKernel"
    static let layerWeightedHistogram = "layerWeightedHistogramKernel"
    static let layerAssign = "layerAssignKernel"
    static let layerMedian = "layerMedianKernel"
    static let layerFillIndex = "layerFillIndexKernel"
    static let layerCount = "layerCountKernel"
    static let layerRemap = "layerRemapKernel"
    // PSFGather.metal
    static let bgCocSeedInit = "bgCocSeedInitKernel"
    static let jfaStep = "jfaStepKernel"
    static let bgCocResolve = "bgCocResolveKernel"
    static let psfSupportSeedInit = "psfSupportSeedInitKernel"
    static let psfSupportResolve = "psfSupportResolveKernel"
    static let psfWeightRaw = "psfWeightRawKernel"
    static let psfWeightNormalize = "psfWeightNormalizeKernel"
    static let psfGather = "psfGatherKernel"
    static let psfLayerComposite = "psfLayerCompositeKernel"
    static let foregroundCoverageAccumulate = "foregroundCoverageAccumulateKernel"
    static let bokehFieldCocDownsample = "bokehFieldCocDownsampleKernel"
    static let bokehFieldComposite = "bokehFieldCompositeKernel"
    // BokehSplatRL.metal
    static let rlPreparePatch = "rlPreparePatchKernel"
    static let rlConvolve = "rlConvolveKernel"
    static let rlRatio = "rlRatioKernel"
    static let rlUpdate = "rlUpdateKernel"
    static let rlWriteback = "rlWritebackKernel"
    static let bokehSplatNorm = "bokehSplatNormKernel"
    static let bokehSplatLink = "bokehSplatLinkKernel"
    static let bokehSplatAccumulate = "bokehSplatAccumulateKernel"
    // MAPDefringe.metal
    static let mapDefringeMorph = "mapDefringeMorphKernel"
    static let mapDefringeMeanPartials = "mapDefringeMeanPartialsKernel"
    static let mapDefringeMeanFinalize = "mapDefringeMeanFinalizeKernel"
    static let mapDefringeGaussianH = "mapDefringeGaussianH"
    static let mapDefringeGaussianV = "mapDefringeGaussianV"
    static let mapDefringeSolve = "mapDefringeSolveKernel"
    static let mapDefringePremul = "mapDefringePremulKernel"
    // LensFinishing.metal
    static let opticalCopy = "opticalCopyKernel"
    static let opticalResample = "opticalResampleKernel"
    static let opticalCropResample = "opticalCropResampleKernel"
    static let opticalClear = "opticalClearKernel"
    static let lensVignetteTint = "lensVignetteTintKernel"
    static let glareDownsample = "glareDownsampleKernel"
    static let glareBlurH = "glareBlurH"
    static let glareBlurV = "glareBlurV"
    static let glareComposite = "glareCompositeKernel"
    static let anamorphicStreakExtract = "anamorphicStreakExtractKernel"
    static let anamorphicStreakComposite = "anamorphicStreakCompositeKernel"
    static let distortionWarp = "distortionWarpKernel"
    static let opticalSrgbExport = "opticalSrgbExportKernel"

    static let stage10To23: [String] = [
        inpaintMask, inpaintAlphaHole, inpaintCoverage, inpaintPullLevel, inpaintCoarsestFill,
        inpaintPushLevel, inpaintGaussianH, inpaintGaussianV, inpaintLuma,
        inpaintRangePartials, inpaintRangeFinalize, inpaintTensorRaw, inpaintTensorCombine,
        inpaintOrientation, inpaintTrace,
        specularLuma, specularGaussianH, specularGaussianV, specularDetect,
        specularMaskStamp, specularMaskPack, specularFillComposite,
        mipDownsample, layerStatsHistogram, layerWeightedHistogram, layerAssign,
        layerMedian, layerFillIndex, layerCount, layerRemap,
        bgCocSeedInit, jfaStep, bgCocResolve, psfSupportSeedInit, psfSupportResolve,
        psfWeightRaw, psfWeightNormalize, psfGather, psfLayerComposite, foregroundCoverageAccumulate,
        bokehFieldCocDownsample, bokehFieldComposite,
        rlPreparePatch, rlConvolve, rlRatio, rlUpdate, rlWriteback,
        bokehSplatNorm, bokehSplatLink, bokehSplatAccumulate,
        mapDefringeMorph, mapDefringeMeanPartials, mapDefringeMeanFinalize,
        mapDefringeGaussianH, mapDefringeGaussianV, mapDefringeSolve, mapDefringePremul,
        opticalCopy, opticalResample, opticalCropResample, opticalClear, lensVignetteTint, glareDownsample,
        glareBlurH, glareBlurV, glareComposite, anamorphicStreakExtract, anamorphicStreakComposite,
        distortionWarp, opticalSrgbExport
    ]
}

/// Complete immutable request for one Optical Stages 1–23 render.
struct OpticalRenderRequest: @unchecked Sendable {
    let linearTexture: MTLTexture
    let lens: LensProfile
    var aperture: Double?
    var focusTapX: Int?
    var focusTapY: Int?
    var manualFocusDistanceMeters: Double?
    var manualFocalLengthMM: Double?
    var maxCoCPx: Double?
    var qualityTier: RenderQualityTier
    var backgroundSamples: Int?
    var foregroundSamples: Int?
    var rlIterations: Int?
    var applyGlare: Bool
    var applyDistortion: Bool
    var produceDisplayOutput: Bool
    /// Precomputed depth map; when `nil` the pipeline runs `DepthEstimatorProtocol`.
    var depthMap: MetricDepthMap?
    var depthArchive: DepthMapArchive?
    var exifFocalLength35mm: Double?
    var depthRGBLinear: [Float]?
    /// RGB-guided depth edge upsampler strength (`0` = off / plain bilinear, `1` = full).
    /// Default ON for `.cinemaFull` and `.fullCinemaExport` through `MasterRenderCoordinator`.
    var guidedDepthUpsampleStrength: Double
    /// Read back the refined full-resolution depth map for the interactive Darkroom Depth Map View.
    var captureRefinedDepth: Bool
    /// Stage 9B-Fix-3: drop the resident CoreML Depth Pro 2 model right after the guided depth
    /// pass finishes (before the CoC / Stage 10–23 / Film V2 finishing / encode allocate their
    /// high-resolution heaps). Set by `MasterRenderCoordinator` on full exports.
    var unloadDepthModelAfterGuided: Bool
    /// Stage 13A: Vision hair-sharp bokeh matte depth fusion before guided upsampling.
    var hairMatteEnabled: Bool
    /// Stage 13A: physical volumetric mist density (`0...1`; `<= 0.001` = zero-cost bypass).
    var mistDensity: Float
    var mistStartMeters: Float
    var mistWarmth: Float
    /// Stage 13A: computational Scheimpflug tilt-shift strength / axis.
    var tiltStrength: Float
    var tiltAxisDegrees: Float

    init(
        linearTexture: MTLTexture,
        lens: LensProfile,
        aperture: Double? = nil,
        focusTapX: Int? = nil,
        focusTapY: Int? = nil,
        manualFocusDistanceMeters: Double? = nil,
        manualFocalLengthMM: Double? = nil,
        maxCoCPx: Double? = nil,
        qualityTier: RenderQualityTier = .fullCinemaExport,
        backgroundSamples: Int? = nil,
        foregroundSamples: Int? = nil,
        rlIterations: Int? = nil,
        applyGlare: Bool = true,
        applyDistortion: Bool = true,
        produceDisplayOutput: Bool = false,
        depthMap: MetricDepthMap? = nil,
        depthArchive: DepthMapArchive? = nil,
        exifFocalLength35mm: Double? = nil,
        depthRGBLinear: [Float]? = nil,
        guidedDepthUpsampleStrength: Double = 1.0,
        captureRefinedDepth: Bool = false,
        unloadDepthModelAfterGuided: Bool = false,
        hairMatteEnabled: Bool = false,
        mistDensity: Float = 0.0,
        mistStartMeters: Float = 2.0,
        mistWarmth: Float = 0.0,
        tiltStrength: Float = 0.0,
        tiltAxisDegrees: Float = 0.0
    ) {
        self.linearTexture = linearTexture
        self.lens = lens
        self.aperture = aperture
        self.focusTapX = focusTapX
        self.focusTapY = focusTapY
        self.manualFocusDistanceMeters = manualFocusDistanceMeters
        self.manualFocalLengthMM = manualFocalLengthMM
        self.maxCoCPx = maxCoCPx
        self.qualityTier = qualityTier
        self.backgroundSamples = backgroundSamples
        self.foregroundSamples = foregroundSamples
        self.rlIterations = rlIterations
        self.applyGlare = applyGlare
        self.applyDistortion = applyDistortion
        self.produceDisplayOutput = produceDisplayOutput
        self.depthMap = depthMap
        self.depthArchive = depthArchive
        self.exifFocalLength35mm = exifFocalLength35mm
        self.depthRGBLinear = depthRGBLinear
        self.guidedDepthUpsampleStrength = guidedDepthUpsampleStrength
        self.captureRefinedDepth = captureRefinedDepth
        self.unloadDepthModelAfterGuided = unloadDepthModelAfterGuided
        self.hairMatteEnabled = hairMatteEnabled
        self.mistDensity = mistDensity.isFinite ? min(max(mistDensity, 0.0), 1.0) : 0.0
        self.mistStartMeters = mistStartMeters.isFinite ? min(max(mistStartMeters, 0.5), 15.0) : 2.0
        self.mistWarmth = mistWarmth.isFinite ? min(max(mistWarmth, -1.0), 1.0) : 0.0
        self.tiltStrength = tiltStrength.isFinite ? min(max(tiltStrength, 0.0), 1.0) : 0.0
        self.tiltAxisDegrees = tiltAxisDegrees.isFinite ? min(max(tiltAxisDegrees, -90.0), 90.0) : 0.0
    }
}

/// Output bundle of one full Optical Stages 1–23 render.
struct OpticalRenderResult: @unchecked Sendable {
    let width: Int
    let height: Int
    /// Final finished scene-linear image (`rgba16Float`).
    let linearTexture: MTLTexture
    /// Optional sRGB-encoded display image (`rgba16Float`, values in `[0, 1]`).
    let displayTexture: MTLTexture?
    let focusDistanceMeters: Double
    let usedManualFocus: Bool
    let depthSource: DepthSource
    /// The exact `MetricDepthMap` used by this render (cached Darkroom depth or freshly estimated).
    let depthMap: MetricDepthMap?
    /// Guided-refined working-resolution metric depth map (interactive preview only; `nil` on
    /// full exports to avoid a 24 MP readback). Drives the live Darkroom Depth Map View.
    let refinedDepthMap: MetricDepthMap?
    let layerCount: Int
    let backgroundSpecularCount: Int
    let foregroundSpecularCount: Int
    let backgroundSamples: Int
    let foregroundSamples: Int
    let rlIterations: Int
    let renderMilliseconds: Double
}

// MARK: - MTLHeap arena & buffer cache

/// Private `MTLHeap` arena implementing transient texture aliasing across Stage 6
/// stage groups. Persistent textures are never made aliasable until `destroy()`.
private final class OpticalTextureArena {
    private let device: MTLDevice
    private var heaps: [MTLHeap] = []
    private var heapTextures: [ObjectIdentifier: MTLTexture] = [:]
    private let preferredHeapSize: Int

    init(device: MTLDevice, pixelCount: Int) {
        self.device = device
        // One `rgba16Float` working texture is 8 bytes/pixel. A heap sized for two full-res
        // working textures + 32 MB covers every live stage-group pair (Stage 21 + Stage 22 at
        // the 24 MP cap) without reserving a second heap, while a single 6000 px texture
        // (composite / finishing destination) still fits comfortably.
        let bytesPerTexture = max(pixelCount, 1) * 8
        let target = bytesPerTexture * 2 + (32 << 20)
        self.preferredHeapSize = max((32 << 20), min(target, 480 << 20))
    }

    private func makeHeap(size: Int) -> MTLHeap? {
        let descriptor = MTLHeapDescriptor()
        descriptor.size = max(size, 1 << 20)
        descriptor.storageMode = .private
        descriptor.cpuCacheMode = .defaultCache
        // Stage 9A.2: MTLHeapDescriptor defaults to untracked hazard tracking for heaps. Multiple
        // optical stages encode dependent kernels into ONE command buffer (separable Gaussian H→V
        // via a scratch heap texture, mip chains, pull-push levels, JFA passes, blur→MAP solve,
        // glare blur→composite). Untracked heap textures have NO automatic barrier between those
        // encoders, which produced nondeterministic garbage (neon blotches, bright rings, 3.99
        // radiance spikes) in the final frame on real GPUs. Tracked heaps make Metal insert the
        // required dependencies; explicit makeAliasable() calls still happen only after
        // commitAndWait, so there is never an in-flight aliasing hazard.
        descriptor.hazardTrackingMode = .tracked
        guard let heap = device.makeHeap(descriptor: descriptor) else { return nil }
        heaps.append(heap)
        return heap
    }

    func allocate(width: Int, height: Int, pixelFormat: MTLPixelFormat) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: max(width, 1),
            height: max(height, 1),
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        let sizeAlign = device.heapTextureSizeAndAlign(descriptor: descriptor)
        for heap in heaps where heap.maxAvailableSize(alignment: sizeAlign.align) >= sizeAlign.size {
            if let texture = heap.makeTexture(descriptor: descriptor) {
                heapTextures[ObjectIdentifier(texture as AnyObject)] = texture
                return texture
            }
        }
        let heapSize = max(preferredHeapSize, Int(sizeAlign.size) + (16 << 20))
        if let heap = makeHeap(size: heapSize), heap.maxAvailableSize(alignment: sizeAlign.align) >= sizeAlign.size,
           let texture = heap.makeTexture(descriptor: descriptor) {
            heapTextures[ObjectIdentifier(texture as AnyObject)] = texture
            return texture
        }
        // Fallback: device-private texture outside the heap (never aliased).
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw OpticalPipelineError.textureAllocationFailed
        }
        return texture
    }

    /// Marks every still-live heap texture `makeAliasable()` except the kept set. Call ONLY after
    /// `commitAndWait` has completed every command buffer that references those textures (no
    /// GPU work in flight): tracked-heap barriers cover intra-command-buffer dependencies and
    /// this releases consumed heap slices immediately for the next stage group.
    func makeAliasable(_ textures: [MTLTexture]) {
        for texture in textures {
            let identifier = ObjectIdentifier(texture as AnyObject)
            if let owned = heapTextures.removeValue(forKey: identifier) {
                owned.makeAliasable()
            }
        }
    }

    func makeAllAliasable(except kept: [MTLTexture] = []) {
        let keptIDs = Set(kept.map { ObjectIdentifier($0 as AnyObject) })
        let identifiers = heapTextures.keys.filter { !keptIDs.contains($0) }
        for identifier in identifiers {
            if let texture = heapTextures.removeValue(forKey: identifier) {
                texture.makeAliasable()
            }
        }
    }

    func destroy() {
        for heap in heaps {
            _ = heap.setPurgeableState(.empty)
        }
        heaps.removeAll()
        heapTextures.removeAll()
    }
}

/// Outcome statistics of one awaited Metal command buffer submission.
struct MetalCommandBufferStats: Sendable {
    /// `gpuEndTime - gpuStartTime` in milliseconds when both timestamps are available, else 0.
    let gpuMilliseconds: Double
    let statusLabel: String
}

/// Failure raised by `commitAndAwaitMetalCommandBuffer` (carries the full Metal error text).
enum MetalCommandBufferFailure: Error, LocalizedError, Sendable, Equatable {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let detail): detail
        }
    }
}

/// First-wins completion gate shared by the Metal command-buffer completion handler and timeout
/// timer. Supports any number of concurrent waiters and guarantees every checked continuation is
/// resumed exactly once with the first outcome — even if the GPU never completes or the caller's
/// task is cancelled.
final class MetalCommandBufferGate: @unchecked Sendable {
    enum Outcome: Sendable {
        case finished(statusLabel: String, errorDescription: String?, gpuMilliseconds: Double)
        case timedOut
    }

    private let lock = NSLock()
    private var outcome: Outcome?
    private var waiters: [CheckedContinuation<Outcome, Never>] = []

    func resume(_ value: Outcome) {
        lock.lock()
        if outcome != nil {
            lock.unlock()
            return
        }
        outcome = value
        let parked = waiters
        waiters.removeAll()
        lock.unlock()
        for continuation in parked {
            continuation.resume(returning: value)
        }
    }

    func wait() async -> Outcome {
        await withCheckedContinuation { (continuation: CheckedContinuation<Outcome, Never>) in
            lock.lock()
            if let outcome {
                lock.unlock()
                continuation.resume(returning: outcome)
                return
            }
            waiters.append(continuation)
            lock.unlock()
        }
    }
}

private func metalCommandBufferStatusLabel(_ status: MTLCommandBufferStatus) -> String {
    switch status {
    case .notEnqueued: return "notEnqueued"
    case .enqueued: return "enqueued"
    case .committed: return "committed"
    case .scheduled: return "scheduled"
    case .completed: return "completed"
    case .error: return "error"
    @unknown default: return "unknown"
    }
}

private func metalErrorDescription(_ error: (any Error)?) -> String? {
    guard let error else { return nil }
    let ns = error as NSError
    return "domain=\(ns.domain) code=\(ns.code) description=\(error.localizedDescription) raw=\(String(describing: error))"
}

/// Finalizes a `MetalCommandBufferGate` outcome into recorded stats or a typed failure.
///
/// Pure and synchronous so it is directly unit-testable (including the `.timedOut` path that
/// must surface a visible `optical:error` on a stalled command buffer).
func resolveMetalCommandBufferOutcome(
    _ outcome: MetalCommandBufferGate.Outcome,
    liveStatusLabel: String,
    liveErrorDescription: String?,
    timeoutSeconds: TimeInterval,
    label: String
) throws -> MetalCommandBufferStats {
    switch outcome {
    case .finished(let handlerStatus, let handlerError, let gpuMilliseconds):
        let completedOK = handlerStatus == "completed"
            && liveStatusLabel == "completed"
            && liveErrorDescription == nil
            && handlerError == nil
        if completedOK {
            let stats = MetalCommandBufferStats(gpuMilliseconds: gpuMilliseconds, statusLabel: "completed")
            OpticalTelemetryContext.recorder?.record(stats)
            return stats
        }
        let detail = "\(label) status=\(handlerStatus) error=\(handlerError ?? liveErrorDescription ?? "nil")"
        OpticalTelemetryContext.recorder?.recordFailure(detail)
        throw MetalCommandBufferFailure.failed(detail)
    case .timedOut:
        let safeTimeout = timeoutSeconds.isFinite ? min(max(timeoutSeconds, 0.0), 3600.0) : 20.0
        let detail = "\(label) timed out after \(Int((safeTimeout * 1000.0).rounded()))ms status=\(liveStatusLabel) error=\(liveErrorDescription ?? "nil")"
        OpticalTelemetryContext.recorder?.recordFailure(detail)
        throw MetalCommandBufferFailure.failed(detail)
    }
}

/// Races a `MetalCommandBufferGate` against an un-cancellable timeout task, invoking `start`
/// (normally `MTLCommandBuffer.commit()`) AFTER the timer is armed.
///
/// Stage 9B-Fix-3C timeout-delivery fix:
/// * The timer is armed **before** `start()` runs, so the timeout outcome can no longer be
///   suppressed by a synchronous `commit()` that blocks in the Metal driver (device fault /
///   command-queue stall): previously the `Task` was created after `commit()`, leaving that
///   whole window un-timed; the timeout error is thrown once `commit()` returns.
/// * The timer is a `Task.detached` so it never inherits the caller's actor executor. Because
///   the helper is `nonisolated(nonsending)` and runs on the caller's executor
///   (`CoCAndTileEngine` / `PSFBaker` / `OpticalPipeline`), a structured `Task { }` would be
///   enqueued on that same serial executor — if the caller's actor is pinned by the stalled
///   synchronous Metal call, the timer could never start. A detached, un-cancellable timer
///   always fires, so `optical:error ... timed out after 20000ms` can never be skipped.
/// * The gate's checked continuation is cancellation-safe and resumed exactly once; the timer
///   is cancelled only after the first outcome has been delivered.
nonisolated(nonsending) func awaitMetalCommandGate(
    _ gate: MetalCommandBufferGate,
    timeoutSeconds: TimeInterval,
    start: () -> Void
) async -> MetalCommandBufferGate.Outcome {
    let clampedTimeout = timeoutSeconds.isFinite ? min(max(timeoutSeconds, 0.001), 3600.0) : 20.0
    let timeoutMilliseconds = Int64((clampedTimeout * 1000.0).rounded())
    // Justified `Task.detached` (AGENTS §2): the watchdog timer must not inherit the caller's
    // actor isolation/executor, or a stalled caller actor would also starve the timeout task.
    let timer = Task.detached(priority: .utility) {
        do {
            try await Task.sleep(for: .milliseconds(timeoutMilliseconds))
        } catch {
            return
        }
        gate.resume(.timedOut)
    }
    start()
    let outcome = await gate.wait()
    timer.cancel()
    return outcome
}

/// Commits a Metal command buffer and awaits its completion handler under a hard timeout, so a
/// GPU stall / device removal can never leave a Swift continuation unresumed. Every command
/// buffer outcome is checked for `status == .error`, non-nil `error`, or non-`.completed` status
/// and thrown with the full `commandBuffer.error` description (never silently ignored).
/// `nonisolated(nonsending)`: runs on the caller's executor so a non-`Sendable`
/// `MTLCommandBuffer` from an actor / test task is never sent across an isolation boundary
/// (Swift 6.2+ region isolation); only the lock-protected `Sendable` gate crosses to the timer.
nonisolated(nonsending) func commitAndAwaitMetalCommandBuffer(
    _ commandBuffer: MTLCommandBuffer,
    timeoutSeconds: TimeInterval,
    label: String
) async throws -> MetalCommandBufferStats {
    let gate = MetalCommandBufferGate()
    commandBuffer.addCompletedHandler { buffer in
        let start = buffer.gpuStartTime
        let end = buffer.gpuEndTime
        let gpuMs = (start > 0 && end > start) ? (end - start) * 1000.0 : 0.0
        gate.resume(.finished(
            statusLabel: metalCommandBufferStatusLabel(buffer.status),
            errorDescription: metalErrorDescription(buffer.error),
            gpuMilliseconds: gpuMs
        ))
    }
    let outcome = await awaitMetalCommandGate(gate, timeoutSeconds: timeoutSeconds) {
        commandBuffer.commit()
    }
    let observedStatus = metalCommandBufferStatusLabel(commandBuffer.status)
    let observedError = metalErrorDescription(commandBuffer.error)
    return try resolveMetalCommandBufferOutcome(
        outcome,
        liveStatusLabel: observedStatus,
        liveErrorDescription: observedError,
        timeoutSeconds: timeoutSeconds,
        label: label
    )
}

/// Lock-protected per-render optical telemetry accumulator: per-sub-stage GPU execution time
/// (`gpuEndTime - gpuStartTime`), command-buffer count and last observed status.
final class OpticalTelemetryRecorder: @unchecked Sendable {
    struct StageSnapshot: Sendable {
        let gpuMilliseconds: Double
        let bufferCount: Int
        let statusLabel: String
    }

    private let lock = NSLock()
    private var currentStage = "coc"
    private var stageGPU: [String: Double] = ["coc": 0]
    private var stageBuffers: [String: Int] = ["coc": 0]
    private var stageStatus: [String: String] = ["coc": "n/a"]
    private var totalGPU: Double = 0
    private var totalBuffers: Int = 0
    private var lastStatus = "n/a"
    private var lastFailure: String?

    func beginStage(_ stage: String) {
        lock.lock()
        currentStage = stage
        if stageGPU[stage] == nil {
            stageGPU[stage] = 0
            stageBuffers[stage] = 0
            stageStatus[stage] = "n/a"
        }
        lock.unlock()
    }

    func record(_ stats: MetalCommandBufferStats) {
        lock.lock()
        let stage = currentStage
        stageGPU[stage, default: 0] += stats.gpuMilliseconds
        stageBuffers[stage, default: 0] += 1
        stageStatus[stage] = stats.statusLabel
        totalGPU += stats.gpuMilliseconds
        totalBuffers += 1
        lastStatus = stats.statusLabel
        lock.unlock()
    }

    func recordFailure(_ detail: String) {
        lock.lock()
        let stage = currentStage
        stageBuffers[stage, default: 0] += 1
        stageStatus[stage] = "error"
        totalBuffers += 1
        lastStatus = "error"
        lastFailure = detail
        lock.unlock()
    }

    func snapshot(_ stage: String) -> StageSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return StageSnapshot(
            gpuMilliseconds: stageGPU[stage] ?? 0,
            bufferCount: stageBuffers[stage] ?? 0,
            statusLabel: stageStatus[stage] ?? "n/a"
        )
    }

    var totalGPUMilliseconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return totalGPU
    }

    var totalBufferCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return totalBuffers
    }

    var lastStatusLabel: String {
        lock.lock()
        defer { lock.unlock() }
        return lastStatus
    }

    /// Stage currently being recorded (used by the terminal `optical:cancelled` / `optical:error`
    /// breadcrumbs so a disappeared render names the exact stage it stopped at).
    var currentStageLabel: String {
        lock.lock()
        defer { lock.unlock() }
        return currentStage
    }

    var lastFailureDescription: String? {
        lock.lock()
        defer { lock.unlock() }
        return lastFailure
    }
}

/// Task-local carrier so every `commitAndWait` in the active `OpticalPipeline.render` task
/// reports GPU execution time / status to that render's `OpticalTelemetryRecorder`.
enum OpticalTelemetryContext {
    @TaskLocal static var recorder: OpticalTelemetryRecorder?
}

/// Non-actor resampler for `OpticalPipeline.cropResample` so the non-`Sendable` `MTLTexture`
/// input/output never cross an actor boundary. Owns only immutable Metal handles (queue/pipeline)
/// shared with the serial `OpticalPipeline` actor; command buffers execute in FIFO GPU order.
final class OpticalCropResampler: @unchecked Sendable {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelineState: MTLComputePipelineState

    init(device: MTLDevice, commandQueue: MTLCommandQueue, pipelineState: MTLComputePipelineState) {
        self.device = device
        self.commandQueue = commandQueue
        self.pipelineState = pipelineState
    }

    func crop(
        texture: MTLTexture,
        cropNormalized: CGRect,
        rotationSteps: Int,
        targetWidth: Int,
        targetHeight: Int
    ) async throws -> MTLTexture {
        let outW = max(targetWidth, 1)
        let outH = max(targetHeight, 1)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: outW,
            height: outH,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let output = device.makeTexture(descriptor: descriptor) else {
            throw OpticalPipelineError.textureAllocationFailed
        }
        let steps = UInt32(((rotationSteps % 4) + 4) % 4)
        var uniforms = BlurUniforms(
            image: SIMD4<UInt32>(UInt32(clamping: outW), UInt32(clamping: outH), steps, 0),
            params: SIMD4<Float>(
                Float(cropNormalized.origin.x),
                Float(cropNormalized.origin.y),
                Float(cropNormalized.size.width),
                Float(cropNormalized.size.height)
            )
        )
        guard let commandBuffer = commandQueue.makeCommandBuffer() else {
            throw OpticalPipelineError.commandBufferFailed("Unable to allocate a crop command buffer.")
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw OpticalPipelineError.encoderUnavailable
        }
        encoder.setComputePipelineState(pipelineState)
        encoder.setTexture(texture, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<BlurUniforms>.stride, index: 0)
        encoder.setTexture(output, index: 1)
        let groupWidth = 16
        let groupHeight = 16
        encoder.dispatchThreadgroups(
            MTLSize(
                width: max((outW + groupWidth - 1) / groupWidth, 1),
                height: max((outH + groupHeight - 1) / groupHeight, 1),
                depth: 1
            ),
            threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1)
        )
        encoder.endEncoding()
        do {
            _ = try await commitAndAwaitMetalCommandBuffer(
                commandBuffer,
                timeoutSeconds: OpticalPipeline.commandBufferTimeoutSeconds,
                label: "opticalCropResample"
            )
        } catch let failure as MetalCommandBufferFailure {
            throw OpticalPipelineError.commandBufferFailed(failure.localizedDescription)
        }
        return output
    }
}

/// Owns transient `MTLBuffer`s (weights, histograms, scratch) for one render.
private final class OpticalBufferCache {
    private let device: MTLDevice
    private var buffers: [MTLBuffer] = []

    init(device: MTLDevice) {
        self.device = device
    }

    func make(length: Int) throws -> MTLBuffer {
        guard let buffer = device.makeBuffer(length: max(length, 16), options: .storageModeShared) else {
            throw OpticalPipelineError.bufferAllocationFailed
        }
        buffers.append(buffer)
        return buffer
    }

    func zeroed(length: Int) throws -> MTLBuffer {
        let buffer = try make(length: length)
        buffer.contents().initializeMemory(as: UInt8.self, repeating: 0, count: max(length, 16))
        return buffer
    }

    func filled(length: Int, byte: UInt8) throws -> MTLBuffer {
        let buffer = try make(length: length)
        buffer.contents().initializeMemory(as: UInt8.self, repeating: byte, count: max(length, 16))
        return buffer
    }

    func floatBuffer(_ values: [Float]) throws -> MTLBuffer {
        let buffer = try make(length: values.count * MemoryLayout<Float>.stride)
        values.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                buffer.contents().copyMemory(from: base, byteCount: values.count * MemoryLayout<Float>.stride)
            }
        }
        return buffer
    }

    func float2Buffer(_ values: [SIMD2<Float>]) throws -> MTLBuffer {
        let buffer = try make(length: values.count * MemoryLayout<SIMD2<Float>>.stride)
        values.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                buffer.contents().copyMemory(from: base, byteCount: raw.count)
            }
        }
        return buffer
    }

    func clear() {
        buffers.removeAll()
    }
}

// MARK: - OpticalPipeline actor

/// Non-`MainActor` Metal actor coordinating Optical Stages 1–23 end to end:
/// `DepthEstimatorProtocol` → Stage 7 `PSFBaker` → Stages 6/8/9 `CoCAndTileEngine`
/// → Stage 10–23 Metal compute kernels from `default.metallib`.
///
/// All transient textures are allocated from a private `MTLHeap` arena and aliased
/// via `makeAliasable()` between the Stage 10–13, Stage 14–20 and Stage 21–23 groups.
actor OpticalPipeline {
    static let shared: OpticalPipeline? = try? OpticalPipeline()

    static let totalStages = 23

    // MARK: Bokeh-field performance & watchdog bounds (Stage 9B-Fix-2D)

    /// Long-edge cap of the reduced-resolution bokeh field (Stages 10–20). At the 6000 px
    /// full-cinema export this runs the heavy out-of-focus gather/scatter field at ≤ 2048 px
    /// (≈ 2.8 MP instead of 24 MP) and composites full-resolution in-focus pixels back with
    /// `bokehFieldCompositeKernel`, so in-focus subjects keep 100% native 24 MP detail while
    /// the GPU never executes a multi-billion-tap full-resolution gather (iOS GPU watchdog).
    static let bokehFieldLongEdgeCap = 2048
    /// Full-resolution |CoC| (px) below which the composite keeps the native sharp pixel.
    static let bokehFieldInFocusCoC: Float = 0.5
    /// Near-focus handoff band factors, in *field* pixels: the full-resolution 16-tap Vogel
    /// micro-disc gather covers `0.5 px < |CoC| <= handoffMax`, and the smoothstep into the
    /// reduced-resolution bokeh field runs across `bokehFieldHandoffMinFactor / fieldScale`
    /// to `bokehFieldHandoffMaxFactor / fieldScale` (≈ 4.4 px → 10.3 px at the 6000 px cap).
    static let bokehFieldHandoffMinFactor: Double = 1.5
    static let bokehFieldHandoffMaxFactor: Double = 3.5
    /// Vogel taps of the full-resolution near-focus micro-disc gather.
    static let bokehFieldMicroTaps = 16
    /// Pixel budget for one split `psfGatherKernel` row-band command buffer.
    static let gatherBandPixelBudget = 512_000
    /// Pixel budget for one split `bokehSplatAccumulateKernel` row-band command buffer.
    static let splatBandPixelBudget = 512_000
    /// Per-frame top-intensity cap on specular points splatted (strongest by peak luminance);
    /// also applied right after detection so RL refinement and splat scatter stay bounded.
    static let maximumSplatPoints = 384
    /// Hard cap on tile linked-list entries (8 B each) so the splat never balloons RAM.
    static let maximumSplatEntries = 2_000_000
    /// Points per `bokehSplatNormKernel` command buffer.
    static let splatNormChunkPoints = 256
    /// Hard timeout for any single optical Metal command buffer wait.
    static let commandBufferTimeoutSeconds: TimeInterval = 20.0
    /// True absolute scene-linear luminance floor for specular detection (`1.0` = diffuse scene
    /// white). Backlit scenes have low P70; multiplying by 1.6 alone produced ~0.42 thresholds
    /// that classified mesh holes / window grilles / sky fringe as thousands of white points.
    static let specularAbsoluteFloor: Float = 1.0
    /// Stage 9D-Fix-1 specular extraction calibration: linear luminance above the exposure-adapted
    /// threshold (`max(absoluteFloor, 1.6× P70)`, clamped ≤ 2.0) AND 2.2× the local neighborhood
    /// mean, plus the shader's local peak-isolation / foreground-discontinuity gates.
    static let specularRelativeThreshold: Float = 2.2

    /// Exposure-adapted absolute specular luminance threshold from the Stage 8 P70 guide scale,
    /// never below the absolute scene-linear diffuse-white floor.
    nonisolated static func specularAbsThreshold(guideScale: Float) -> Float {
        let midWhite = guideScale.isFinite && guideScale > 0 ? guideScale : 0.18
        return min(max(midWhite * 1.6, specularAbsoluteFloor), 2.0)
    }

    /// Scale applied to the working frame to obtain the bokeh-field resolution (`1.0` when the
    /// frame's long edge already fits `bokehFieldLongEdgeCap`).
    nonisolated static func bokehFieldScale(width: Int, height: Int) -> Double {
        let longEdge = max(width, height)
        guard longEdge > bokehFieldLongEdgeCap else { return 1.0 }
        return Double(bokehFieldLongEdgeCap) / Double(longEdge)
    }

    /// Full-resolution |CoC| handoff band (px) for `fieldScale`: the near-focus micro-disc
    /// gather runs up to `max` and the field bokeh blend ramps `min...max`.
    nonisolated static func bokehFieldHandoff(fieldScale: Double) -> (min: Float, max: Float) {
        let safeScale = max(fieldScale.isFinite ? fieldScale : 1.0, 1e-3)
        let low = Float(bokehFieldHandoffMinFactor / safeScale)
        let high = Float(bokehFieldHandoffMaxFactor / safeScale)
        return (low, max(high, low + 1e-4))
    }

    /// Pure mirror of `bokehFieldCompositeKernel`'s near-focus weights: `micro` blends the
    /// native sharp pixel into the 16-tap micro-disc gather, `field` blends that into the
    /// reduced-resolution bokeh field. Both are continuous smoothsteps in full-res |CoC|.
    nonisolated static func bokehFieldCompositeWeights(
        cocMagnitude: Float,
        inFocusCoC: Float = OpticalPipeline.bokehFieldInFocusCoC,
        handoffMin: Float,
        handoffMax: Float
    ) -> (micro: Float, field: Float) {
        let magnitude = max(cocMagnitude.isFinite ? cocMagnitude : 0, 0)
        let low = max(inFocusCoC, 0)
        let minCoc = max(handoffMin, low + 1e-4)
        let maxCoc = max(handoffMax, minCoc + 1e-4)
        func smooth(_ edge0: Float, _ edge1: Float, _ value: Float) -> Float {
            let t = min(max((value - edge0) / (edge1 - edge0), 0), 1)
            return t * t * (3 - 2 * t)
        }
        let fieldWeight = smooth(minCoc, maxCoc, magnitude)
        let micro = smooth(low, max(low * 2, low + 0.25), magnitude)
        return (micro, fieldWeight)
    }

    /// Pure mirror of `bokehFieldCompositeKernel`'s foreground bokeh-spill coverage blend
    /// (`smoothstep(0.01, 0.20, coverage)`). Non-zero coverage on an in-focus background pixel
    /// inside an out-of-focus foreground layer's spill keeps the blurred field instead of a
    /// sharp CoC≈0 white cutout rim.
    nonisolated static func bokehFieldCoverageBlend(foregroundCoverage: Float) -> Float {
        let coverage = min(max(foregroundCoverage.isFinite ? foregroundCoverage : 0, 0), 1)
        let t = min(max((coverage - 0.01) / 0.19, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Pure mirror of `bokehFieldCompositeKernel`'s effective field weight including the
    /// foreground-spill coverage override (`centerCoc >= -inFocusCoC` only).
    nonisolated static func bokehFieldEffectiveFieldWeight(
        cocMagnitude: Float,
        foregroundCoverage: Float,
        centerCoc: Float,
        inFocusCoC: Float = OpticalPipeline.bokehFieldInFocusCoC,
        handoffMin: Float,
        handoffMax: Float
    ) -> Float {
        let weights = bokehFieldCompositeWeights(
            cocMagnitude: cocMagnitude,
            inFocusCoC: inFocusCoC,
            handoffMin: handoffMin,
            handoffMax: handoffMax
        )
        let low = max(inFocusCoC, 0)
        if centerCoc >= -low {
            return max(weights.field, bokehFieldCoverageBlend(foregroundCoverage: foregroundCoverage))
        }
        return weights.field
    }

    /// Emits one `optical:<stage>` sub-stage log line with elapsed ms, accumulated GPU execution
    /// time (`gpuEndTime - gpuStartTime` when > 0), last command-buffer status, buffer count,
    /// current RAM footprint (MB) and stage-specific details. Synchronous flush survives a hang.
    nonisolated static func logOpticalStage(
        _ stage: String,
        elapsedMilliseconds: Double,
        recorder: OpticalTelemetryRecorder,
        recorderStage: String? = nil,
        details: String
    ) {
        let snapshot = recorder.snapshot(recorderStage ?? stage)
        let gpuText = snapshot.gpuMilliseconds > 0
            ? String(format: "%.1f", snapshot.gpuMilliseconds)
            : "0"
        let message = "optical:\(stage) elapsedMs=\(Int(elapsedMilliseconds.rounded())) gpuMs=\(gpuText) status=\(snapshot.statusLabel) buffers=\(snapshot.bufferCount) ramMB=\(AppSessionLogger.currentPhysFootprintMB()) \(details)"
        AppSessionLogger.shared.log(.capture, message, flushImmediately: true)
    }

    /// Stage 9B-Fix-3C: flush-immediate `coc:<pass>` breadcrumb for the Stage 14 foreground
    /// layer partition (full exports only) carrying the live telemetry-recorder status.
    nonisolated static func logCoCSubStage(
        _ name: String,
        elapsedMilliseconds: Double,
        details: String
    ) {
        let recorder = OpticalTelemetryContext.recorder
        let status = recorder?.lastStatusLabel ?? "n/a"
        let buffers = recorder?.totalBufferCount ?? 0
        let elapsed = elapsedMilliseconds.isFinite ? max(elapsedMilliseconds, 0) : 0
        let message = "coc:\(name) elapsedMs=\(Int(elapsed.rounded())) status=\(status) buffers=\(buffers) ramMB=\(AppSessionLogger.currentPhysFootprintMB()) \(details)"
        AppSessionLogger.shared.log(.capture, message, flushImmediately: true)
    }

    // MARK: - Swift 6.4 `-O` executor-hop safe telemetry scopes (Stage 9B-Fix-3E)

    /// Installs the per-render `OpticalTelemetryContext` recorder task-local and awaits the
    /// actor-isolated `performRender` from a **nonisolated** static helper.
    ///
    /// The `TaskLocal.withValue` scope must not be written inline around actor-isolated work.
    /// In the Swift 6.4 SDK the async `withValue(_:operation:)` parameter is
    /// `nonisolated(nonsending)`, so a closure created inside `OpticalPipeline` that touches
    /// `self` (calling `self.performRender`) "behaves like" a `nonisolated(nonsending)` function
    /// and receives the actor as an implicit `Builtin.ImplicitActor` parameter. Swift 6.4.0–6.4.3
    /// at `-O` shipped an `OptimizeHopToExecutor` regression (swift#92915, fixed by swift#93358 in
    /// Swift 6.4.4 / Xcode 27.3) that dropped the hop back to the calling actor for exactly those
    /// closures once they suspended on another actor or on a continuation: the render task kept
    /// running **off** the `OpticalPipeline` executor after the Stage 6–9 awaits (unsynchronized
    /// actor state, lost resumptions) with no error and no command-buffer timeout — visible only
    /// in the Release `-O` device archive because CI compiles Simulator tests with `-Onone`.
    ///
    /// Creating the `withValue` closure here (a nonisolated context) makes it a plain nonisolated
    /// async closure without an implicit actor parameter: it crosses into the actor with one real
    /// `await` hop into `performRender`, and every suspension inside `performRender` is then an
    /// ordinary actor-isolated function hop.
    private nonisolated static func renderWithTelemetryRecorder(
        pipeline: OpticalPipeline,
        request: OpticalRenderRequest,
        progress: (@Sendable (OpticalStageProgress) -> Void)?,
        recorder: OpticalTelemetryRecorder
    ) async throws -> OpticalRenderResult {
        try await OpticalTelemetryContext.$recorder.withValue(recorder) {
            try await pipeline.performRender(request: request, progress: progress, recorder: recorder)
        }
    }

    /// Same nonisolated task-local scope for the Stage 7 PSF bake, so the PSF recorder's GPU
    /// time / buffer counts never leak into the `optical:coc` counters (see
    /// `renderWithTelemetryRecorder` for why the closure must not inherit actor isolation).
    private nonisolated static func bakeAtlasesWithTelemetryRecorder(
        _ baker: PSFBaker,
        lens: LensProfile,
        aperture: Double?,
        recorder: OpticalTelemetryRecorder
    ) async throws -> PSFAtlasPair {
        try await OpticalTelemetryContext.$recorder.withValue(recorder) {
            try await baker.bakeDualSignAtlases(for: lens, aperture: aperture)
        }
    }

    /// Equal-mass log-spaced strata centers for continuous-depth foreground scenes (Stage
    /// 9B-Fix-3): splits a jump-weighted histogram into `count` quantile strata, deduplicated by
    /// the same 25% log-distance merge used by peak picking.
    ///
    /// Strictly `O(count × bins)` with every loop bounded; empty/zero-mass histograms, mismatched
    /// edges, non-finite totals/edges/centers and huge `count` values are all guarded so the
    /// function always returns finite, strictly positive, sorted centres.
    /// Published on the main `OpticalPipeline` body (not the private implementation extension) so
    /// the pure-math regression tests can exercise it directly with `@testable import`.
    nonisolated static func stratifiedLayerCenters(
        weightedHistogram: [UInt32],
        edges: [Double],
        count: Int
    ) -> [Double] {
        let bins = weightedHistogram.count
        guard bins > 0, edges.count == bins + 1, count >= 2 else { return [] }
        let strataCount = min(count, bins)
        var total = 0.0
        for value in weightedHistogram {
            total += Double(value)
        }
        guard total.isFinite, total > 0 else { return [] }
        var centers: [Double] = []
        for stratum in 0..<strataCount {
            let target = (Double(stratum) + 0.5) / Double(strataCount) * total
            var cumulative = 0.0
            var chosen = bins - 1
            for (index, value) in weightedHistogram.enumerated() {
                cumulative += Double(value)
                if cumulative >= target {
                    chosen = index
                    break
                }
            }
            let lowEdge = edges[chosen]
            let highEdge = edges[chosen + 1]
            let safeLow = lowEdge.isFinite ? max(lowEdge, 1e-9) : 1e-9
            let safeHigh = highEdge.isFinite ? max(highEdge, 1e-9) : safeLow
            let center = (safeLow * max(safeHigh, safeLow)).squareRoot()
            guard center.isFinite, center > 0 else { continue }
            if let last = centers.last,
               abs(log(center / last)) <= OcclusionLayerMath.mergeLogDistance {
                continue
            }
            centers.append(center)
        }
        return centers.sorted()
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let library: MTLLibrary
    private let psfBaker: PSFBaker
    private let cocEngine: CoCAndTileEngine
    private let lutGenerator: DistortionLUTGenerator
    private let depthEstimator: any DepthEstimatorProtocol
    private let guidedDepthUpsampler: GuidedDepthUpsampler
    private let dummyLayerTexture: MTLTexture
    nonisolated let cropResampler: OpticalCropResampler
    private var pipelines: [String: MTLComputePipelineState] = [:]

    init(depthEstimator: (any DepthEstimatorProtocol)? = nil) throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw OpticalPipelineError.metalUnavailable
        }
        guard let queue = device.makeCommandQueue() else {
            throw OpticalPipelineError.commandQueueUnavailable
        }
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else if let bundleLibrary = try? device.makeDefaultLibrary(bundle: .main) {
            library = bundleLibrary
        } else {
            throw OpticalPipelineError.libraryUnavailable
        }
        let baker: PSFBaker
        if let shared = PSFBaker.shared {
            baker = shared
        } else {
            do {
                baker = try PSFBaker()
            } catch {
                throw OpticalPipelineError.pipelineCreationFailed("PSFBaker: \(error.localizedDescription)")
            }
        }
        let coc: CoCAndTileEngine
        if let shared = CoCAndTileEngine.shared {
            coc = shared
        } else {
            do {
                coc = try CoCAndTileEngine()
            } catch {
                throw OpticalPipelineError.pipelineCreationFailed("CoCAndTileEngine: \(error.localizedDescription)")
            }
        }
        let dummyDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Uint,
            width: 1,
            height: 1,
            mipmapped: false
        )
        dummyDescriptor.usage = [.shaderRead]
        dummyDescriptor.storageMode = .shared
        guard let dummy = device.makeTexture(descriptor: dummyDescriptor) else {
            throw OpticalPipelineError.textureAllocationFailed
        }
        var zero: UInt32 = 0
        let zeroRegion = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: 1, height: 1, depth: 1))
        withUnsafeBytes(of: &zero) { raw in
            if let base = raw.baseAddress {
                dummy.replace(region: zeroRegion, mipmapLevel: 0, withBytes: base, bytesPerRow: 4)
            }
        }
        guard let cropFunction = library.makeFunction(name: OpticalKernelName.opticalCropResample) else {
            throw OpticalPipelineError.functionMissing(OpticalKernelName.opticalCropResample)
        }
        let cropPSO: MTLComputePipelineState
        do {
            cropPSO = try device.makeComputePipelineState(function: cropFunction)
        } catch {
            throw OpticalPipelineError.pipelineCreationFailed("\(OpticalKernelName.opticalCropResample): \(error.localizedDescription)")
        }
        self.device = device
        self.commandQueue = queue
        self.library = library
        self.psfBaker = baker
        self.cocEngine = coc
        self.lutGenerator = DistortionLUTGenerator()
        self.depthEstimator = depthEstimator ?? DepthPro2CoreMLEstimator.shared
        let guidedUpsampler: GuidedDepthUpsampler
        do {
            guidedUpsampler = try GuidedDepthUpsampler(device: device, library: library)
        } catch {
            throw OpticalPipelineError.pipelineCreationFailed("GuidedDepthUpsampler: \(error.localizedDescription)")
        }
        self.guidedDepthUpsampler = guidedUpsampler
        self.dummyLayerTexture = dummy
        self.cropResampler = OpticalCropResampler(device: device, commandQueue: queue, pipelineState: cropPSO)
    }

    // MARK: - Public API

    /// Runs Optical Stages 1–23 on a linear scene-radiance texture. Wraps the render in an
    /// `OpticalTelemetryContext` recorder task-local so every awaited command buffer reports its
    /// GPU time/status to the `optical:*` sub-stage logs, and emits `optical:error` with the full
    /// Metal `commandBuffer.error` description on any failure.
    func render(
        request: OpticalRenderRequest,
        progress: (@Sendable (OpticalStageProgress) -> Void)? = nil
    ) async throws -> OpticalRenderResult {
        let start = ContinuousClock.now
        let recorder = OpticalTelemetryRecorder()
        let apertureText = request.aperture.map { String(format: "%.2f", $0) } ?? "open"
        AppSessionLogger.shared.log(
            .capture,
            "optical:enter dims=\(request.linearTexture.width)x\(request.linearTexture.height) lens=\(request.lens.id) aperture=\(apertureText) tier=\(request.qualityTier.rawValue) guided=\(String(format: "%.2f", request.guidedDepthUpsampleStrength)) unloadAfterGuided=\(request.unloadDepthModelAfterGuided) ramMB=\(AppSessionLogger.currentPhysFootprintMB())",
            flushImmediately: true
        )
        // Stage 9B-Fix-3D terminal guard: every `optical:enter` line must be paired with a
        // terminal line (`optical:done` on success, `optical:cancelled` on task cancellation,
        // `optical:error` on any thrown failure). If the task unwinds through a cancellation
        // path that never reaches `performRender`'s end, the `defer` still emits
        // `optical:cancelled` flush-immediately so a render can never disappear silently.
        let dimsText = "\(request.linearTexture.width)x\(request.linearTexture.height)"
        var loggedTerminal = false
        defer {
            if !loggedTerminal {
                let elapsed = Self.milliseconds(from: start, to: ContinuousClock.now)
                AppSessionLogger.shared.log(
                    .capture,
                    level: .warning,
                    "optical:cancelled elapsedMs=\(Int(elapsed.rounded())) status=\(recorder.lastStatusLabel) buffers=\(recorder.totalBufferCount) stage=\(recorder.currentStageLabel) reason=unterminated ramMB=\(AppSessionLogger.currentPhysFootprintMB()) dims=\(dimsText) commandBufferError=\(recorder.lastFailureDescription ?? "none")",
                    flushImmediately: true
                )
            }
        }
        do {
            // Stage 9B-Fix-3E: install the telemetry task-local from a **nonisolated** static
            // helper instead of wrapping `self.performRender` in an inline
            // `OpticalTelemetryContext.$recorder.withValue(recorder) { try await self.performRender(...) }`
            // closure. In the Swift 6.4 SDK `TaskLocal.withValue`'s async operation parameter is
            // `nonisolated(nonsending)`, so a closure created inside this actor that touches
            // `self` "behaves like" a `nonisolated(nonsending)` function (implicit
            // `Builtin.ImplicitActor` parameter), and Swift 6.4.0–6.4.3 at `-O` shipped an
            // `OptimizeHopToExecutor` regression (swift#92915, fixed in swift#93358 / Swift 6.4.4
            // / Xcode 27.3) that deleted such a closure's hop back to its actor after it
            // suspended on another actor or a continuation. The Release (`-O`) device build then
            // continued the optical render off the `OpticalPipeline` executor — the Release-only
            // stall right after `optical:coc-join` that never fired a command-buffer timeout or
            // `optical:error` while `-Onone` Simulator CI stayed green.
            let result = try await Self.renderWithTelemetryRecorder(
                pipeline: self,
                request: request,
                progress: progress,
                recorder: recorder
            )
            // `performRender` logs `optical:done` as its terminal line before returning.
            loggedTerminal = true
            return result
        } catch is CancellationError {
            loggedTerminal = true
            let elapsed = Self.milliseconds(from: start, to: ContinuousClock.now)
            AppSessionLogger.shared.log(
                .capture,
                level: .warning,
                "optical:cancelled elapsedMs=\(Int(elapsed.rounded())) status=\(recorder.lastStatusLabel) buffers=\(recorder.totalBufferCount) stage=\(recorder.currentStageLabel) reason=task-cancelled ramMB=\(AppSessionLogger.currentPhysFootprintMB()) dims=\(dimsText) commandBufferError=\(recorder.lastFailureDescription ?? "none")",
                flushImmediately: true
            )
            throw CancellationError()
        } catch {
            loggedTerminal = true
            let elapsed = Self.milliseconds(from: start, to: ContinuousClock.now)
            AppSessionLogger.shared.log(
                .capture,
                level: .error,
                "optical:error elapsedMs=\(Int(elapsed.rounded())) status=\(recorder.lastStatusLabel) buffers=\(recorder.totalBufferCount) stage=\(recorder.currentStageLabel) ramMB=\(AppSessionLogger.currentPhysFootprintMB()) dims=\(dimsText) error=\(error.localizedDescription) commandBufferError=\(recorder.lastFailureDescription ?? "none")",
                flushImmediately: true
            )
            throw error
        }
    }

    private func performRender(
        request: OpticalRenderRequest,
        progress: (@Sendable (OpticalStageProgress) -> Void)?,
        recorder: OpticalTelemetryRecorder
    ) async throws -> OpticalRenderResult {
        let clock = ContinuousClock()
        let totalStart = clock.now
        var stageStart = totalStart
        let apertureText = request.aperture.map { String(format: "%.2f", $0) } ?? "open"
        let sourceWidth = request.linearTexture.width
        let sourceHeight = request.linearTexture.height
        guard sourceWidth > 0, sourceHeight > 0 else {
            throw OpticalPipelineError.invalidInput("Input texture has zero dimensions.")
        }
        // Stage 9B-Fix-3D: cancelled Darkroom preview tasks (every slider edit calls
        // `previewTask?.cancel()` while an in-flight render keeps running through the shared
        // optical actors) exit at stage boundaries with a typed `CancellationError` that
        // `render` logs as `optical:cancelled` instead of piling superseded renders onto the
        // shared CoC / PSF / optical command queues.
        try Task.checkCancellation()

        // --- Stages 1-5: metric depth ------------------------------------------
        emit(progress, 1, "Running Global Metric Depth Baseline")
        emit(progress, 2, "Tiling Depth Super-Resolution")
        emit(progress, 3, "Aligning Depth Tiles (Huber IRLS)")
        emit(progress, 4, "Removing Depth Seams (Raised Cosine)")
        emit(progress, 5, "Fusing High-Frequency Depth Contours")
        var depthMap: MetricDepthMap
        if let provided = request.depthMap {
            depthMap = provided
        } else {
            // Depth Pro 2 (CoreML) needs scene pixels. When no pre-demosaiced buffer was supplied,
            // read back a compact ≤768 px linear probe of the input so the learned estimator runs
            // on real pixels instead of silently degrading to the plane fallback.
            var probeRGB = request.depthRGBLinear
            var probeWidth = sourceWidth
            var probeHeight = sourceHeight
            if probeRGB == nil {
                let probe = try await makeDepthRGBProbe(from: request.linearTexture)
                probeRGB = probe.rgb
                probeWidth = probe.width
                probeHeight = probe.height
            }
            let input = DepthEstimationInput(
                width: probeWidth,
                height: probeHeight,
                rgbLinear: probeRGB,
                exifFocalLength35mm: request.exifFocalLength35mm,
                depthArchive: request.depthArchive
            )
            let depthQuality: DepthPro2QualityMode = request.qualityTier == .interactivePreview
                ? .standard
                : .ultraExport
            do {
                depthMap = try await depthEstimator.estimateMetricDepth(
                    for: input,
                    qualityMode: depthQuality
                )
            } catch {
                throw OpticalPipelineError.depthEstimationFailed(error.localizedDescription)
            }
        }

        let qualityTier = request.qualityTier
        let arena = OpticalTextureArena(device: device, pixelCount: sourceWidth * sourceHeight)
        defer { arena.destroy() }
        let buffers = OpticalBufferCache(device: device)
        defer { buffers.clear() }
        var transient: [MTLTexture] = []

        // Interactive preview tier: working resolution capped at 1024 px long edge.
        var workingTexture = request.linearTexture
        var width = sourceWidth
        var height = sourceHeight
        if let maxEdge = qualityTier.maxLongEdge, max(sourceWidth, sourceHeight) > maxEdge {
            let scale = Double(maxEdge) / Double(max(sourceWidth, sourceHeight))
            let targetWidth = max(Int((Double(sourceWidth) * scale).rounded()), 1)
            let targetHeight = max(Int((Double(sourceHeight) * scale).rounded()), 1)
            let resized = try makeWorkingTexture(
                width: targetWidth,
                height: targetHeight,
                pixelFormat: .rgba16Float,
                arena: arena,
                transient: &transient,
                shared: false,
                persistent: true
            )
            let commandBuffer = try makeCommandBuffer()
            let uniforms = BlurUniforms.make(width: targetWidth, height: targetHeight, radius: 0)
            try encode2D(commandBuffer, kernel: OpticalKernelName.opticalResample, width: targetWidth, height: targetHeight) { encoder in
                encoder.setTexture(request.linearTexture, index: 0)
                bindUniform(uniforms, to: encoder, index: 0)
                encoder.setTexture(resized, index: 1)
            }
            try await commitAndWait(commandBuffer)
            workingTexture = resized
            width = targetWidth
            height = targetHeight
        }
        AppSessionLogger.shared.log(
            .capture,
            "optical:setup dims=\(width)x\(height) source=\(sourceWidth)x\(sourceHeight) tier=\(qualityTier.rawValue) depth=\(depthMap.width)x\(depthMap.height) depthSource=\(depthMap.source.rawValue) guided=\(String(format: "%.2f", request.guidedDepthUpsampleStrength)) ramMB=\(AppSessionLogger.currentPhysFootprintMB())",
            flushImmediately: true
        )

        // --- Stage 13A: Vision hair-sharp bokeh matte depth fusion (compact depth grid) --------
        // Runs only when explicitly enabled (per-photo toggle, bypassed for Lens: None); operates on
        // the ≤768 px Depth Pro 2 probe + coarse depth map (<1.5 MB, zero full-res textures).
        if request.hairMatteEnabled, depthMap.width > 0, depthMap.height > 0 {
            try Task.checkCancellation()
            if let probe = try? await makeDepthRGBProbe(from: workingTexture) {
                let refined = await VisionHairMatteRefiner.refine(
                    depthMap: depthMap,
                    rgbLinear: probe.rgb,
                    rgbWidth: probe.width,
                    rgbHeight: probe.height
                )
                if let refinedMap = refined.depthMap {
                    depthMap = refinedMap
                }
                AppSessionLogger.shared.log(
                    .capture,
                    "optical:hair-matte enabled=\(!refined.bypassed) coverage=\(String(format: "%.3f", refined.coverage)) elapsedMs=\(Int(refined.elapsedMilliseconds.rounded())) dims=\(depthMap.width)x\(depthMap.height)"
                )
            }
        }

        // --- Pre-Stage 6: RGB-guided depth edge upsampling ----------------------
        // Refine the coarse Depth Pro 2 metric depth map against the full-resolution cropped RGB
        // guide before focus/CoC so bokeh edges snap onto thin stems, hair and high-contrast
        // silhouettes instead of bleeding through a coarse bilinear upsample.
        try Task.checkCancellation()
        let guidedStrength: Double = {
            let value = request.guidedDepthUpsampleStrength
            return value.isFinite ? min(max(value, 0.0), 1.0) : 1.0
        }()
        let depthTexture: MTLTexture
        if guidedStrength > 1e-4, depthMap.width > 0, depthMap.height > 0 {
            let coarseDepth = autoreleasepool {
                Self.coarseDepthMeters(from: depthMap)
            }
            let refinedTexture: MTLTexture
            if request.captureRefinedDepth {
                // Small shared texture (interactive preview ≤ 1024 px) so the refined map can be
                // read straight back for the live Darkroom Depth Map View.
                refinedTexture = try GuidedDepthUpsampler.makeSharedScalarTexture(
                    device: device,
                    values: [Float](repeating: 4.0, count: width * height),
                    width: width,
                    height: height
                )
            } else {
                refinedTexture = try makeWorkingTexture(
                    width: width,
                    height: height,
                    pixelFormat: .r32Float,
                    arena: arena,
                    transient: &transient,
                    shared: false,
                    persistent: true
                )
            }
            let guidedOptions = GuidedDepthUpsampleOptions(
                isEnabled: true,
                strength: guidedStrength,
                radius: 10,
                sigmaSpatial: 1.0,
                sigmaRange: 0.10
            )
            let guidedBuffer = try makeCommandBuffer()
            let guidedTemporaries = try guidedDepthUpsampler.encodeUpsample(
                guide: workingTexture,
                coarseDepthMeters: coarseDepth,
                coarseWidth: depthMap.width,
                coarseHeight: depthMap.height,
                outputDepthMeters: refinedTexture,
                options: guidedOptions,
                personMatte: depthMap.personMatte,
                commandBuffer: guidedBuffer
            )
            try await commitAndWait(guidedBuffer)
            _ = guidedTemporaries
            depthTexture = refinedTexture
        } else {
            let depthMeters: [Float] = autoreleasepool {
                Self.depthMeters(from: depthMap, width: width, height: height)
            }
            depthTexture = try CoCAndTileEngine.makeDepthTexture(depth: depthMeters, width: width, height: height)
        }
        // Stage 9B-Fix-3 memory win: Depth Pro 2's CoreML model (~750 MB resident) is dead once
        // the coarse metric depth has been refined by the guided pass. Drop it before CoC /
        // Stage 10–23 / Film V2 finishing / encode allocate high-resolution heaps.
        if request.unloadDepthModelAfterGuided,
           let coreMLEstimator = depthEstimator as? DepthPro2CoreMLEstimator {
            await coreMLEstimator.unloadModel()
            AppSessionLogger.shared.log(
                .capture,
                "render:depth-model-unloaded stage=guided ramMB=\(AppSessionLogger.currentPhysFootprintMB())",
                flushImmediately: true
            )
        }
        var refinedDepthMap: MetricDepthMap?
        if request.captureRefinedDepth,
           let refinedDepthMeters = GuidedDepthUpsampler.readDepthMeters(from: depthTexture) {
            refinedDepthMap = Self.metricMap(
                fromDepthMeters: refinedDepthMeters,
                width: width,
                height: height,
                source: depthMap.source,
                focalLengthPx: depthMap.focalLengthPx * Double(width) / Double(max(depthMap.width, 1))
            )
        }

        // Stage 9B-Fix-3E: sample the memory budget ONCE here — after the Depth Pro 2 model unload
        // (full exports) and immediately before the CoC engine allocates its luma / inverse-depth /
        // CoC textures — instead of inside the `optical:coc-join` → `optical:coc-prep` window
        // (pure synchronous CPU code). This keeps the device-only `os_proc_available_memory()`
        // kernel query out of the instrumented gap while preserving the 9B-Fix-3D memory state
        // the Stage 15/19 gather-sample tier is calibrated against.
        let budgetSnapshot = MemoryBudgetMonitor.current()

        // --- Stages 6-9: focus, dual-sign PSF atlases, signed CoC, tile bounds --
        try Task.checkCancellation()
        let cocStart = clock.now
        AppSessionLogger.shared.log(
            .capture,
            "optical:coc-start dims=\(width)x\(height) lens=\(request.lens.id) aperture=\(apertureText) guided=\(String(format: "%.2f", guidedStrength)) ramMB=\(AppSessionLogger.currentPhysFootprintMB())",
            flushImmediately: true
        )
        emit(progress, 6, "Selecting Focus Plane")
        let cocRequest = CoCRequest(
            lens: request.lens,
            aperture: request.aperture,
            focusTapX: request.focusTapX,
            focusTapY: request.focusTapY,
            manualFocusDistanceMeters: request.manualFocusDistanceMeters,
            manualFocalLengthMM: request.manualFocalLengthMM,
            maxCoCPx: request.maxCoCPx,
            tileSize: 16,
            logsSubStages: qualityTier == .fullCinemaExport,
            tiltStrength: request.tiltStrength,
            tiltAxisDegrees: request.tiltAxisDegrees
        )
        let cocInputs = CoCTextureInputs(
            rgbLinearTexture: workingTexture,
            fusedDepthMetersTexture: depthTexture
        )
        // Stage 9B-Fix-3D: the Stage 6–9 PSF bake and CoC engine run sequentially on this actor
        // instead of racing two `async let` child tasks across the shared `PSFBaker` and
        // `CoCAndTileEngine` actors. The concurrent `async let` join was the ONLY un-timed,
        // un-logged suspension point between `coc:tiles` and `optical:coc`: if either child's
        // completion or the parent join resumption stalled, the 20 s command-buffer timeout
        // could never fire and the render vanished with no terminal log. Every GPU pass below
        // still routes through `commitAndAwaitMetalCommandBuffer` (hard 20 s timeout + full
        // status/error check), and every step after `coc:tiles` (`coc:post-tiles` from the CoC
        // engine, `optical:coc-join`, `optical:coc-prep`, then `optical:coc`) is logged
        // flush-immediately on BOTH quality tiers (`optical:` namespace keeps interactive
        // previews `coc:*`-quiet).
        let psfRecorder = OpticalTelemetryRecorder()
        let atlasPair: PSFAtlasPair
        var cocResult: CoCRenderResult
        do {
            atlasPair = try await Self.bakeAtlasesWithTelemetryRecorder(
                psfBaker,
                lens: request.lens,
                aperture: request.aperture,
                recorder: psfRecorder
            )
            let psfSnapshot = psfRecorder.snapshot("coc")
            let psfGpuText = psfSnapshot.gpuMilliseconds > 0
                ? String(format: "%.1f", psfSnapshot.gpuMilliseconds)
                : "0"
            let psfStatus = psfSnapshot.bufferCount == 0 ? "cached" : psfSnapshot.statusLabel
            AppSessionLogger.shared.log(
                .capture,
                "optical:psf elapsedMs=\(Int(Self.milliseconds(from: cocStart, to: clock.now).rounded())) gpuMs=\(psfGpuText) status=\(psfStatus) buffers=\(psfSnapshot.bufferCount) ramMB=\(AppSessionLogger.currentPhysFootprintMB()) dims=\(width)x\(height) atlases=\(atlasPair.width)x\(atlasPair.height)x2",
                flushImmediately: true
            )
            emit(progress, 7, "Baking Dual-Sign Chromatic PSF Atlases")
            try Task.checkCancellation()
            cocResult = try await cocEngine.process(
                inputs: cocInputs,
                request: cocRequest
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw OpticalPipelineError.pipelineCreationFailed(error.localizedDescription)
        }
        // First parent-side breadcrumb after the CoC actor returned: proves the actor result
        // delivery / `await` resumption completed (pairs with the engine's `coc:post-tiles`).
        Self.logOpticalStage(
            "coc-join",
            elapsedMilliseconds: Self.milliseconds(from: cocStart, to: clock.now),
            recorder: recorder,
            recorderStage: "coc",
            details: "join=resumed dims=\(width)x\(height) lens=\(request.lens.id) tiles=\(cocResult.tileCols)x\(cocResult.tileRows) focus=\(String(format: "%.2f", cocResult.focusDistanceMeters))m guided=\(String(format: "%.2f", guidedStrength))"
        )
        // The pre-Stage 6 guided depth texture has been consumed by the CoC engine; release its
        // heap slice immediately for the Stage 10–23 transients (the shared preview copy stays
        // readable for the Darkroom Depth Map View).
        if !request.captureRefinedDepth {
            arena.makeAliasable([depthTexture])
        }
        emit(progress, 8, "Refining Depth & Computing Signed CoC")
        emit(progress, 9, "Bounding & Dilating Per-Tile PSF Radii")

        guard cocResult.width == width, cocResult.height == height else {
            throw OpticalPipelineError.invalidInput("CoC engine output dimensions changed unexpectedly.")
        }
        // Stage 9B-Fix-3: the CoC engine already calibrated `maxCoCPx` to the soft-knee
        // asymptote (~4% of the long edge, e.g. 240 px at 4000×6000). Keep the Stage 9A.2
        // 12%-of-short-edge physical safety ceiling on top for explicit diagnostic overrides.
        let shortEdge = min(width, height)
        let physicalMaxCoCPx = max(Float(shortEdge) * 0.12, 2.0)
        let maxCoCPx = min(Float(cocResult.maxCoCPx), physicalMaxCoCPx)
        // Drop the Stage 8 refined inverse-depth texture (96 MB at 24 MP): Stages 10–23 only
        // consume `cocPxTexture`. `dummyLayerTexture` is a 1×1 placeholder, never read.
        cocResult = replacingCoCTextures(
            cocResult,
            inverseDepthTexture: dummyLayerTexture,
            cocTexture: cocResult.cocPxTexture
        )
        let focusDistanceMeters = cocResult.focusDistanceMeters
        let usedManualFocus = cocResult.usedManualFocus
        // Copy the (already bounded) tile-bounds table into its shared MTLBuffer through plain,
        // closure-free, aliasing-free steps (Stage 9B-Fix-3E Release `-O` hang fix).
        let dilatedTileBounds = cocResult.dilatedTileBounds
        let tileBoundsRecordCount = dilatedTileBounds.count
        let tileBoundsByteCount = tileBoundsRecordCount * MemoryLayout<TileBoundsRecord>.stride
        let tileBoundsBuffer = try buffers.make(length: max(tileBoundsByteCount, 1))
        if tileBoundsRecordCount > 0 {
            let destination = tileBoundsBuffer.contents().bindMemory(
                to: TileBoundsRecord.self,
                capacity: tileBoundsRecordCount
            )
            for index in 0..<tileBoundsRecordCount {
                destination[index] = dilatedTileBounds[index]
            }
        }

        // Sampling configuration: MemoryBudgetMonitor scales full export; interactive is 64/48.
        let budgetTier = budgetSnapshot.tier
        let budgetSamples = MemoryBudgetMonitor.recommendedGatherSamples(for: budgetTier)
        let backgroundSamples = request.backgroundSamples
            ?? (qualityTier.isInteractive ? qualityTier.backgroundGatherSamples : min(qualityTier.fullBackgroundSamples, budgetSamples.background))
        let foregroundSamples = request.foregroundSamples
            ?? (qualityTier.isInteractive ? qualityTier.foregroundGatherSamples : min(qualityTier.fullForegroundSamples, budgetSamples.foreground))
        let rlIterations = request.rlIterations ?? qualityTier.rlIterations

        // Stage 9B-Fix-2D: reduced-resolution bokeh field policy. At 4000×6000 (24 MP) the naive
        // full-res Stages 15/19 gather (448/384 taps × 24 M px) is ~11 billion samples in ONE
        // command buffer and exceeds the iOS GPU watchdog; run Stages 10–20 at ≤ 2048 px long
        // edge (~2.8 MP, 8.6× fewer gather samples) and composite full-resolution in-focus pixels
        // back by CoC weight in `bokehFieldCompositeKernel`.
        let fieldScale = Self.bokehFieldScale(width: width, height: height)
        let usesBokehField = fieldScale < 0.999
        let fieldWidth = max(Int((Double(width) * fieldScale).rounded()), 1)
        let fieldHeight = max(Int((Double(height) * fieldScale).rounded()), 1)
        /// Reduced-resolution foreground bokeh-spill coverage used by `bokehFieldCompositeKernel`
        /// so in-focus background pixels under an out-of-focus foreground bleed stay blurred.
        var fieldForegroundCoverage: MTLTexture?

        // Pre-`optical:coc` breadcrumb: arena alias, tile-bounds copy and sampling/field policy
        // all completed with ZERO additional GPU command buffers in the `coc-join` → `coc-prep` window.
        Self.logOpticalStage(
            "coc-prep",
            elapsedMilliseconds: Self.milliseconds(from: cocStart, to: clock.now),
            recorder: recorder,
            recorderStage: "coc",
            details: "dims=\(width)x\(height) lens=\(request.lens.id) field=\(fieldWidth)x\(fieldHeight) fieldScale=\(String(format: "%.4f", fieldScale)) tileRecords=\(cocResult.dilatedTileBounds.count) bgSamples=\(backgroundSamples) fgSamples=\(foregroundSamples) rl=\(rlIterations)"
        )
        try Task.checkCancellation()
        Self.logOpticalStage(
            "coc",
            elapsedMilliseconds: Self.milliseconds(from: stageStart, to: clock.now),
            recorder: recorder,
            details: "dims=\(width)x\(height) lens=\(request.lens.id) field=\(fieldWidth)x\(fieldHeight) fieldScale=\(String(format: "%.4f", fieldScale)) maxCoC=\(String(format: "%.1f", maxCoCPx)) focus=\(String(format: "%.2f", focusDistanceMeters))m guided=\(String(format: "%.2f", guidedStrength))"
        )
        stageStart = clock.now
        recorder.beginStage("pullpush")

        var graphRGB = workingTexture
        var graphCoc = cocResult.cocPxTexture
        var graphWidth = width
        var graphHeight = height
        var graphMaxCoCPx = maxCoCPx
        if usesBokehField {
            let fieldRGB = try makeWorkingTexture(
                width: fieldWidth,
                height: fieldHeight,
                pixelFormat: .rgba16Float,
                arena: arena,
                transient: &transient,
                shared: false,
                persistent: true
            )
            let fieldCoc = try makeWorkingTexture(
                width: fieldWidth,
                height: fieldHeight,
                pixelFormat: .r32Float,
                arena: arena,
                transient: &transient,
                shared: false,
                persistent: true
            )
            let fieldCoverage = try makeWorkingTexture(
                width: fieldWidth,
                height: fieldHeight,
                pixelFormat: .r32Float,
                arena: arena,
                transient: &transient,
                shared: false,
                persistent: true
            )
            let resampleBuffer = try makeCommandBuffer()
            let clearDims = SIMD4<UInt32>(UInt32(fieldWidth), UInt32(fieldHeight), 0, 0)
            try encode2D(resampleBuffer, kernel: OpticalKernelName.opticalClear, width: fieldWidth, height: fieldHeight) { encoder in
                bindUniform(clearDims, to: encoder, index: 0)
                encoder.setTexture(fieldCoverage, index: 0)
            }
            let rgbUniforms = BlurUniforms.make(width: fieldWidth, height: fieldHeight, radius: 0)
            try encode2D(resampleBuffer, kernel: OpticalKernelName.opticalResample, width: fieldWidth, height: fieldHeight) { encoder in
                encoder.setTexture(workingTexture, index: 0)
                bindUniform(rgbUniforms, to: encoder, index: 0)
                encoder.setTexture(fieldRGB, index: 1)
            }
            let cocUniforms = BlurUniforms(
                image: SIMD4<UInt32>(UInt32(fieldWidth), UInt32(fieldHeight), 0, 0),
                params: SIMD4<Float>(Float(fieldScale), 0, 0, 0)
            )
            try encode2D(resampleBuffer, kernel: OpticalKernelName.bokehFieldCocDownsample, width: fieldWidth, height: fieldHeight) { encoder in
                encoder.setTexture(cocResult.cocPxTexture, index: 0)
                bindUniform(cocUniforms, to: encoder, index: 0)
                encoder.setTexture(fieldCoc, index: 1)
            }
            try await commitAndWait(resampleBuffer, label: "bokehFieldResample")
            graphRGB = fieldRGB
            graphCoc = fieldCoc
            graphWidth = fieldWidth
            graphHeight = fieldHeight
            graphMaxCoCPx = maxCoCPx * Float(fieldScale)
            fieldForegroundCoverage = fieldCoverage
        }
        let graphShortEdge = min(graphWidth, graphHeight)
        let maxSplatRadius = min(
            0.18 * Float(max(graphWidth, graphHeight)),
            max(Float(graphShortEdge) * 0.06, 1.0)
        )

        // =====================================================================
        // Stage group A: Stages 10-13 (inpainting, speculars, mip bases)
        // =====================================================================
        try Task.checkCancellation()
        emit(progress, 10, "Cutting Foreground & Pull-Push Inpainting")
        let holeMask = try await runHoleMask(
            coc: graphCoc,
            width: graphWidth,
            height: graphHeight,
            dilationRadius: 2,
            cocThreshold: -0.5,
            arena: arena,
            transient: &transient,
            shared: false,
            buffers: buffers
        )
        let inpaintResult = try await runInpaintStructure(
            rgbSource: graphRGB,
            holeMask: holeMask,
            arena: arena,
            transient: &transient,
            shared: false,
            buffers: buffers,
            persistentOutput: true
        )
        let bgInpainted = inpaintResult.filled
        emit(progress, 11, "Propagating Structure Tensor Along Background Edges")

        Self.logOpticalStage(
            "pullpush",
            elapsedMilliseconds: Self.milliseconds(from: stageStart, to: clock.now),
            recorder: recorder,
            details: "dims=\(width)x\(height) graph=\(graphWidth)x\(graphHeight) fieldScale=\(String(format: "%.4f", fieldScale))"
        )
        stageStart = clock.now
        recorder.beginStage("bokeh")

        emit(progress, 12, "Extracting Background Specular Points")
        let specBlurs = try await computeSpecularBlurs(
            rgbSource: graphRGB,
            arena: arena,
            transient: &transient,
            shared: false,
            buffers: buffers,
            persistentOutputs: true
        )
        let specularAbsThreshold = Self.specularAbsThreshold(guideScale: cocResult.guideScale)
        let bgParams = SpecularExtractUniforms.make(
            width: graphWidth,
            height: graphHeight,
            sign: 0,
            maxPoints: 65_536,
            layerMaskEnable: false,
            absThreshold: specularAbsThreshold,
            relThreshold: Self.specularRelativeThreshold
        )
        let bgDetection = try await detectSpeculars(
            rgbSource: graphRGB,
            coc: graphCoc,
            luma: specBlurs.luma,
            localMean: specBlurs.localMean,
            logBlur: specBlurs.logBlur,
            layerIndex: nil,
            layerIndexValue: nil,
            params: bgParams,
            buffers: buffers
        )
        let bgPointsIn = bgDetection.points
        let bgCount = bgDetection.count
        let bgDiffuse: MTLTexture
        if bgCount > 0 {
            bgDiffuse = try await removeSpeculars(
                source: bgInpainted,
                points: bgPointsIn,
                count: bgCount,
                luma: specBlurs.luma,
                width: graphWidth,
                height: graphHeight,
                removeRadius: 3,
                removeThresholdRatio: 0.35,
                fillSigma: 5.0,
                cocGate: bgParams.options.x,
                arena: arena,
                transient: &transient,
                shared: false,
                buffers: buffers,
                persistentOutput: true
            )
        } else {
            bgDiffuse = bgInpainted
        }

        emit(progress, 13, "Building Mipmap Pyramids")
        let bgMipChain = try await buildMipChain(
            source: bgDiffuse,
            maxLevels: 6,
            arena: arena,
            transient: &transient,
            shared: false,
            persistentLevels: true,
            buffers: buffers
        )
        // Group A transients are no longer referenced: alias their heap memory. The live
        // background composite base (bgWithSpec, or bgGather when no background speculars were
        // splatted) was allocated persistent above, so it is NOT in `transient` and Stage 17-20
        // intermediates can never reuse or corrupt its heap storage.
        if !transient.isEmpty {
            arena.makeAliasable(transient)
            transient.removeAll()
        }

        // =====================================================================
        // Stage group B: Stages 14-20 (layers, gather, RL splat, defringe, over)
        // =====================================================================
        try Task.checkCancellation()
        emit(progress, 14, "Partitioning Foreground Into Discontinuity Layers")
        // Stage 9B-Fix-3: the field CoC map is `coc * fieldScale` sampled at `1/fieldScale`
        // larger pixel spacing, so its per-field-pixel gradient is already the same physical
        // px/px gradient as full-res. Keep the 1.5 threshold and only relax it slightly
        // (`1.5 * sqrt(fieldScale)`) to compensate for resample softening, floored at 1.0.
        let layerJumpThreshold: Float = usesBokehField
            ? max(1.5 * Float(fieldScale.squareRoot()), 1.0)
            : 1.5
        let partition = try await partitionForegroundLayers(
            coc: graphCoc,
            width: graphWidth,
            height: graphHeight,
            maxCoCPx: max(graphMaxCoCPx, 1.0),
            maxLayers: 4,
            bgThreshold: 0.5,
            jumpThreshold: layerJumpThreshold,
            minLayerFraction: 0.004,
            arena: arena,
            transient: &transient,
            shared: false,
            buffers: buffers,
            persistentOutput: true,
            subStageTelemetry: qualityTier == .fullCinemaExport,
            fullFrameDims: "\(width)x\(height)"
        )
        let layerCount = partition.layerCount
        let layerIndexTexture = partition.layerIndexTexture

        emit(progress, 15, "Gathering Background Bokeh (\(backgroundSamples) samples)")
        let bgCoc = try await runBackgroundCocFill(
            coc: graphCoc,
            width: graphWidth,
            height: graphHeight,
            bgThreshold: 0.5,
            arena: arena,
            transient: &transient,
            shared: false,
            buffers: buffers
        )
        let bgGather = try await runBackgroundGather(
            sourceMips: bgMipChain,
            bgCoc: bgCoc,
            tileBounds: tileBoundsBuffer,
            atlas: atlasPair.rearAtlas,
            samples: backgroundSamples,
            width: graphWidth,
            height: graphHeight,
            tileSize: 16,
            qualityIndex: qualityTier.gatherQualityIndex,
            maxCoCPx: graphMaxCoCPx,
            arena: arena,
            transient: &transient,
            shared: false,
            buffers: buffers,
            // The background base is the live composite whenever no background specular
            // splat replaces it; keep it alive across the foreground layers.
            persistentOutput: bgCount == 0,
            // The dilated tile bounds belong to the full-resolution working frame; the reduced
            // bokeh field relies on the per-pixel CoC early-out instead.
            useTileBounds: !usesBokehField,
            lens: request.lens
        )

        emit(progress, 16, "Richardson-Lucy Specular Refinement & Bokeh Splat")
        var bgPointsForSplat = bgPointsIn
        if bgCount > 0 && rlIterations > 0 {
            bgPointsForSplat = try await refineSpeculars(
                pointsIn: bgPointsIn,
                count: bgCount,
                source: graphRGB,
                iterations: rlIterations,
                nativeSigmaPx: 1.4,
                patchRadius: 5,
                eps: 1e-8,
                buffers: buffers
            )
        }
        let bgWithSpec: MTLTexture
        if bgCount > 0 {
            bgWithSpec = try await splatBokeh(
                canvas: bgGather,
                points: bgPointsForSplat,
                count: bgCount,
                atlas: atlasPair.rearAtlas,
                energyScale: 1.0,
                maxRadius: maxSplatRadius,
                width: graphWidth,
                height: graphHeight,
                arena: arena,
                transient: &transient,
                shared: false,
                buffers: buffers,
                // Stage 9A.2 arena fix: this texture is the live background composite
                // consumed by every foreground layer + Stages 21-23. It must NEVER be made
                // aliasable at the end of Stage group A (previously it was, so the heap
                // reused its storage for Stage 17/19 intermediates and corrupted the frame).
                persistentOutput: true,
                lens: request.lens
            )
        } else {
            bgWithSpec = bgGather
        }

        // Foreground layers: Stage 17 MAP defringe → Stage 18 speculars →
        // Stage 19 pull-push behind fill + translucent gather + over composite →
        // Stage 20 foreground splat.
        var composite: MTLTexture = bgWithSpec
        var foregroundSpecularTotal = 0
        if layerCount == 0 {
            emit(progress, 17, "MAP Defringing Foreground Layers (none)")
            emit(progress, 18, "Preparing Foreground Speculars (none)")
            emit(progress, 19, "Gathering Foreground Bokeh (0 layers)")
            emit(progress, 20, "Splatting Foreground Bokeh (0 layers)")
        }
        for layer in 0..<layerCount {
            let centerSigned = partition.centersCoc[layer]
            // `centersCoc` is already Float; clamp the layer blur magnitude to the physical cap.
            let centerMagnitude = min(max(-centerSigned, 0.0), graphMaxCoCPx)

            emit(progress, 17, "MAP Defringing Foreground Layer L\(layer)")
            let fgCleanAlpha = try await runMapDefringe(
                obs: graphRGB,
                background: bgInpainted,
                layerIndex: layerIndexTexture,
                activeLayer: layer,
                layerCount: layerCount,
                bandRadius: 3,
                lambdaReg: 0.05,
                statsSigma: 2.0,
                arena: arena,
                transient: &transient,
                shared: false,
                buffers: buffers,
                persistentOutput: false
            )

            emit(progress, 18, "Preparing Foreground Speculars L\(layer)")
            let fgParams = SpecularExtractUniforms.make(
                width: graphWidth,
                height: graphHeight,
                sign: 1,
                maxPoints: 65_536,
                layerMaskEnable: true,
                layerIndex: layer,
                absThreshold: specularAbsThreshold,
                relThreshold: Self.specularRelativeThreshold
            )
            let fgDetection = try await detectSpeculars(
                rgbSource: graphRGB,
                coc: graphCoc,
                luma: specBlurs.luma,
                localMean: specBlurs.localMean,
                logBlur: specBlurs.logBlur,
                layerIndex: layerIndexTexture,
                layerIndexValue: UInt32(layer),
                params: fgParams,
                buffers: buffers
            )
            let fgCount = fgDetection.count
            foregroundSpecularTotal += fgCount

            // Localized Pull-Push fill behind the layer silhouette.
            let behindHole = try await runAlphaHoleMask(
                fgAlphaTexture: fgCleanAlpha,
                width: graphWidth,
                height: graphHeight,
                dilationRadius: 2,
                arena: arena,
                transient: &transient,
                shared: false,
                buffers: buffers
            )
            let behindCoverage = try await runCoverageFromHoleMask(
                holeMask: behindHole,
                width: graphWidth,
                height: graphHeight,
                arena: arena,
                transient: &transient,
                shared: false,
                buffers: buffers
            )
            let fgFilled = try await runPullPush(
                colorSource: fgCleanAlpha,
                coverage: behindCoverage,
                arena: arena,
                transient: &transient,
                shared: false,
                steering: false,
                orientation: nil,
                stepPx: 0.8,
                buffers: buffers,
                outputPersistent: false
            )
            let fgPremul = try await runPremultiplyLayer(
                filled: fgFilled,
                cleanAlpha: fgCleanAlpha,
                width: graphWidth,
                height: graphHeight,
                arena: arena,
                transient: &transient,
                shared: false,
                buffers: buffers,
                persistentOutput: false
            )
            let fgMipChain = try await buildMipChain(
                source: fgPremul,
                maxLevels: 6,
                arena: arena,
                transient: &transient,
                shared: false,
                persistentLevels: false,
                buffers: buffers
            )
            let support = try await runSupportMask(
                alphaTexture: fgCleanAlpha,
                width: graphWidth,
                height: graphHeight,
                layerCocMagnitude: centerMagnitude,
                maxCoCPx: graphMaxCoCPx,
                arena: arena,
                transient: &transient,
                shared: false,
                buffers: buffers
            )
            emit(progress, 19, "Gathering Foreground Bokeh L\(layer) (\(foregroundSamples) samples)")
            let layerGather = try await runForegroundGather(
                sourceMips: fgMipChain,
                support: support,
                atlas: atlasPair.frontAtlas,
                samples: foregroundSamples,
                width: graphWidth,
                height: graphHeight,
                tileSize: 16,
                qualityIndex: qualityTier.gatherQualityIndex,
                maxCoCPx: graphMaxCoCPx,
                layerCocMagnitude: centerMagnitude,
                arena: arena,
                transient: &transient,
                shared: false,
                buffers: buffers,
                lens: request.lens
            )
            emit(progress, 20, "Splatting Foreground Bokeh L\(layer)")
            let layerWithSpec: MTLTexture
            if fgCount > 0 {
                var fgPointsForSplat = fgDetection.points
                if rlIterations > 0 {
                    fgPointsForSplat = try await refineSpeculars(
                        pointsIn: fgDetection.points,
                        count: fgCount,
                        source: graphRGB,
                        iterations: rlIterations,
                        nativeSigmaPx: 1.4,
                        patchRadius: 5,
                        eps: 1e-8,
                        buffers: buffers
                    )
                }
                layerWithSpec = try await splatBokeh(
                    canvas: layerGather,
                    points: fgPointsForSplat,
                    count: fgCount,
                    atlas: atlasPair.frontAtlas,
                    energyScale: 1.0,
                    maxRadius: maxSplatRadius,
                    width: graphWidth,
                    height: graphHeight,
                    arena: arena,
                    transient: &transient,
                    shared: false,
                    buffers: buffers,
                    lens: request.lens
                )
            } else {
                layerWithSpec = layerGather
            }

            // Far-to-near premultiplied Porter-Duff "over".
            let compositeInput = composite
            let compositeOut = try makeWorkingTexture(
                width: graphWidth,
                height: graphHeight,
                pixelFormat: .rgba16Float,
                arena: arena,
                transient: &transient,
                shared: false,
                persistent: true
            )
            let compositeBuffer = try makeCommandBuffer()
            try encode2D(compositeBuffer, kernel: OpticalKernelName.psfLayerComposite, width: graphWidth, height: graphHeight) { encoder in
                encoder.setTexture(compositeInput, index: 0)
                encoder.setTexture(layerWithSpec, index: 1)
                encoder.setTexture(compositeOut, index: 2)
            }
            var releasedCoverage: MTLTexture?
            if usesBokehField, let coverageIn = fieldForegroundCoverage {
                let coverageOut = try makeWorkingTexture(
                    width: graphWidth,
                    height: graphHeight,
                    pixelFormat: .r32Float,
                    arena: arena,
                    transient: &transient,
                    shared: false,
                    persistent: true
                )
                try encode2D(compositeBuffer, kernel: OpticalKernelName.foregroundCoverageAccumulate, width: graphWidth, height: graphHeight) { encoder in
                    encoder.setTexture(coverageIn, index: 0)
                    encoder.setTexture(layerWithSpec, index: 1)
                    encoder.setTexture(coverageOut, index: 2)
                }
                fieldForegroundCoverage = coverageOut
                releasedCoverage = coverageIn
            }
            try await commitAndWait(compositeBuffer)
            composite = compositeOut

            // Alias per-layer transients (plus the consumed composite / coverage inputs) before
            // the next layer; the new composite output stays live for the next pass.
            var aliasable = transient
            aliasable.append(compositeInput)
            if let releasedCoverage {
                aliasable.append(releasedCoverage)
            }
            arena.makeAliasable(aliasable)
            transient.removeAll()
        }
        let compositeFinal = composite

        Self.logOpticalStage(
            "bokeh",
            elapsedMilliseconds: Self.milliseconds(from: stageStart, to: clock.now),
            recorder: recorder,
            details: "dims=\(width)x\(height) graph=\(graphWidth)x\(graphHeight) fieldScale=\(String(format: "%.4f", fieldScale)) layers=\(layerCount) bgSpec=\(bgCount) fgSpec=\(foregroundSpecularTotal) bgSamples=\(backgroundSamples) fgSamples=\(foregroundSamples) rl=\(rlIterations)"
        )
        stageStart = clock.now
        recorder.beginStage("composite")

        // =====================================================================
        // Stage group C: full-res bokeh composite (field path) + Stages 21-23 finishing
        // =====================================================================
        let compositeForFinishing: MTLTexture
        if usesBokehField {
            guard let coverageTexture = fieldForegroundCoverage else {
                throw OpticalPipelineError.invalidInput("Bokeh field foreground coverage texture was not allocated.")
            }
            // Device-private result texture (never part of the arena) so the full-res composite
            // survives `makeAllAliasable()` and the arena returns to a clean zeroed heap for the
            // Stage 21/22 full-resolution transients.
            let fullComposite = try makeResultTexture(width: width, height: height, pixelFormat: .rgba16Float)
            let handoff = Self.bokehFieldHandoff(fieldScale: fieldScale)
            let compositeUniforms = BlurUniforms(
                image: SIMD4<UInt32>(UInt32(width), UInt32(height), UInt32(fieldWidth), UInt32(fieldHeight)),
                params: SIMD4<Float>(
                    Self.bokehFieldInFocusCoC,
                    handoff.min,
                    handoff.max,
                    0
                )
            )
            // Stage 9B-Fix-3: split the full-resolution composite into bounded row bands
            // (≤ `gatherBandPixelBudget` px per command buffer) so the fused 16-tap near-focus
            // micro-disc gather can never approach the iOS GPU watchdog budget in one buffer.
            let compositeRowsPerBand = max(Self.gatherBandPixelBudget / max(width, 1), 1)
            var compositeRowStart = 0
            while compositeRowStart < height {
                try Task.checkCancellation()
                let compositeRowCount = min(compositeRowsPerBand, height - compositeRowStart)
                let compositeBand = SIMD2<UInt32>(
                    UInt32(clamping: compositeRowStart),
                    UInt32(clamping: compositeRowCount)
                )
                let compositeBuffer = try makeCommandBuffer()
                try encode2D(
                    compositeBuffer,
                    kernel: OpticalKernelName.bokehFieldComposite,
                    width: width,
                    height: compositeRowCount
                ) { encoder in
                    encoder.setTexture(workingTexture, index: 0)
                    encoder.setTexture(compositeFinal, index: 1)
                    encoder.setTexture(cocResult.cocPxTexture, index: 2)
                    bindUniform(compositeUniforms, to: encoder, index: 0)
                    encoder.setTexture(fullComposite, index: 3)
                    // Hardware-bilinear full-resolution guide for the 16-tap near-focus micro gather.
                    encoder.setTexture(workingTexture, index: 4)
                    // Reduced-resolution foreground bokeh-spill coverage (prevents sharp CoC≈0 rim).
                    encoder.setTexture(coverageTexture, index: 5)
                    bindUniform(compositeBand, to: encoder, index: 1)
                }
                try await commitAndWait(
                    compositeBuffer,
                    label: "bokehFieldComposite rows \(compositeRowStart)..<\(compositeRowStart + compositeRowCount)"
                )
                compositeRowStart += compositeRowCount
            }
            // Every reduced-resolution bokeh-field texture is consumed by the full-resolution
            // composite; release the entire arena before the finishing transients allocate.
            arena.makeAllAliasable()
            compositeForFinishing = fullComposite
        } else {
            // Keep only the live composite for finishing; drop every other arena intermediate.
            arena.makeAllAliasable(except: [compositeFinal])
            compositeForFinishing = compositeFinal
        }
        // The signed CoC map has been consumed by the bokeh graph + full-res composite; release
        // both Stage 8 textures (2 × 96 MB at 24 MP) before the finishing work allocates.
        cocResult = replacingCoCTextures(
            cocResult,
            inverseDepthTexture: dummyLayerTexture,
            cocTexture: dummyLayerTexture
        )

        try Task.checkCancellation()
        // Stage 13A: physical volumetric mist in scene-linear space BEFORE film emulation. Fused
        // into the finishing final destination (no extra full-res allocation) using the compact
        // coarse Depth Pro 2 map (bilinearly sampled in the kernel).
        var mistUniforms: VolumetricMistUniforms?
        var mistDepthTexture: MTLTexture?
        if request.mistDensity > VolumetricMistMath.minimumDensity,
           depthMap.width > 0, depthMap.height > 0 {
            let depthMeters = Self.depthMeters(from: depthMap, width: depthMap.width, height: depthMap.height)
            mistDepthTexture = try GuidedDepthUpsampler.makeSharedScalarTexture(
                device: device,
                values: depthMeters,
                width: depthMap.width,
                height: depthMap.height
            )
            mistUniforms = VolumetricMistUniforms.make(
                workingWidth: width,
                workingHeight: height,
                depthWidth: depthMap.width,
                depthHeight: depthMap.height,
                density: request.mistDensity,
                startMeters: request.mistStartMeters,
                warmth: request.mistWarmth
            )
        }
        let resultLinear = try makeResultTexture(width: width, height: height, pixelFormat: .rgba16Float)
        let finalLinear = try await runFinishing(
            composite: compositeForFinishing,
            lens: request.lens,
            aperture: request.aperture,
            width: width,
            height: height,
            applyGlare: request.applyGlare,
            applyDistortion: request.applyDistortion,
            arena: arena,
            transient: &transient,
            shared: false,
            buffers: buffers,
            progress: progress,
            finalDestination: resultLinear,
            mist: mistUniforms,
            mistDepthTexture: mistDepthTexture
        )
        var displayTexture: MTLTexture?
        if request.produceDisplayOutput {
            let display = try makeResultTexture(width: width, height: height, pixelFormat: .rgba16Float)
            let displayBuffer = try makeCommandBuffer()
            let uniforms = LensFinishingUniforms.make(
                lens: request.lens,
                aperture: request.aperture,
                width: width,
                height: height,
                stage: 24
            )
            try encode2D(displayBuffer, kernel: OpticalKernelName.opticalSrgbExport, width: width, height: height) { encoder in
                encoder.setTexture(finalLinear, index: 0)
                bindUniform(uniforms, to: encoder, index: 0)
                encoder.setTexture(display, index: 1)
            }
            try await commitAndWait(displayBuffer, label: "opticalSrgbExport")
            displayTexture = display
        }
        if !transient.isEmpty {
            arena.makeAliasable(transient)
            transient.removeAll()
        }

        Self.logOpticalStage(
            "composite",
            elapsedMilliseconds: Self.milliseconds(from: stageStart, to: clock.now),
            recorder: recorder,
            details: "dims=\(width)x\(height) mode=\(usesBokehField ? "bokehFieldComposite" : "nativeFullRes") field=\(fieldWidth)x\(fieldHeight) display=\(request.produceDisplayOutput)"
        )

        let totalMilliseconds = Self.milliseconds(from: totalStart, to: clock.now)
        let totalGpuMilliseconds = recorder.totalGPUMilliseconds
        let totalGpuText = totalGpuMilliseconds > 0 ? String(format: "%.1f", totalGpuMilliseconds) : "0"
        AppSessionLogger.shared.log(
            .capture,
            "optical:done elapsedMs=\(Int(totalMilliseconds.rounded())) gpuMs=\(totalGpuText) status=\(recorder.lastStatusLabel) buffers=\(recorder.totalBufferCount) ramMB=\(AppSessionLogger.currentPhysFootprintMB()) dims=\(width)x\(height) graph=\(graphWidth)x\(graphHeight) fieldScale=\(String(format: "%.4f", fieldScale)) layers=\(layerCount) bgSpec=\(bgCount) fgSpec=\(foregroundSpecularTotal) bgSamples=\(backgroundSamples) fgSamples=\(foregroundSamples) rl=\(rlIterations)",
            flushImmediately: true
        )
        return OpticalRenderResult(
            width: width,
            height: height,
            linearTexture: finalLinear,
            displayTexture: displayTexture,
            focusDistanceMeters: focusDistanceMeters,
            usedManualFocus: usedManualFocus,
            depthSource: depthMap.source,
            depthMap: depthMap,
            refinedDepthMap: refinedDepthMap,
            layerCount: layerCount,
            backgroundSpecularCount: bgCount,
            foregroundSpecularCount: foregroundSpecularTotal,
            backgroundSamples: backgroundSamples,
            foregroundSamples: foregroundSamples,
            rlIterations: rlIterations,
            renderMilliseconds: totalMilliseconds
        )
    }

    // MARK: - Compact linear probes (CoreML depth input + Darkroom interactive preview)

    /// Long-edge limit of the linear RGB probe handed to `DepthEstimatorProtocol` when the caller
    /// did not supply `depthRGBLinear`.
    static let depthProbeLongEdge = 768

    /// Resamples any linear RGBA texture to `targetWidth × targetHeight` (`rgba16Float`, shared)
    /// with the GPU optical resampler and returns RGBA floats.
    private func resampledRGBA(
        from texture: MTLTexture,
        targetWidth: Int,
        targetHeight: Int
    ) async throws -> [Float] {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: max(targetWidth, 1),
            height: max(targetHeight, 1),
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let resampled = device.makeTexture(descriptor: descriptor) else {
            throw OpticalPipelineError.textureAllocationFailed
        }
        let commandBuffer = try makeCommandBuffer()
        let uniforms = BlurUniforms.make(width: targetWidth, height: targetHeight, radius: 0)
        try encode2D(commandBuffer, kernel: OpticalKernelName.opticalResample, width: targetWidth, height: targetHeight) { encoder in
            encoder.setTexture(texture, index: 0)
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setTexture(resampled, index: 1)
        }
        try await commitAndWait(commandBuffer)
        return try await readTextureRGBA(resampled)
    }

    /// Linear RGB probe of the input texture (≤ 768 px long edge) used as the CoreML Depth Pro 2
    /// `frame` source when no pre-demosaiced depth buffer was supplied.
    private func makeDepthRGBProbe(
        from texture: MTLTexture
    ) async throws -> (rgb: [Float], width: Int, height: Int) {
        let sourceWidth = max(texture.width, 1)
        let sourceHeight = max(texture.height, 1)
        let scale = min(1.0, Double(Self.depthProbeLongEdge) / Double(max(sourceWidth, sourceHeight)))
        let probeWidth = max(Int((Double(sourceWidth) * scale).rounded()), 1)
        let probeHeight = max(Int((Double(sourceHeight) * scale).rounded()), 1)
        let rgba = try await resampledRGBA(from: texture, targetWidth: probeWidth, targetHeight: probeHeight)
        var rgb = [Float](repeating: 0, count: probeWidth * probeHeight * 3)
        let count = min(probeWidth * probeHeight, rgba.count / 4)
        for index in 0..<count {
            rgb[index * 3] = Self.sanitizedLinearValue(rgba[index * 4])
            rgb[index * 3 + 1] = Self.sanitizedLinearValue(rgba[index * 4 + 1])
            rgb[index * 3 + 2] = Self.sanitizedLinearValue(rgba[index * 4 + 2])
        }
        return (rgb, probeWidth, probeHeight)
    }

    /// Sanitizes one scene-linear sample read back from the GPU: NaN / ±Inf / negatives → 0 and
    /// values above the physical radiance ceiling are clamped, so preview and depth inputs can
    /// never propagate garbage into the CoreML estimator or the interactive pipeline.
    nonisolated static func sanitizedLinearValue(_ value: Float, ceiling: Float = 64.0) -> Float {
        guard value.isFinite else { return 0 }
        return min(max(value, 0.0), max(ceiling, 0.0))
    }

    /// Drops persistent idle caches (baked PSF atlases + Stage 23 distortion LUTs) so idle RAM
    /// returns to baseline after a capture render finishes or on a memory warning. Returns the
    /// number of cached entries released.
    @discardableResult
    func purgeIdleCaches() async -> Int {
        let atlases = await psfBaker.cachedAtlasCount()
        let luts = await lutGenerator.cachedCount()
        await psfBaker.clearCache()
        await lutGenerator.clearCache()
        return atlases + luts
    }

    /// Crops (and optionally quarter-turn rotates) a scene-linear texture to an exact centered
    /// focal-length + aspect-ratio rectangle, bilinearly resampled into `targetWidth × targetHeight`.
    /// Shared by Darkroom preview and full-resolution export so both match Live View 1:1.
    /// Non-isolated so the non-Sendable `MTLTexture` result never crosses the actor boundary.
    nonisolated func cropResample(
        texture: MTLTexture,
        cropNormalized: CGRect,
        rotationSteps: Int,
        targetWidth: Int,
        targetHeight: Int
    ) async throws -> MTLTexture {
        try await cropResampler.crop(
            texture: texture,
            cropNormalized: cropNormalized,
            rotationSteps: rotationSteps,
            targetWidth: targetWidth,
            targetHeight: targetHeight
        )
    }

    /// Estimates full-frame metric depth for `texture` (Stage 1–5 CoreML / fallback) without
    /// running the optical graph. Used by `MasterRenderCoordinator` to keep cached session depth
    /// in full-sensor coordinates before applying the centered focal/aspect crop.
    func estimateMetricDepth(
        from texture: QueueConfinedBox<MTLTexture>,
        exifFocalLength35mm: Double?,
        depthArchive: DepthMapArchive?,
        qualityTier: RenderQualityTier
    ) async throws -> MetricDepthMap {
        let probe = try await makeDepthRGBProbe(from: texture.value)
        let input = DepthEstimationInput(
            width: probe.width,
            height: probe.height,
            rgbLinear: probe.rgb,
            exifFocalLength35mm: exifFocalLength35mm,
            depthArchive: depthArchive
        )
        let depthQuality: DepthPro2QualityMode = qualityTier == .interactivePreview
            ? .standard
            : .ultraExport
        do {
            return try await depthEstimator.estimateMetricDepth(
                for: input,
                qualityMode: depthQuality
            )
        } catch {
            throw OpticalPipelineError.depthEstimationFailed(error.localizedDescription)
        }
    }

    /// Darkroom interactive preview source: GPU-downsamples a demosaiced linear texture to
    /// `maxLongEdge` (never upscales) and returns row-major linear RGB floats.
    func readDownsampledTextureRGB(
        _ texture: sending MTLTexture,
        maxLongEdge: Int
    ) async throws -> (rgb: [Float], width: Int, height: Int) {
        let sourceWidth = max(texture.width, 1)
        let sourceHeight = max(texture.height, 1)
        let limit = max(maxLongEdge, 1)
        let scale = min(1.0, Double(limit) / Double(max(sourceWidth, sourceHeight)))
        let targetWidth = max(Int((Double(sourceWidth) * scale).rounded()), 1)
        let targetHeight = max(Int((Double(sourceHeight) * scale).rounded()), 1)
        let rgba: [Float]
        if targetWidth == sourceWidth, targetHeight == sourceHeight {
            rgba = try await readTextureRGBA(texture)
        } else {
            rgba = try await resampledRGBA(from: texture, targetWidth: targetWidth, targetHeight: targetHeight)
        }
        var rgb = [Float](repeating: 0, count: targetWidth * targetHeight * 3)
        let count = min(targetWidth * targetHeight, rgba.count / 4)
        for index in 0..<count {
            // Stage 9A P0: the Darkroom preview source is finite, non-negative linear light.
            rgb[index * 3] = Self.sanitizedLinearValue(rgba[index * 4])
            rgb[index * 3 + 1] = Self.sanitizedLinearValue(rgba[index * 4 + 1])
            rgb[index * 3 + 2] = Self.sanitizedLinearValue(rgba[index * 4 + 2])
        }
        return (rgb, targetWidth, targetHeight)
    }

    // MARK: - Depth bridge

    /// Converts a `MetricDepthMap` inverse-depth buffer (1/m) to row-major metric depth meters at
    /// its native coarse resolution (input to the RGB-guided upsampler).
    nonisolated static func coarseDepthMeters(from map: MetricDepthMap) -> [Float] {
        let count = max(map.width * map.height, 1)
        guard map.width > 0, map.height > 0, map.inverseDepth.count >= map.width * map.height else {
            return [Float](repeating: 4.0, count: count)
        }
        var output = [Float](repeating: 4.0, count: count)
        for index in 0..<count {
            let inv = map.inverseDepth[index]
            guard inv.isFinite, inv > 1e-6 else { continue }
            let clamped = min(max(inv, 1e-4), 20.0)
            output[index] = 1.0 / clamped
        }
        return output
    }

    /// Builds a `MetricDepthMap` from row-major metric depth meters.
    nonisolated static func metricMap(
        fromDepthMeters depthMeters: [Float],
        width: Int,
        height: Int,
        source: DepthSource,
        focalLengthPx: Double
    ) -> MetricDepthMap {
        let count = max(width * height, 0)
        var inverse = [Float](repeating: 0, count: count)
        for index in 0..<min(count, depthMeters.count) {
            let value = depthMeters[index]
            guard value.isFinite, value > 0 else { continue }
            inverse[index] = Float(min(max(1.0 / Double(value), 1e-4), 20.0))
        }
        return MetricDepthMap(
            width: width,
            height: height,
            inverseDepth: inverse,
            focalLengthPx: focalLengthPx.isFinite && focalLengthPx > 0 ? focalLengthPx : 1.0,
            source: source
        )
    }

    /// Resamples a `MetricDepthMap` to `width × height` and converts to metric meters.
    nonisolated static func depthMeters(from map: MetricDepthMap, width: Int, height: Int) -> [Float] {
        let w = max(width, 1)
        let h = max(height, 1)
        var output = [Float](repeating: 4.0, count: w * h)
        guard map.width > 0, map.height > 0, map.inverseDepth.count >= map.width * map.height else {
            return output
        }
        let srcW = map.width
        let srcH = map.height
        let sameSize = (srcW == w && srcH == h)
        let scaleX = Double(srcW) / Double(w)
        let scaleY = Double(srcH) / Double(h)
        let inverse = map.inverseDepth
        for y in 0..<h {
            let sy = sameSize
                ? Double(y)
                : min(max((Double(y) + 0.5) * scaleY - 0.5, 0.0), Double(srcH - 1))
            let y0 = Int(sy)
            let y1 = min(y0 + 1, srcH - 1)
            let fy = Float(sy - Double(y0))
            for x in 0..<w {
                let sx = sameSize
                    ? Double(x)
                    : min(max((Double(x) + 0.5) * scaleX - 0.5, 0.0), Double(srcW - 1))
                let x0 = Int(sx)
                let x1 = min(x0 + 1, srcW - 1)
                let fx = Float(sx - Double(x0))
                let v00 = inverse[y0 * srcW + x0]
                let v10 = inverse[y0 * srcW + x1]
                let v01 = inverse[y1 * srcW + x0]
                let v11 = inverse[y1 * srcW + x1]
                let top = v00 * (1 - fx) + v10 * fx
                let bottom = v01 * (1 - fx) + v11 * fx
                let sampled = top * (1 - fy) + bottom * fy
                let safeInv: Float
                if sampled.isFinite, sampled > 1e-6 {
                    safeInv = min(max(sampled, 1e-4), 20.0)
                } else {
                    safeInv = 0.25
                }
                output[y * w + x] = 1.0 / safeInv
            }
        }
        return output
    }

    // MARK: - Command buffer & encoding helpers

    private func emit(
        _ progress: (@Sendable (OpticalStageProgress) -> Void)?,
        _ stage: Int,
        _ label: String
    ) {
        progress?(OpticalStageProgress(stage: stage, total: Self.totalStages, label: label))
    }

    private func pipelineState(_ kernel: String) throws -> MTLComputePipelineState {
        if let cached = pipelines[kernel] {
            return cached
        }
        guard let function = library.makeFunction(name: kernel) else {
            throw OpticalPipelineError.functionMissing(kernel)
        }
        do {
            let state = try device.makeComputePipelineState(function: function)
            pipelines[kernel] = state
            return state
        } catch {
            throw OpticalPipelineError.pipelineCreationFailed("\(kernel): \(error.localizedDescription)")
        }
    }

    private func makeCommandBuffer() throws -> MTLCommandBuffer {
        guard let buffer = commandQueue.makeCommandBuffer() else {
            throw OpticalPipelineError.commandBufferFailed("Unable to allocate a command buffer.")
        }
        return buffer
    }

    @discardableResult
    private func commitAndWait(
        _ commandBuffer: MTLCommandBuffer,
        label: String = "optical"
    ) async throws -> MetalCommandBufferStats {
        do {
            return try await commitAndAwaitMetalCommandBuffer(
                commandBuffer,
                timeoutSeconds: Self.commandBufferTimeoutSeconds,
                label: label
            )
        } catch let failure as MetalCommandBufferFailure {
            throw OpticalPipelineError.commandBufferFailed(failure.localizedDescription)
        }
    }

    private func encode2D(
        _ commandBuffer: MTLCommandBuffer,
        kernel: String,
        width: Int,
        height: Int,
        configure: (MTLComputeCommandEncoder) -> Void
    ) throws {
        let state = try pipelineState(kernel)
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw OpticalPipelineError.encoderUnavailable
        }
        encoder.setComputePipelineState(state)
        configure(encoder)
        let groupWidth = 16
        let groupHeight = 16
        let groups = MTLSize(
            width: max((width + groupWidth - 1) / groupWidth, 1),
            height: max((height + groupHeight - 1) / groupHeight, 1),
            depth: 1
        )
        encoder.dispatchThreadgroups(
            groups,
            threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1)
        )
        encoder.endEncoding()
    }

    private func encode1D(
        _ commandBuffer: MTLCommandBuffer,
        kernel: String,
        threads: Int,
        threadsPerThreadgroup: Int = 64,
        configure: (MTLComputeCommandEncoder) -> Void
    ) throws {
        let state = try pipelineState(kernel)
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw OpticalPipelineError.encoderUnavailable
        }
        encoder.setComputePipelineState(state)
        configure(encoder)
        let groupSize = max(threadsPerThreadgroup, 1)
        let groups = max((threads + groupSize - 1) / groupSize, 1)
        encoder.dispatchThreadgroups(
            MTLSize(width: groups, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: groupSize, height: 1, depth: 1)
        )
        encoder.endEncoding()
    }

    private func encodeThreadgroups(
        _ commandBuffer: MTLCommandBuffer,
        kernel: String,
        groups: MTLSize,
        threadsPerThreadgroup: MTLSize,
        configure: (MTLComputeCommandEncoder) -> Void
    ) throws {
        let state = try pipelineState(kernel)
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw OpticalPipelineError.encoderUnavailable
        }
        encoder.setComputePipelineState(state)
        configure(encoder)
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threadsPerThreadgroup)
        encoder.endEncoding()
    }

    // MARK: - Texture helpers

    private func makeWorkingTexture(
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        persistent: Bool = false
    ) throws -> MTLTexture {
        if let arena, !shared {
            let texture = try arena.allocate(width: width, height: height, pixelFormat: pixelFormat)
            if !persistent {
                transient.append(texture)
            }
            return texture
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: max(width, 1),
            height: max(height, 1),
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw OpticalPipelineError.textureAllocationFailed
        }
        if !persistent {
            transient.append(texture)
        }
        return texture
    }

    private func makeResultTexture(width: Int, height: Int, pixelFormat: MTLPixelFormat) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: max(width, 1),
            height: max(height, 1),
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .private
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw OpticalPipelineError.textureAllocationFailed
        }
        return texture
    }

    private func makeSharedRGBATexture(rgb: [Float], width: Int, height: Int) throws -> MTLTexture {
        guard width > 0, height > 0, rgb.count == width * height * 3 else {
            throw OpticalPipelineError.invalidInput("RGB array does not match width*height*3.")
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw OpticalPipelineError.textureAllocationFailed
        }
        var rgba = [Float](repeating: 1.0, count: width * height * 4)
        for index in 0..<(width * height) {
            rgba[index * 4] = rgb[index * 3]
            rgba[index * 4 + 1] = rgb[index * 3 + 1]
            rgba[index * 4 + 2] = rgb[index * 3 + 2]
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        rgba.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: width * 4 * MemoryLayout<Float>.stride)
            }
        }
        return texture
    }

    private func makeSharedScalarTexture(values: [Float], width: Int, height: Int, pixelFormat: MTLPixelFormat) throws -> MTLTexture {
        guard width > 0, height > 0, values.count == width * height else {
            throw OpticalPipelineError.invalidInput("Scalar array does not match width*height.")
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw OpticalPipelineError.textureAllocationFailed
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        values.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: width * MemoryLayout<Float>.stride)
            }
        }
        return texture
    }

    private func makeSharedUInt32Texture(values: [UInt32], width: Int, height: Int) throws -> MTLTexture {
        guard width > 0, height > 0, values.count == width * height else {
            throw OpticalPipelineError.invalidInput("UInt32 array does not match width*height.")
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Uint,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw OpticalPipelineError.textureAllocationFailed
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        values.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: width * MemoryLayout<UInt32>.stride)
            }
        }
        return texture
    }

    private func buildMipChain(
        source: MTLTexture,
        maxLevels: Int,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        persistentLevels: Bool,
        buffers: OpticalBufferCache
    ) async throws -> [MTLTexture] {
        _ = buffers
        return try await buildMipChainEncoded(
            source: source,
            maxLevels: maxLevels,
            arena: arena,
            transient: &transient,
            shared: shared,
            persistentLevels: persistentLevels
        )
    }

    private func buildMipChainEncoded(
        source: MTLTexture,
        maxLevels: Int,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        persistentLevels: Bool
    ) async throws -> [MTLTexture] {
        var chain: [MTLTexture] = [source]
        var w = source.width
        var h = source.height
        let commandBuffer = try makeCommandBuffer()
        while chain.count < max(maxLevels, 1) {
            if min(w, h) < 4 {
                break
            }
            let nextW = max((w + 1) / 2, 1)
            let nextH = max((h + 1) / 2, 1)
            if nextW >= w && nextH >= h {
                break
            }
            let next = try makeWorkingTexture(
                width: nextW,
                height: nextH,
                pixelFormat: source.pixelFormat,
                arena: arena,
                transient: &transient,
                shared: shared,
                persistent: persistentLevels
            )
            let uniforms = BlurUniforms.make(width: nextW, height: nextH, radius: 0)
            let previous = chain[chain.count - 1]
            try encode2D(commandBuffer, kernel: OpticalKernelName.mipDownsample, width: nextW, height: nextH) { encoder in
                encoder.setTexture(previous, index: 0)
                bindUniform(uniforms, to: encoder, index: 0)
                encoder.setTexture(next, index: 1)
            }
            chain.append(next)
            w = nextW
            h = nextH
        }
        try await commitAndWait(commandBuffer)
        return chain
    }

    // MARK: - Atomic counter & buffer helpers

    private func makeCounterBuffer(maxCount: Int, buffers: OpticalBufferCache) throws -> MTLBuffer {
        let buffer = try buffers.make(length: MemoryLayout<SpecularAtomicCounter>.stride)
        let pointer = buffer.contents().assumingMemoryBound(to: SpecularAtomicCounter.self)
        pointer.pointee = SpecularAtomicCounter(count: 0, maxCount: UInt32(maxCount))
        return buffer
    }

    private func readCounter(_ buffer: MTLBuffer) -> Int {
        let pointer = buffer.contents().assumingMemoryBound(to: SpecularAtomicCounter.self)
        return Int(min(pointer.pointee.count, pointer.pointee.maxCount))
    }

    private func readUInt32Array(_ buffer: MTLBuffer, count: Int) -> [UInt32] {
        let pointer = buffer.contents().assumingMemoryBound(to: UInt32.self)
        return Array(UnsafeBufferPointer(start: pointer, count: count))
    }

    private func readPointRecords(_ buffer: MTLBuffer, count: Int) -> [SpecularPointRecord] {
        guard count > 0 else { return [] }
        let pointer = buffer.contents().assumingMemoryBound(to: SpecularPointRecord.self)
        return Array(UnsafeBufferPointer(start: pointer, count: count))
    }
}

// MARK: - Gaussian weights helper

extension OpticalPipeline {
    nonisolated static func gaussianWeights(sigma: Double, radius: Int? = nil) -> (radius: Int, weights: [Float]) {
        let safeSigma = max(sigma, 1e-3)
        let r = max(radius ?? Int(ceil(3.0 * safeSigma)), 1)
        var weights = [Float](repeating: 0, count: 2 * r + 1)
        var sum = 0.0
        for k in -r...r {
            let value = exp(-0.5 * Double(k * k) / (safeSigma * safeSigma))
            weights[k + r] = Float(value)
            sum += value
        }
        if sum > 0 {
            for index in weights.indices {
                weights[index] /= Float(sum)
            }
        }
        return (r, weights)
    }

    nonisolated static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: end)
        let components = duration.components
        return Double(components.seconds) * 1000.0 + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }

    nonisolated static func rgbFromRGBA(_ rgba: [Float]) -> [Float] {
        let pixelCount = rgba.count / 4
        var rgb = [Float]()
        rgb.reserveCapacity(pixelCount * 3)
        for index in 0..<pixelCount {
            rgb.append(rgba[index * 4])
            rgb.append(rgba[index * 4 + 1])
            rgb.append(rgba[index * 4 + 2])
        }
        return rgb
    }
}

private func bindUniform<T>(_ value: T, to encoder: MTLComputeCommandEncoder, index: Int) {
    var copy = value
    withUnsafePointer(to: &copy) { pointer in
        encoder.setBytes(UnsafeRawPointer(pointer), length: MemoryLayout<T>.stride, index: index)
    }
}

// MARK: - Stage helpers (Stages 10-23)

private extension OpticalPipeline {
    struct SpecularBlurSet {
        let luma: MTLTexture
        let localMean: MTLTexture
        let logBlur: MTLTexture
    }

    struct InpaintResult {
        let filled: MTLTexture
        /// Returned only to stage-level debug callers (`returnOrientation: true`); the production
        /// render path aliases this transient immediately after tracing.
        let orientation: MTLTexture?
    }

    struct OcclusionPartitionResult {
        let layerIndexTexture: MTLTexture
        let centersCoc: [Float]
        let layerCount: Int
        let fgCount: Int
    }

    struct SpecularDetection {
        let points: MTLBuffer
        let counter: MTLBuffer
        let count: Int
    }

    /// Copy of a `CoCRenderResult` with swapped texture references so consumed Stage 8 textures
    /// (`inverseDepthRefinedTexture` / `cocPxTexture`, 96 MB each at 24 MP) can be released early.
    func replacingCoCTextures(
        _ result: CoCRenderResult,
        inverseDepthTexture: MTLTexture,
        cocTexture: MTLTexture
    ) -> CoCRenderResult {
        CoCRenderResult(
            width: result.width,
            height: result.height,
            tileSize: result.tileSize,
            tileCols: result.tileCols,
            tileRows: result.tileRows,
            focusDistanceMeters: result.focusDistanceMeters,
            usedManualFocus: result.usedManualFocus,
            focusSampleCount: result.focusSampleCount,
            guideScale: result.guideScale,
            equivalentFocalLengthMM: result.equivalentFocalLengthMM,
            equivalentAperture: result.equivalentAperture,
            maxCoCPx: result.maxCoCPx,
            inverseDepthRefinedTexture: inverseDepthTexture,
            cocPxTexture: cocTexture,
            rawTileBounds: result.rawTileBounds,
            dilatedTileBounds: result.dilatedTileBounds
        )
    }

    // MARK: Encoding helpers

    func encodeSeparableGaussian(
        _ commandBuffer: MTLCommandBuffer,
        horizontalKernel: String,
        verticalKernel: String,
        src: MTLTexture,
        scratch: MTLTexture,
        dst: MTLTexture,
        horizontal: (radius: Int, weights: [Float]),
        vertical: (radius: Int, weights: [Float]),
        buffers: OpticalBufferCache
    ) throws {
        let hBuffer = try buffers.floatBuffer(horizontal.weights)
        let hUniform = BlurUniforms.make(width: src.width, height: src.height, radius: horizontal.radius)
        try encode2D(commandBuffer, kernel: horizontalKernel, width: src.width, height: src.height) { encoder in
            encoder.setTexture(src, index: 0)
            encoder.setBuffer(hBuffer, offset: 0, index: 0)
            bindUniform(hUniform, to: encoder, index: 1)
            encoder.setTexture(scratch, index: 2)
        }
        let vBuffer = try buffers.floatBuffer(vertical.weights)
        let vUniform = BlurUniforms.make(width: src.width, height: src.height, radius: vertical.radius)
        try encode2D(commandBuffer, kernel: verticalKernel, width: src.width, height: src.height) { encoder in
            encoder.setTexture(scratch, index: 0)
            encoder.setBuffer(vBuffer, offset: 0, index: 0)
            bindUniform(vUniform, to: encoder, index: 1)
            encoder.setTexture(dst, index: 2)
        }
    }

    func encodeSymmetricGaussian(
        _ commandBuffer: MTLCommandBuffer,
        horizontalKernel: String,
        verticalKernel: String,
        src: MTLTexture,
        scratch: MTLTexture,
        dst: MTLTexture,
        sigma: Double,
        buffers: OpticalBufferCache
    ) throws {
        let gaussian = OpticalPipeline.gaussianWeights(sigma: sigma)
        try encodeSeparableGaussian(
            commandBuffer,
            horizontalKernel: horizontalKernel,
            verticalKernel: verticalKernel,
            src: src,
            scratch: scratch,
            dst: dst,
            horizontal: gaussian,
            vertical: gaussian,
            buffers: buffers
        )
    }

    // MARK: Stages 10-11 — mask, coverage, pull-push, structure tensor

    func runHoleMask(
        coc: MTLTexture,
        width: Int,
        height: Int,
        dilationRadius: Int,
        cocThreshold: Float,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache
    ) async throws -> MTLTexture {
        _ = buffers
        let mask = try makeWorkingTexture(
            width: width,
            height: height,
            pixelFormat: .r32Float,
            arena: arena,
            transient: &transient,
            shared: shared
        )
        let uniforms = InpaintUniforms.make(
            width: width,
            height: height,
            dilationRadius: dilationRadius,
            cocThreshold: cocThreshold
        )
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: OpticalKernelName.inpaintMask, width: width, height: height) { encoder in
            encoder.setTexture(coc, index: 0)
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setTexture(mask, index: 1)
        }
        try await commitAndWait(commandBuffer)
        return mask
    }

    func runAlphaHoleMask(
        fgAlphaTexture: MTLTexture,
        width: Int,
        height: Int,
        dilationRadius: Int,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache
    ) async throws -> MTLTexture {
        _ = buffers
        let mask = try makeWorkingTexture(
            width: width,
            height: height,
            pixelFormat: .r32Float,
            arena: arena,
            transient: &transient,
            shared: shared
        )
        let uniforms = InpaintUniforms.make(
            width: width,
            height: height,
            dilationRadius: dilationRadius
        )
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: OpticalKernelName.inpaintAlphaHole, width: width, height: height) { encoder in
            encoder.setTexture(fgAlphaTexture, index: 0)
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setTexture(mask, index: 1)
        }
        try await commitAndWait(commandBuffer)
        return mask
    }

    func runCoverageFromHoleMask(
        holeMask: MTLTexture,
        width: Int,
        height: Int,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache
    ) async throws -> MTLTexture {
        _ = buffers
        let coverage = try makeWorkingTexture(
            width: width,
            height: height,
            pixelFormat: .r32Float,
            arena: arena,
            transient: &transient,
            shared: shared
        )
        let uniforms = InpaintUniforms.make(width: width, height: height)
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: OpticalKernelName.inpaintCoverage, width: width, height: height) { encoder in
            encoder.setTexture(holeMask, index: 0)
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setTexture(coverage, index: 1)
        }
        try await commitAndWait(commandBuffer)
        return coverage
    }

    func runPullPush(
        colorSource: MTLTexture,
        coverage: MTLTexture,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        steering: Bool,
        orientation: MTLTexture?,
        stepPx: Float,
        minSize: Int = 6,
        maxLevels: Int = 10,
        buffers: OpticalBufferCache,
        outputPersistent: Bool = false
    ) async throws -> MTLTexture {
        _ = buffers
        let colorFormat = colorSource.pixelFormat
        var colors: [MTLTexture] = [colorSource]
        var covs: [MTLTexture] = [coverage]
        var widths: [Int] = [colorSource.width]
        var heights: [Int] = [colorSource.height]
        // Textures allocated inside this call (all heap-backed when `arena != nil`); every one
        // except the returned `coarse` output is aliased immediately after the GPU completes so
        // successive pull-push passes at export resolution reuse the same heap storage.
        var createdTextures: [MTLTexture] = []
        let pullBuffer = try makeCommandBuffer()

        while colors.count < max(maxLevels, 1) {
            let w = widths[widths.count - 1]
            let h = heights[heights.count - 1]
            if min(w, h) <= minSize {
                break
            }
            let nextW = max((w + 1) / 2, 1)
            let nextH = max((h + 1) / 2, 1)
            if nextW >= w && nextH >= h {
                break
            }
            let nextColor = try makeWorkingTexture(
                width: nextW,
                height: nextH,
                pixelFormat: colorFormat,
                arena: arena,
                transient: &transient,
                shared: shared
            )
            let nextCov = try makeWorkingTexture(
                width: nextW,
                height: nextH,
                pixelFormat: .r32Float,
                arena: arena,
                transient: &transient,
                shared: shared
            )
            var uniforms = InpaintUniforms.make(width: w, height: h, level: colors.count, levelCount: 0)
            uniforms.image = SIMD4<UInt32>(UInt32(w), UInt32(h), UInt32(nextW), UInt32(nextH))
            let srcColor = colors[colors.count - 1]
            let srcCov = covs[covs.count - 1]
            try encode2D(pullBuffer, kernel: OpticalKernelName.inpaintPullLevel, width: nextW, height: nextH) { encoder in
                encoder.setTexture(srcColor, index: 0)
                encoder.setTexture(srcCov, index: 1)
                bindUniform(uniforms, to: encoder, index: 0)
                encoder.setTexture(nextColor, index: 2)
                encoder.setTexture(nextCov, index: 3)
            }
            createdTextures.append(nextColor)
            createdTextures.append(nextCov)
            colors.append(nextColor)
            covs.append(nextCov)
            widths.append(nextW)
            heights.append(nextH)
        }

        let topIndex = colors.count - 1
        let topFilled = try makeWorkingTexture(
            width: widths[topIndex],
            height: heights[topIndex],
            pixelFormat: colorFormat,
            arena: arena,
            transient: &transient,
            shared: shared
        )
        createdTextures.append(topFilled)
        let fillUniforms = InpaintUniforms.make(
            width: widths[topIndex],
            height: heights[topIndex],
            level: topIndex,
            levelCount: colors.count
        )
        try encode1D(pullBuffer, kernel: OpticalKernelName.inpaintCoarsestFill, threads: 1, threadsPerThreadgroup: 1) { encoder in
            encoder.setTexture(colors[topIndex], index: 0)
            encoder.setTexture(covs[topIndex], index: 1)
            bindUniform(fillUniforms, to: encoder, index: 0)
            encoder.setTexture(topFilled, index: 2)
        }

        var coarse = topFilled
        if colors.count >= 2 {
            for level in stride(from: colors.count - 2, through: 0, by: -1) {
                let w = widths[level]
                let h = heights[level]
                let isFinal = level == 0
                let dst = try makeWorkingTexture(
                    width: w,
                    height: h,
                    pixelFormat: colorFormat,
                    arena: arena,
                    transient: &transient,
                    shared: shared,
                    persistent: outputPersistent && isFinal
                )
                createdTextures.append(dst)
                let uniforms = InpaintUniforms.make(
                    width: w,
                    height: h,
                    level: level,
                    levelCount: colors.count,
                    steering: steering,
                    stepPx: stepPx
                )
                let orientBinding = orientation ?? colors[level]
                try encode2D(pullBuffer, kernel: OpticalKernelName.inpaintPushLevel, width: w, height: h) { encoder in
                    encoder.setTexture(coarse, index: 0)
                    encoder.setTexture(colors[level], index: 1)
                    encoder.setTexture(covs[level], index: 2)
                    encoder.setTexture(orientBinding, index: 3)
                    bindUniform(uniforms, to: encoder, index: 0)
                    encoder.setTexture(dst, index: 4)
                }
                coarse = dst
            }
        }
        try await commitAndWait(pullBuffer)
        if let arena {
            let coarseID = ObjectIdentifier(coarse as AnyObject)
            arena.makeAliasable(createdTextures.filter { ObjectIdentifier($0 as AnyObject) != coarseID })
        }
        return coarse
    }

    func runInpaintStructure(
        rgbSource: MTLTexture,
        holeMask: MTLTexture,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache,
        persistentOutput: Bool,
        returnOrientation: Bool = false
    ) async throws -> InpaintResult {
        let w = rgbSource.width
        let h = rgbSource.height
        let coverage = try await runCoverageFromHoleMask(
            holeMask: holeMask,
            width: w,
            height: h,
            arena: arena,
            transient: &transient,
            shared: shared,
            buffers: buffers
        )
        let baseFull = try await runPullPush(
            colorSource: rgbSource,
            coverage: coverage,
            arena: arena,
            transient: &transient,
            shared: shared,
            steering: false,
            orientation: nil,
            stepPx: 0.8,
            buffers: buffers
        )

        // Structure tensor pipeline: luma → range → blur (1.6) → raw tensor → blur (2.2).
        // Half-float (`rgba16Float`) tensor textures halve the Stage 10–11 heap footprint at the
        // 6000 px / 24 MP export cap while preserving tensor orientation/coherence precision.
        let luma = try makeWorkingTexture(width: w, height: h, pixelFormat: .r32Float, arena: arena, transient: &transient, shared: shared)
        let lumaScratch = try makeWorkingTexture(width: w, height: h, pixelFormat: .r32Float, arena: arena, transient: &transient, shared: shared)
        let lumaSmooth = try makeWorkingTexture(width: w, height: h, pixelFormat: .r32Float, arena: arena, transient: &transient, shared: shared)
        let rawTensor = try makeWorkingTexture(width: w, height: h, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let tensorScratch = try makeWorkingTexture(width: w, height: h, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let tensorBlurred = try makeWorkingTexture(width: w, height: h, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let pixelCount = w * h
        let groupCount = max((pixelCount + 255) / 256, 1)
        let partials = try buffers.make(length: groupCount * MemoryLayout<SIMD2<Float>>.stride)
        let rangeBuffer = try buffers.make(length: 2 * MemoryLayout<Float>.stride)
        let tensorUniforms = InpaintUniforms.make(width: w, height: h, maxTraceSteps: 64)

        let tensorBuffer = try makeCommandBuffer()
        try encode2D(tensorBuffer, kernel: OpticalKernelName.inpaintLuma, width: w, height: h) { encoder in
            encoder.setTexture(baseFull, index: 0)
            bindUniform(tensorUniforms, to: encoder, index: 0)
            encoder.setTexture(luma, index: 1)
        }
        try encodeThreadgroups(
            tensorBuffer,
            kernel: OpticalKernelName.inpaintRangePartials,
            groups: MTLSize(width: groupCount, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1)
        ) { encoder in
            encoder.setTexture(luma, index: 0)
            bindUniform(tensorUniforms, to: encoder, index: 0)
            encoder.setBuffer(partials, offset: 0, index: 1)
        }
        try encode1D(tensorBuffer, kernel: OpticalKernelName.inpaintRangeFinalize, threads: 1, threadsPerThreadgroup: 1) { encoder in
            encoder.setBuffer(partials, offset: 0, index: 0)
            bindUniform(UInt32(groupCount), to: encoder, index: 1)
            encoder.setBuffer(rangeBuffer, offset: 0, index: 2)
        }
        try encodeSymmetricGaussian(
            tensorBuffer,
            horizontalKernel: OpticalKernelName.inpaintGaussianH,
            verticalKernel: OpticalKernelName.inpaintGaussianV,
            src: luma,
            scratch: lumaScratch,
            dst: lumaSmooth,
            sigma: 1.6,
            buffers: buffers
        )
        try encode2D(tensorBuffer, kernel: OpticalKernelName.inpaintTensorRaw, width: w, height: h) { encoder in
            encoder.setTexture(lumaSmooth, index: 0)
            encoder.setTexture(holeMask, index: 1)
            encoder.setBuffer(rangeBuffer, offset: 0, index: 0)
            bindUniform(tensorUniforms, to: encoder, index: 1)
            encoder.setTexture(rawTensor, index: 2)
        }
        try encodeSymmetricGaussian(
            tensorBuffer,
            horizontalKernel: OpticalKernelName.inpaintGaussianH,
            verticalKernel: OpticalKernelName.inpaintGaussianV,
            src: rawTensor,
            scratch: tensorScratch,
            dst: tensorBlurred,
            sigma: 2.2,
            buffers: buffers
        )
        try await commitAndWait(tensorBuffer)
        if let arena {
            // baseFull, luma chain and tensor scratch are dead after this commit; free their heap
            // slices before the tensor pull-push allocates its pyramid.
            arena.makeAliasable([baseFull, luma, lumaScratch, lumaSmooth, tensorScratch])
        }

        let tensorPullPush = try await runPullPush(
            colorSource: rawTensor,
            coverage: coverage,
            arena: arena,
            transient: &transient,
            shared: shared,
            steering: false,
            orientation: nil,
            stepPx: 0.8,
            buffers: buffers
        )
        if let arena {
            arena.makeAliasable([rawTensor])
        }

        let tensorFilled = try makeWorkingTexture(width: w, height: h, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let traceUniforms = InpaintUniforms.make(
            width: w,
            height: h,
            cocThreshold: -0.5,
            stepPx: 0.8,
            coherenceGain: 1.6,
            agreementSigma: 0.30,
            tensorSigma: 1.6,
            integrationSigma: 2.2,
            maxTraceSteps: 64
        )
        // Combine blurred + pulled tensor first, then release both inputs before allocating the
        // orientation blur pair (keeps the 24 MP Stage 10–11 heap peak below Jetsam limits).
        let combineBuffer = try makeCommandBuffer()
        try encode2D(combineBuffer, kernel: OpticalKernelName.inpaintTensorCombine, width: w, height: h) { encoder in
            encoder.setTexture(tensorBlurred, index: 0)
            encoder.setTexture(tensorPullPush, index: 1)
            bindUniform(tensorUniforms, to: encoder, index: 0)
            encoder.setTexture(tensorFilled, index: 2)
        }
        try await commitAndWait(combineBuffer)
        if let arena {
            arena.makeAliasable([tensorBlurred, tensorPullPush])
        }

        let tensorScratch2 = try makeWorkingTexture(width: w, height: h, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let tensorSmooth = try makeWorkingTexture(width: w, height: h, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let orientation = try makeWorkingTexture(width: w, height: h, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let orientationBuffer = try makeCommandBuffer()
        try encodeSymmetricGaussian(
            orientationBuffer,
            horizontalKernel: OpticalKernelName.inpaintGaussianH,
            verticalKernel: OpticalKernelName.inpaintGaussianV,
            src: tensorFilled,
            scratch: tensorScratch2,
            dst: tensorSmooth,
            sigma: 2.2,
            buffers: buffers
        )
        try encode2D(orientationBuffer, kernel: OpticalKernelName.inpaintOrientation, width: w, height: h) { encoder in
            encoder.setTexture(tensorSmooth, index: 0)
            bindUniform(traceUniforms, to: encoder, index: 0)
            encoder.setTexture(orientation, index: 1)
        }
        try await commitAndWait(orientationBuffer)
        if let arena {
            arena.makeAliasable([tensorFilled, tensorScratch2, tensorSmooth])
        }

        // Anisotropic Push pass: steer Push taps along the dominant edge tangent
        // (cos phi, sin phi) weighted by coherence using the solved tangent field.
        let baseSteered = try await runPullPush(
            colorSource: rgbSource,
            coverage: coverage,
            arena: arena,
            transient: &transient,
            shared: shared,
            steering: true,
            orientation: orientation,
            stepPx: 2.0,
            buffers: buffers
        )
        if let arena {
            arena.makeAliasable([coverage])
        }
        let filled = try makeWorkingTexture(
            width: w,
            height: h,
            pixelFormat: .rgba16Float,
            arena: arena,
            transient: &transient,
            shared: shared,
            persistent: persistentOutput
        )
        let traceBuffer = try makeCommandBuffer()
        try encode2D(traceBuffer, kernel: OpticalKernelName.inpaintTrace, width: w, height: h) { encoder in
            encoder.setTexture(rgbSource, index: 0)
            encoder.setTexture(baseSteered, index: 1)
            encoder.setTexture(orientation, index: 2)
            encoder.setTexture(holeMask, index: 3)
            bindUniform(traceUniforms, to: encoder, index: 0)
            encoder.setTexture(filled, index: 4)
        }
        try await commitAndWait(traceBuffer)
        if let arena {
            var aliasable = [baseSteered, holeMask]
            if !returnOrientation {
                aliasable.append(orientation)
            }
            arena.makeAliasable(aliasable)
        }
        return InpaintResult(
            filled: filled,
            orientation: returnOrientation ? Optional(orientation) : nil
        )
    }

    // MARK: Stages 12 & 18 — specular extraction / removal

    func computeSpecularBlurs(
        rgbSource: MTLTexture,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache,
        persistentOutputs: Bool
    ) async throws -> SpecularBlurSet {
        let w = rgbSource.width
        let h = rgbSource.height
        let luma = try makeWorkingTexture(width: w, height: h, pixelFormat: .r32Float, arena: arena, transient: &transient, shared: shared, persistent: persistentOutputs)
        let localMean = try makeWorkingTexture(width: w, height: h, pixelFormat: .r32Float, arena: arena, transient: &transient, shared: shared, persistent: persistentOutputs)
        let logBlur = try makeWorkingTexture(width: w, height: h, pixelFormat: .r32Float, arena: arena, transient: &transient, shared: shared, persistent: persistentOutputs)
        let localScratch = try makeWorkingTexture(width: w, height: h, pixelFormat: .r32Float, arena: arena, transient: &transient, shared: shared)
        let logScratch = try makeWorkingTexture(width: w, height: h, pixelFormat: .r32Float, arena: arena, transient: &transient, shared: shared)
        let uniforms = SpecularExtractUniforms.make(width: w, height: h, sign: 0)
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: OpticalKernelName.specularLuma, width: w, height: h) { encoder in
            encoder.setTexture(rgbSource, index: 0)
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setTexture(luma, index: 1)
        }
        try encodeSymmetricGaussian(
            commandBuffer,
            horizontalKernel: OpticalKernelName.specularGaussianH,
            verticalKernel: OpticalKernelName.specularGaussianV,
            src: luma,
            scratch: localScratch,
            dst: localMean,
            sigma: 4.0,
            buffers: buffers
        )
        try encodeSymmetricGaussian(
            commandBuffer,
            horizontalKernel: OpticalKernelName.specularGaussianH,
            verticalKernel: OpticalKernelName.specularGaussianV,
            src: luma,
            scratch: logScratch,
            dst: logBlur,
            sigma: 1.1,
            buffers: buffers
        )
        try await commitAndWait(commandBuffer)
        return SpecularBlurSet(luma: luma, localMean: localMean, logBlur: logBlur)
    }

    func detectSpeculars(
        rgbSource: MTLTexture,
        coc: MTLTexture,
        luma: MTLTexture,
        localMean: MTLTexture,
        logBlur: MTLTexture,
        layerIndex: MTLTexture?,
        layerIndexValue: UInt32?,
        params: SpecularExtractUniforms,
        buffers: OpticalBufferCache
    ) async throws -> SpecularDetection {
        let maxPoints = Int(params.image.z)
        let points = try buffers.make(length: maxPoints * MemoryLayout<SpecularPointRecord>.stride)
        let counter = try makeCounterBuffer(maxCount: maxPoints, buffers: buffers)
        let layerTexture = layerIndex ?? dummyLayerTexture
        var uniforms = params
        if let layerIndexValue {
            uniforms.kernelParams.w = layerIndexValue
            uniforms.extra.x = 1
        } else {
            uniforms.kernelParams.w = UInt32.max
            uniforms.extra.x = 0
        }
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: OpticalKernelName.specularDetect, width: rgbSource.width, height: rgbSource.height) { encoder in
            encoder.setTexture(rgbSource, index: 0)
            encoder.setTexture(luma, index: 1)
            encoder.setTexture(localMean, index: 2)
            encoder.setTexture(logBlur, index: 3)
            encoder.setTexture(coc, index: 4)
            encoder.setTexture(layerTexture, index: 5)
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setBuffer(points, offset: 0, index: 1)
            encoder.setBuffer(counter, offset: 0, index: 2)
        }
        try await commitAndWait(commandBuffer)
        let rawCount = min(readCounter(counter), maxPoints)
        guard rawCount > Self.maximumSplatPoints else {
            return SpecularDetection(points: points, counter: counter, count: rawCount)
        }
        // Per-frame top-intensity cap: keep only the strongest peak-luminance highlights so dense
        // backlit mesh / edge fields can never fan out thousands of splats.
        let records = readPointRecords(points, count: rawCount)
        let ranked = records.enumerated().sorted { lhs, rhs in
            if lhs.element.rgb.w != rhs.element.rgb.w {
                return lhs.element.rgb.w > rhs.element.rgb.w
            }
            return lhs.offset < rhs.offset
        }
        let kept = ranked.prefix(Self.maximumSplatPoints).map(\.element)
        let pruned = try buffers.make(length: kept.count * MemoryLayout<SpecularPointRecord>.stride)
        kept.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                pruned.contents().copyMemory(from: base, byteCount: raw.count)
            }
        }
        return SpecularDetection(points: pruned, counter: counter, count: kept.count)
    }

    func removeSpeculars(
        source: MTLTexture,
        points: MTLBuffer,
        count: Int,
        luma: MTLTexture,
        width: Int,
        height: Int,
        removeRadius: Int,
        removeThresholdRatio: Float,
        fillSigma: Float,
        cocGate: Float,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache,
        persistentOutput: Bool
    ) async throws -> MTLTexture {
        let mask = try makeWorkingTexture(width: width, height: height, pixelFormat: .r32Float, arena: arena, transient: &transient, shared: shared)
        let packed = try makeWorkingTexture(width: width, height: height, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let scratch = try makeWorkingTexture(width: width, height: height, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let blurred = try makeWorkingTexture(width: width, height: height, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let output = try makeWorkingTexture(
            width: width,
            height: height,
            pixelFormat: .rgba16Float,
            arena: arena,
            transient: &transient,
            shared: shared,
            persistent: persistentOutput
        )
        var params = SpecularExtractUniforms.make(
            width: width,
            height: height,
            sign: 0,
            maxPoints: 65_536,
            removeRadius: removeRadius,
            cocGate: cocGate,
            removeThresholdRatio: removeThresholdRatio,
            fillSigma: fillSigma
        )
        params.kernelParams.z = UInt32(max(removeRadius, 1))

        let commandBuffer = try makeCommandBuffer()
        let clearDims = SIMD4<UInt32>(UInt32(width), UInt32(height), 0, 0)
        try encode2D(commandBuffer, kernel: OpticalKernelName.opticalClear, width: width, height: height) { encoder in
            bindUniform(clearDims, to: encoder, index: 0)
            encoder.setTexture(mask, index: 0)
        }
        try encodeThreadgroups(
            commandBuffer,
            kernel: OpticalKernelName.specularMaskStamp,
            groups: MTLSize(width: count, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1)
        ) { encoder in
            encoder.setTexture(luma, index: 0)
            bindUniform(params, to: encoder, index: 0)
            encoder.setBuffer(points, offset: 0, index: 1)
            encoder.setTexture(mask, index: 2)
        }
        try encode2D(commandBuffer, kernel: OpticalKernelName.specularMaskPack, width: width, height: height) { encoder in
            encoder.setTexture(source, index: 0)
            encoder.setTexture(mask, index: 1)
            bindUniform(params, to: encoder, index: 0)
            encoder.setTexture(packed, index: 2)
        }
        try encodeSymmetricGaussian(
            commandBuffer,
            horizontalKernel: OpticalKernelName.specularGaussianH,
            verticalKernel: OpticalKernelName.specularGaussianV,
            src: packed,
            scratch: scratch,
            dst: blurred,
            sigma: Double(max(fillSigma, 1e-3)),
            buffers: buffers
        )
        try encode2D(commandBuffer, kernel: OpticalKernelName.specularFillComposite, width: width, height: height) { encoder in
            encoder.setTexture(source, index: 0)
            encoder.setTexture(mask, index: 1)
            encoder.setTexture(blurred, index: 2)
            bindUniform(params, to: encoder, index: 0)
            encoder.setTexture(output, index: 3)
        }
        try await commitAndWait(commandBuffer)
        return output
    }

    // MARK: Stage 14 — discontinuity-only 4-layer foreground partition

    func partitionForegroundLayers(
        coc: MTLTexture,
        width: Int,
        height: Int,
        maxCoCPx: Float,
        maxLayers: Int,
        bgThreshold: Float,
        jumpThreshold: Float,
        minLayerFraction: Float,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache,
        persistentOutput: Bool,
        subStageTelemetry: Bool = false,
        fullFrameDims: String? = nil
    ) async throws -> OcclusionPartitionResult {
        let sRangeMax = max(maxCoCPx, 1.0)
        let statsBins = OcclusionLayerMath.statsBins
        // Stage 9B-Fix-3C: flush-immediate `coc:depth-hist` → `coc:layers` breadcrumbs for full
        // exports so the Stage 14 partition can never be a black box either. `dims=` is the
        // parent render's working frame (`fullFrameDims`); `graph=` is the field this partition
        // actually runs on (the reduced bokeh field when the long edge exceeds 2048 px).
        let frameDimText = fullFrameDims ?? "\(width)x\(height)"
        let graphDimText = "\(width)x\(height)"
        let partitionClock = ContinuousClock()
        var partitionPassStart = partitionClock.now
        func logPartitionSubStage(_ name: String, details: String) {
            guard subStageTelemetry else { return }
            Self.logCoCSubStage(
                name,
                elapsedMilliseconds: Self.milliseconds(from: partitionPassStart, to: partitionClock.now),
                details: details
            )
            partitionPassStart = partitionClock.now
        }
        let valueHistogramBuffer = try buffers.zeroed(length: statsBins * MemoryLayout<UInt32>.stride)
        let baseOptions = SIMD4<Float>(bgThreshold, jumpThreshold, minLayerFraction, sRangeMax)
        let baseExtra = SIMD4<UInt32>(UInt32(max(maxLayers, 1)), UInt32(width), UInt32(height), 0)
        let statsUniforms = OcclusionLayerUniforms(
            layerMinCoC: .zero,
            layerMaxCoC: .zero,
            layerCenterCoC: .zero,
            layerCount: 0,
            activeLayer: 0,
            flags: 0,
            histBins: UInt32(statsBins),
            remap: SIMD4<UInt32>(0, 1, 2, 3),
            options: baseOptions,
            extra: baseExtra
        )
        let statsBuffer = try makeCommandBuffer()
        try encode2D(statsBuffer, kernel: OpticalKernelName.layerStatsHistogram, width: width, height: height) { encoder in
            encoder.setTexture(coc, index: 0)
            bindUniform(statsUniforms, to: encoder, index: 0)
            encoder.setBuffer(valueHistogramBuffer, offset: 0, index: 1)
        }
        try await commitAndWait(statsBuffer)
        let valueHistogram = readUInt32Array(valueHistogramBuffer, count: statsBins)
        let fgCount = valueHistogram.reduce(0) { $0 + Int($1) }

        if fgCount == 0 {
            let emptyLayer = try makeWorkingTexture(
                width: width,
                height: height,
                pixelFormat: .r32Uint,
                arena: arena,
                transient: &transient,
                shared: shared,
                persistent: persistentOutput
            )
            let fillInfo = SIMD4<UInt32>(UInt32(width), UInt32(height), 255, 0)
            let fillBuffer = try makeCommandBuffer()
            try encode2D(fillBuffer, kernel: OpticalKernelName.layerFillIndex, width: width, height: height) { encoder in
                bindUniform(fillInfo, to: encoder, index: 0)
                encoder.setTexture(emptyLayer, index: 0)
            }
            try await commitAndWait(fillBuffer)
            logPartitionSubStage(
                "depth-hist",
                details: "dims=\(frameDimText) graph=\(graphDimText) p50=0.000 sMin=0.000 sMax=0.000 bins=\(statsBins) weightedBins=\(OcclusionLayerMath.weightedBins) fg=0"
            )
            logPartitionSubStage("layers", details: "dims=\(frameDimText) graph=\(graphDimText) layers=0 fg=0")
            return OcclusionPartitionResult(layerIndexTexture: emptyLayer, centersCoc: [], layerCount: 0, fgCount: 0)
        }

        let bgDouble = Double(bgThreshold)
        let rangeMaxDouble = Double(sRangeMax)
        let sMin = max(
            OcclusionLayerMath.percentile(valueHistogram, percentile: 0.005, rangeMin: bgDouble, rangeMax: rangeMaxDouble),
            bgDouble
        )
        let sMaxRaw = OcclusionLayerMath.percentile(valueHistogram, percentile: 0.995, rangeMin: bgDouble, rangeMax: rangeMaxDouble)
        let sMax = max(sMaxRaw, sMin * 1.0001)
        let medianMagnitude = max(
            OcclusionLayerMath.median(valueHistogram, rangeMin: bgDouble, rangeMax: rangeMaxDouble),
            bgDouble
        )

        var centerMagnitudes: [Double]
        if sMax <= sMin * 1.02 {
            centerMagnitudes = [medianMagnitude]
        } else {
            let weightedBins = OcclusionLayerMath.weightedBins
            let weightedBuffer = try buffers.zeroed(length: weightedBins * MemoryLayout<UInt32>.stride)
            let countBuffer = try buffers.zeroed(length: weightedBins * MemoryLayout<UInt32>.stride)
            let weightedUniforms = OcclusionLayerUniforms(
                layerMinCoC: SIMD4<Float>(Float(sMin), 0, 0, 0),
                layerMaxCoC: SIMD4<Float>(Float(sMax), 0, 0, 0),
                layerCenterCoC: .zero,
                layerCount: 0,
                activeLayer: 0,
                flags: 0,
                histBins: UInt32(weightedBins),
                remap: SIMD4<UInt32>(0, 1, 2, 3),
                options: baseOptions,
                extra: baseExtra
            )
            let weightedCommand = try makeCommandBuffer()
            try encode2D(weightedCommand, kernel: OpticalKernelName.layerWeightedHistogram, width: width, height: height) { encoder in
                encoder.setTexture(coc, index: 0)
                bindUniform(weightedUniforms, to: encoder, index: 0)
                encoder.setBuffer(weightedBuffer, offset: 0, index: 1)
                encoder.setBuffer(countBuffer, offset: 0, index: 2)
            }
            try await commitAndWait(weightedCommand)
            let weightedHistogram = readUInt32Array(weightedBuffer, count: weightedBins)
            let edges = OcclusionLayerMath.geometricEdges(sMin: sMin, sMax: sMax * 1.001, bins: weightedBins)
            let peaks = OcclusionLayerMath.peakCenters(
                weightedHistogram: weightedHistogram,
                edges: edges,
                maxLayers: maxLayers
            )
            centerMagnitudes = peaks.isEmpty ? [medianMagnitude] : peaks
            // Stage 9B-Fix-3: a continuous-depth foreground (desk → keys → laptop) can form one
            // broad histogram hump that prominence-peak picking merges into `layers = 1` even
            // though strong foreground/midground/background silhouettes exist. When the
            // jump-weighted histogram carries significant discontinuity evidence (jump pixels
            // are weighted 5× vs 1×) across a wide |CoC| range, stratify the weighted histogram
            // into 2–3 equal-mass log-spaced layers instead of collapsing to a single blur.
            if centerMagnitudes.count <= 1, maxLayers > 1, sMax > sMin * 2.0 {
                let weightedTotal = weightedHistogram.reduce(0.0) { $0 + Double($1) }
                let countHistogram = readUInt32Array(countBuffer, count: weightedBins)
                let countTotal = countHistogram.reduce(0.0) { $0 + Double($1) }
                let jumpEnergyShare = weightedTotal > 0
                    ? max(weightedTotal - countTotal, 0) / weightedTotal
                    : 0
                if jumpEnergyShare >= 0.05 {
                    let strata = min(maxLayers, sMax > sMin * 4.0 ? 3 : 2)
                    let stratified = Self.stratifiedLayerCenters(
                        weightedHistogram: weightedHistogram,
                        edges: edges,
                        count: strata
                    )
                    if stratified.count >= 2 {
                        centerMagnitudes = stratified
                    }
                }
            }
        }
        centerMagnitudes.sort()
        if centerMagnitudes.count > maxLayers {
            centerMagnitudes = Array(centerMagnitudes.prefix(maxLayers))
        }
        logPartitionSubStage(
            "depth-hist",
            details: "dims=\(frameDimText) graph=\(graphDimText) p50=\(String(format: "%.3f", medianMagnitude)) sMin=\(String(format: "%.3f", sMin)) sMax=\(String(format: "%.3f", sMax)) bins=\(statsBins) weightedBins=\(OcclusionLayerMath.weightedBins) fg=\(fgCount) candidates=\(centerMagnitudes.count)"
        )
        let layerCount = max(centerMagnitudes.count, 1)
        let signedCenters = centerMagnitudes.map { Float(-$0) }

        let rawLayerTexture = try makeWorkingTexture(
            width: width,
            height: height,
            pixelFormat: .r32Uint,
            arena: arena,
            transient: &transient,
            shared: shared,
            persistent: persistentOutput && layerCount == 1
        )
        let medianLayerTexture: MTLTexture
        if layerCount > 1 {
            medianLayerTexture = try makeWorkingTexture(
                width: width,
                height: height,
                pixelFormat: .r32Uint,
                arena: arena,
                transient: &transient,
                shared: shared,
                persistent: persistentOutput
            )
        } else {
            medianLayerTexture = rawLayerTexture
        }
        let countsRaw = try buffers.zeroed(length: 4 * MemoryLayout<UInt32>.stride)
        let assignUniforms = OcclusionLayerUniforms(
            layerMinCoC: .zero,
            layerMaxCoC: .zero,
            layerCenterCoC: Self.paddedVector(signedCenters),
            layerCount: UInt32(layerCount),
            activeLayer: 0,
            flags: 0,
            histBins: UInt32(OcclusionLayerMath.weightedBins),
            remap: SIMD4<UInt32>(0, 1, 2, 3),
            options: baseOptions,
            extra: baseExtra
        )
        let assignCommand = try makeCommandBuffer()
        try encode2D(assignCommand, kernel: OpticalKernelName.layerAssign, width: width, height: height) { encoder in
            encoder.setTexture(coc, index: 0)
            bindUniform(assignUniforms, to: encoder, index: 0)
            encoder.setTexture(rawLayerTexture, index: 1)
        }
        let countedLayerTexture: MTLTexture
        if layerCount > 1 {
            try encode2D(assignCommand, kernel: OpticalKernelName.layerMedian, width: width, height: height) { encoder in
                encoder.setTexture(rawLayerTexture, index: 0)
                bindUniform(assignUniforms, to: encoder, index: 0)
                encoder.setTexture(medianLayerTexture, index: 1)
            }
            countedLayerTexture = medianLayerTexture
        } else {
            countedLayerTexture = rawLayerTexture
        }
        let countUniforms = OcclusionLayerUniforms(
            layerMinCoC: .zero,
            layerMaxCoC: .zero,
            layerCenterCoC: .zero,
            layerCount: UInt32(layerCount),
            activeLayer: 0,
            flags: 0,
            histBins: UInt32(OcclusionLayerMath.weightedBins),
            remap: SIMD4<UInt32>(0, 1, 2, 3),
            options: baseOptions,
            extra: baseExtra
        )
        try encode2D(assignCommand, kernel: OpticalKernelName.layerCount, width: width, height: height) { encoder in
            encoder.setTexture(countedLayerTexture, index: 0)
            bindUniform(countUniforms, to: encoder, index: 0)
            encoder.setBuffer(countsRaw, offset: 0, index: 1)
        }
        try await commitAndWait(assignCommand)
        let counts = readUInt32Array(countsRaw, count: 4)
        let fgTotal = counts.prefix(layerCount).reduce(0) { $0 + Int($1) }
        let dropThreshold = max(Int(minLayerFraction * Float(fgCount)), 1)

        var remap: [UInt32] = [UInt32.max, UInt32.max, UInt32.max, UInt32.max]
        var keptCenters: [Float] = []
        for layer in 0..<layerCount {
            let countForLayer = layer < counts.count ? Int(counts[layer]) : 0
            if countForLayer >= dropThreshold {
                remap[layer] = UInt32(keptCenters.count)
                keptCenters.append(signedCenters[layer])
            }
        }
        if keptCenters.isEmpty {
            var bestLayer = 0
            var bestCount = -1
            for layer in 0..<layerCount {
                let countForLayer = layer < counts.count ? Int(counts[layer]) : 0
                if countForLayer > bestCount {
                    bestCount = countForLayer
                    bestLayer = layer
                }
            }
            remap = [UInt32.max, UInt32.max, UInt32.max, UInt32.max]
            remap[bestLayer] = 0
            keptCenters = [signedCenters[bestLayer]]
        }

        let identityRemap = remap.enumerated().allSatisfy { index, value in
            index < keptCenters.count ? value == UInt32(index) : value == UInt32.max
        }
        let finalTexture: MTLTexture
        if identityRemap && keptCenters.count == layerCount {
            finalTexture = countedLayerTexture
        } else {
            let remapTexture = try makeWorkingTexture(
                width: width,
                height: height,
                pixelFormat: .r32Uint,
                arena: arena,
                transient: &transient,
                shared: shared,
                persistent: persistentOutput
            )
            let remapUniforms = OcclusionLayerUniforms(
                layerMinCoC: .zero,
                layerMaxCoC: .zero,
                layerCenterCoC: Self.paddedVector(keptCenters),
                layerCount: UInt32(keptCenters.count),
                activeLayer: 0,
                flags: 2,
                histBins: UInt32(OcclusionLayerMath.weightedBins),
                remap: SIMD4<UInt32>(remap[0], remap[1], remap[2], remap[3]),
                options: baseOptions,
                extra: baseExtra
            )
            let remapCommand = try makeCommandBuffer()
            try encode2D(remapCommand, kernel: OpticalKernelName.layerRemap, width: width, height: height) { encoder in
                encoder.setTexture(coc, index: 0)
                encoder.setTexture(countedLayerTexture, index: 1)
                bindUniform(remapUniforms, to: encoder, index: 0)
                encoder.setTexture(remapTexture, index: 2)
            }
            try await commitAndWait(remapCommand)
            finalTexture = remapTexture
        }
        let centerList = keptCenters.map { String(format: "%.3f", $0) }.joined(separator: ",")
        logPartitionSubStage(
            "layers",
            details: "dims=\(frameDimText) graph=\(graphDimText) layers=\(keptCenters.count) centers=[\(centerList)] fg=\(fgTotal)"
        )
        return OcclusionPartitionResult(
            layerIndexTexture: finalTexture,
            centersCoc: keptCenters,
            layerCount: keptCenters.count,
            fgCount: fgTotal
        )
    }

    static func paddedVector(_ values: [Float]) -> SIMD4<Float> {
        SIMD4<Float>(
            values.count > 0 ? values[0] : 0,
            values.count > 1 ? values[1] : 0,
            values.count > 2 ? values[2] : 0,
            values.count > 3 ? values[3] : 0
        )
    }

    // MARK: Stages 15 & 19 — JFA, weight tables, radial gather

    func runJFA(
        width: Int,
        height: Int,
        initKernel: String,
        initConfigure: (MTLComputeCommandEncoder) -> Void,
        resolveKernel: String,
        resolveConfigure: (MTLComputeCommandEncoder, MTLTexture) -> Void,
        seedFormat: MTLPixelFormat,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache,
        resolveOutput: MTLTexture
    ) async throws {
        let seedsA = try makeWorkingTexture(width: width, height: height, pixelFormat: seedFormat, arena: arena, transient: &transient, shared: shared)
        let seedsB = try makeWorkingTexture(width: width, height: height, pixelFormat: seedFormat, arena: arena, transient: &transient, shared: shared)
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: initKernel, width: width, height: height) { encoder in
            initConfigure(encoder)
            encoder.setTexture(seedsA, index: 1)
        }
        var source = seedsA
        var destination = seedsB
        var step = 1
        while step < max(width, height) {
            step <<= 1
        }
        step >>= 1
        while step >= 1 {
            let stepValue = UInt32(step)
            try encode2D(commandBuffer, kernel: OpticalKernelName.jfaStep, width: width, height: height) { encoder in
                encoder.setTexture(source, index: 0)
                bindUniform(stepValue, to: encoder, index: 0)
                encoder.setTexture(destination, index: 1)
            }
            swap(&source, &destination)
            step >>= 1
        }
        try encode2D(commandBuffer, kernel: resolveKernel, width: width, height: height) { encoder in
            resolveConfigure(encoder, source)
        }
        try await commitAndWait(commandBuffer)
    }

    func runBackgroundCocFill(
        coc: MTLTexture,
        width: Int,
        height: Int,
        bgThreshold: Float,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache
    ) async throws -> MTLTexture {
        let output = try makeWorkingTexture(width: width, height: height, pixelFormat: .r32Float, arena: arena, transient: &transient, shared: shared)
        let uniforms = GatherUniforms.make(
            width: width,
            height: height,
            tileSize: 16,
            samples: 64,
            maxCoCPx: 1024,
            bgThreshold: bgThreshold
        )
        let seedUniforms = uniforms
        try await runJFA(
            width: width,
            height: height,
            initKernel: OpticalKernelName.bgCocSeedInit,
            initConfigure: { encoder in
                encoder.setTexture(coc, index: 0)
                bindUniform(seedUniforms, to: encoder, index: 0)
            },
            resolveKernel: OpticalKernelName.bgCocResolve,
            resolveConfigure: { encoder, seedTexture in
                encoder.setTexture(seedTexture, index: 0)
                encoder.setTexture(coc, index: 1)
                bindUniform(uniforms, to: encoder, index: 0)
                encoder.setTexture(output, index: 2)
            },
            seedFormat: .r32Uint,
            arena: arena,
            transient: &transient,
            shared: shared,
            buffers: buffers,
            resolveOutput: output
        )
        return output
    }

    func runSupportMask(
        alphaTexture: MTLTexture,
        width: Int,
        height: Int,
        layerCocMagnitude: Float,
        maxCoCPx: Float,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache
    ) async throws -> MTLTexture {
        let output = try makeWorkingTexture(width: width, height: height, pixelFormat: .r32Float, arena: arena, transient: &transient, shared: shared)
        let uniforms = GatherUniforms.make(
            width: width,
            height: height,
            tileSize: 16,
            samples: 64,
            maxCoCPx: maxCoCPx,
            layerMode: 1,
            atlasSign: -1,
            layerCocMagnitude: layerCocMagnitude
        )
        let seedUniforms = uniforms
        try await runJFA(
            width: width,
            height: height,
            initKernel: OpticalKernelName.psfSupportSeedInit,
            initConfigure: { encoder in
                encoder.setTexture(alphaTexture, index: 0)
                bindUniform(seedUniforms, to: encoder, index: 0)
            },
            resolveKernel: OpticalKernelName.psfSupportResolve,
            resolveConfigure: { encoder, seedTexture in
                encoder.setTexture(seedTexture, index: 0)
                bindUniform(uniforms, to: encoder, index: 0)
                encoder.setTexture(output, index: 1)
            },
            seedFormat: .r32Uint,
            arena: arena,
            transient: &transient,
            shared: shared,
            buffers: buffers,
            resolveOutput: output
        )
        return output
    }

    func makeWeightTable(
        atlas: MTLTexture,
        uniforms: GatherUniforms,
        buffers: OpticalBufferCache
    ) async throws -> MTLBuffer {
        let cols = Int(uniforms.kernelParams.z)
        let samples = Int(uniforms.kernelParams.x)
        let table = try buffers.make(length: cols * samples * MemoryLayout<SIMD4<Float>>.stride)
        let commandBuffer = try makeCommandBuffer()
        try encode1D(commandBuffer, kernel: OpticalKernelName.psfWeightRaw, threads: cols * samples) { encoder in
            encoder.setTexture(atlas, index: 0)
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setBuffer(table, offset: 0, index: 1)
        }
        // Stage 9A.2: one thread per atlas column normalizes all RGB channels together
        // (3-thread-per-column channel RMW raced on the same float4 table entries).
        try encode1D(commandBuffer, kernel: OpticalKernelName.psfWeightNormalize, threads: cols) { encoder in
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setBuffer(table, offset: 0, index: 1)
        }
        try await commitAndWait(commandBuffer)
        return table
    }

    /// Precomputes the normalized Vogel disk sample directions `(v, u)` once on the CPU so the
    /// gather kernel never executes `sqrt/sin/cos` per tap per pixel (448 × 24 M transcendentals
    /// were a major part of the 24 MP stall). Rotation by the per-pixel IGN jitter is a cheap
    /// 2D rotation of these precomputed offsets.
    func makeVogelOffsets(samples: Int, buffers: OpticalBufferCache) throws -> MTLBuffer {
        let count = max(samples, 1)
        let goldenAngle: Float = 2.3999632297286533
        var offsets: [SIMD2<Float>] = []
        offsets.reserveCapacity(count)
        for s in 0..<count {
            let k = Float(s) + 0.5
            let r = (k / Float(count)).squareRoot()
            let theta = k * goldenAngle
            offsets.append(SIMD2<Float>(r * sin(theta), r * cos(theta)))
        }
        return try buffers.float2Buffer(offsets)
    }

    func encodeGatherPass(
        _ commandBuffer: MTLCommandBuffer,
        mips: [MTLTexture],
        cocTexture: MTLTexture,
        supportTexture: MTLTexture,
        tileBounds: MTLBuffer,
        weightTable: MTLBuffer,
        vogelOffsets: MTLBuffer,
        uniforms: GatherUniforms,
        output: MTLTexture,
        width: Int,
        rowStart: Int,
        rowCount: Int
    ) throws {
        guard !mips.isEmpty else {
            throw OpticalPipelineError.invalidInput("Gather requires at least one mip level.")
        }
        func mip(_ index: Int) -> MTLTexture {
            index < mips.count ? mips[index] : mips[mips.count - 1]
        }
        let band = SIMD2<UInt32>(UInt32(clamping: rowStart), UInt32(clamping: rowCount))
        try encode2D(commandBuffer, kernel: OpticalKernelName.psfGather, width: width, height: rowCount) { encoder in
            encoder.setTexture(mip(0), index: 0)
            encoder.setTexture(mip(1), index: 1)
            encoder.setTexture(mip(2), index: 2)
            encoder.setTexture(mip(3), index: 3)
            encoder.setTexture(mip(4), index: 4)
            encoder.setTexture(mip(5), index: 5)
            encoder.setTexture(cocTexture, index: 6)
            encoder.setTexture(supportTexture, index: 7)
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setBuffer(tileBounds, offset: 0, index: 1)
            encoder.setBuffer(weightTable, offset: 0, index: 2)
            encoder.setBuffer(vogelOffsets, offset: 0, index: 3)
            bindUniform(band, to: encoder, index: 4)
            encoder.setTexture(output, index: 8)
        }
    }

    /// Runs the radial gather in bounded row-band command buffers (`gatherBandPixelBudget` px per
    /// buffer) so no single Metal command buffer can approach the iOS GPU watchdog budget.
    func performGather(
        mips: [MTLTexture],
        cocTexture: MTLTexture,
        supportTexture: MTLTexture,
        tileBounds: MTLBuffer,
        weightTable: MTLBuffer,
        uniforms: GatherUniforms,
        output: MTLTexture,
        width: Int,
        height: Int,
        buffers: OpticalBufferCache
    ) async throws {
        guard height > 0, width > 0, !mips.isEmpty else { return }
        let samples = Int(uniforms.kernelParams.x)
        let vogelOffsets = try makeVogelOffsets(samples: samples, buffers: buffers)
        let rowsPerBand = max(Self.gatherBandPixelBudget / max(width, 1), 1)
        var rowStart = 0
        while rowStart < height {
            let rowCount = min(rowsPerBand, height - rowStart)
            let commandBuffer = try makeCommandBuffer()
            try encodeGatherPass(
                commandBuffer,
                mips: mips,
                cocTexture: cocTexture,
                supportTexture: supportTexture,
                tileBounds: tileBounds,
                weightTable: weightTable,
                vogelOffsets: vogelOffsets,
                uniforms: uniforms,
                output: output,
                width: width,
                rowStart: rowStart,
                rowCount: rowCount
            )
            try await commitAndWait(commandBuffer, label: "psfGather rows \(rowStart)..<\(rowStart + rowCount)")
            rowStart += rowCount
        }
    }

    func runBackgroundGather(
        sourceMips: [MTLTexture],
        bgCoc: MTLTexture,
        tileBounds: MTLBuffer,
        atlas: MTLTexture,
        samples: Int,
        width: Int,
        height: Int,
        tileSize: Int,
        qualityIndex: Int,
        maxCoCPx: Float,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache,
        persistentOutput: Bool,
        useTileBounds: Bool = true,
        lens: LensProfile? = nil
    ) async throws -> MTLTexture {
        let squeeze = max(lens?.resolvedAnamorphicSqueeze ?? 1.0, 1.0)
        var uniforms = GatherUniforms.make(
            width: width,
            height: height,
            tileSize: tileSize,
            samples: samples,
            qualityTier: qualityIndex,
            radialRotationEnable: squeeze <= 1.0001,
            mipLevelCount: sourceMips.count,
            jitterEnable: true,
            maxCoCPx: maxCoCPx,
            minCoCPx: 0.5,
            occlusionRejectStrength: 0.6,
            layerMode: 0,
            atlasSign: 1,
            outsideValue: 0,
            bgThreshold: 0.5
        )
        uniforms.outside.z = squeeze
        let weightTable = try await makeWeightTable(atlas: atlas, uniforms: uniforms, buffers: buffers)
        let output = try makeWorkingTexture(
            width: width,
            height: height,
            pixelFormat: .rgba16Float,
            arena: arena,
            transient: &transient,
            shared: shared,
            persistent: persistentOutput
        )
        try await performGather(
            mips: sourceMips,
            cocTexture: bgCoc,
            supportTexture: bgCoc,
            tileBounds: tileBounds,
            weightTable: weightTable,
            uniforms: useTileBounds ? uniforms : withTileBoundsDisabled(uniforms),
            output: output,
            width: width,
            height: height,
            buffers: buffers
        )
        return output
    }

    func runForegroundGather(
        sourceMips: [MTLTexture],
        support: MTLTexture,
        atlas: MTLTexture,
        samples: Int,
        width: Int,
        height: Int,
        tileSize: Int,
        qualityIndex: Int,
        maxCoCPx: Float,
        layerCocMagnitude: Float,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache,
        lens: LensProfile? = nil
    ) async throws -> MTLTexture {
        let squeeze = max(lens?.resolvedAnamorphicSqueeze ?? 1.0, 1.0)
        var uniforms = GatherUniforms.make(
            width: width,
            height: height,
            tileSize: tileSize,
            samples: samples,
            qualityTier: qualityIndex,
            radialRotationEnable: squeeze <= 1.0001,
            mipLevelCount: sourceMips.count,
            jitterEnable: true,
            maxCoCPx: maxCoCPx,
            minCoCPx: 0.5,
            occlusionRejectStrength: 0.0,
            layerMode: 1,
            atlasSign: -1,
            layerCocMagnitude: layerCocMagnitude,
            outsideValue: 0,
            bgThreshold: 0.5
        )
        uniforms.outside.z = squeeze
        let weightTable = try await makeWeightTable(atlas: atlas, uniforms: uniforms, buffers: buffers)
        let output = try makeWorkingTexture(
            width: width,
            height: height,
            pixelFormat: .rgba16Float,
            arena: arena,
            transient: &transient,
            shared: shared
        )
        let dummyCoc = sourceMips.first ?? support
        try await performGather(
            mips: sourceMips,
            cocTexture: dummyCoc,
            supportTexture: support,
            tileBounds: tileBoundsDummy(buffers: buffers),
            weightTable: weightTable,
            uniforms: withTileBoundsDisabled(uniforms),
            output: output,
            width: width,
            height: height,
            buffers: buffers
        )
        return output
    }

    func tileBoundsDummy(buffers: OpticalBufferCache) throws -> MTLBuffer {
        try buffers.zeroed(length: MemoryLayout<TileBoundsRecord>.stride)
    }

    func withTileBoundsDisabled(_ uniforms: GatherUniforms) -> GatherUniforms {
        var copy = uniforms
        copy.selector.x = 0
        return copy
    }

    // MARK: Stages 16 & 20 — RL refinement and bokeh splat

    func refineSpeculars(
        pointsIn: MTLBuffer,
        count: Int,
        source: MTLTexture,
        iterations: Int,
        nativeSigmaPx: Float,
        patchRadius: Int,
        eps: Float,
        buffers: OpticalBufferCache
    ) async throws -> MTLBuffer {
        guard count > 0, iterations > 0 else { return pointsIn }
        let stride = MemoryLayout<SpecularPointRecord>.stride
        let pointsOut = try buffers.make(length: count * stride)
        let batchSize = 256
        let radius = min(max(patchRadius, 1), 5)
        let patchSize = 2 * radius + 1
        let pixels = patchSize * patchSize
        let perBatchBytes = batchSize * pixels * MemoryLayout<SIMD4<Float>>.stride
        let obsBuffer = try buffers.make(length: perBatchBytes)
        let estBuffer = try buffers.make(length: perBatchBytes)
        let tmpA = try buffers.make(length: perBatchBytes)
        let tmpB = try buffers.make(length: perBatchBytes)
        let tmpC = try buffers.make(length: perBatchBytes)
        let gaussian = OpticalPipeline.gaussianWeights(sigma: Double(nativeSigmaPx), radius: radius)
        let kernelBuffer = try buffers.floatBuffer(gaussian.weights)

        var start = 0
        while start < count {
            let batchCount = min(batchSize, count - start)
            let uniforms = RLDeconvUniforms.make(
                pointCount: batchCount,
                width: source.width,
                height: source.height,
                iterations: iterations,
                patchRadius: radius,
                tileSize: 64,
                skipRL: false,
                additiveToCanvas: true,
                nativeSigmaPx: nativeSigmaPx,
                eps: eps,
                energyScale: 1.0,
                maxRadiusPx: 0,
                atlasCell: 49,
                atlasCols: 13,
                atlasRows: 8,
                tileEntryCapacity: 0
            )
            let byteOffset = start * stride
            let commandBuffer = try makeCommandBuffer()
            try encode1D(commandBuffer, kernel: OpticalKernelName.rlPreparePatch, threads: batchCount, threadsPerThreadgroup: 64) { encoder in
                encoder.setTexture(source, index: 0)
                encoder.setBuffer(pointsIn, offset: byteOffset, index: 0)
                encoder.setBuffer(obsBuffer, offset: 0, index: 1)
                encoder.setBuffer(estBuffer, offset: 0, index: 2)
                bindUniform(uniforms, to: encoder, index: 3)
            }
            for _ in 0..<iterations {
                try encode1D(commandBuffer, kernel: OpticalKernelName.rlConvolve, threads: batchCount * pixels, threadsPerThreadgroup: 64) { encoder in
                    encoder.setBuffer(estBuffer, offset: 0, index: 0)
                    encoder.setBuffer(kernelBuffer, offset: 0, index: 1)
                    encoder.setBuffer(tmpA, offset: 0, index: 2)
                    bindUniform(uniforms, to: encoder, index: 3)
                }
                try encode1D(commandBuffer, kernel: OpticalKernelName.rlRatio, threads: batchCount * pixels, threadsPerThreadgroup: 64) { encoder in
                    encoder.setBuffer(obsBuffer, offset: 0, index: 0)
                    encoder.setBuffer(tmpA, offset: 0, index: 1)
                    encoder.setBuffer(tmpB, offset: 0, index: 2)
                    bindUniform(uniforms, to: encoder, index: 3)
                }
                try encode1D(commandBuffer, kernel: OpticalKernelName.rlConvolve, threads: batchCount * pixels, threadsPerThreadgroup: 64) { encoder in
                    encoder.setBuffer(tmpB, offset: 0, index: 0)
                    encoder.setBuffer(kernelBuffer, offset: 0, index: 1)
                    encoder.setBuffer(tmpC, offset: 0, index: 2)
                    bindUniform(uniforms, to: encoder, index: 3)
                }
                try encode1D(commandBuffer, kernel: OpticalKernelName.rlUpdate, threads: batchCount * pixels, threadsPerThreadgroup: 64) { encoder in
                    encoder.setBuffer(estBuffer, offset: 0, index: 0)
                    encoder.setBuffer(tmpC, offset: 0, index: 1)
                    bindUniform(uniforms, to: encoder, index: 2)
                }
            }
            try encode1D(commandBuffer, kernel: OpticalKernelName.rlWriteback, threads: batchCount, threadsPerThreadgroup: 64) { encoder in
                encoder.setBuffer(pointsIn, offset: byteOffset, index: 0)
                encoder.setBuffer(estBuffer, offset: 0, index: 1)
                encoder.setBuffer(pointsOut, offset: byteOffset, index: 2)
                bindUniform(uniforms, to: encoder, index: 3)
            }
            try await commitAndWait(commandBuffer)
            start += batchCount
        }
        return pointsOut
    }

    func estimateSplatEntries(
        records: [SpecularPointRecord],
        width: Int,
        height: Int,
        maxRadius: Float,
        tileSize: Int
    ) -> Int {
        var total = 0
        let capLimit = OpticalPipeline.maximumSplatEntries
        for record in records {
            let rad = min(abs(record.coc) * 0.5, max(maxRadius, 0))
            if rad < 1.2 {
                total += 1
                if total > capLimit {
                    return total
                }
                continue
            }
            let half = Int(ceil(Double(rad) * 1.05)) + 1
            let xa = max(Int(floor(Double(record.pos.x))) - half, 0)
            let xb = min(Int(ceil(Double(record.pos.x))) + half + 1, width)
            let ya = max(Int(floor(Double(record.pos.y))) - half, 0)
            let yb = min(Int(ceil(Double(record.pos.y))) + half + 1, height)
            if xa >= xb || ya >= yb {
                continue
            }
            let tilesX = (xb - 1) / tileSize - xa / tileSize + 1
            let tilesY = (yb - 1) / tileSize - ya / tileSize + 1
            total += max(tilesX * tilesY, 1)
            if total > capLimit {
                return total
            }
        }
        return total
    }

    func splatBokeh(
        canvas: MTLTexture,
        points: MTLBuffer,
        count: Int,
        atlas: MTLTexture,
        energyScale: Float,
        maxRadius: Float,
        width: Int,
        height: Int,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache,
        persistentOutput: Bool = false,
        lens: LensProfile? = nil
    ) async throws -> MTLTexture {
        if count <= 0 {
            return canvas
        }
        // CPU-side read of the sparse shared point buffer sizes the tile lists exactly and
        // bounds the scatter cost: only the `maximumSplatPoints` strongest highlights are splatted
        // (a dense 24 MP highlight field can otherwise queue 65,536 PSF discs across the field).
        let records = readPointRecords(points, count: count)
        var effectivePoints = points
        var effectiveRecords = records
        if records.count > Self.maximumSplatPoints {
            let ranked = records.enumerated().sorted { lhs, rhs in
                let left = lhs.element.energy.x * 0.2126 + lhs.element.energy.y * 0.7152 + lhs.element.energy.z * 0.0722
                let right = rhs.element.energy.x * 0.2126 + rhs.element.energy.y * 0.7152 + rhs.element.energy.z * 0.0722
                if left == right { return lhs.offset < rhs.offset }
                return left > right
            }
            let kept = ranked.prefix(Self.maximumSplatPoints).map(\.element)
            let pruned = try buffers.make(length: kept.count * MemoryLayout<SpecularPointRecord>.stride)
            kept.withUnsafeBytes { raw in
                if let base = raw.baseAddress {
                    pruned.contents().copyMemory(from: base, byteCount: raw.count)
                }
            }
            effectivePoints = pruned
            effectiveRecords = kept
        }
        let effectiveCount = effectiveRecords.count
        guard effectiveCount > 0 else { return canvas }

        let capLimit = Self.maximumSplatEntries
        var tileSize = 64
        var capacity = estimateSplatEntries(records: effectiveRecords, width: width, height: height, maxRadius: maxRadius, tileSize: tileSize)
        while capacity > capLimit && tileSize < 1024 {
            tileSize *= 2
            capacity = estimateSplatEntries(records: effectiveRecords, width: width, height: height, maxRadius: maxRadius, tileSize: tileSize)
        }
        if capacity <= capLimit {
            // Safety margin for any estimate drift; kept under the hard cap.
            capacity = min(capacity * 2 + effectiveCount, capLimit)
        }
        capacity = min(max(capacity, 1), capLimit)
        let tileCols = max((width + tileSize - 1) / tileSize, 1)
        let tileRows = max((height + tileSize - 1) / tileSize, 1)
        let tileCount = tileCols * tileRows
        let uniforms = RLDeconvUniforms.make(
            pointCount: effectiveCount,
            width: width,
            height: height,
            iterations: 0,
            patchRadius: 5,
            tileSize: tileSize,
            skipRL: true,
            additiveToCanvas: true,
            nativeSigmaPx: 1.4,
            eps: 1e-8,
            energyScale: energyScale,
            maxRadiusPx: maxRadius,
            atlasCell: 49,
            atlasCols: 13,
            atlasRows: 8,
            tileEntryCapacity: capacity
        )
        var splatUniforms = uniforms
        if let lens, lens.resolvedAnamorphicSqueeze > 1.0001 {
            splatUniforms.atlas.w = 1
        }
        let tileHead = try buffers.filled(length: tileCount * MemoryLayout<UInt32>.stride, byte: 0xFF)
        let entryCounter = try buffers.zeroed(length: MemoryLayout<UInt32>.stride)
        let entries = try buffers.make(length: capacity * MemoryLayout<SplatTileEntry>.stride)
        let norm = try buffers.make(length: effectiveCount * MemoryLayout<SIMD4<Float>>.stride)
        let output = try makeWorkingTexture(
            width: width,
            height: height,
            pixelFormat: .rgba16Float,
            arena: arena,
            transient: &transient,
            shared: shared,
            persistent: persistentOutput
        )
        // Stage 16/20: normalize per-point splat weights in bounded chunks of points (one
        // command buffer each), then bin points into tile lists in one cheap pass.
        let pointStride = MemoryLayout<SpecularPointRecord>.stride
        let normStride = MemoryLayout<SIMD4<Float>>.stride
        var pointStart = 0
        while pointStart < effectiveCount {
            let batchCount = min(Self.splatNormChunkPoints, effectiveCount - pointStart)
            let commandBuffer = try makeCommandBuffer()
            try encodeThreadgroups(
                commandBuffer,
                kernel: OpticalKernelName.bokehSplatNorm,
                groups: MTLSize(width: batchCount, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1)
            ) { encoder in
                encoder.setTexture(atlas, index: 0)
                encoder.setBuffer(effectivePoints, offset: pointStart * pointStride, index: 0)
                encoder.setBuffer(norm, offset: pointStart * normStride, index: 1)
                bindUniform(splatUniforms, to: encoder, index: 2)
            }
            try await commitAndWait(commandBuffer, label: "bokehSplatNorm \(pointStart)..<\(pointStart + batchCount)")
            pointStart += batchCount
        }
        let linkBuffer = try makeCommandBuffer()
        try encode1D(linkBuffer, kernel: OpticalKernelName.bokehSplatLink, threads: effectiveCount, threadsPerThreadgroup: 64) { encoder in
            encoder.setBuffer(effectivePoints, offset: 0, index: 0)
            encoder.setBuffer(tileHead, offset: 0, index: 1)
            encoder.setBuffer(entries, offset: 0, index: 2)
            encoder.setBuffer(entryCounter, offset: 0, index: 3)
            bindUniform(splatUniforms, to: encoder, index: 4)
        }
        try await commitAndWait(linkBuffer, label: "bokehSplatLink")

        // Stage 20 accumulate in bounded row-band command buffers (extra.y = rowStart,
        // extra.z = rowCount); the kernel also caps visited tile entries per pixel.
        let rowsPerBand = max(Self.splatBandPixelBudget / max(width, 1), 1)
        var rowStart = 0
        while rowStart < height {
            let rowCount = min(rowsPerBand, height - rowStart)
            var bandUniforms = splatUniforms
            bandUniforms.extra.y = Float(rowStart)
            bandUniforms.extra.z = Float(rowCount)
            let commandBuffer = try makeCommandBuffer()
            try encode2D(commandBuffer, kernel: OpticalKernelName.bokehSplatAccumulate, width: width, height: rowCount) { encoder in
                encoder.setTexture(canvas, index: 0)
                encoder.setTexture(atlas, index: 1)
                encoder.setBuffer(effectivePoints, offset: 0, index: 0)
                encoder.setBuffer(norm, offset: 0, index: 1)
                encoder.setBuffer(entries, offset: 0, index: 2)
                encoder.setBuffer(tileHead, offset: 0, index: 3)
                bindUniform(bandUniforms, to: encoder, index: 4)
                encoder.setTexture(output, index: 2)
            }
            try await commitAndWait(commandBuffer, label: "bokehSplatAccumulate rows \(rowStart)..<\(rowStart + rowCount)")
            rowStart += rowCount
        }
        return output
    }

    // MARK: Stage 17 — MAP defringe + layer premultiply

    func runMapDefringe(
        obs: MTLTexture,
        background: MTLTexture,
        layerIndex: MTLTexture,
        activeLayer: Int,
        layerCount: Int,
        bandRadius: Int,
        lambdaReg: Float,
        statsSigma: Float,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache,
        persistentOutput: Bool
    ) async throws -> MTLTexture {
        let w = obs.width
        let h = obs.height
        let flags = try makeWorkingTexture(width: w, height: h, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let packed = try makeWorkingTexture(width: w, height: h, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let definiteCount = try buffers.make(length: MemoryLayout<UInt32>.stride)

        func resetCount() {
            definiteCount.contents().assumingMemoryBound(to: UInt32.self).pointee = 0
        }
        resetCount()
        let firstUniform = MAPDefringeUniforms.make(
            width: w,
            height: h,
            activeLayer: activeLayer,
            layerCount: layerCount,
            bandRadius: bandRadius,
            useMaskAsDefinite: false,
            lambdaReg: lambdaReg,
            statsSigma: statsSigma
        )
        let morphBuffer = try makeCommandBuffer()
        try encode2D(morphBuffer, kernel: OpticalKernelName.mapDefringeMorph, width: w, height: h) { encoder in
            encoder.setTexture(obs, index: 0)
            encoder.setTexture(layerIndex, index: 1)
            bindUniform(firstUniform, to: encoder, index: 0)
            encoder.setTexture(flags, index: 2)
            encoder.setTexture(packed, index: 3)
            encoder.setBuffer(definiteCount, offset: 0, index: 1)
        }
        try await commitAndWait(morphBuffer)
        let erodedCount = definiteCount.contents().assumingMemoryBound(to: UInt32.self).pointee
        if erodedCount == 0 {
            resetCount()
            let fallbackUniform = MAPDefringeUniforms.make(
                width: w,
                height: h,
                activeLayer: activeLayer,
                layerCount: layerCount,
                bandRadius: bandRadius,
                useMaskAsDefinite: true,
                lambdaReg: lambdaReg,
                statsSigma: statsSigma
            )
            let fallbackBuffer = try makeCommandBuffer()
            try encode2D(fallbackBuffer, kernel: OpticalKernelName.mapDefringeMorph, width: w, height: h) { encoder in
                encoder.setTexture(obs, index: 0)
                encoder.setTexture(layerIndex, index: 1)
                bindUniform(fallbackUniform, to: encoder, index: 0)
                encoder.setTexture(flags, index: 2)
                encoder.setTexture(packed, index: 3)
                encoder.setBuffer(definiteCount, offset: 0, index: 1)
            }
            try await commitAndWait(fallbackBuffer)
        }

        let scratch = try makeWorkingTexture(width: w, height: h, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let blurred = try makeWorkingTexture(width: w, height: h, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
        let output = try makeWorkingTexture(
            width: w,
            height: h,
            pixelFormat: .rgba16Float,
            arena: arena,
            transient: &transient,
            shared: shared,
            persistent: persistentOutput
        )
        let pixelCount = w * h
        let groupCount = max((pixelCount + 255) / 256, 1)
        let partials = try buffers.make(length: groupCount * MemoryLayout<SIMD4<Float>>.stride)
        let meanBuffer = try buffers.make(length: MemoryLayout<SIMD4<Float>>.stride)
        let uniform = MAPDefringeUniforms.make(
            width: w,
            height: h,
            activeLayer: activeLayer,
            layerCount: layerCount,
            bandRadius: bandRadius,
            useMaskAsDefinite: false,
            lambdaReg: lambdaReg,
            statsSigma: statsSigma
        )
        let commandBuffer = try makeCommandBuffer()
        try encodeThreadgroups(
            commandBuffer,
            kernel: OpticalKernelName.mapDefringeMeanPartials,
            groups: MTLSize(width: groupCount, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1)
        ) { encoder in
            encoder.setTexture(packed, index: 0)
            bindUniform(uniform, to: encoder, index: 0)
            encoder.setBuffer(partials, offset: 0, index: 1)
        }
        try encode1D(commandBuffer, kernel: OpticalKernelName.mapDefringeMeanFinalize, threads: 1, threadsPerThreadgroup: 1) { encoder in
            encoder.setBuffer(partials, offset: 0, index: 0)
            bindUniform(UInt32(groupCount), to: encoder, index: 1)
            encoder.setBuffer(meanBuffer, offset: 0, index: 2)
        }
        try encodeSymmetricGaussian(
            commandBuffer,
            horizontalKernel: OpticalKernelName.mapDefringeGaussianH,
            verticalKernel: OpticalKernelName.mapDefringeGaussianV,
            src: packed,
            scratch: scratch,
            dst: blurred,
            sigma: Double(max(statsSigma, 1e-3)),
            buffers: buffers
        )
        try encode2D(commandBuffer, kernel: OpticalKernelName.mapDefringeSolve, width: w, height: h) { encoder in
            encoder.setTexture(obs, index: 0)
            encoder.setTexture(background, index: 1)
            encoder.setTexture(flags, index: 2)
            encoder.setTexture(blurred, index: 3)
            encoder.setBuffer(meanBuffer, offset: 0, index: 0)
            bindUniform(uniform, to: encoder, index: 1)
            encoder.setTexture(output, index: 4)
        }
        try await commitAndWait(commandBuffer)
        return output
    }

    func runPremultiplyLayer(
        filled: MTLTexture,
        cleanAlpha: MTLTexture,
        width: Int,
        height: Int,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache,
        persistentOutput: Bool
    ) async throws -> MTLTexture {
        _ = buffers
        let output = try makeWorkingTexture(
            width: width,
            height: height,
            pixelFormat: .rgba16Float,
            arena: arena,
            transient: &transient,
            shared: shared,
            persistent: persistentOutput
        )
        let uniform = MAPDefringeUniforms.make(width: width, height: height, activeLayer: 0, layerCount: 1)
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: OpticalKernelName.mapDefringePremul, width: width, height: height) { encoder in
            encoder.setTexture(filled, index: 0)
            encoder.setTexture(cleanAlpha, index: 1)
            bindUniform(uniform, to: encoder, index: 0)
            encoder.setTexture(output, index: 2)
        }
        try await commitAndWait(commandBuffer)
        return output
    }

    // MARK: Stages 21-23 — lens finishing

    func runFinishing(
        composite: MTLTexture,
        lens: LensProfile,
        aperture: Double?,
        width: Int,
        height: Int,
        applyGlare: Bool,
        applyDistortion: Bool,
        arena: OpticalTextureArena?,
        transient: inout [MTLTexture],
        shared: Bool,
        buffers: OpticalBufferCache,
        progress: (@Sendable (OpticalStageProgress) -> Void)?,
        finalDestination: MTLTexture?,
        mist: VolumetricMistUniforms? = nil,
        mistDepthTexture: MTLTexture? = nil
    ) async throws -> MTLTexture {
        let glareStrength = Float(lens.finishing.veilingGlareStrength)
        let doesGlare = applyGlare && glareStrength > 0
        let doesDistortion = applyDistortion
        let streakStrength = lens.resolvedAnamorphicStreakStrength
        let doesStreak = applyGlare && streakStrength > 0.001
        let lastStage = doesDistortion ? 23 : (doesGlare ? 22 : 21)
        let doesMist = mist != nil && mistDepthTexture != nil
        func releaseConsumed(_ texture: MTLTexture) {
            guard let arena, !shared else { return }
            arena.makeAliasable([texture])
            transient.removeAll { $0 === texture }
        }

        // --- Stage 21: cos^4 + aperture-coupled mechanical vignetting + tint ----
        emit(progress, 21, "Applying Mechanical Vignetting & Glass Tint")
        let stage21Output: MTLTexture
        if lastStage == 21, !doesStreak, !doesMist, let finalDestination {
            stage21Output = finalDestination
        } else {
            stage21Output = try makeWorkingTexture(
                width: width,
                height: height,
                pixelFormat: .rgba16Float,
                arena: arena,
                transient: &transient,
                shared: shared,
                persistent: lastStage == 21 && !doesStreak
            )
        }
        let vignetteUniforms = LensFinishingUniforms.make(
            lens: lens,
            aperture: aperture,
            width: width,
            height: height,
            stage: 21
        )
        let vignetteBuffer = try makeCommandBuffer()
        try encode2D(vignetteBuffer, kernel: OpticalKernelName.lensVignetteTint, width: width, height: height) { encoder in
            encoder.setTexture(composite, index: 0)
            bindUniform(vignetteUniforms, to: encoder, index: 0)
            encoder.setTexture(stage21Output, index: 1)
        }
        try await commitAndWait(vignetteBuffer)
        var finished = stage21Output

        // --- Stage 22: angular veiling glare ------------------------------------
        emit(progress, 22, "Rendering Angular Veiling Glare")
        if doesGlare {
            let ds = max(Int((Double(width) / 96.0).rounded()), 1)
            let smallW = ds > 1 ? max(width / ds, 4) : width
            let smallH = ds > 1 ? max(height / ds, 4) : height
            let angular = max(0.035 * Double(width), 0.8)
            let sigma = max(angular / Double(max(ds, 1)) / 2.2, 0.6)
            let streak = Float(lens.finishing.veilingGlareStreak)

            let small = try makeWorkingTexture(width: smallW, height: smallH, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
            let isoScratch = try makeWorkingTexture(width: smallW, height: smallH, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
            let iso = try makeWorkingTexture(width: smallW, height: smallH, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
            let stage22Uniforms = LensFinishingUniforms.make(
                lens: lens,
                aperture: aperture,
                width: width,
                height: height,
                stage: 22,
                smallWidth: smallW,
                smallHeight: smallH,
                glareSigmaSmall: Float(sigma),
                downsampleFactor: Float(ds)
            )
            let stage22Output: MTLTexture
            if lastStage == 22, !doesStreak, !doesMist, let finalDestination {
                stage22Output = finalDestination
            } else {
                stage22Output = try makeWorkingTexture(
                    width: width,
                    height: height,
                    pixelFormat: .rgba16Float,
                    arena: arena,
                    transient: &transient,
                    shared: shared,
                    persistent: lastStage == 22 && !doesStreak && finalDestination == nil && !shared
                )
            }
            let commandBuffer = try makeCommandBuffer()
            try encode2D(commandBuffer, kernel: OpticalKernelName.glareDownsample, width: smallW, height: smallH) { encoder in
                encoder.setTexture(finished, index: 0)
                bindUniform(stage22Uniforms, to: encoder, index: 0)
                encoder.setTexture(small, index: 1)
            }
            try encodeSymmetricGaussian(
                commandBuffer,
                horizontalKernel: OpticalKernelName.glareBlurH,
                verticalKernel: OpticalKernelName.glareBlurV,
                src: small,
                scratch: isoScratch,
                dst: iso,
                sigma: sigma,
                buffers: buffers
            )
            var streakX = iso
            var streakY = iso
            if streak > 0 {
                let streakXTexture = try makeWorkingTexture(width: smallW, height: smallH, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
                let streakXTemp = try makeWorkingTexture(width: smallW, height: smallH, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
                let streakYTexture = try makeWorkingTexture(width: smallW, height: smallH, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
                let streakYTemp = try makeWorkingTexture(width: smallW, height: smallH, pixelFormat: .rgba16Float, arena: arena, transient: &transient, shared: shared)
                let sigmaUnit = OpticalPipeline.gaussianWeights(sigma: 1.0)
                let sigmaLong = OpticalPipeline.gaussianWeights(sigma: max(sigma * 3.0, 1.0))
                // gx = gaussian(small, sigma=(1.0, sy)) → horizontal sigma 1, vertical sy
                try encodeSeparableGaussian(
                    commandBuffer,
                    horizontalKernel: OpticalKernelName.glareBlurH,
                    verticalKernel: OpticalKernelName.glareBlurV,
                    src: small,
                    scratch: streakXTemp,
                    dst: streakXTexture,
                    horizontal: sigmaUnit,
                    vertical: sigmaLong,
                    buffers: buffers
                )
                // gy = gaussian(small, sigma=(sy, 1.0)) → horizontal sy, vertical 1
                try encodeSeparableGaussian(
                    commandBuffer,
                    horizontalKernel: OpticalKernelName.glareBlurH,
                    verticalKernel: OpticalKernelName.glareBlurV,
                    src: small,
                    scratch: streakYTemp,
                    dst: streakYTexture,
                    horizontal: sigmaLong,
                    vertical: sigmaUnit,
                    buffers: buffers
                )
                streakX = streakXTexture
                streakY = streakYTexture
            }
            try encode2D(commandBuffer, kernel: OpticalKernelName.glareComposite, width: width, height: height) { encoder in
                encoder.setTexture(finished, index: 0)
                encoder.setTexture(iso, index: 1)
                encoder.setTexture(streakX, index: 2)
                encoder.setTexture(streakY, index: 3)
                bindUniform(stage22Uniforms, to: encoder, index: 0)
                encoder.setTexture(stage22Output, index: 4)
            }
            try await commitAndWait(commandBuffer)
            let consumed = finished
            finished = stage22Output
            if consumed !== finalDestination {
                releaseConsumed(consumed)
            }
        }

        // --- Stage 23: Brown-Conrady LUT warp (Catmull-Rom bicubic) ---------------
        emit(progress, 23, "Warping Distortion LUT (Catmull-Rom Bicubic)")
        if doesDistortion {
            let k1 = Float(lens.finishing.distortionK1)
            let k2 = Float(lens.finishing.distortionK2)
            let lut = try await lutGenerator.lut(width: width, height: height, k1: k1, k2: k2)
            let stage23Output: MTLTexture
            if let finalDestination, !doesStreak, !doesMist {
                stage23Output = finalDestination
            } else {
                stage23Output = try makeWorkingTexture(
                    width: width,
                    height: height,
                    pixelFormat: .rgba16Float,
                    arena: arena,
                    transient: &transient,
                    shared: shared
                )
            }
            let warpUniforms = LensFinishingUniforms.make(
                lens: lens,
                aperture: aperture,
                width: width,
                height: height,
                stage: 23,
                cropScale: lut.cropScale
            )
            let warpBuffer = try makeCommandBuffer()
            try encode2D(warpBuffer, kernel: OpticalKernelName.distortionWarp, width: width, height: height) { encoder in
                encoder.setTexture(finished, index: 0)
                encoder.setTexture(lut.texture, index: 1)
                bindUniform(warpUniforms, to: encoder, index: 0)
                encoder.setTexture(stage23Output, index: 2)
            }
            try await commitAndWait(warpBuffer)
            let consumed = finished
            finished = stage23Output
            if consumed !== finalDestination {
                releaseConsumed(consumed)
            }
        }

        // --- Stage 11B: HDR-gated anamorphic horizontal streak (compact grid only) ---
        if doesStreak {
            let longEdge = max(width, height)
            let compactScale = longEdge > 512 ? 512.0 / Double(longEdge) : 1.0
            let compactW = max(Int((Double(width) * compactScale).rounded()), 1)
            let compactH = max(Int((Double(height) * compactScale).rounded()), 1)
            let lambda = max(Double(compactW) * 0.05, 6.0)
            let radius = min(max(compactW - 1, 1), max(Int((4.0 * lambda).rounded(.up)), 8))
            let weights = (0...(2 * radius)).map { Float(exp(-abs(Double($0 - radius)) / lambda)) }
            let weightBuffer = try buffers.floatBuffer(weights)
            let blurUniform = BlurUniforms.make(width: compactW, height: compactH, radius: radius)
            let streakUniform = AnamorphicStreakUniforms.make(
                fullWidth: width,
                fullHeight: height,
                compactWidth: compactW,
                compactHeight: compactH,
                threshold: 1.5,
                strength: streakStrength,
                decayLambda: Float(lambda),
                tint: lens.resolvedAnamorphicStreakTint
            )
            let extracted = try makeWorkingTexture(
                width: compactW,
                height: compactH,
                pixelFormat: .rgba16Float,
                arena: arena,
                transient: &transient,
                shared: shared
            )
            let blurred = try makeWorkingTexture(
                width: compactW,
                height: compactH,
                pixelFormat: .rgba16Float,
                arena: arena,
                transient: &transient,
                shared: shared
            )
            let streakOutput: MTLTexture
            if let finalDestination, !doesMist {
                streakOutput = finalDestination
            } else {
                streakOutput = try makeWorkingTexture(
                    width: width,
                    height: height,
                    pixelFormat: .rgba16Float,
                    arena: arena,
                    transient: &transient,
                    shared: shared,
                    persistent: true
                )
            }
            let streakBuffer = try makeCommandBuffer()
            try encode2D(streakBuffer, kernel: OpticalKernelName.anamorphicStreakExtract, width: compactW, height: compactH) { encoder in
                encoder.setTexture(finished, index: 0)
                bindUniform(streakUniform, to: encoder, index: 0)
                encoder.setTexture(extracted, index: 1)
            }
            try encode2D(streakBuffer, kernel: OpticalKernelName.glareBlurH, width: compactW, height: compactH) { encoder in
                encoder.setTexture(extracted, index: 0)
                encoder.setBuffer(weightBuffer, offset: 0, index: 0)
                bindUniform(blurUniform, to: encoder, index: 1)
                encoder.setTexture(blurred, index: 2)
            }
            try encode2D(streakBuffer, kernel: OpticalKernelName.anamorphicStreakComposite, width: width, height: height) { encoder in
                encoder.setTexture(finished, index: 0)
                encoder.setTexture(blurred, index: 1)
                bindUniform(streakUniform, to: encoder, index: 0)
                encoder.setTexture(streakOutput, index: 2)
            }
            try await commitAndWait(streakBuffer, label: "anamorphicStreak")
            let consumed = finished
            finished = streakOutput
            if consumed !== finalDestination {
                releaseConsumed(consumed)
            }
            releaseConsumed(extracted)
            releaseConsumed(blurred)
        }

        // --- Stage 13A: volumetric mist (scene-linear, fused into finalDestination) ---
        if let mist, let mistDepthTexture {
            let mistOutput: MTLTexture
            if let finalDestination {
                mistOutput = finalDestination
            } else {
                mistOutput = try makeWorkingTexture(
                    width: width,
                    height: height,
                    pixelFormat: .rgba16Float,
                    arena: arena,
                    transient: &transient,
                    shared: shared,
                    persistent: true
                )
            }
            let mistBuffer = try makeCommandBuffer()
            try encode2D(mistBuffer, kernel: "volumetricMistKernel", width: width, height: height) { encoder in
                encoder.setTexture(finished, index: 0)
                encoder.setTexture(mistDepthTexture, index: 1)
                bindUniform(mist, to: encoder, index: 0)
                encoder.setTexture(mistOutput, index: 2)
            }
            try await commitAndWait(mistBuffer, label: "volumetricMist")
            let consumed = finished
            finished = mistOutput
            if consumed !== finalDestination {
                releaseConsumed(consumed)
            }
        }
        return finished
    }
}

// MARK: - Texture readback & debug stage entry points

extension OpticalPipeline {
    nonisolated static func readSharedRGBA(_ texture: MTLTexture) -> [Float]? {
        let w = texture.width
        let h = texture.height
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: w, height: h, depth: 1))
        if texture.pixelFormat == .rgba16Float {
            var bits = [UInt16](repeating: 0, count: w * h * 4)
            let ok: Bool = bits.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return false }
                texture.getBytes(base, bytesPerRow: w * 4 * MemoryLayout<UInt16>.stride, from: region, mipmapLevel: 0)
                return true
            }
            guard ok else { return nil }
            var out = [Float](repeating: 0, count: bits.count)
            for index in bits.indices {
                out[index] = Float(Float16(bitPattern: bits[index]))
            }
            return out
        }
        if texture.pixelFormat == .rgba32Float {
            var values = [Float](repeating: 0, count: w * h * 4)
            let ok: Bool = values.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return false }
                texture.getBytes(base, bytesPerRow: w * 4 * MemoryLayout<Float>.stride, from: region, mipmapLevel: 0)
                return true
            }
            return ok ? values : nil
        }
        return nil
    }

    nonisolated static func readSharedUInt32(_ texture: MTLTexture) -> [UInt32]? {
        guard texture.pixelFormat == .r32Uint else { return nil }
        let w = texture.width
        let h = texture.height
        var values = [UInt32](repeating: 0, count: w * h)
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: w, height: h, depth: 1))
        let ok: Bool = values.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.getBytes(base, bytesPerRow: w * MemoryLayout<UInt32>.stride, from: region, mipmapLevel: 0)
            return true
        }
        return ok ? values : nil
    }

    private func copyTextureToBuffer(_ texture: MTLTexture, bytesPerPixel: Int) async throws -> (buffer: MTLBuffer, alignedRowBytes: Int) {
        let w = texture.width
        let h = texture.height
        let rowBytes = w * bytesPerPixel
        let aligned = ((rowBytes + 255) / 256) * 256
        guard let buffer = device.makeBuffer(length: max(aligned * h, 16), options: .storageModeShared) else {
            throw OpticalPipelineError.bufferAllocationFailed
        }
        let commandBuffer = try makeCommandBuffer()
        guard let blit = commandBuffer.makeBlitCommandEncoder() else {
            throw OpticalPipelineError.encoderUnavailable
        }
        blit.copy(
            from: texture,
            sourceSlice: 0,
            sourceLevel: 0,
            sourceOrigin: MTLOrigin(x: 0, y: 0, z: 0),
            sourceSize: MTLSize(width: w, height: h, depth: 1),
            to: buffer,
            destinationOffset: 0,
            destinationBytesPerRow: aligned,
            destinationBytesPerImage: aligned * h
        )
        blit.endEncoding()
        try await commitAndWait(commandBuffer)
        return (buffer, aligned)
    }

    /// Reads the display or linear texture from an `OpticalRenderResult` without
    /// crossing isolation with a bare `MTLTexture`.
    func readResultTextureRGBA(_ result: OpticalRenderResult, display: Bool) async throws -> [Float] {
        let texture: MTLTexture?
        if display {
            texture = result.displayTexture
        } else {
            texture = result.linearTexture
        }
        guard let texture else {
            throw OpticalPipelineError.invalidInput("Optical render result has no display texture.")
        }
        return try await readTextureRGBA(texture)
    }

    /// Reads a private or shared `rgba16Float` / `rgba32Float` texture into RGBA floats.
    func readTextureRGBA(_ texture: MTLTexture) async throws -> [Float] {
        let w = texture.width
        let h = texture.height
        let isHalf = texture.pixelFormat == .rgba16Float
        guard isHalf || texture.pixelFormat == .rgba32Float else {
            throw OpticalPipelineError.invalidInput("Unsupported RGBA readback pixel format.")
        }
        let bytesPerPixel = isHalf ? 8 : 16
        let copied = try await copyTextureToBuffer(texture, bytesPerPixel: bytesPerPixel)
        let raw = copied.buffer.contents()
        var output = [Float](repeating: 0, count: w * h * 4)
        if isHalf {
            let rowStride = copied.alignedRowBytes / MemoryLayout<UInt16>.stride
            let pointer = raw.assumingMemoryBound(to: UInt16.self)
            for y in 0..<h {
                let row = y * rowStride
                for x in 0..<w {
                    let source = row + x * 4
                    let target = (y * w + x) * 4
                    output[target] = Float(Float16(bitPattern: pointer[source]))
                    output[target + 1] = Float(Float16(bitPattern: pointer[source + 1]))
                    output[target + 2] = Float(Float16(bitPattern: pointer[source + 2]))
                    output[target + 3] = Float(Float16(bitPattern: pointer[source + 3]))
                }
            }
        } else {
            let rowStride = copied.alignedRowBytes / MemoryLayout<Float>.stride
            let pointer = raw.assumingMemoryBound(to: Float.self)
            for y in 0..<h {
                let row = y * rowStride
                for x in 0..<w {
                    let source = row + x * 4
                    let target = (y * w + x) * 4
                    output[target] = pointer[source]
                    output[target + 1] = pointer[source + 1]
                    output[target + 2] = pointer[source + 2]
                    output[target + 3] = pointer[source + 3]
                }
            }
        }
        return output
    }
}

// MARK: - Debug / stage-level entry points (real Metal kernels, shared textures)

extension OpticalPipeline {
    /// Runs Stages 10–11 on an RGB array with a signed CoC map.
    func debugInpaint(
        rgb: [Float],
        cocPx: [Float],
        width: Int,
        height: Int,
        structure: Bool
    ) async throws -> (filled: [Float], orientation: [Float]) {
        let rgbTexture = try makeSharedRGBATexture(rgb: rgb, width: width, height: height)
        let cocTexture = try makeSharedScalarTexture(values: cocPx, width: width, height: height, pixelFormat: .r32Float)
        let buffers = OpticalBufferCache(device: device)
        defer { buffers.clear() }
        var transient: [MTLTexture] = []
        let holeMask = try await runHoleMask(
            coc: cocTexture,
            width: width,
            height: height,
            dilationRadius: 2,
            cocThreshold: -0.5,
            arena: nil,
            transient: &transient,
            shared: true,
            buffers: buffers
        )
        if structure {
            let result = try await runInpaintStructure(
                rgbSource: rgbTexture,
                holeMask: holeMask,
                arena: nil,
                transient: &transient,
                shared: true,
                buffers: buffers,
                persistentOutput: false,
                returnOrientation: true
            )
            let filled = Self.readSharedRGBA(result.filled) ?? []
            let orientation = result.orientation.flatMap { Self.readSharedRGBA($0) } ?? []
            return (Self.rgbFromRGBA(filled), orientation)
        }
        let coverage = try await runCoverageFromHoleMask(
            holeMask: holeMask,
            width: width,
            height: height,
            arena: nil,
            transient: &transient,
            shared: true,
            buffers: buffers
        )
        let filled = try await runPullPush(
            colorSource: rgbTexture,
            coverage: coverage,
            arena: nil,
            transient: &transient,
            shared: true,
            steering: false,
            orientation: nil,
            stepPx: 0.8,
            buffers: buffers
        )
        let filledRGBA = Self.readSharedRGBA(filled) ?? []
        return (Self.rgbFromRGBA(filledRGBA), [])
    }

    /// Runs Stage 14 foreground layer partitioning on a signed CoC array.
    func debugPartitionLayers(
        cocPx: [Float],
        width: Int,
        height: Int,
        maxLayers: Int = 4,
        bgThreshold: Float = 0.5,
        jumpThreshold: Float = 1.5
    ) async throws -> (layerIndex: [Int32], centersSigned: [Float]) {
        let cocTexture = try makeSharedScalarTexture(values: cocPx, width: width, height: height, pixelFormat: .r32Float)
        let buffers = OpticalBufferCache(device: device)
        defer { buffers.clear() }
        var transient: [MTLTexture] = []
        let maxAbs = cocPx.reduce(Float(1.0)) { max($0, abs($1)) }
        let result = try await partitionForegroundLayers(
            coc: cocTexture,
            width: width,
            height: height,
            maxCoCPx: maxAbs,
            maxLayers: maxLayers,
            bgThreshold: bgThreshold,
            jumpThreshold: jumpThreshold,
            minLayerFraction: 0.004,
            arena: nil,
            transient: &transient,
            shared: true,
            buffers: buffers,
            persistentOutput: false
        )
        let rawIndex = Self.readSharedUInt32(result.layerIndexTexture) ?? []
        let layerIndex: [Int32] = rawIndex.map { $0 == 255 ? -1 : Int32($0) }
        return (layerIndex, result.centersCoc)
    }

    /// Runs the real Stage 12 / 18 specular detector with the production exposure-adapted
    /// thresholds for unit tests (counts only; no splat / gather). `foreground == true` uses the
    /// foreground sign gate + CoC discontinuity gate. `cocPx` lets tests inject depth edges.
    func debugSpecularCount(
        rgb: [Float],
        width: Int,
        height: Int,
        guideScale: Float,
        cocPx: [Float]? = nil,
        foreground: Bool = false
    ) async throws -> Int {
        let rgbTexture = try makeSharedRGBATexture(rgb: rgb, width: width, height: height)
        let defaultCoC: Float = foreground ? -3.0 : 40.0
        let cocValues = cocPx ?? [Float](repeating: defaultCoC, count: width * height)
        let cocTexture = try makeSharedScalarTexture(
            values: cocValues,
            width: width,
            height: height,
            pixelFormat: .r32Float
        )
        let buffers = OpticalBufferCache(device: device)
        defer { buffers.clear() }
        var transient: [MTLTexture] = []
        let blurs = try await computeSpecularBlurs(
            rgbSource: rgbTexture,
            arena: nil,
            transient: &transient,
            shared: true,
            buffers: buffers,
            persistentOutputs: false
        )
        let params = SpecularExtractUniforms.make(
            width: width,
            height: height,
            sign: foreground ? 1 : 0,
            maxPoints: 65_536,
            layerMaskEnable: false,
            absThreshold: Self.specularAbsThreshold(guideScale: guideScale),
            relThreshold: Self.specularRelativeThreshold
        )
        let detection = try await detectSpeculars(
            rgbSource: rgbTexture,
            coc: cocTexture,
            luma: blurs.luma,
            localMean: blurs.localMean,
            logBlur: blurs.logBlur,
            layerIndex: nil,
            layerIndexValue: nil,
            params: params,
            buffers: buffers
        )
        return detection.count
    }

    /// Runs Stages 12, 13, 15 & 16 (background speculars, mips, gather, RL, splat).
    func debugBackgroundBokeh(
        rgb: [Float],
        cocPx: [Float],
        width: Int,
        height: Int,
        lens: LensProfile,
        aperture: Double? = nil,
        samples: Int = 448,
        rlIterations: Int = 4,
        nativeSigmaPx: Float = 1.4
    ) async throws -> (
        output: [Float],
        specularCount: Int,
        inputPeakLuma: Float,
        refinedPeakLuma: Float,
        energyBefore: [Float],
        energyAfter: [Float]
    ) {
        let rgbTexture = try makeSharedRGBATexture(rgb: rgb, width: width, height: height)
        let cocTexture = try makeSharedScalarTexture(values: cocPx, width: width, height: height, pixelFormat: .r32Float)
        let atlasPair = try await psfBaker.bakeDualSignAtlases(for: lens, aperture: aperture)
        let buffers = OpticalBufferCache(device: device)
        defer { buffers.clear() }
        var transient: [MTLTexture] = []

        let blurs = try await computeSpecularBlurs(
            rgbSource: rgbTexture,
            arena: nil,
            transient: &transient,
            shared: true,
            buffers: buffers,
            persistentOutputs: false
        )
        let params = SpecularExtractUniforms.make(width: width, height: height, sign: 0, maxPoints: 65_536)
        let detection = try await detectSpeculars(
            rgbSource: rgbTexture,
            coc: cocTexture,
            luma: blurs.luma,
            localMean: blurs.localMean,
            logBlur: blurs.logBlur,
            layerIndex: nil,
            layerIndexValue: nil,
            params: params,
            buffers: buffers
        )
        let count = detection.count
        var inputPeak: Float = 0
        var energyBefore = [Float]()
        if count > 0 {
            let records = readPointRecords(detection.points, count: count)
            for record in records {
                inputPeak = max(inputPeak, record.rgb.w)
                energyBefore.append(record.energy.x)
                energyBefore.append(record.energy.y)
                energyBefore.append(record.energy.z)
            }
        }
        var pointsForSplat = detection.points
        var refinedPeak: Float = inputPeak
        var energyAfter = energyBefore
        if count > 0 && rlIterations > 0 {
            let refined = try await refineSpeculars(
                pointsIn: detection.points,
                count: count,
                source: rgbTexture,
                iterations: rlIterations,
                nativeSigmaPx: nativeSigmaPx,
                patchRadius: 5,
                eps: 1e-8,
                buffers: buffers
            )
            pointsForSplat = refined
            let records = readPointRecords(refined, count: count)
            refinedPeak = 0
            energyAfter = []
            for record in records {
                refinedPeak = max(refinedPeak, record.energy.w)
                energyAfter.append(record.energy.x)
                energyAfter.append(record.energy.y)
                energyAfter.append(record.energy.z)
            }
        }

        let bgDiffuse: MTLTexture
        if count > 0 {
            bgDiffuse = try await removeSpeculars(
                source: rgbTexture,
                points: detection.points,
                count: count,
                luma: blurs.luma,
                width: width,
                height: height,
                removeRadius: 3,
                removeThresholdRatio: 0.35,
                fillSigma: 5.0,
                cocGate: params.options.x,
                arena: nil,
                transient: &transient,
                shared: true,
                buffers: buffers,
                persistentOutput: false
            )
        } else {
            bgDiffuse = rgbTexture
        }
        // Hardware bilinear sampling requires a filterable pixel format; the debug entry point
        // may hand us an `rgba32Float` shared source (raw test arrays), so convert it to
        // `rgba16Float` once before building the mip chain.
        let mipSource: MTLTexture
        if bgDiffuse.pixelFormat == .rgba16Float {
            mipSource = bgDiffuse
        } else {
            let converted = try makeWorkingTexture(
                width: width,
                height: height,
                pixelFormat: .rgba16Float,
                arena: nil,
                transient: &transient,
                shared: true
            )
            let copyBuffer = try makeCommandBuffer()
            try encode2D(copyBuffer, kernel: OpticalKernelName.opticalCopy, width: width, height: height) { encoder in
                encoder.setTexture(bgDiffuse, index: 0)
                encoder.setTexture(converted, index: 1)
            }
            try await commitAndWait(copyBuffer, label: "debugBokehCopy")
            mipSource = converted
        }
        let mips = try await buildMipChain(
            source: mipSource,
            maxLevels: 6,
            arena: nil,
            transient: &transient,
            shared: true,
            persistentLevels: false,
            buffers: buffers
        )
        var gatherUniforms = GatherUniforms.make(
            width: width,
            height: height,
            tileSize: 16,
            samples: samples,
            qualityTier: 2,
            radialRotationEnable: true,
            mipLevelCount: mips.count,
            jitterEnable: true,
            maxCoCPx: Float(max(width, height)) * 0.25,
            minCoCPx: 0.5,
            occlusionRejectStrength: 0.0,
            layerMode: 0,
            atlasSign: 1,
            outsideValue: 0,
            bgThreshold: 0.5
        )
        gatherUniforms.selector.x = 0
        gatherUniforms.outside.z = lens.resolvedAnamorphicSqueeze
        if lens.resolvedAnamorphicSqueeze > 1.0001 {
            gatherUniforms.options.y = 0
        }
        let weightTable = try await makeWeightTable(atlas: atlasPair.rearAtlas, uniforms: gatherUniforms, buffers: buffers)
        let gatherOutput = try makeWorkingTexture(
            width: width,
            height: height,
            pixelFormat: .rgba16Float,
            arena: nil,
            transient: &transient,
            shared: true
        )
        let dummyBounds = try buffers.zeroed(length: MemoryLayout<TileBoundsRecord>.stride)
        try await performGather(
            mips: mips,
            cocTexture: cocTexture,
            supportTexture: cocTexture,
            tileBounds: dummyBounds,
            weightTable: weightTable,
            uniforms: gatherUniforms,
            output: gatherOutput,
            width: width,
            height: height,
            buffers: buffers
        )

        let maxRadius = 0.18 * Float(max(width, height))
        let splatted: MTLTexture
        if count > 0 {
            splatted = try await splatBokeh(
                canvas: gatherOutput,
                points: pointsForSplat,
                count: count,
                atlas: atlasPair.rearAtlas,
                energyScale: 1.0,
                maxRadius: maxRadius,
                width: width,
                height: height,
                arena: nil,
                transient: &transient,
                shared: true,
                buffers: buffers,
                lens: lens
            )
        } else {
            splatted = gatherOutput
        }
        let outputRGBA = Self.readSharedRGBA(splatted) ?? []
        return (
            output: Self.rgbFromRGBA(outputRGBA),
            specularCount: count,
            inputPeakLuma: inputPeak,
            refinedPeakLuma: refinedPeak,
            energyBefore: energyBefore,
            energyAfter: energyAfter
        )
    }

    /// Runs Stage 12 detection + Stage 16 RL on an impulse image with a uniform bg CoC.
    func debugRLPeak(
        rgb: [Float],
        width: Int,
        height: Int,
        cocValue: Float = 5.0,
        sigma: Float = 1.4,
        iterations: Int = 4
    ) async throws -> (count: Int, inputPeakLuma: Float, sharpenedPeakLuma: Float, energyBefore: [Float], energyAfter: [Float]) {
        let result = try await debugBackgroundBokeh(
            rgb: rgb,
            cocPx: [Float](repeating: cocValue, count: width * height),
            width: width,
            height: height,
            lens: try Self.testLens(),
            aperture: nil,
            samples: 64,
            rlIterations: iterations,
            nativeSigmaPx: sigma
        )
        return (result.specularCount, result.inputPeakLuma, result.refinedPeakLuma, result.energyBefore, result.energyAfter)
    }

    /// Loads the first bundled lens profile (test helper).
    static func testLens(id: String? = nil) throws -> LensProfile {
        let profiles = LensProfileLoader.loadAll(from: .main)
        if let id, let match = profiles.first(where: { $0.id == id }) {
            return match
        }
        guard let first = profiles.first else {
            throw OpticalPipelineError.invalidInput("No bundled lens profiles are available.")
        }
        return first
    }

    /// Runs Stage 17 MAP defringe on synthetic arrays.
    func debugMapDefringe(
        rgb: [Float],
        background: [Float],
        mask: [Float],
        width: Int,
        height: Int,
        bandRadius: Int = 3,
        lambdaReg: Float = 0.05
    ) async throws -> (foreground: [Float], alpha: [Float]) {
        let obsTexture = try makeSharedRGBATexture(rgb: rgb, width: width, height: height)
        let bgTexture = try makeSharedRGBATexture(rgb: background, width: width, height: height)
        var layerValues = [UInt32](repeating: 255, count: width * height)
        for index in 0..<(width * height) where mask[index] > 0.5 {
            layerValues[index] = 0
        }
        let layerTexture = try makeSharedUInt32Texture(values: layerValues, width: width, height: height)
        let buffers = OpticalBufferCache(device: device)
        defer { buffers.clear() }
        var transient: [MTLTexture] = []
        let output = try await runMapDefringe(
            obs: obsTexture,
            background: bgTexture,
            layerIndex: layerTexture,
            activeLayer: 0,
            layerCount: 1,
            bandRadius: bandRadius,
            lambdaReg: lambdaReg,
            statsSigma: 2.0,
            arena: nil,
            transient: &transient,
            shared: true,
            buffers: buffers,
            persistentOutput: false
        )
        let rgba = Self.readSharedRGBA(output) ?? []
        var foreground = [Float](repeating: 0, count: width * height * 3)
        var alpha = [Float](repeating: 0, count: width * height)
        for index in 0..<(width * height) {
            foreground[index * 3] = rgba[index * 4]
            foreground[index * 3 + 1] = rgba[index * 4 + 1]
            foreground[index * 3 + 2] = rgba[index * 4 + 2]
            alpha[index] = rgba[index * 4 + 3]
        }
        return (foreground, alpha)
    }

    /// Runs Stages 21–23 finishing on a linear RGB array.
    func debugFinishing(
        rgb: [Float],
        width: Int,
        height: Int,
        lens: LensProfile,
        aperture: Double? = nil,
        applyGlare: Bool,
        applyDistortion: Bool
    ) async throws -> [Float] {
        let input = try makeSharedRGBATexture(rgb: rgb, width: width, height: height)
        let buffers = OpticalBufferCache(device: device)
        defer { buffers.clear() }
        var transient: [MTLTexture] = []
        let output = try await runFinishing(
            composite: input,
            lens: lens,
            aperture: aperture,
            width: width,
            height: height,
            applyGlare: applyGlare,
            applyDistortion: applyDistortion,
            arena: nil,
            transient: &transient,
            shared: true,
            buffers: buffers,
            progress: nil,
            finalDestination: nil
        )
        let rgba = Self.readSharedRGBA(output) ?? []
        return Self.rgbFromRGBA(rgba)
    }

    /// Runs Stage 19/20 foreground see-through gather + over composite on arrays.
    func debugForegroundComposite(
        foregroundRGB: [Float],
        alpha: [Float],
        backgroundRGB: [Float],
        width: Int,
        height: Int,
        lens: LensProfile,
        aperture: Double? = nil,
        samples: Int = 384,
        layerCocMagnitude: Float = 30.0
    ) async throws -> (composited: [Float], gatheredAlpha: [Float]) {
        let atlasPair = try await psfBaker.bakeDualSignAtlases(for: lens, aperture: aperture)
        let buffers = OpticalBufferCache(device: device)
        defer { buffers.clear() }
        var transient: [MTLTexture] = []
        let background = try makeSharedRGBATexture(rgb: backgroundRGB, width: width, height: height)

        // rgba16f source combining filled foreground RGB and its soft alpha.
        let cleanDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        cleanDescriptor.usage = [.shaderRead, .shaderWrite]
        cleanDescriptor.storageMode = .shared
        guard let cleanAlpha = device.makeTexture(descriptor: cleanDescriptor) else {
            throw OpticalPipelineError.textureAllocationFailed
        }
        var rgba16 = [UInt16](repeating: 0, count: width * height * 4)
        for index in 0..<(width * height) {
            rgba16[index * 4] = Float16(foregroundRGB[index * 3]).bitPattern
            rgba16[index * 4 + 1] = Float16(foregroundRGB[index * 3 + 1]).bitPattern
            rgba16[index * 4 + 2] = Float16(foregroundRGB[index * 3 + 2]).bitPattern
            rgba16[index * 4 + 3] = Float16(alpha[index]).bitPattern
        }
        let region = MTLRegion(origin: MTLOrigin(x: 0, y: 0, z: 0), size: MTLSize(width: width, height: height, depth: 1))
        rgba16.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                cleanAlpha.replace(region: region, mipmapLevel: 0, withBytes: base, bytesPerRow: width * 4 * MemoryLayout<UInt16>.stride)
            }
        }
        let premul = try await runPremultiplyLayer(
            filled: cleanAlpha,
            cleanAlpha: cleanAlpha,
            width: width,
            height: height,
            arena: nil,
            transient: &transient,
            shared: true,
            buffers: buffers,
            persistentOutput: false
        )
        let mips = try await buildMipChain(
            source: premul,
            maxLevels: 6,
            arena: nil,
            transient: &transient,
            shared: true,
            persistentLevels: false,
            buffers: buffers
        )
        let support = try await runSupportMask(
            alphaTexture: cleanAlpha,
            width: width,
            height: height,
            layerCocMagnitude: layerCocMagnitude,
            maxCoCPx: layerCocMagnitude,
            arena: nil,
            transient: &transient,
            shared: true,
            buffers: buffers
        )
        let gather = try await runForegroundGather(
            sourceMips: mips,
            support: support,
            atlas: atlasPair.frontAtlas,
            samples: samples,
            width: width,
            height: height,
            tileSize: 16,
            qualityIndex: 0,
            maxCoCPx: layerCocMagnitude,
            layerCocMagnitude: layerCocMagnitude,
            arena: nil,
            transient: &transient,
            shared: true,
            buffers: buffers,
            lens: lens
        )
        let composite = try makeWorkingTexture(
            width: width,
            height: height,
            pixelFormat: .rgba16Float,
            arena: nil,
            transient: &transient,
            shared: true,
            persistent: true
        )
        let compositeBuffer = try makeCommandBuffer()
        try encode2D(compositeBuffer, kernel: OpticalKernelName.psfLayerComposite, width: width, height: height) { encoder in
            encoder.setTexture(background, index: 0)
            encoder.setTexture(gather, index: 1)
            encoder.setTexture(composite, index: 2)
        }
        try await commitAndWait(compositeBuffer)
        let composited = Self.rgbFromRGBA(Self.readSharedRGBA(composite) ?? [])
        let gatherRGBA = Self.readSharedRGBA(gather) ?? []
        var gatheredAlpha = [Float](repeating: 0, count: width * height)
        for index in 0..<(width * height) {
            gatheredAlpha[index] = gatherRGBA[index * 4 + 3]
        }
        return (composited, gatheredAlpha)
    }
}

