import CoreGraphics
import Foundation
import Metal

/// Errors raised by the Stage 4 Film V2 Metal pipeline.
enum FilmPipelineError: Error, LocalizedError, Sendable, Equatable {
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
    case renderFailed(String)

    var errorDescription: String? {
        switch self {
        case .metalUnavailable: "Metal is unavailable on this device."
        case .libraryUnavailable: "The default Metal shader library could not be loaded."
        case .commandQueueUnavailable: "Metal could not create a command queue."
        case .functionMissing(let name): "Metal shader function '\(name)' was not found in default.metallib."
        case .pipelineCreationFailed(let detail): "Metal compute pipeline creation failed: \(detail)"
        case .textureAllocationFailed: "Metal could not allocate a Film V2 texture."
        case .bufferAllocationFailed: "Metal could not allocate a Film V2 buffer."
        case .encoderUnavailable: "Metal could not create a compute command encoder."
        case .commandBufferFailed(let detail): "Metal command buffer failed: \(detail)"
        case .invalidInput(let detail): "Invalid Film V2 input: \(detail)"
        case .renderFailed(let detail): "Film V2 render failed: \(detail)"
        }
    }
}

/// Result of one Film V2 render: display texture, linear export texture, CGImage preview,
/// encoded HEIF/JPEG bytes (when metadata is available), and full telemetry.
///
/// The GPU textures are immutable once the render completes; `FilmRenderOutput` is marked
/// `@unchecked Sendable` so the value can cross from `FilmPipeline` back to `MainActor`.
struct FilmRenderOutput: @unchecked Sendable {
    let stockID: String
    let stockDisplayName: String
    let printStockFamily: String
    let printStockName: String
    let printCurveLabel: String
    let width: Int
    let height: Int
    /// Display-encoded sRGB (`rgba16Float`, values in `[0, 1]`).
    let displayTexture: MTLTexture
    /// Final linear-sRGB export (`rgba32Float`, values in `[0, 1]`).
    let linearOutTexture: MTLTexture
    /// 8-bit sRGB preview / PhotoKit image.
    let cgImage: CGImage
    /// Encoded 10-bit HEIC (or JPEG fallback) with custom CineGlass EXIF.
    let encodedData: Data?
    let analysis: LightAnalysisResult
    let timing: FilmTimingTelemetry
    let renderMilliseconds: Double
    let metadata: CaptureMetadata?

    /// Display-encoded sRGB pixels in row-major RGB order (length = width × height × 3).
    func displayRGB() -> [Float] {
        FilmPipeline.readDisplayRGB(from: displayTexture) ?? []
    }

    /// Final linear sRGB pixels in row-major RGB order (length = width × height × 3).
    func linearRGB() -> [Float] {
        FilmPipeline.readFloatRGB(from: linearOutTexture) ?? []
    }
}

/// Immutable session state captured by `FilmPipeline.prepareLinearExposure`
/// (Film V2 Steps 1–5) and consumed by `finishFromLinearExposure` (Steps 6–15).
struct FilmSessionContext: Sendable {
    let stock: FilmStockProfile
    let metadata: CaptureMetadata?
    let overrides: LabTimingOverrides
    let width: Int
    let height: Int
    let analysis: LightAnalysisResult
    let resolved: LabTimingEngine.Resolved
    /// Value embedded in the PhotoKit EXIF `UserComment` `"pipeline"` field.
    let pipelineTag: String
    let analysisMilliseconds: Double
    let prepareMilliseconds: Double
    let priorMilliseconds: Double
    let exposureColorMilliseconds: Double
}

/// Scene-linear exposure texture + context returned by `prepareLinearExposure`.
struct FilmLinearExposure: @unchecked Sendable {
    let linearTexture: MTLTexture
    let context: FilmSessionContext
}

/// Neutral scene-linear exposure texture returned by `prepareNeutralExposure` (Spectral V3/V4:
/// virtual exposure only, no CAT16 stock-gel chromatic warping). Pool-owned; release with
/// `releaseNeutralExposure(_:)`.
struct FilmNeutralExposure: @unchecked Sendable {
    let linearTexture: MTLTexture
}

