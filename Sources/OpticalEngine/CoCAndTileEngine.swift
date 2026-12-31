import Foundation
import Metal

/// Errors raised by the Stage 6/8/9 Metal CoC & tile-bounds engine.
enum CoCAndTileError: Error, LocalizedError, Sendable, Equatable {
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
    case noValidDepthAtTap
    case invalidFocusDistance

    var errorDescription: String? {
        switch self {
        case .metalUnavailable: "Metal is unavailable on this device."
        case .libraryUnavailable: "The default Metal shader library could not be loaded."
        case .commandQueueUnavailable: "Metal could not create a command queue."
        case .functionMissing(let name): "Metal shader function '\(name)' was not found in default.metallib."
        case .pipelineCreationFailed(let detail): "CoC compute pipeline creation failed: \(detail)"
        case .textureAllocationFailed: "Metal could not allocate a CoC texture."
        case .bufferAllocationFailed: "Metal could not allocate a CoC buffer."
        case .encoderUnavailable: "Metal could not create a compute command encoder."
        case .commandBufferFailed(let detail): "CoC command buffer failed: \(detail)"
        case .invalidInput(let detail): "Invalid CoC input: \(detail)"
        case .noValidDepthAtTap: "No valid metric depth samples exist around the focus tap."
        case .invalidFocusDistance: "Focus distance must exceed the equivalent focal length."
        }
    }
}

/// Sendable envelope for the two texture inputs of Stage 6–9 processing.
struct CoCTextureInputs: @unchecked Sendable {
    let rgbLinearTexture: MTLTexture
    let fusedDepthMetersTexture: MTLTexture
}

/// Request parameters for Stages 6, 8 & 9.
struct CoCRequest: Sendable, Equatable {
    let lens: LensProfile
    /// Active physical f-number (`nil` = lens open stop).
    let aperture: Double?
    /// Tap-to-focus pixel coordinate (defaults to frame center when omitted).
    let focusTapX: Int?
    let focusTapY: Int?
    /// Direct manual focus distance override in meters (bypasses Stage 6 median).
    let manualFocusDistanceMeters: Double?
    /// Optional manual focal length override in 35mm-equivalent mm.
    let manualFocalLengthMM: Double?
    /// Optional CoC clamp limit in pixels.
    let maxCoCPx: Double?
    /// Stage 9 tile size (16 px).
    let tileSize: Int
    /// Stage 9B-Fix-3C/3D: emit flush-immediate `coc:luma-hist` → `coc:map` → `coc:tiles` →
    /// `coc:post-tiles` sub-stage breadcrumbs. Enabled only for `.fullCinemaExport` renders so
    /// Darkroom preview scrubbing stays quiet.
    let logsSubStages: Bool
    /// Stage 13A: computational Scheimpflug tilt-shift strength (`0...1`; `0` = flat focus plane).
    let tiltStrength: Float
    /// Stage 13A: tilt-shift plane axis in degrees (`-90...90`; 0 = horizontal u axis).
    let tiltAxisDegrees: Float

    init(
        lens: LensProfile,
        aperture: Double? = nil,
        focusTapX: Int? = nil,
        focusTapY: Int? = nil,
        manualFocusDistanceMeters: Double? = nil,
        manualFocalLengthMM: Double? = nil,
        maxCoCPx: Double? = nil,
        tileSize: Int = 16,
        logsSubStages: Bool = false,
        tiltStrength: Float = 0.0,
        tiltAxisDegrees: Float = 0.0
    ) {
        self.lens = lens
        self.aperture = aperture
        self.focusTapX = focusTapX
        self.focusTapY = focusTapY
        self.manualFocusDistanceMeters = manualFocusDistanceMeters
        self.manualFocalLengthMM = manualFocalLengthMM
        self.maxCoCPx = maxCoCPx
        self.tileSize = tileSize
        self.logsSubStages = logsSubStages
        self.tiltStrength = tiltStrength.isFinite ? min(max(tiltStrength, 0.0), 1.0) : 0.0
        self.tiltAxisDegrees = tiltAxisDegrees.isFinite ? min(max(tiltAxisDegrees, -90.0), 90.0) : 0.0
    }
}