/// Non-`MainActor` Metal actor owning the Film V2 15-step physical film pipeline.
///
/// All GPU resources (`MTLDevice`, `MTLCommandQueue`, compiled `MTLComputePipelineState`s,
/// and the transient texture pool) stay inside the actor; only immutable, `Sendable` outputs
/// cross back to callers. Every command buffer is awaited with a Swift 6-safe continuation
/// around `addCompletedHandler` — no GCD queues, groups, or semaphores.
actor FilmPipeline {
    /// Lazily constructed shared pipeline (`nil` when Metal is unavailable, e.g. unsupported Simulator).
    static let shared: FilmPipeline? = try? FilmPipeline()

    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let pipelines: [String: MTLComputePipelineState]
    private let texturePool: FilmTexturePool

    // MARK: Init

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw FilmPipelineError.metalUnavailable
        }
        guard let queue = device.makeCommandQueue() else {
            throw FilmPipelineError.commandQueueUnavailable
        }
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else if let bundleLibrary = try? device.makeDefaultLibrary(bundle: .main) {
            library = bundleLibrary
        } else {
            throw FilmPipelineError.libraryUnavailable
        }

        var compiled: [String: MTLComputePipelineState] = [:]
        for name in FilmKernelName.all {
            guard let function = library.makeFunction(name: name) else {
                throw FilmPipelineError.functionMissing(name)
            }
            do {
                compiled[name] = try device.makeComputePipelineState(function: function)
            } catch {
                throw FilmPipelineError.pipelineCreationFailed("\(name): \(error.localizedDescription)")
            }
        }

        self.device = device
        self.commandQueue = queue
        self.pipelines = compiled
        self.texturePool = FilmTexturePool(device: device)
    }

    // MARK: Public render APIs

    /// Runs the 15-step Film V2 pipeline on a pre-demosaiced linear sRGB texture.
    ///
    /// Used by unit tests and callers that already hold scene-linear light. When `metadata`
    /// is non-nil the display result is also encoded as 10-bit HEIF (JPEG fallback) with
    /// custom EXIF.
    func render(
        linearTexture: sending MTLTexture,
        stock: FilmStockProfile,
        metadata: CaptureMetadata? = nil,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        pipelineTag: String = "FilmV2",
        onPhase: (@Sendable (String) -> Void)? = nil
    ) async throws -> FilmRenderOutput {
        try await renderCore(
            inputTexture: linearTexture,
            stock: stock,
            metadata: metadata,
            overrides: overrides,
            pipelineTag: pipelineTag,
            priorMilliseconds: 0,
            onPhase: onPhase
        )
    }

    /// Full capture path: RAW/HEIF demosaic (Step 1) → Film V2 Steps 2–15 → encoded image.
    func render(
        payload: CapturedFramePayload,
        stock: FilmStockProfile,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        pipelineTag: String = "FilmV2",
        onPhase: (@Sendable (String) -> Void)? = nil
    ) async throws -> FilmRenderOutput {
        let clock = ContinuousClock()
        let start = clock.now
        let metalDevice = device
        onPhase?("decode")
        let linearTexture: MTLTexture = try autoreleasepool {
            try RawDemosaic.makeLinearTexture(from: payload, device: metalDevice)
        }
        let demosaicMilliseconds = milliseconds(from: start, to: clock.now)
        return try await renderCore(
            inputTexture: linearTexture,
            stock: stock,
            metadata: payload.metadata,
            overrides: overrides,
            pipelineTag: pipelineTag,
            priorMilliseconds: demosaicMilliseconds,
            onPhase: onPhase
        )
    }

    // MARK: Split radiometric entry points (Stage 6)

    /// Film V2 Steps 1–5 (RAW demosaic → Light Analysis → Lab Timing → CAT16 +
    /// clip neutralization → Virtual Exposure + clip extension) returning the
    /// scene-linear exposure texture and a `FilmSessionContext`.
    func prepareLinearExposure(
        payload: CapturedFramePayload,
        stock: FilmStockProfile,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        pipelineTag: String = "Optical23+FilmV2"
    ) async throws -> FilmLinearExposure {
        let clock = ContinuousClock()
        let start = clock.now
        let metalDevice = device
        let linearTexture: MTLTexture = try autoreleasepool {
            try RawDemosaic.makeLinearTexture(from: payload, device: metalDevice)
        }
        let demosaicMilliseconds = milliseconds(from: start, to: clock.now)
        do {
            return try await preparePhase(
                inputTexture: linearTexture,
                stock: stock,
                metadata: payload.metadata,
                overrides: overrides,
                pipelineTag: pipelineTag,
                priorMilliseconds: demosaicMilliseconds
            )
        } catch {
            texturePool.drain()
            throw error
        }
    }

    /// Steps 2–5 on an already demosaiced linear texture (used by the synthetic
    /// linear path of `MasterRenderCoordinator` and unit tests).
    func prepareLinearExposure(
        linearTexture: sending MTLTexture,
        stock: FilmStockProfile,
        metadata: CaptureMetadata? = nil,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        pipelineTag: String = "FilmV2",
        priorMilliseconds: Double = 0
    ) async throws -> FilmLinearExposure {
        do {
            return try await preparePhase(
                inputTexture: linearTexture,
                stock: stock,
                metadata: metadata,
                overrides: overrides,
                pipelineTag: pipelineTag,
                priorMilliseconds: priorMilliseconds
            )
        } catch {
            texturePool.drain()
            throw error
        }
    }

    /// Neutral scene-linear preparation for Spectral V3/V4: applies ONLY the virtual exposure
    /// (manual negative EV + clip extension) on the already scene-linear texture — no CAT16
    /// stock-gel chromatic adaptation and no sensor-clip neutralization — so balanced whites stay
    /// genuinely clean and all stock colour character is governed by the 3D spectral + OKLab
    /// pipeline. Film V2's `prepareLinearExposure` path is untouched.
    func prepareNeutralExposure(
        linearTexture: sending MTLTexture,
        stock: FilmStockProfile,
        overrides: LabTimingOverrides = LabTimingOverrides()
    ) async throws -> FilmNeutralExposure {
        let width = linearTexture.width
        let height = linearTexture.height
        guard width > 0, height > 0 else {
            throw FilmPipelineError.invalidInput("Input texture has zero dimensions.")
        }
        let evOffset = LabTimingEngine.clampNegativeExposureEV(overrides.negativeExposureEV ?? 0)
        let uniforms = FilmUniforms(
            dimensions: SIMD4<UInt32>(UInt32(width), UInt32(height), 0, overrides.grainSeed),
            sensor: SIMD4<Float>(
                Float(stock.sensor.clipLevel),
                0,
                Float(stock.sensor.clipExtensionHeadroom),
                evOffset
            ),
            flags: SIMD4<UInt32>(0, 0, 0, 0),
            frame: SIMD4<Float>(Float(width), Float(height), 0, 0)
        )
        do {
            let exposed = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
            let commandBuffer = try makeCommandBuffer()
            try encode2D(
                commandBuffer,
                kernel: FilmKernelName.virtualExposure,
                width: width,
                height: height
            ) { encoder in
                encoder.setTexture(linearTexture, index: 0)
                encoder.setTexture(exposed, index: 1)
                bindUniform(uniforms, to: encoder, index: 0)
            }
            try await commitAndWait(commandBuffer)
            texturePool.drain()
            return FilmNeutralExposure(linearTexture: exposed)
        } catch {
            texturePool.drain()
            throw error
        }
    }

    /// Releases the neutral-exposure texture owned by `texturePool`.
    func releaseNeutralExposure(_ exposure: FilmNeutralExposure) {
        texturePool.recycle(exposure.linearTexture)
        texturePool.drain()
    }

    /// Film V2 Steps 6–15 (Halation → Negative/DIR/Grain/Fade → 2383/3513
    /// Print/Fade → Viewing → Oklab Hunt → Dye Matrix + Export) on the
    /// scene-linear texture produced by the optical engine.
    func finishFromLinearExposure(
        linearTexture: MTLTexture,
        context: FilmSessionContext,
        onPhase: (@Sendable (String) -> Void)? = nil
    ) async throws -> FilmRenderOutput {
        defer { texturePool.drain() }
        return try await finishPhase(
            linearTexture: linearTexture,
            context: context,
            recycleInput: false,
            onPhase: onPhase
        )
    }

    /// Releases the Step 5 scene-linear exposure copy owned by `texturePool` once the optical
    /// engine has consumed it (216 MB at the 6000 px / 24 MP cap) so the Film V2 finishing phase
    /// does not stack on top of it. `context` stays valid for `finishFromLinearExposure`.
    func releasePreparedInput(_ exposure: FilmLinearExposure) {
        texturePool.recycle(exposure.linearTexture)
        texturePool.drain()
    }

    /// Releases cached transient textures (idle-memory trim after the capture queue drains, at
    /// render completion or on a memory warning): full-resolution export intermediates (> 2048 px
    /// long edge) are purged first, then every remaining idle pool entry. Returns the number of
    /// textures released.
    @discardableResult
    func purgeIdleTextures() -> Int {
        texturePool.purgeLargeTextures(aboveLongEdge: 2048) + texturePool.drain()
    }

    // MARK: Split phase implementations

    private func renderCore(
        inputTexture: MTLTexture,
        stock: FilmStockProfile,
        metadata: CaptureMetadata?,
        overrides: LabTimingOverrides,
        pipelineTag: String,
        priorMilliseconds: Double,
        onPhase: (@Sendable (String) -> Void)? = nil
    ) async throws -> FilmRenderOutput {
        defer { texturePool.drain() }
        let prepared = try await preparePhase(
            inputTexture: inputTexture,
            stock: stock,
            metadata: metadata,
            overrides: overrides,
            pipelineTag: pipelineTag,
            priorMilliseconds: priorMilliseconds
        )
        return try await finishPhase(
            linearTexture: prepared.linearTexture,
            context: prepared.context,
            recycleInput: true,
            onPhase: onPhase
        )
    }

    private func preparePhase(
        inputTexture: MTLTexture,
        stock: FilmStockProfile,
        metadata: CaptureMetadata?,
        overrides: LabTimingOverrides,
        pipelineTag: String,
        priorMilliseconds: Double
    ) async throws -> FilmLinearExposure {
        let clock = ContinuousClock()
        let start = clock.now
        let width = inputTexture.width
        let height = inputTexture.height
        guard width > 0, height > 0 else {
            throw FilmPipelineError.invalidInput("Input texture has zero dimensions.")
        }

        // --- Step 2: Light Analysis ------------------------------------------------
        let analysisStart = clock.now
        let analysis = try await analyzeLight(texture: inputTexture, timing: stock.timing)
        let analysisMilliseconds = milliseconds(from: analysisStart, to: clock.now)

        // --- Step 3: Lab Timing ----------------------------------------------------
        let resolved = LabTimingEngine.resolveTiming(stock: stock, analysis: analysis, overrides: overrides)

        let colorStart = clock.now

        // --- Steps 4 & 5: CAT16 + clip neutralization + virtual exposure ------------
        let cat16Params = LabTimingEngine.cat16Params(
            sceneXY: resolved.sceneIlluminantXY,
            balanceKelvin: Float(stock.balanceKelvin),
            degreeFactor: Float(stock.cat16DegreeFactor),
            adaptingLuminance: analysis.adaptingLuminance
        )
        let uniforms = FilmUniforms(
            dimensions: SIMD4<UInt32>(UInt32(width), UInt32(height), 0, resolved.grainSeed),
            sensor: SIMD4<Float>(
                Float(stock.sensor.clipLevel),
                Float(stock.sensor.neutralizeStrength),
                Float(stock.sensor.clipExtensionHeadroom),
                resolved.negativeExposureEV
            ),
            flags: SIMD4<UInt32>(
                resolved.grainEnabled ? 1 : 0,
                resolved.negativeFadeEnabled ? 1 : 0,
                resolved.printFadeEnabled ? 1 : 0,
                0
            ),
            frame: SIMD4<Float>(Float(width), Float(height), 0, 0)
        )

        let adapted = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        let neutralized = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        let exposed = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        let exposureCommandBuffer = try makeCommandBuffer()
        try encode2D(exposureCommandBuffer, kernel: FilmKernelName.cat16, width: width, height: height) { encoder in
            encoder.setTexture(inputTexture, index: 0)
            encoder.setTexture(adapted, index: 1)
            bindUniform(cat16Params, to: encoder, index: 0)
        }
        try encode2D(exposureCommandBuffer, kernel: FilmKernelName.neutralize, width: width, height: height) { encoder in
            encoder.setTexture(adapted, index: 0)
            encoder.setTexture(neutralized, index: 1)
            bindUniform(uniforms, to: encoder, index: 0)
        }
        try encode2D(exposureCommandBuffer, kernel: FilmKernelName.virtualExposure, width: width, height: height) { encoder in
            encoder.setTexture(neutralized, index: 0)
            encoder.setTexture(exposed, index: 1)
            bindUniform(uniforms, to: encoder, index: 0)
        }
        try await commitAndWait(exposureCommandBuffer)
        texturePool.recycle(adapted)
        texturePool.recycle(neutralized)
        // Stage 9B-Fix-2: release the CAT16/neutralized intermediates BEFORE the Optical
        // engine's MTLHeap arena allocates its 6000 px (24 MP) working textures. Only the
        // exposed scene-linear texture crosses into the optical stage.
        texturePool.drain()
        let exposureColorMilliseconds = milliseconds(from: colorStart, to: clock.now)
        let prepareMilliseconds = milliseconds(from: start, to: clock.now)
        let context = FilmSessionContext(
            stock: stock,
            metadata: metadata,
            overrides: overrides,
            width: width,
            height: height,
            analysis: analysis,
            resolved: resolved,
            pipelineTag: pipelineTag,
            analysisMilliseconds: analysisMilliseconds,
            prepareMilliseconds: prepareMilliseconds,
            priorMilliseconds: priorMilliseconds,
            exposureColorMilliseconds: exposureColorMilliseconds
        )
        return FilmLinearExposure(linearTexture: exposed, context: context)
    }

    private func finishPhase(
        linearTexture: MTLTexture,
        context: FilmSessionContext,
        recycleInput: Bool,
        onPhase: (@Sendable (String) -> Void)? = nil
    ) async throws -> FilmRenderOutput {
        let clock = ContinuousClock()
        let finishStart = clock.now
        let colorStart = clock.now
        let stock = context.stock
        let resolved = context.resolved
        let metadata = context.metadata
        let analysis = context.analysis
        // The optical engine may render an interactive preview at a smaller working
        // resolution than the capture context; finish at the texture's resolution.
        let width = linearTexture.width
        let height = linearTexture.height
        guard width > 0, height > 0 else {
            throw FilmPipelineError.invalidInput("Scene-linear texture has zero dimensions.")
        }
        let pixelCount = width * height
        var current = linearTexture
        var ownsCurrent = recycleInput

        // --- Step 6: Halation ------------------------------------------------------
        let halationParams = LabTimingEngine.halationParams(from: stock.halation, scale: resolved.halationScale)
        if halationParams.config.y > 0 {
            let sigmas = halationSigmas(radiusFraction: stock.halation.radiusFraction, width: width)
            let halated = try await applyHalationPhase(
                input: current,
                params: halationParams,
                sigmaWide: sigmas.wide,
                sigmaCore: sigmas.core
            )
            if ownsCurrent {
                texturePool.recycle(current)
            }
            current = halated
            ownsCurrent = true
        }

        // --- Steps 7 & 8: Negative H&D curves + DIR couplers -----------------------
        let negativeParams = LabTimingEngine.negativeCurveParams(from: stock.negativeCurve)
        let dirParams = LabTimingEngine.dirCouplerParams(from: stock.dirCoupler, negative: stock.negativeCurve)
        let densityDIR = try await applyNegativeDIRPhase(
            exposed: current,
            negativeParams: negativeParams,
            dirParams: dirParams,
            edgeSigmaPx: stock.dirCoupler.edgeSigmaPx
        )
        if ownsCurrent {
            texturePool.recycle(current)
        }
        current = densityDIR
        ownsCurrent = true

        // --- Step 9: Physical film grain -------------------------------------------
        if resolved.grainEnabled && resolved.grainScale > 0 {
            let grainParams = LabTimingEngine.grainParams(
                from: stock.grain,
                seed: resolved.grainSeed,
                grainScale: resolved.grainScale,
                width: width,
                height: height
            )
            let grainDensity = try await applyGrainPhase(
                density: current,
                params: grainParams,
                clumpSigma: max(Float(stock.grain.clumpSigmaPx), 1e-3)
            )
            texturePool.recycle(current)
            current = grainDensity
        }

        // --- Step 10: Optional negative fade ---------------------------------------
        if resolved.negativeFadeEnabled {
            let fadeParams = LabTimingEngine.negativeFadeParams(from: stock.negativeFade, enabled: true)
            let faded = try await applyNegativeFadePhase(density: current, params: fadeParams)
            texturePool.recycle(current)
            current = faded
        }

        // --- Step 11: Printer lights + 2383 / 3513 print curve ----------------------
        let printerLights: SIMD3<Float>
        if let overrideLights = resolved.printerLightsOverride {
            printerLights = overrideLights
        } else {
            printerLights = try await computeAutoPrinterLights(density: current, timing: stock.timing, pixelCount: pixelCount)
        }

        let printParams = LabTimingEngine.printCurveParams(
            from: stock.printStock,
            printerLights: printerLights,
            contrast: resolved.printContrast
        )
        let printDensity = try await runSingleKernel2D(
            kernel: FilmKernelName.printDensity,
            input: current,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(printParams, to: encoder, index: 0)
        }
        texturePool.recycle(current)
        current = printDensity

        // --- Step 12: Print dye fade + transmittance -------------------------------
        if resolved.printFadeEnabled {
            let printFadeParams = LabTimingEngine.printFadeParams(from: stock.printFade, enabled: true)
            let faded = try await runSingleKernel2D(
                kernel: FilmKernelName.printFade,
                input: current,
                outputFormat: .rgba32Float
            ) { encoder in
                bindUniform(printFadeParams, to: encoder, index: 0)
            }
            texturePool.recycle(current)
            current = faded
        }
        let transmittance = try await runSingleKernel2D(
            kernel: FilmKernelName.printTransmittance,
            input: current,
            outputFormat: .rgba32Float
        ) { _ in }
        texturePool.recycle(current)
        current = transmittance

        // --- Step 13: Viewing conditions -------------------------------------------
        let viewingParams = LabTimingEngine.viewingParams(from: stock.viewing)
        let viewed = try await applyViewingPhase(
            transmittance: current,
            viewing: stock.viewing,
            params: viewingParams
        )
        texturePool.recycle(current)
        current = viewed

        // --- Step 14: Hunt effect in Oklab -----------------------------------------
        let perceptualParams = LabTimingEngine.perceptualParams(
            from: stock.perceptual,
            saturation: resolved.printSaturation
        )
        let perceived = try await runSingleKernel2D(
            kernel: FilmKernelName.hunt,
            input: current,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(perceptualParams, to: encoder, index: 0)
        }
        texturePool.recycle(current)
        current = perceived

        // --- Step 15: Dye matrix + highlight desat + sRGB encode -------------------
        let exportParams = LabTimingEngine.exportParams(from: stock.export)
        let linearOut = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        let display = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba16Float)
        let exportCommandBuffer = try makeCommandBuffer()
        try encode2D(exportCommandBuffer, kernel: FilmKernelName.exportLinear, width: width, height: height) { encoder in
            encoder.setTexture(current, index: 0)
            encoder.setTexture(linearOut, index: 1)
            bindUniform(exportParams, to: encoder, index: 0)
        }
        try encode2D(exportCommandBuffer, kernel: FilmKernelName.srgbEncode, width: width, height: height) { encoder in
            encoder.setTexture(linearOut, index: 0)
            encoder.setTexture(display, index: 1)
        }
        try await commitAndWait(exportCommandBuffer)
        texturePool.recycle(current)
        // Release every recycled Steps 6–15 intermediate (px × 16 B each — hundreds of MB at
        // 24 MP) before the CPU display readback + HEIC encode allocate their own buffers.
        texturePool.drain()
        onPhase?("encode")

        // --- Preview CGImage + encoded HEIF/JPEG with custom EXIF ------------------
        guard let displayRGB = Self.readDisplayRGB(from: display) else {
            throw FilmPipelineError.renderFailed("Unable to read back the display texture.")
        }
        let cgImage: CGImage = try autoreleasepool {
            try PhotoKitSaver.makeSRGBImage(fromRGB: displayRGB, width: width, height: height)
        }
        let finishColorMilliseconds = milliseconds(from: colorStart, to: clock.now)
        let colorMathMilliseconds = context.exposureColorMilliseconds + finishColorMilliseconds

        let encodeStart = clock.now
        let encodedData: Data? = try autoreleasepool { () -> Data? in
            guard let metadata else { return nil }
            let filmTag = FilmExifTag(
                lensId: metadata.lensID,
                filmStockId: stock.id,
                printStock: stock.printStock.name,
                printerLightsRGB: [printerLights.x, printerLights.y, printerLights.z],
                pipeline: context.pipelineTag
            )
            return try PhotoKitSaver.encodeImageWithMetadata(
                displayRGB: displayRGB,
                width: width,
                height: height,
                metadata: metadata,
                filmTag: filmTag
            )
        }
        let encodeMilliseconds = metadata == nil ? 0 : milliseconds(from: encodeStart, to: clock.now)
        let totalMilliseconds = context.priorMilliseconds + context.prepareMilliseconds + milliseconds(from: finishStart, to: clock.now)

        let timing = FilmTimingTelemetry(
            autoNegativeExposureEV: resolved.autoNegativeExposureEV,
            negativeExposureEV: resolved.negativeExposureEV,
            printerLightsRGB: printerLights,
            printContrast: resolved.printContrast,
            printSaturation: resolved.printSaturation,
            printStockFamily: resolved.printStockFamily,
            printStockName: resolved.printStockName,
            halationScale: resolved.halationScale,
            grainScale: resolved.grainScale,
            grainEnabled: resolved.grainEnabled,
            grainSeed: resolved.grainSeed,
            sceneIlluminantXY: resolved.sceneIlluminantXY,
            negativeFadeEnabled: resolved.negativeFadeEnabled,
            printFadeEnabled: resolved.printFadeEnabled,
            analysisMilliseconds: context.analysisMilliseconds,
            colorMathMilliseconds: colorMathMilliseconds,
            encodeMilliseconds: encodeMilliseconds,
            totalMilliseconds: totalMilliseconds
        )

        return FilmRenderOutput(
            stockID: stock.id,
            stockDisplayName: stock.displayName,
            printStockFamily: stock.printStock.family,
            printStockName: stock.printStock.name,
            printCurveLabel: stock.printCurveLabel,
            width: width,
            height: height,
            displayTexture: display,
            linearOutTexture: linearOut,
            cgImage: cgImage,
            encodedData: encodedData,
            analysis: analysis,
            timing: timing,
            renderMilliseconds: totalMilliseconds,
            metadata: metadata
        )
    }

    // MARK: Stage 2 — Light analysis (GPU reduction + exact radix median)

    /// Runs the `LightAnalysisReduce.metal` reduction on a linear sRGB texture.
    func analyzeLight(texture: MTLTexture, timing: FilmStockProfile.Timing) async throws -> LightAnalysisResult {
        let width = texture.width
        let height = texture.height
        let pixelCount = width * height
        guard pixelCount > 0 else {
            throw FilmPipelineError.invalidInput("Cannot analyze an empty frame.")
        }
        let groups = reductionGroupCount(pixelCount: pixelCount)
        let totalThreads = groups * 64
        let reduction = ReductionParams(
            info: SIMD4<UInt32>(UInt32(totalThreads), UInt32(pixelCount), 0, 0)
        )

        let lumaBuffer = try makeEmptyBuffer(length: pixelCount * MemoryLayout<Float>.stride)
        let partialsBuffer = try makeEmptyBuffer(length: totalThreads * MemoryLayout<LightAnalysisAccum>.stride)
        var config = LightAnalyzer.makeConfig(timing: timing, medianLuma: 0, pixelCount: pixelCount)

        // Pass 1: per-pixel luma + per-thread accumulators.
        let pixelCommandBuffer = try makeCommandBuffer()
        try encode1D(pixelCommandBuffer, kernel: FilmKernelName.lightPixel, groups: groups) { encoder in
            encoder.setTexture(texture, index: 0)
            encoder.setBuffer(lumaBuffer, offset: 0, index: 0)
            encoder.setBuffer(partialsBuffer, offset: 0, index: 1)
            bindUniform(config, to: encoder, index: 2)
            bindUniform(reduction, to: encoder, index: 3)
        }
        try await commitAndWait(pixelCommandBuffer)

        // Pass 2: exact 4-pass 8-bit radix selection for lower/upper median order statistics.
        let countsLo = try makeEmptyBuffer(length: 256 * MemoryLayout<UInt32>.stride)
        let countsHi = try makeEmptyBuffer(length: 256 * MemoryLayout<UInt32>.stride)
        let kLo = UInt32((pixelCount - 1) / 2)
        let kHi = UInt32(pixelCount / 2)
        var prefixLo: UInt32 = 0
        var prefixHi: UInt32 = 0
        var mask: UInt32 = 0

        for shift in stride(from: 24, through: 0, by: -8) {
            let shiftBits = UInt32(shift)
            let radixParams = RadixSelectParams(
                state: SIMD4<UInt32>(prefixLo, prefixHi, shiftBits, mask),
                grid: SIMD4<UInt32>(UInt32(totalThreads), UInt32(pixelCount), 0, 0)
            )
            let radixCommandBuffer = try makeCommandBuffer()
            guard let blit = radixCommandBuffer.makeBlitCommandEncoder() else {
                throw FilmPipelineError.encoderUnavailable
            }
            let clearRange = 0..<(256 * MemoryLayout<UInt32>.stride)
            blit.fill(buffer: countsLo, range: clearRange, value: 0)
            blit.fill(buffer: countsHi, range: clearRange, value: 0)
            blit.endEncoding()

            try encode1D(radixCommandBuffer, kernel: FilmKernelName.lightRadix, groups: groups) { encoder in
                encoder.setBuffer(lumaBuffer, offset: 0, index: 0)
                encoder.setBuffer(countsLo, offset: 0, index: 1)
                encoder.setBuffer(countsHi, offset: 0, index: 2)
                bindUniform(radixParams, to: encoder, index: 3)
            }
            try await commitAndWait(radixCommandBuffer)

            let loCounts = Self.readUInt32Buffer(countsLo, count: 256)
            let hiCounts = Self.readUInt32Buffer(countsHi, count: 256)
            let binLo = Self.selectRadixBin(loCounts, k: kLo)
            let binHi = Self.selectRadixBin(hiCounts, k: kHi)
            prefixLo |= binLo << shiftBits
            prefixHi |= binHi << shiftBits
            mask |= UInt32(0xFF) << shiftBits
        }

        let medianLuma = LightAnalyzer.medianFromKeys(lower: prefixLo, upper: prefixHi)
        config.medianAndCount = SIMD4<Float>(medianLuma, Float(pixelCount), 0, 0)
        let medianParams = MedianParams(median: SIMD4<Float>(medianLuma, 0, 0, 0))

        // Pass 3: backlight count with the known median + finalize scalars.
        let backlightPartials = try makeEmptyBuffer(length: totalThreads * MemoryLayout<Float>.stride)
        let resultBuffer = try makeEmptyBuffer(length: MemoryLayout<LightAnalysisResultUniform>.stride)
        let finalizeCommandBuffer = try makeCommandBuffer()
        try encode1D(finalizeCommandBuffer, kernel: FilmKernelName.lightBacklight, groups: groups) { encoder in
            encoder.setBuffer(lumaBuffer, offset: 0, index: 0)
            encoder.setBuffer(backlightPartials, offset: 0, index: 1)
            bindUniform(medianParams, to: encoder, index: 2)
            bindUniform(reduction, to: encoder, index: 3)
        }
        try encodeSingleThread(finalizeCommandBuffer, kernel: FilmKernelName.lightFinalize) { encoder in
            encoder.setBuffer(partialsBuffer, offset: 0, index: 0)
            encoder.setBuffer(backlightPartials, offset: 0, index: 1)
            encoder.setBuffer(resultBuffer, offset: 0, index: 2)
            bindUniform(config, to: encoder, index: 3)
            bindUniform(reduction, to: encoder, index: 4)
        }
        try await commitAndWait(finalizeCommandBuffer)

        let uniform = resultBuffer.contents().assumingMemoryBound(to: LightAnalysisResultUniform.self).pointee
        return LightAnalyzer.makeResult(from: uniform)
    }

    // MARK: Private GPU phases

    /// Steps 4 & 5 already applied; runs a single-result 2D kernel (input texture 0 → output texture 1).
    private func runSingleKernel2D(
        kernel: String,
        input: MTLTexture,
        outputFormat: MTLPixelFormat,
        configure: (MTLComputeCommandEncoder) -> Void
    ) async throws -> MTLTexture {
        let width = input.width
        let height = input.height
        let output = try texturePool.acquire(width: width, height: height, pixelFormat: outputFormat)
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: kernel, width: width, height: height) { encoder in
            encoder.setTexture(input, index: 0)
            encoder.setTexture(output, index: 1)
            configure(encoder)
        }
        try await commitAndWait(commandBuffer)
        return output
    }

    /// Step 6: halation excess → wide/core separable Gaussian blurs → red/orange scatter composite.
    private func applyHalationPhase(
        input: MTLTexture,
        params: HalationParams,
        sigmaWide: Double,
        sigmaCore: Double
    ) async throws -> MTLTexture {
        let width = input.width
        let height = input.height

        let excess = try texturePool.acquire(width: width, height: height, pixelFormat: .r32Float)
        let scratch = try texturePool.acquire(width: width, height: height, pixelFormat: .r32Float)
        let haloWide = try texturePool.acquire(width: width, height: height, pixelFormat: .r32Float)

        let wideKernel = makeGaussianKernel(sigma: sigmaWide)
        let wideWeights = try makeFloatBuffer(wideKernel.weights)
        let wideBlurParams = GaussianBlurParams(
            geometry: SIMD4<UInt32>(UInt32(width), UInt32(height), UInt32(wideKernel.radius), 0)
        )

        let wideCommandBuffer = try makeCommandBuffer()
        try encode2D(wideCommandBuffer, kernel: FilmKernelName.halationExcess, width: width, height: height) { encoder in
            encoder.setTexture(input, index: 0)
            encoder.setTexture(excess, index: 1)
            bindUniform(params, to: encoder, index: 0)
        }
        try encode2D(wideCommandBuffer, kernel: FilmKernelName.blurR32H, width: width, height: height) { encoder in
            encoder.setTexture(excess, index: 0)
            encoder.setTexture(scratch, index: 1)
            encoder.setBuffer(wideWeights, offset: 0, index: 0)
            bindUniform(wideBlurParams, to: encoder, index: 1)
        }
        try encode2D(wideCommandBuffer, kernel: FilmKernelName.blurR32V, width: width, height: height) { encoder in
            encoder.setTexture(scratch, index: 0)
            encoder.setTexture(haloWide, index: 1)
            encoder.setBuffer(wideWeights, offset: 0, index: 0)
            bindUniform(wideBlurParams, to: encoder, index: 1)
        }
        try await commitAndWait(wideCommandBuffer)
        texturePool.recycle(scratch)

        let coreKernel = makeGaussianKernel(sigma: sigmaCore)
        let coreBlurred: Bool
        let haloCore: MTLTexture
        if coreKernel.radius > 0 {
            let coreScratch = try texturePool.acquire(width: width, height: height, pixelFormat: .r32Float)
            let coreOutput = try texturePool.acquire(width: width, height: height, pixelFormat: .r32Float)
            let coreWeights = try makeFloatBuffer(coreKernel.weights)
            let coreBlurParams = GaussianBlurParams(
                geometry: SIMD4<UInt32>(UInt32(width), UInt32(height), UInt32(coreKernel.radius), 0)
            )
            let coreCommandBuffer = try makeCommandBuffer()
            try encode2D(coreCommandBuffer, kernel: FilmKernelName.blurR32H, width: width, height: height) { encoder in
                encoder.setTexture(excess, index: 0)
                encoder.setTexture(coreScratch, index: 1)
                encoder.setBuffer(coreWeights, offset: 0, index: 0)
                bindUniform(coreBlurParams, to: encoder, index: 1)
            }
            try encode2D(coreCommandBuffer, kernel: FilmKernelName.blurR32V, width: width, height: height) { encoder in
                encoder.setTexture(coreScratch, index: 0)
                encoder.setTexture(coreOutput, index: 1)
                encoder.setBuffer(coreWeights, offset: 0, index: 0)
                bindUniform(coreBlurParams, to: encoder, index: 1)
            }
            try await commitAndWait(coreCommandBuffer)
            texturePool.recycle(coreScratch)
            haloCore = coreOutput
            coreBlurred = true
        } else {
            haloCore = excess
            coreBlurred = false
        }

        let output = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        let compositeCommandBuffer = try makeCommandBuffer()
        try encode2D(compositeCommandBuffer, kernel: FilmKernelName.halationComposite, width: width, height: height) { encoder in
            encoder.setTexture(input, index: 0)
            encoder.setTexture(haloWide, index: 1)
            encoder.setTexture(haloCore, index: 2)
            encoder.setTexture(output, index: 3)
            bindUniform(params, to: encoder, index: 0)
        }
        try await commitAndWait(compositeCommandBuffer)

        if coreBlurred {
            texturePool.recycle(haloCore)
        }
        texturePool.recycle(excess)
        texturePool.recycle(haloWide)
        return output
    }

    /// Steps 7 & 8: logistic negative H&D curves + DIR edge adjacency + interlayer coupling.
    private func applyNegativeDIRPhase(
        exposed: MTLTexture,
        negativeParams: NegativeCurveParams,
        dirParams: DirCouplerParams,
        edgeSigmaPx: Double
    ) async throws -> MTLTexture {
        let density = try await runSingleKernel2D(
            kernel: FilmKernelName.negativeCurve,
            input: exposed,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(negativeParams, to: encoder, index: 0)
        }
        let coupled = try await applyDIRPhase(
            density: density,
            dirParams: dirParams,
            edgeSigmaPx: edgeSigmaPx
        )
        texturePool.recycle(density)
        return coupled
    }

    /// Step 8 applied to an existing negative density texture (keeps `density` alive; caller recycles).
    private func applyDIRPhase(
        density: MTLTexture,
        dirParams: DirCouplerParams,
        edgeSigmaPx: Double
    ) async throws -> MTLTexture {
        let width = density.width
        let height = density.height
        let edgeStrength = dirParams.options.x
        var blurred = density
        var didBlur = false

        if edgeStrength != 0 {
            let sigma = max(edgeSigmaPx, 1e-3)
            let kernel = makeGaussianKernel(sigma: sigma)
            if kernel.radius > 0 {
                let scratch = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
                let blurOutput = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
                let weights = try makeFloatBuffer(kernel.weights)
                let blurParams = GaussianBlurParams(
                    geometry: SIMD4<UInt32>(UInt32(width), UInt32(height), UInt32(kernel.radius), 0)
                )
                let blurCommandBuffer = try makeCommandBuffer()
                try encode2D(blurCommandBuffer, kernel: FilmKernelName.blurRGBH, width: width, height: height) { encoder in
                    encoder.setTexture(density, index: 0)
                    encoder.setTexture(scratch, index: 1)
                    encoder.setBuffer(weights, offset: 0, index: 0)
                    bindUniform(blurParams, to: encoder, index: 1)
                }
                try encode2D(blurCommandBuffer, kernel: FilmKernelName.blurRGBV, width: width, height: height) { encoder in
                    encoder.setTexture(scratch, index: 0)
                    encoder.setTexture(blurOutput, index: 1)
                    encoder.setBuffer(weights, offset: 0, index: 0)
                    bindUniform(blurParams, to: encoder, index: 1)
                }
                try await commitAndWait(blurCommandBuffer)
                texturePool.recycle(scratch)
                blurred = blurOutput
                didBlur = true
            }
        }

        let output = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: FilmKernelName.dirInterlayer, width: width, height: height) { encoder in
            encoder.setTexture(density, index: 0)
            encoder.setTexture(blurred, index: 1)
            encoder.setTexture(output, index: 2)
            bindUniform(dirParams, to: encoder, index: 0)
        }
        try await commitAndWait(commandBuffer)
        if didBlur {
            texturePool.recycle(blurred)
        }
        return output
    }

    /// Step 9: negative-density physical grain with deterministic clumped noise.
    private func applyGrainPhase(
        density: MTLTexture,
        params: GrainParams,
        clumpSigma: Float
    ) async throws -> MTLTexture {
        let width = density.width
        let height = density.height
        let pixelCount = width * height

        let rawNoise = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        let noiseCommandBuffer = try makeCommandBuffer()
        try encode2D(noiseCommandBuffer, kernel: FilmKernelName.grainSeed, width: width, height: height) { encoder in
            encoder.setTexture(rawNoise, index: 0)
            bindUniform(params, to: encoder, index: 0)
        }

        let finalNoise: MTLTexture
        let clumped = clumpSigma > 0.05
        var clumpScratch: MTLTexture?
        if clumped {
            let scratch = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
            clumpScratch = scratch
            let clumpedNoise = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
            let kernel = makeGaussianKernel(sigma: Double(clumpSigma))
            let weights = try makeFloatBuffer(kernel.weights)
            let blurParams = GaussianBlurParams(
                geometry: SIMD4<UInt32>(UInt32(width), UInt32(height), UInt32(kernel.radius), 1)
            )
            try encode2D(noiseCommandBuffer, kernel: FilmKernelName.blurRGBH, width: width, height: height) { encoder in
                encoder.setTexture(rawNoise, index: 0)
                encoder.setTexture(scratch, index: 1)
                encoder.setBuffer(weights, offset: 0, index: 0)
                bindUniform(blurParams, to: encoder, index: 1)
            }
            try encode2D(noiseCommandBuffer, kernel: FilmKernelName.blurRGBV, width: width, height: height) { encoder in
                encoder.setTexture(scratch, index: 0)
                encoder.setTexture(clumpedNoise, index: 1)
                encoder.setBuffer(weights, offset: 0, index: 0)
                bindUniform(blurParams, to: encoder, index: 1)
            }
            finalNoise = clumpedNoise
        } else {
            finalNoise = rawNoise
        }
        try await commitAndWait(noiseCommandBuffer)
        if let clumpScratch {
            texturePool.recycle(clumpScratch)
        }
        if clumped {
            texturePool.recycle(rawNoise)
        }

        // Clump-normalization statistics: population mean + std per channel.
        let groups = reductionGroupCount(pixelCount: pixelCount)
        let totalThreads = groups * 64
        let reduction = ReductionParams(info: SIMD4<UInt32>(UInt32(totalThreads), UInt32(pixelCount), 0, 0))
        let statsPartials = try makeEmptyBuffer(length: totalThreads * MemoryLayout<GrainStatsPartial>.stride)
        let statsResult = try makeEmptyBuffer(length: MemoryLayout<GrainStatsResult>.stride)
        let statsCommandBuffer = try makeCommandBuffer()
        try encode1D(statsCommandBuffer, kernel: FilmKernelName.grainStats, groups: groups) { encoder in
            encoder.setTexture(finalNoise, index: 0)
            encoder.setBuffer(statsPartials, offset: 0, index: 0)
            bindUniform(reduction, to: encoder, index: 1)
        }
        try encodeSingleThread(statsCommandBuffer, kernel: FilmKernelName.grainStatsFinalize) { encoder in
            encoder.setBuffer(statsPartials, offset: 0, index: 0)
            encoder.setBuffer(statsResult, offset: 0, index: 1)
            bindUniform(reduction, to: encoder, index: 2)
        }
        try await commitAndWait(statsCommandBuffer)

        let output = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        let applyCommandBuffer = try makeCommandBuffer()
        try encode2D(applyCommandBuffer, kernel: FilmKernelName.grainApply, width: width, height: height) { encoder in
            encoder.setTexture(density, index: 0)
            encoder.setTexture(finalNoise, index: 1)
            encoder.setTexture(output, index: 2)
            bindUniform(params, to: encoder, index: 0)
            encoder.setBuffer(statsResult, offset: 0, index: 1)
        }
        try await commitAndWait(applyCommandBuffer)
        texturePool.recycle(finalNoise)
        return output
    }

    /// Step 10: negative fade kernel.
    private func applyNegativeFadePhase(density: MTLTexture, params: NegativeFadeParams) async throws -> MTLTexture {
        try await runSingleKernel2D(
            kernel: FilmKernelName.negativeFade,
            input: density,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(params, to: encoder, index: 0)
        }
    }

    /// Automatic printer-light reduction from the faded negative density (Step 3b).
    private func computeAutoPrinterLights(
        density: MTLTexture,
        timing: FilmStockProfile.Timing,
        pixelCount: Int
    ) async throws -> SIMD3<Float> {
        let groups = reductionGroupCount(pixelCount: pixelCount)
        let totalThreads = groups * 64
        let reduction = ReductionParams(info: SIMD4<UInt32>(UInt32(totalThreads), UInt32(pixelCount), 0, 0))
        let partials = try makeEmptyBuffer(length: totalThreads * MemoryLayout<PrinterStatsPartial>.stride)
        let resultBuffer = try makeEmptyBuffer(length: MemoryLayout<PrinterStatsResult>.stride)
        let commandBuffer = try makeCommandBuffer()
        try encode1D(commandBuffer, kernel: FilmKernelName.printerStats, groups: groups) { encoder in
            encoder.setTexture(density, index: 0)
            encoder.setBuffer(partials, offset: 0, index: 0)
            bindUniform(reduction, to: encoder, index: 1)
        }
        try encodeSingleThread(commandBuffer, kernel: FilmKernelName.printerStatsFinalize) { encoder in
            encoder.setBuffer(partials, offset: 0, index: 0)
            encoder.setBuffer(resultBuffer, offset: 0, index: 1)
            bindUniform(reduction, to: encoder, index: 2)
        }
        try await commitAndWait(commandBuffer)
        let stats = resultBuffer.contents().assumingMemoryBound(to: PrinterStatsResult.self).pointee
        return LabTimingEngine.resolveAutoPrinterLights(stats: stats, timing: timing)
    }

    /// Step 13: viewing surround gamma, projection flare, and black-point tightening.
    private func applyViewingPhase(
        transmittance: MTLTexture,
        viewing: FilmStockProfile.Viewing,
        params: ViewingParams
    ) async throws -> MTLTexture {
        let width = transmittance.width
        let height = transmittance.height
        let pixelCount = width * height
        let flare = params.config.y

        let viewed = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)

        if flare > 0 {
            let sigmaView = max(viewing.flareBlurFraction * Double(width), 0.5)
            let kernel = makeGaussianKernel(sigma: sigmaView)
            let weights = try makeFloatBuffer(kernel.weights)
            let blurParams = GaussianBlurParams(
                geometry: SIMD4<UInt32>(UInt32(width), UInt32(height), UInt32(kernel.radius), 0)
            )
            let blurHorizontal = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
            let blurVertical = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)

            let groups = reductionGroupCount(pixelCount: pixelCount)
            let totalThreads = groups * 64
            let reduction = ReductionParams(info: SIMD4<UInt32>(UInt32(totalThreads), UInt32(pixelCount), 0, 0))
            let meanPartials = try makeEmptyBuffer(length: totalThreads * MemoryLayout<SIMD4<Float>>.stride)
            let meanBuffer = try makeEmptyBuffer(length: MemoryLayout<SIMD4<Float>>.stride)

            let prepareCommandBuffer = try makeCommandBuffer()
            try encode1D(prepareCommandBuffer, kernel: FilmKernelName.viewingMeanPartials, groups: groups) { encoder in
                encoder.setTexture(transmittance, index: 0)
                encoder.setBuffer(meanPartials, offset: 0, index: 0)
                bindUniform(params, to: encoder, index: 1)
                bindUniform(reduction, to: encoder, index: 2)
            }
            try encodeSingleThread(prepareCommandBuffer, kernel: FilmKernelName.viewingMeanFinalize) { encoder in
                encoder.setBuffer(meanPartials, offset: 0, index: 0)
                encoder.setBuffer(meanBuffer, offset: 0, index: 1)
                bindUniform(reduction, to: encoder, index: 2)
            }
            try encode2D(prepareCommandBuffer, kernel: FilmKernelName.viewingBlurH, width: width, height: height) { encoder in
                encoder.setTexture(transmittance, index: 0)
                encoder.setTexture(blurHorizontal, index: 1)
                encoder.setBuffer(weights, offset: 0, index: 0)
                bindUniform(blurParams, to: encoder, index: 1)
                bindUniform(params, to: encoder, index: 2)
            }
            try encode2D(prepareCommandBuffer, kernel: FilmKernelName.blurRGBV, width: width, height: height) { encoder in
                encoder.setTexture(blurHorizontal, index: 0)
                encoder.setTexture(blurVertical, index: 1)
                encoder.setBuffer(weights, offset: 0, index: 0)
                bindUniform(blurParams, to: encoder, index: 1)
            }
            try await commitAndWait(prepareCommandBuffer)
            texturePool.recycle(blurHorizontal)

            let compositeCommandBuffer = try makeCommandBuffer()
            try encode2D(compositeCommandBuffer, kernel: FilmKernelName.viewingComposite, width: width, height: height) { encoder in
                encoder.setTexture(transmittance, index: 0)
                encoder.setTexture(blurVertical, index: 1)
                encoder.setTexture(viewed, index: 2)
                encoder.setBuffer(meanBuffer, offset: 0, index: 0)
                bindUniform(params, to: encoder, index: 1)
            }
            try await commitAndWait(compositeCommandBuffer)
            texturePool.recycle(blurVertical)
            return viewed
        }

        // No projection flare: composite ignores the blur texture and mean buffer.
        let dummyMean = try makeEmptyBuffer(length: MemoryLayout<SIMD4<Float>>.stride)
        let compositeCommandBuffer = try makeCommandBuffer()
        try encode2D(compositeCommandBuffer, kernel: FilmKernelName.viewingComposite, width: width, height: height) { encoder in
            encoder.setTexture(transmittance, index: 0)
            encoder.setTexture(transmittance, index: 1)
            encoder.setTexture(viewed, index: 2)
            encoder.setBuffer(dummyMean, offset: 0, index: 0)
            bindUniform(params, to: encoder, index: 1)
        }
        try await commitAndWait(compositeCommandBuffer)
        return viewed
    }

    // MARK: Internal stage-parity entry points (FilmV2ColorMathTests)

    /// Creates a standalone linear-sRGB input texture (`rgba32Float`, shared) for tests and
    /// Stage 6 handoff. Nonisolated so callers can allocate inputs without actor state.
    nonisolated func makeLinearTexture(rgb: [Float], width: Int, height: Int) throws -> MTLTexture {
        guard width > 0, height > 0, rgb.count == width * height * 3 else {
            throw FilmPipelineError.invalidInput("RGB buffer does not match \(width)×\(height)×3.")
        }
        guard let device = MTLCreateSystemDefaultDevice() else {
            throw FilmPipelineError.metalUnavailable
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
            throw FilmPipelineError.textureAllocationFailed
        }
        try FilmPipeline.fillRGBTexture(texture, rgb: rgb)
        return texture
    }

    func runCAT16Stage(
        inputRGB: [Float],
        width: Int,
        height: Int,
        sceneXY: SIMD2<Float>,
        balanceKelvin: Float,
        degreeFactor: Float,
        adaptingLuminance: Float
    ) async throws -> [Float] {
        defer { texturePool.drain() }
        let input = try writeRGBTexture(inputRGB, width: width, height: height)
        let params = LabTimingEngine.cat16Params(
            sceneXY: sceneXY,
            balanceKelvin: balanceKelvin,
            degreeFactor: degreeFactor,
            adaptingLuminance: adaptingLuminance
        )
        let output = try await runSingleKernel2D(
            kernel: FilmKernelName.cat16,
            input: input,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(params, to: encoder, index: 0)
        }
        return try readRGB(output)
    }

    func runVirtualExposureStage(
        inputRGB: [Float],
        width: Int,
        height: Int,
        deltaEV: Float,
        clipLevel: Float,
        neutralizeStrength: Float,
        headroom: Float
    ) async throws -> (neutralized: [Float], exposed: [Float]) {
        defer { texturePool.drain() }
        let input = try writeRGBTexture(inputRGB, width: width, height: height)
        let uniforms = FilmUniforms(
            dimensions: SIMD4<UInt32>(UInt32(width), UInt32(height), 0, 0),
            sensor: SIMD4<Float>(clipLevel, neutralizeStrength, headroom, deltaEV),
            flags: SIMD4<UInt32>(0, 0, 0, 0),
            frame: SIMD4<Float>(Float(width), Float(height), 0, 0)
        )
        let neutralizedTexture = try await runSingleKernel2D(
            kernel: FilmKernelName.neutralize,
            input: input,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(uniforms, to: encoder, index: 0)
        }
        let neutralized = try readRGB(neutralizedTexture)
        let exposedTexture = try await runSingleKernel2D(
            kernel: FilmKernelName.virtualExposure,
            input: neutralizedTexture,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(uniforms, to: encoder, index: 0)
        }
        let exposed = try readRGB(exposedTexture)
        return (neutralized, exposed)
    }

    func runHalationStage(
        inputRGB: [Float],
        width: Int,
        height: Int,
        halation: FilmStockProfile.Halation,
        scale: Float = 1.0
    ) async throws -> [Float] {
        defer { texturePool.drain() }
        let params = LabTimingEngine.halationParams(from: halation, scale: scale)
        guard params.config.y > 0 else {
            return inputRGB.map { max($0, 0) }
        }
        let input = try writeRGBTexture(inputRGB, width: width, height: height)
        let sigmas = halationSigmas(radiusFraction: halation.radiusFraction, width: width)
        let output = try await applyHalationPhase(
            input: input,
            params: params,
            sigmaWide: sigmas.wide,
            sigmaCore: sigmas.core
        )
        return try readRGB(output)
    }

    func runNegativeCurveStage(
        exposureRGB: [Float],
        width: Int,
        height: Int,
        params: NegativeCurveParams
    ) async throws -> [Float] {
        defer { texturePool.drain() }
        let input = try writeRGBTexture(exposureRGB, width: width, height: height)
        let output = try await runSingleKernel2D(
            kernel: FilmKernelName.negativeCurve,
            input: input,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(params, to: encoder, index: 0)
        }
        return try readRGB(output)
    }

    func runNegativeDIRStage(
        exposureRGB: [Float],
        width: Int,
        height: Int,
        negative: FilmStockProfile.NegativeCurve,
        dir: FilmStockProfile.DirCoupler
    ) async throws -> (beforeDir: [Float], afterDir: [Float]) {
        defer { texturePool.drain() }
        let input = try writeRGBTexture(exposureRGB, width: width, height: height)
        let negativeParams = LabTimingEngine.negativeCurveParams(from: negative)
        let dirParams = LabTimingEngine.dirCouplerParams(from: dir, negative: negative)
        let density = try await runSingleKernel2D(
            kernel: FilmKernelName.negativeCurve,
            input: input,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(negativeParams, to: encoder, index: 0)
        }
        let before = try readRGB(density)
        let coupled = try await applyDIRPhase(
            density: density,
            dirParams: dirParams,
            edgeSigmaPx: dir.edgeSigmaPx
        )
        let after = try readRGB(coupled)
        return (before, after)
    }

    func runGrainStage(
        densityRGB: [Float],
        width: Int,
        height: Int,
        grain: FilmStockProfile.Grain,
        seed: UInt32,
        grainScale: Float
    ) async throws -> [Float] {
        defer { texturePool.drain() }
        guard grainScale > 0 else {
            return densityRGB
        }
        let input = try writeRGBTexture(densityRGB, width: width, height: height)
        let params = LabTimingEngine.grainParams(
            from: grain,
            seed: seed,
            grainScale: grainScale,
            width: width,
            height: height
        )
        let output = try await applyGrainPhase(
            density: input,
            params: params,
            clumpSigma: max(Float(grain.clumpSigmaPx), 1e-3)
        )
        return try readRGB(output)
    }

    func runPrintStage(
        densityRGB: [Float],
        width: Int,
        height: Int,
        printStock: FilmStockProfile.PrintStock,
        printerLights: SIMD3<Float>,
        contrast: Float = 1.0
    ) async throws -> (printDensity: [Float], transmittance: [Float]) {
        defer { texturePool.drain() }
        let input = try writeRGBTexture(densityRGB, width: width, height: height)
        let params = LabTimingEngine.printCurveParams(
            from: printStock,
            printerLights: printerLights,
            contrast: contrast
        )
        let dense = try await runSingleKernel2D(
            kernel: FilmKernelName.printDensity,
            input: input,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(params, to: encoder, index: 0)
        }
        let printDensity = try readRGB(dense)
        let transTexture = try await runSingleKernel2D(
            kernel: FilmKernelName.printTransmittance,
            input: dense,
            outputFormat: .rgba32Float
        ) { _ in }
        let transmittance = try readRGB(transTexture)
        return (printDensity, transmittance)
    }

    func runPrintFadeStage(
        printDensityRGB: [Float],
        width: Int,
        height: Int,
        printFade: FilmStockProfile.PrintFade
    ) async throws -> (fadedDensity: [Float], transmittance: [Float]) {
        defer { texturePool.drain() }
        let input = try writeRGBTexture(printDensityRGB, width: width, height: height)
        let params = LabTimingEngine.printFadeParams(from: printFade, enabled: printFade.enabled)
        let fadedTex = try await runSingleKernel2D(
            kernel: FilmKernelName.printFade,
            input: input,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(params, to: encoder, index: 0)
        }
        let fadedDensity = try readRGB(fadedTex)
        let transTexture = try await runSingleKernel2D(
            kernel: FilmKernelName.printTransmittance,
            input: fadedTex,
            outputFormat: .rgba32Float
        ) { _ in }
        let transmittance = try readRGB(transTexture)
        return (fadedDensity, transmittance)
    }

    func runViewingStage(
        transmittanceRGB: [Float],
        width: Int,
        height: Int,
        viewing: FilmStockProfile.Viewing
    ) async throws -> [Float] {
        defer { texturePool.drain() }
        let input = try writeRGBTexture(transmittanceRGB, width: width, height: height)
        let params = LabTimingEngine.viewingParams(from: viewing)
        let output = try await applyViewingPhase(transmittance: input, viewing: viewing, params: params)
        return try readRGB(output)
    }

    func runHuntStage(
        linearRGB: [Float],
        width: Int,
        height: Int,
        perceptual: FilmStockProfile.Perceptual,
        saturation: Float
    ) async throws -> [Float] {
        defer { texturePool.drain() }
        let input = try writeRGBTexture(linearRGB, width: width, height: height)
        let params = LabTimingEngine.perceptualParams(from: perceptual, saturation: saturation)
        let output = try await runSingleKernel2D(
            kernel: FilmKernelName.hunt,
            input: input,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(params, to: encoder, index: 0)
        }
        return try readRGB(output)
    }

    func runExportStage(
        linearRGB: [Float],
        width: Int,
        height: Int,
        export: FilmStockProfile.Export
    ) async throws -> (linearOut: [Float], displaySRGB: [Float]) {
        defer { texturePool.drain() }
        let input = try writeRGBTexture(linearRGB, width: width, height: height)
        let params = LabTimingEngine.exportParams(from: export)
        let linearOutTexture = try await runSingleKernel2D(
            kernel: FilmKernelName.exportLinear,
            input: input,
            outputFormat: .rgba32Float
        ) { encoder in
            bindUniform(params, to: encoder, index: 0)
        }
        let linearOut = try readRGB(linearOutTexture)
        let displayTexture = try await runSingleKernel2D(
            kernel: FilmKernelName.srgbEncode,
            input: linearOutTexture,
            outputFormat: .rgba16Float
        ) { _ in }
        guard let display = Self.readDisplayRGB(from: displayTexture) else {
            throw FilmPipelineError.renderFailed("Unable to read back stage display texture.")
        }
        return (linearOut, display)
    }

    // MARK: Texture & buffer helpers

    private func writeRGBTexture(_ rgb: [Float], width: Int, height: Int) throws -> MTLTexture {
        guard width > 0, height > 0, rgb.count == width * height * 3 else {
            throw FilmPipelineError.invalidInput("RGB buffer does not match \(width)×\(height)×3.")
        }
        let texture = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        try fillRGBTexture(texture, rgb: rgb)
        return texture
    }

    private func fillRGBTexture(_ texture: MTLTexture, rgb: [Float]) throws {
        try FilmPipeline.fillRGBTexture(texture, rgb: rgb)
    }

    private static func fillRGBTexture(_ texture: MTLTexture, rgb: [Float]) throws {
        let width = texture.width
        let height = texture.height
        guard rgb.count == width * height * 3 else {
            throw FilmPipelineError.invalidInput("RGB buffer does not match texture dimensions.")
        }
        var rgba = [Float](repeating: 1.0, count: width * height * 4)
        for index in 0..<(width * height) {
            rgba[index * 4] = rgb[index * 3]
            rgba[index * 4 + 1] = rgb[index * 3 + 1]
            rgba[index * 4 + 2] = rgb[index * 3 + 2]
        }
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )
        let copied: Bool = rgba.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.replace(
                region: region,
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: width * 4 * MemoryLayout<Float>.stride
            )
            return true
        }
        guard copied else {
            throw FilmPipelineError.renderFailed("Unable to upload RGB pixels to a Metal texture.")
        }
    }

    private func readRGB(_ texture: MTLTexture) throws -> [Float] {
        guard let pixels = Self.readFloatRGBA(texture) else {
            throw FilmPipelineError.renderFailed("Unable to read back GPU texture.")
        }
        let pixelCount = texture.width * texture.height
        var output = [Float]()
        output.reserveCapacity(pixelCount * 3)
        for index in 0..<pixelCount {
            output.append(pixels[index * 4])
            output.append(pixels[index * 4 + 1])
            output.append(pixels[index * 4 + 2])
        }
        return output
    }

    private func makeEmptyBuffer(length: Int) throws -> MTLBuffer {
        guard let buffer = device.makeBuffer(length: max(length, 16), options: .storageModeShared) else {
            throw FilmPipelineError.bufferAllocationFailed
        }
        return buffer
    }

    private func makeFloatBuffer(_ values: [Float]) throws -> MTLBuffer {
        let length = max(values.count * MemoryLayout<Float>.stride, 16)
        guard let buffer = device.makeBuffer(length: length, options: .storageModeShared) else {
            throw FilmPipelineError.bufferAllocationFailed
        }
        values.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                buffer.contents().copyMemory(from: base, byteCount: values.count * MemoryLayout<Float>.stride)
            }
        }
        return buffer
    }

    // MARK: Command encoding

    private func makeCommandBuffer() throws -> MTLCommandBuffer {
        guard let buffer = commandQueue.makeCommandBuffer() else {
            throw FilmPipelineError.commandBufferFailed("Unable to allocate a command buffer.")
        }
        return buffer
    }

    private func commitAndWait(_ commandBuffer: MTLCommandBuffer) async throws {
        // Shared Stage 9B-Fix-2D helper: hard timeout + full status/error check on every Film V2
        // command buffer (never leaves a continuation unresumed on a GPU stall/timeout).
        do {
            _ = try await commitAndAwaitMetalCommandBuffer(
                commandBuffer,
                timeoutSeconds: OpticalPipeline.commandBufferTimeoutSeconds,
                label: "film"
            )
        } catch let failure as MetalCommandBufferFailure {
            throw FilmPipelineError.commandBufferFailed(failure.localizedDescription)
        }
    }

    private func pipelineState(_ kernel: String) throws -> MTLComputePipelineState {
        guard let state = pipelines[kernel] else {
            throw FilmPipelineError.functionMissing(kernel)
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
            throw FilmPipelineError.encoderUnavailable
        }
        encoder.setComputePipelineState(state)
        configure(encoder)
        let groupWidth = 16
        let groupHeight = 16
        let groups = MTLSize(
            width: (width + groupWidth - 1) / groupWidth,
            height: (height + groupHeight - 1) / groupHeight,
            depth: 1
        )
        let threads = MTLSize(width: groupWidth, height: groupHeight, depth: 1)
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threads)
        encoder.endEncoding()
    }

    private func encode1D(
        _ commandBuffer: MTLCommandBuffer,
        kernel: String,
        groups: Int,
        configure: (MTLComputeCommandEncoder) -> Void
    ) throws {
        let state = try pipelineState(kernel)
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw FilmPipelineError.encoderUnavailable
        }
        encoder.setComputePipelineState(state)
        configure(encoder)
        encoder.dispatchThreadgroups(
            MTLSize(width: max(groups, 1), height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1)
        )
        encoder.endEncoding()
    }

    private func encodeSingleThread(
        _ commandBuffer: MTLCommandBuffer,
        kernel: String,
        configure: (MTLComputeCommandEncoder) -> Void
    ) throws {
        let state = try pipelineState(kernel)
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw FilmPipelineError.encoderUnavailable
        }
        encoder.setComputePipelineState(state)
        configure(encoder)
        encoder.dispatchThreadgroups(
            MTLSize(width: 1, height: 1, depth: 1),
            threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1)
        )
        encoder.endEncoding()
    }

    // MARK: Readback helpers (nonisolated so FilmRenderOutput can decode pixels)

    /// Reads an `rgba32Float` texture into interleaved RGBA floats.
    static func readFloatRGBA(_ texture: MTLTexture) -> [Float]? {
        guard texture.pixelFormat == .rgba32Float else { return nil }
        let width = texture.width
        let height = texture.height
        var pixels = [Float](repeating: 0, count: width * height * 4)
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )
        let ok: Bool = pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.getBytes(base, bytesPerRow: width * 4 * MemoryLayout<Float>.stride, from: region, mipmapLevel: 0)
            return true
        }
        return ok ? pixels : nil
    }

    /// Reads an `rgba32Float` texture into row-major RGB floats.
    static func readFloatRGB(from texture: MTLTexture) -> [Float]? {
        guard let pixels = readFloatRGBA(texture) else { return nil }
        let pixelCount = texture.width * texture.height
        var output = [Float]()
        output.reserveCapacity(pixelCount * 3)
        for index in 0..<pixelCount {
            output.append(pixels[index * 4])
            output.append(pixels[index * 4 + 1])
            output.append(pixels[index * 4 + 2])
        }
        return output
    }

    /// Reads an `rgba16Float` display texture into row-major RGB floats.
    static func readDisplayRGB(from texture: MTLTexture) -> [Float]? {
        if texture.pixelFormat == .rgba32Float {
            return readFloatRGB(from: texture)
        }
        guard texture.pixelFormat == .rgba16Float else { return nil }
        let width = texture.width
        let height = texture.height
        var halfBits = [UInt16](repeating: 0, count: width * height * 4)
        let region = MTLRegion(
            origin: MTLOrigin(x: 0, y: 0, z: 0),
            size: MTLSize(width: width, height: height, depth: 1)
        )
        let ok: Bool = halfBits.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.getBytes(base, bytesPerRow: width * 4 * MemoryLayout<UInt16>.stride, from: region, mipmapLevel: 0)
            return true
        }
        guard ok else { return nil }
        let pixelCount = width * height
        var output = [Float]()
        output.reserveCapacity(pixelCount * 3)
        for index in 0..<pixelCount {
            let offset = index * 4
            // Stage 9A P0: display-encoded sRGB is a finite [0, 1] signal. Unpack IEEE-754 binary16
            // with `Float16(bitPattern:)` and sanitize before any CGImage / HEIC encoding.
            output.append(Self.sanitizedDisplayValue(Float(Float16(bitPattern: halfBits[offset]))))
            output.append(Self.sanitizedDisplayValue(Float(Float16(bitPattern: halfBits[offset + 1]))))
            output.append(Self.sanitizedDisplayValue(Float(Float16(bitPattern: halfBits[offset + 2]))))
        }
        return output
    }

    /// Clamps an unpacked display-encoded half-float sample to a finite `[0, 1]` value.
    static func sanitizedDisplayValue(_ value: Float) -> Float {
        guard value.isFinite else {
            return value > 0 ? 1.0 : 0.0
        }
        return min(max(value, 0.0), 1.0)
    }

    private static func readUInt32Buffer(_ buffer: MTLBuffer, count: Int) -> [UInt32] {
        let pointer = buffer.contents().assumingMemoryBound(to: UInt32.self)
        return Array(UnsafeBufferPointer(start: pointer, count: count))
    }

    private static func selectRadixBin(_ counts: [UInt32], k: UInt32) -> UInt32 {
        var cumulative: UInt32 = 0
        for bin in 0..<counts.count {
            let next = cumulative &+ counts[bin]
            if k < next {
                return UInt32(bin)
            }
            cumulative = next
        }
        return UInt32(max(counts.count - 1, 0))
    }
}