/// Immutable output bundle from Stages 6, 8 & 9.
struct CoCRenderResult: @unchecked Sendable {
    let width: Int
    let height: Int
    let tileSize: Int
    let tileCols: Int
    let tileRows: Int
    /// Stage 6 metric focus plane in meters (median or manual override).
    let focusDistanceMeters: Double
    let usedManualFocus: Bool
    let focusSampleCount: Int
    /// Stage 8 guide normalisation scale (70th percentile luma, or histogram estimate).
    let guideScale: Float
    let equivalentFocalLengthMM: Double
    let equivalentAperture: Double
    let maxCoCPx: Double
    /// Stage 8 refined inverse-depth map (`r32Float`, `1/m`).
    let inverseDepthRefinedTexture: MTLTexture
    /// Stage 8 clamped signed CoC map (`r32Float`, pixels; negative = foreground).
    let cocPxTexture: MTLTexture
    /// Stage 9 raw per-tile bounds.
    let rawTileBounds: [TileBoundsRecord]
    /// Stage 9 neighbor-dilated per-tile bounds.
    let dilatedTileBounds: [TileBoundsRecord]

    /// Refined inverse-depth pixels (row-major `1/m`).
    func inverseDepthValues() -> [Float] {
        CoCAndTileEngine.readR32Float(from: inverseDepthRefinedTexture) ?? []
    }
}

/// Kernel names in `CoCAndTileBounds.metal`.
enum CoCKernelName {
    static let focusMedian = "focusMedianKernel"
    static let lumaHistogram = "cocLumaHistogramKernel"
    static let guidedBilateral = "cocGuidedBilateralKernel"
    static let signed = "cocSignedKernel"
    static let tileBounds = "cocTileBoundsKernel"
    static let tileDilate = "cocTileDilateKernel"

    static let all: [String] = [
        focusMedian, lumaHistogram, guidedBilateral, signed, tileBounds, tileDilate
    ]
}