// MARK: - File-private helpers & kernel names

private enum FilmKernelName {
    static let lightPixel = "lightAnalysisPixelKernel"
    static let lightRadix = "lightAnalysisRadixCountKernel"
    static let lightBacklight = "lightAnalysisBacklightKernel"
    static let lightFinalize = "lightAnalysisFinalizeKernel"
    static let cat16 = "cat16Kernel"
    static let neutralize = "sensorNeutralizeKernel"
    static let virtualExposure = "virtualExposureKernel"
    static let halationExcess = "halationExcessKernel"
    static let blurR32H = "gaussianBlurR32H_Kernel"
    static let blurR32V = "gaussianBlurR32V_Kernel"
    static let halationComposite = "halationCompositeKernel"
    static let negativeCurve = "negativeCurveKernel"
    static let blurRGBH = "gaussianBlurRGBH_Kernel"
    static let blurRGBV = "gaussianBlurRGBV_Kernel"
    static let dirInterlayer = "dirInterlayerKernel"
    static let grainSeed = "grainSeedKernel"
    static let grainStats = "grainStatsKernel"
    static let grainStatsFinalize = "grainStatsFinalizeKernel"
    static let grainApply = "grainApplyKernel"
    static let negativeFade = "negativeFadeKernel"
    static let printerStats = "printerLightStatsKernel"
    static let printerStatsFinalize = "printerLightStatsFinalizeKernel"
    static let printDensity = "printDensityKernel"
    static let printFade = "printFadeKernel"
    static let printTransmittance = "printTransmittanceKernel"
    static let viewingMeanPartials = "viewingMeanPartialsKernel"
    static let viewingMeanFinalize = "viewingMeanFinalizeKernel"
    static let viewingBlurH = "viewingBlurHKernel"
    static let viewingComposite = "viewingCompositeKernel"
    static let hunt = "huntOklabKernel"
    static let exportLinear = "exportLinearKernel"
    static let srgbEncode = "srgbEncodeKernel"

    static let all: [String] = [
        lightPixel, lightRadix, lightBacklight, lightFinalize,
        cat16, neutralize, virtualExposure,
        halationExcess, blurR32H, blurR32V, halationComposite,
        negativeCurve, blurRGBH, blurRGBV, dirInterlayer,
        grainSeed, grainStats, grainStatsFinalize, grainApply,
        negativeFade, printerStats, printerStatsFinalize,
        printDensity, printFade, printTransmittance,
        viewingMeanPartials, viewingMeanFinalize, viewingBlurH, viewingComposite,
        hunt, exportLinear, srgbEncode
    ]
}

private func bindUniform<T>(_ value: T, to encoder: MTLComputeCommandEncoder, index: Int) {
    var copy = value
    withUnsafePointer(to: &copy) { pointer in
        encoder.setBytes(UnsafeRawPointer(pointer), length: MemoryLayout<T>.stride, index: index)
    }
}

private func reductionGroupCount(pixelCount: Int) -> Int {
    max(1, min(64, (pixelCount + 63) / 64))
}

private func makeGaussianKernel(sigma: Double) -> (radius: Int, weights: [Float]) {
    let s = max(sigma, 1e-4)
    let radius = Int(4.0 * s + 0.5)
    var weights = [Double](repeating: 0, count: 2 * radius + 1)
    for index in 0...(2 * radius) {
        let offset = Double(index - radius) / s
        weights[index] = exp(-0.5 * offset * offset)
    }
    let total = weights.reduce(0, +)
    let normalized = weights.map { Float($0 / total) }
    return (radius, normalized)
}

private func halationSigmas(radiusFraction: Double, width: Int) -> (wide: Double, core: Double) {
    let wide = max(radiusFraction * Double(width), 0.35)
    return (wide, wide * 0.35)
}

private func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
    let duration = start.duration(to: end)
    let seconds = Double(duration.components.seconds)
    let attoseconds = Double(duration.components.attoseconds) / 1e18
    return (seconds + attoseconds) * 1000.0
}