/// Non-`MainActor` Metal actor implementing Optical Stages 6, 8 & 9.
actor CoCAndTileEngine {
    static let shared: CoCAndTileEngine? = try? CoCAndTileEngine()
    static let histogramBins = 2048
    static let lumaHistogramMax = 16.0
    static let bilateralSigmaS = 2.0 / 1.5
    static let bilateralSigmaR = 0.22
    static let bilateralEps = 1e-4
    /// Soft-knee hyperbolic CoC asymptote as a fraction of the working frame's long edge
    /// (~4%: 240 px at 4000×6000, 180 px at 4500×3000).
    static let softMaxCoCFraction = 0.04

    /// Gentle focus-plane deadzone in pixels (0.01 px on tiny working frames, ≤ 0.5 px at 24 MP).
    nonisolated static func focusDeadzonePx(shortEdge: Double) -> Double {
        min(max(shortEdge * 0.0001, 0.01), 0.5)
    }

    /// Pure Swift mirror of `cocSignedKernel`'s deadzone + soft-knee hyperbolic compression:
    ///
    ///     linearPx = raw physical signed CoC in pixels (linear in signed disparity)
    ///     m        = max(|linearPx| - deadzone, 0)
    ///     output   = sign(linearPx) * softMax * tanh(m / softMax)
    ///
    /// Monotonic, C0-continuous at the deadzone knee (smooth above it), and asymptotically capped at `softMaxPx` instead of
    /// hard-clipping (so close-focus foreground blur eases into the ceiling down a soft knee).
    nonisolated static func softKneeCoCPx(
        linearPx: Double,
        softMaxPx: Double,
        deadzonePx: Double
    ) -> Double {
        guard linearPx.isFinite, softMaxPx.isFinite, softMaxPx > 0, deadzonePx.isFinite else {
            return 0.0
        }
        let magnitude = max(abs(linearPx) - max(deadzonePx, 0.0), 0.0)
        let compressed = softMaxPx * tanh(magnitude / softMaxPx)
        guard compressed.isFinite else { return 0.0 }
        return linearPx < 0 ? -compressed : compressed
    }

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelines: [String: MTLComputePipelineState]

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw CoCAndTileError.metalUnavailable
        }
        guard let queue = device.makeCommandQueue() else {
            throw CoCAndTileError.commandQueueUnavailable
        }
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else if let bundleLibrary = try? device.makeDefaultLibrary(bundle: .main) {
            library = bundleLibrary
        } else {
            throw CoCAndTileError.libraryUnavailable
        }
        var compiled: [String: MTLComputePipelineState] = [:]
        for name in CoCKernelName.all {
            guard let function = library.makeFunction(name: name) else {
                throw CoCAndTileError.functionMissing(name)
            }
            do {
                compiled[name] = try device.makeComputePipelineState(function: function)
            } catch {
                throw CoCAndTileError.pipelineCreationFailed("\(name): \(error.localizedDescription)")
            }
        }
        self.device = device
        self.commandQueue = queue
        self.pipelines = compiled
    }

    // MARK: Public processing

    /// Convenience path from raw `[Float]` RGB linear pixels + depth-meter pixels.
    func process(
        rgbLinear: [Float],
        depthMeters: [Float],
        width: Int,
        height: Int,
        request: CoCRequest
    ) async throws -> CoCRenderResult {
        let rgbTexture = try Self.makeRGBATexture(rgb: rgbLinear, width: width, height: height)
        let depthTexture = try Self.makeDepthTexture(depth: depthMeters, width: width, height: height)
        return try await process(
            rgbLinearTexture: rgbTexture,
            fusedDepthMetersTexture: depthTexture,
            request: request
        )
    }

    /// Sendable-envelope overload used across actor boundaries.
    func process(
        inputs: CoCTextureInputs,
        request: CoCRequest
    ) async throws -> CoCRenderResult {
        try await process(
            rgbLinearTexture: inputs.rgbLinearTexture,
            fusedDepthMetersTexture: inputs.fusedDepthMetersTexture,
            request: request
        )
    }

    /// Runs Stage 6 focus median, Stage 8 guided bilateral + signed CoC, and Stage 9 tile bounds.
    func process(
        rgbLinearTexture: MTLTexture,
        fusedDepthMetersTexture: MTLTexture,
        request: CoCRequest
    ) async throws -> CoCRenderResult {
        let width = rgbLinearTexture.width
        let height = rgbLinearTexture.height
        guard width > 0, height > 0 else {
            throw CoCAndTileError.invalidInput("Textures have zero dimensions.")
        }
        guard fusedDepthMetersTexture.width == width, fusedDepthMetersTexture.height == height else {
            throw CoCAndTileError.invalidInput("Depth texture dimensions must match RGB texture.")
        }
        let lens = request.lens
        let tileSize = min(max(request.tileSize, 1), 1024)
        let tileCols = max((width + tileSize - 1) / tileSize, 1)
        let tileRows = max((height + tileSize - 1) / tileSize, 1)
        let tileCountProduct = tileCols.multipliedReportingOverflow(by: tileRows)
        guard !tileCountProduct.overflow else {
            throw CoCAndTileError.invalidInput("Tile grid is too large for this frame.")
        }
        let tileCount = tileCountProduct.partialValue
        let pixelProduct = width.multipliedReportingOverflow(by: height)
        guard !pixelProduct.overflow else {
            throw CoCAndTileError.invalidInput("Pixel count is too large for this frame.")
        }
        let pixelCount = pixelProduct.partialValue

        let focalMM = request.manualFocalLengthMM ?? lens.equivalentFocalLength35mm
        guard focalMM.isFinite, focalMM > 0 else {
            throw CoCAndTileError.invalidInput("Equivalent focal length must be positive.")
        }
        let equivalentAperture: Double
        do {
            equivalentAperture = try SignedCoCMath.equivalentAperture(
                lens: lens,
                aperture: request.aperture
            )
            _ = try SignedCoCMath.apertureFactor(
                lens: lens,
                aperture: request.aperture
            )
        } catch {
            throw CoCAndTileError.invalidInput("Invalid aperture for lens \(lens.id).")
        }
        let physicalAperture = request.aperture ?? lens.physicalMinAperture
        // Stage 9B-Fix-3: continuous distance falloff calibration. The signed CoC stays linear in
        // the focus-relative disparity `(z - z_f) / z = z_f * (1/z_f - 1/z)`, then passes a gentle
        // focus-plane deadzone and a soft-knee hyperbolic-tangent compression whose asymptote is
        // ~4% of the frame's long edge instead of a runaway hard clamp (256 px at close focus).
        // Mid-ground objects (e.g. laptop at 0.7 m) stay clearly distinct from far background
        // (monitor at 1.2 m) and a close macro focus no longer cliff-drops into a single blob.
        let longEdge = Double(max(width, height))
        let shortEdge = Double(min(width, height))
        let defaultSoftMaxCoCPx = max(longEdge * Self.softMaxCoCFraction, 2.0)
        // Stage 9B-Fix-3C: reject a non-finite diagnostic override (NaN / +Inf) instead of
        // feeding it into `CoCUniforms.focus.y` and `searchRadiusTiles` (an infinite search
        // radius would turn the tile dilation into a multi-billion-iteration GPU loop).
        let requestedMaxCoCPx = request.maxCoCPx.flatMap { $0.isFinite ? $0 : nil }
        let maxCoCPx = max(
            requestedMaxCoCPx ?? defaultSoftMaxCoCPx,
            1.0
        )
        let deadzonePx = Self.focusDeadzonePx(shortEdge: shortEdge)
        let tapX = request.focusTapX ?? (width / 2)
        let tapY = request.focusTapY ?? (height / 2)
        // Bounded O(tiles × (2r+1)²) dilation support: the production ceiling is ≤ 23 tiles at
        // the 12%-of-short-edge physical cap, so 64 can never be reached by a real frame while
        // guaranteeing the GPU dilation loop stays strictly finite for any override.
        let searchRadiusRaw = ceil((maxCoCPx * 0.5) / Double(tileSize))
        let searchRadiusTiles = min(
            max(Int(searchRadiusRaw.isFinite ? min(searchRadiusRaw, 1_000_000) : 1), 1),
            64
        )

        // Stage 13A: pack the tilt-shift parameters into the reserved CoCUniforms slots so the
        // 96-byte Metal ABI stays untouched. When `tiltStrength <= 0` all reserved slots stay 0
        // (bit-identical to the flat-plane path).
        let tiltActive = request.tiltStrength > 1e-4
        let tiltAxisRadians = Float(request.tiltAxisDegrees * .pi / 180.0)
        // The tilted focal plane pivots through the active focus tap (same normalized pivot used
        // by Stage 6 focus selection).
        let focusU0 = (Float(max(tapX, 0)) + 0.5) / Float(max(width, 1))
        let focusV0 = (Float(max(tapY, 0)) + 0.5) / Float(max(height, 1))

        func makeUniforms(
            focusMeters: Double,
            guideScale: Float,
            manualFlag: Float
        ) -> CoCUniforms {
            CoCUniforms(
                image: SIMD4<UInt32>(
                    UInt32(width),
                    UInt32(height),
                    UInt32(tileSize),
                    tiltActive ? request.tiltStrength.bitPattern : 0
                ),
                tap: SIMD4<UInt32>(
                    UInt32(max(tapX, 0)),
                    UInt32(max(tapY, 0)),
                    UInt32(tileCols),
                    UInt32(tileRows)
                ),
                focus: SIMD4<Float>(
                    Float(focusMeters),
                    Float(maxCoCPx),
                    guideScale,
                    manualFlag
                ),
                lens: SIMD4<Float>(
                    Float(focalMM),
                    Float(equivalentAperture),
                    Float(physicalAperture),
                    tiltActive ? tiltAxisRadians : 0
                ),
                options: SIMD4<Float>(
                    Float(Self.bilateralSigmaS),
                    Float(Self.bilateralSigmaR),
                    Float(Self.bilateralEps),
                    Float(deadzonePx)
                ),
                extra: SIMD4<UInt32>(
                    UInt32(searchRadiusTiles),
                    UInt32(Self.histogramBins),
                    tiltActive ? focusU0.bitPattern : 0,
                    tiltActive ? focusV0.bitPattern : 0
                )
            )
        }

        // Stage 9B-Fix-3C per-pass sub-telemetry (full exports only): every pass between
        // `optical:psf` and `optical:coc` now emits a flush-immediate breadcrumb so a hang can
        // never hide in a black box again.
        let clock = ContinuousClock()
        var passStart = clock.now
        var committedBuffers = 0
        var lastStatus = "n/a"
        var lastGPUMs = 0.0
        func recordStats(_ stats: MetalCommandBufferStats) {
            committedBuffers += 1
            lastStatus = stats.statusLabel
            lastGPUMs = stats.gpuMilliseconds
        }
        func logSubStage(_ name: String, details: String) {
            guard request.logsSubStages else { return }
            let elapsed = OpticalPipeline.milliseconds(from: passStart, to: clock.now)
            let gpuText = lastGPUMs > 0 ? String(format: "%.1f", lastGPUMs) : "0"
            AppSessionLogger.shared.log(
                .capture,
                "coc:\(name) elapsedMs=\(Int(elapsed.rounded())) gpuMs=\(gpuText) status=\(lastStatus) buffers=\(committedBuffers) ramMB=\(AppSessionLogger.currentPhysFootprintMB()) \(details)",
                flushImmediately: true
            )
            passStart = clock.now
            // Each logged pass reports only its own GPU time: the following pass starts from 0
            // (so `coc:post-tiles`, logged after result assembly with no new commit, shows gpuMs=0).
            lastGPUMs = 0.0
        }

        // --- Stage 6: focus plane selection ------------------------------------
        let focusDistanceMeters: Double
        let usedManualFocus: Bool
        let focusSampleCount: Int
        if let manual = request.manualFocusDistanceMeters {
            guard manual.isFinite, manual > 0 else {
                throw CoCAndTileError.invalidFocusDistance
            }
            focusDistanceMeters = manual
            usedManualFocus = true
            focusSampleCount = 0
        } else {
            let focusBuffer = try makeBuffer(length: MemoryLayout<FocusResult>.stride)
            let uniforms = makeUniforms(focusMeters: 1.0, guideScale: 1.0, manualFlag: 0.0)
            let commandBuffer = try makeCommandBuffer()
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
                throw CoCAndTileError.encoderUnavailable
            }
            encoder.setComputePipelineState(try pipelineState(CoCKernelName.focusMedian))
            encoder.setTexture(fusedDepthMetersTexture, index: 0)
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setBuffer(focusBuffer, offset: 0, index: 1)
            encoder.dispatchThreadgroups(
                MTLSize(width: 1, height: 1, depth: 1),
                threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1)
            )
            encoder.endEncoding()
            let focusStats = try await commitAndWait(commandBuffer)
            recordStats(focusStats)
            let result: FocusResult = focusBuffer.contents()
                .assumingMemoryBound(to: FocusResult.self)
                .pointee
            let medianDepth = Double(result.focus.x)
            guard medianDepth.isFinite, medianDepth > 0, result.focus.y > 0 else {
                throw CoCAndTileError.noValidDepthAtTap
            }
            focusDistanceMeters = medianDepth
            usedManualFocus = false
            focusSampleCount = Int(result.focus.y)
        }
        guard focusDistanceMeters * 1000.0 > focalMM + 1e-6 else {
            throw CoCAndTileError.invalidFocusDistance
        }

        // --- Stage 8a: luma + histogram (70th percentile guide scale) ----------
        let lumaBuffer = try makeBuffer(length: pixelCount * MemoryLayout<Float>.stride)
        let histogramBuffer = try makeEmptyBuffer(
            length: Self.histogramBins * MemoryLayout<UInt32>.stride
        )
        let clearBuffer = try makeCommandBuffer()
        guard let blit = clearBuffer.makeBlitCommandEncoder() else {
            throw CoCAndTileError.encoderUnavailable
        }
        blit.fill(buffer: histogramBuffer, range: 0..<histogramBuffer.length, value: 0)
        blit.endEncoding()
        let clearStats = try await commitAndWait(clearBuffer)
        recordStats(clearStats)

        let initialUniforms = makeUniforms(
            focusMeters: focusDistanceMeters,
            guideScale: 1.0,
            manualFlag: usedManualFocus ? 1.0 : 0.0
        )
        let lumaCommandBuffer = try makeCommandBuffer()
        try encode2D(
            lumaCommandBuffer,
            kernel: CoCKernelName.lumaHistogram,
            width: width,
            height: height
        ) { encoder in
            encoder.setTexture(rgbLinearTexture, index: 0)
            bindUniform(initialUniforms, to: encoder, index: 0)
            encoder.setBuffer(lumaBuffer, offset: 0, index: 1)
            encoder.setBuffer(histogramBuffer, offset: 0, index: 2)
        }
        let lumaStats = try await commitAndWait(lumaCommandBuffer)
        recordStats(lumaStats)
        let histogram = Self.readUInt32Buffer(histogramBuffer, count: Self.histogramBins)
        let guideScale = Self.guideScaleFromHistogram(
            histogram,
            percentile: 0.70,
            maxValue: Self.lumaHistogramMax
        )
        logSubStage(
            "luma-hist",
            details: "p70=\(String(format: "%.4f", guideScale)) bins=\(Self.histogramBins) focus=\(String(format: "%.3f", focusDistanceMeters))m dims=\(width)x\(height) sigmaR=\(String(format: "%.3f", Self.bilateralSigmaR))"
        )
        let uniforms = makeUniforms(
            focusMeters: focusDistanceMeters,
            guideScale: guideScale,
            manualFlag: usedManualFocus ? 1.0 : 0.0
        )

        // --- Stage 8b/c: guided bilateral inverse depth -> signed CoC ----------
        let invRefinedTexture = try makePixelTexture(
            width: width,
            height: height,
            pixelFormat: .r32Float
        )
        let cocTexture = try makePixelTexture(
            width: width,
            height: height,
            pixelFormat: .r32Float
        )
        let bilateralCommandBuffer = try makeCommandBuffer()
        try encode2D(
            bilateralCommandBuffer,
            kernel: CoCKernelName.guidedBilateral,
            width: width,
            height: height
        ) { encoder in
            encoder.setTexture(fusedDepthMetersTexture, index: 0)
            encoder.setBuffer(lumaBuffer, offset: 0, index: 0)
            bindUniform(uniforms, to: encoder, index: 1)
            encoder.setTexture(invRefinedTexture, index: 1)
        }
        try encode2D(
            bilateralCommandBuffer,
            kernel: CoCKernelName.signed,
            width: width,
            height: height
        ) { encoder in
            encoder.setTexture(invRefinedTexture, index: 0)
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setTexture(cocTexture, index: 1)
        }
        let mapStats = try await commitAndWait(bilateralCommandBuffer)
        recordStats(mapStats)
        logSubStage(
            "map",
            details: "dims=\(width)x\(height) maxCoC=\(String(format: "%.1f", maxCoCPx)) deadzone=\(String(format: "%.3f", deadzonePx)) guideScale=\(String(format: "%.4f", guideScale))"
        )

        // --- Stage 9a: per-16x16 tile bounds -----------------------------------
        let rawBoundsBuffer = try makeEmptyBuffer(
            length: tileCount * MemoryLayout<TileBoundsRecord>.stride
        )
        let boundsCommandBuffer = try makeCommandBuffer()
        try encodeTileKernel(
            boundsCommandBuffer,
            kernel: CoCKernelName.tileBounds,
            tileCols: tileCols,
            tileRows: tileRows
        ) { encoder in
            encoder.setTexture(cocTexture, index: 0)
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setBuffer(rawBoundsBuffer, offset: 0, index: 1)
        }
        let boundsStats = try await commitAndWait(boundsCommandBuffer)
        recordStats(boundsStats)

        // --- Stage 9b: parallel neighbor dilation by ceil(maxRadius / 16) ------
        let dilatedBoundsBuffer = try makeEmptyBuffer(
            length: tileCount * MemoryLayout<TileBoundsRecord>.stride
        )
        let dilateCommandBuffer = try makeCommandBuffer()
        try encodeTileKernel(
            dilateCommandBuffer,
            kernel: CoCKernelName.tileDilate,
            tileCols: tileCols,
            tileRows: tileRows
        ) { encoder in
            bindUniform(uniforms, to: encoder, index: 0)
            encoder.setBuffer(rawBoundsBuffer, offset: 0, index: 1)
            encoder.setBuffer(dilatedBoundsBuffer, offset: 0, index: 2)
        }
        let dilateStats = try await commitAndWait(dilateCommandBuffer)
        recordStats(dilateStats)

        let rawBounds = Self.readTileBounds(rawBoundsBuffer, count: tileCount)
        let dilatedBounds = Self.readTileBounds(dilatedBoundsBuffer, count: tileCount)
        logSubStage(
            "tiles",
            details: "tiles=\(tileCols)x\(tileRows) tileSize=\(tileSize) searchRadius=\(searchRadiusTiles) maxCoC=\(String(format: "%.1f", maxCoCPx)) dims=\(width)x\(height)"
        )
        let result = CoCRenderResult(
            width: width,
            height: height,
            tileSize: tileSize,
            tileCols: tileCols,
            tileRows: tileRows,
            focusDistanceMeters: focusDistanceMeters,
            usedManualFocus: usedManualFocus,
            focusSampleCount: focusSampleCount,
            guideScale: guideScale,
            equivalentFocalLengthMM: focalMM,
            equivalentAperture: equivalentAperture,
            maxCoCPx: maxCoCPx,
            inverseDepthRefinedTexture: invRefinedTexture,
            cocPxTexture: cocTexture,
            rawTileBounds: rawBounds,
            dilatedTileBounds: dilatedBounds
        )
        // Stage 9B-Fix-3D: the engine-side step AFTER `coc:tiles` — proves the result bundle was
        // assembled and the actor is returning to the caller. The parent's matching
        // `optical:coc-join` line proves the `await` resumed; the gap between the two lines has
        // zero GPU work (the last committed buffer is #7 = the CoC `tileDilate` pass counted in
        // the parent recorder together with the guided depth pass).
        logSubStage(
            "post-tiles",
            details: "stage=return dims=\(width)x\(height) tiles=\(tileCols)x\(tileRows) tileRecords=\(result.dilatedTileBounds.count) gpuBuffers=\(committedBuffers)"
        )
        return result
    }

    // MARK: GPU encoding helpers

    private func pipelineState(_ kernel: String) throws -> MTLComputePipelineState {
        guard let state = pipelines[kernel] else {
            throw CoCAndTileError.functionMissing(kernel)
        }
        return state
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
            throw CoCAndTileError.encoderUnavailable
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

    private func encodeTileKernel(
        _ commandBuffer: MTLCommandBuffer,
        kernel: String,
        tileCols: Int,
        tileRows: Int,
        configure: (MTLComputeCommandEncoder) -> Void
    ) throws {
        let state = try pipelineState(kernel)
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw CoCAndTileError.encoderUnavailable
        }
        encoder.setComputePipelineState(state)
        configure(encoder)
        let groupWidth = 8
        let groupHeight = 8
        let groups = MTLSize(
            width: max((tileCols + groupWidth - 1) / groupWidth, 1),
            height: max((tileRows + groupHeight - 1) / groupHeight, 1),
            depth: 1
        )
        encoder.dispatchThreadgroups(
            groups,
            threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1)
        )
        encoder.endEncoding()
    }

    private func makePixelTexture(
        width: Int,
        height: Int,
        pixelFormat: MTLPixelFormat
    ) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: pixelFormat,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw CoCAndTileError.textureAllocationFailed
        }
        return texture
    }

    private func makeBuffer(length: Int) throws -> MTLBuffer {
        guard let buffer = device.makeBuffer(length: max(length, 16), options: .storageModeShared) else {
            throw CoCAndTileError.bufferAllocationFailed
        }
        return buffer
    }

    private func makeEmptyBuffer(length: Int) throws -> MTLBuffer {
        try makeBuffer(length: length)
    }

    private func makeCommandBuffer() throws -> MTLCommandBuffer {
        guard let buffer = commandQueue.makeCommandBuffer() else {
            throw CoCAndTileError.commandBufferFailed("Unable to allocate a command buffer.")
        }
        return buffer
    }

    private func commitAndWait(_ commandBuffer: MTLCommandBuffer) async throws -> MetalCommandBufferStats {
        // Shared Stage 9B-Fix-2D helper: hard timeout + full status/error check so a stalled GPU
        // command buffer can never leave the render task waiting forever.
        do {
            return try await commitAndAwaitMetalCommandBuffer(
                commandBuffer,
                timeoutSeconds: OpticalPipeline.commandBufferTimeoutSeconds,
                label: "coc"
            )
        } catch let failure as MetalCommandBufferFailure {
            throw CoCAndTileError.commandBufferFailed(failure.localizedDescription)
        }
    }

    // MARK: Pure helpers (nonisolated, unit-testable)

    /// Estimates the 70th percentile guide scale from the 2048-bin luma histogram.
    ///
    /// Strictly `O(bins)` with every degenerate input guarded: empty histogram, zero total
    /// count (flat/empty frame), non-finite percentile or `maxValue`, and non-finite results
    /// all fall back to a finite scale in `[1e-3, maxValue]`.
    nonisolated static func guideScaleFromHistogram(
        _ counts: [UInt32],
        percentile: Double,
        maxValue: Double
    ) -> Float {
        guard !counts.isEmpty, maxValue.isFinite, maxValue > 0 else { return 1.0 }
        let total = counts.reduce(UInt64(0)) { $0 + UInt64($1) }
        guard total > 0 else { return 1.0 }
        let safePercentile = percentile.isFinite ? min(max(percentile, 0.0), 1.0) : 0.70
        let target = safePercentile * Double(total)
        var cumulative = 0.0
        var chosenBin = counts.count - 1
        for (bin, count) in counts.enumerated() {
            cumulative += Double(count)
            if cumulative >= target {
                chosenBin = bin
                break
            }
        }
        let binCount = Double(counts.count)
        let value = (Double(chosenBin) + 0.5) * maxValue / binCount
        let scale = Float(value)
        return scale.isFinite ? max(scale, 1e-3) : 1.0
    }

    /// Reads an `r32Float` texture into row-major floats.
    nonisolated static func readR32Float(from texture: MTLTexture) -> [Float]? {
        guard texture.pixelFormat == .r32Float else { return nil }
        let width = texture.width
        let height = texture.height
        var values = [Float](repeating: 0, count: width * height)
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )
        let ok: Bool = values.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.getBytes(
                base,
                bytesPerRow: width * MemoryLayout<Float>.stride,
                from: region,
                mipmapLevel: 0
            )
            return true
        }
        return ok ? values : nil
    }

    /// Creates a shared `rgba32Float` texture filled from row-major RGB floats.
    nonisolated static func makeRGBATexture(
        rgb: [Float],
        width: Int,
        height: Int
    ) throws -> MTLTexture {
        guard width > 0, height > 0 else {
            throw CoCAndTileError.invalidInput("RGB texture dimensions must be positive.")
        }
        guard rgb.count == width * height * 3 else {
            throw CoCAndTileError.invalidInput("RGB buffer must be width * height * 3.")
        }
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw CoCAndTileError.metalUnavailable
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
            throw CoCAndTileError.textureAllocationFailed
        }
        var rgba = [Float](repeating: 0, count: width * height * 4)
        for index in 0..<(width * height) {
            rgba[index * 4] = rgb[index * 3]
            rgba[index * 4 + 1] = rgb[index * 3 + 1]
            rgba[index * 4 + 2] = rgb[index * 3 + 2]
            rgba[index * 4 + 3] = 1.0
        }
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )
        rgba.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(
                    region: region,
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: width * 4 * MemoryLayout<Float>.stride
                )
            }
        }
        return texture
    }

    /// Creates a shared `r32Float` depth texture from row-major metric depth (meters).
    nonisolated static func makeDepthTexture(
        depth: [Float],
        width: Int,
        height: Int
    ) throws -> MTLTexture {
        guard width > 0, height > 0 else {
            throw CoCAndTileError.invalidInput("Depth texture dimensions must be positive.")
        }
        guard depth.count == width * height else {
            throw CoCAndTileError.invalidInput("Depth buffer must be width * height.")
        }
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw CoCAndTileError.metalUnavailable
        }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            throw CoCAndTileError.textureAllocationFailed
        }
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )
        depth.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(
                    region: region,
                    mipmapLevel: 0,
                    withBytes: base,
                    bytesPerRow: width * MemoryLayout<Float>.stride
                )
            }
        }
        return texture
    }

    private static func readUInt32Buffer(_ buffer: MTLBuffer, count: Int) -> [UInt32] {
        let pointer = buffer.contents().assumingMemoryBound(to: UInt32.self)
        return Array(UnsafeBufferPointer(start: pointer, count: count))
    }

    private static func readTileBounds(_ buffer: MTLBuffer, count: Int) -> [TileBoundsRecord] {
        let pointer = buffer.contents().assumingMemoryBound(to: TileBoundsRecord.self)
        return Array(UnsafeBufferPointer(start: pointer, count: count))
    }
}

private func bindUniform<T>(_ value: T, to encoder: MTLComputeCommandEncoder, index: Int) {
    var copy = value
    withUnsafePointer(to: &copy) { pointer in
        encoder.setBytes(UnsafeRawPointer(pointer), length: MemoryLayout<T>.stride, index: index)
    }
}
