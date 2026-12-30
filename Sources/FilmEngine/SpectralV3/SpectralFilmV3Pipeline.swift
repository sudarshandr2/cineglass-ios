import CoreGraphics
import Foundation
import Metal

/// Kernel identifiers for `Sources/FilmEngine/SpectralV3/Shaders/SpectralFilmV3.metal`.
private enum SpectralV3KernelName {
    static let halationExcess = "spectralV3HalationExcessKernel"
    static let blur = "spectralV3BlurKernel"
    static let halationComposite = "spectralV3HalationCompositeKernel"
    static let point = "spectralV3PointKernel"
    static let grainEncode = "spectralV3GrainEncodeKernel"

    static let all: [String] = [halationExcess, blur, halationComposite, point, grainEncode]
}

/// Non-`MainActor` Metal actor owning the isolated Spectral Film Engine V3 graph.
///
/// The 5-kernel pipeline is strictly separate from `FilmPipeline` (Film V2) and
/// `FilmPipelineEngine` (Chromagraph): V3 never mutates the V2 texture pool or shared uniforms.
/// Every command buffer is awaited through the shared timeout/status-checked
/// `commitAndAwaitMetalCommandBuffer` helper (same contract as Film V2 / Optical 23).
actor SpectralFilmV3Pipeline {
    private let commandQueue: MTLCommandQueue
    private let pipelines: [String: MTLComputePipelineState]
    private let texturePool: FilmTexturePool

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
        for name in SpectralV3KernelName.all {
            guard let function = library.makeFunction(name: name) else {
                throw FilmPipelineError.functionMissing(name)
            }
            do {
                compiled[name] = try device.makeComputePipelineState(function: function)
            } catch {
                throw FilmPipelineError.pipelineCreationFailed("\(name): \(error.localizedDescription)")
            }
        }
        self.commandQueue = queue
        self.pipelines = compiled
        self.texturePool = FilmTexturePool(device: device)
    }

    // MARK: - Public render API

    /// Renders scene-linear light through Spectral V3 into a `FilmRenderOutput`
    /// (identical output contract to Film V2: display + linear textures, CGImage, EXIF bytes).
    ///
    /// - Parameter applyEVOverride: `true` for standalone `.filmOnly` renders (applies the
    ///   manual `negativeExposureEV` offset here). `false` for `.cinemaFull`, where Film V2's
    ///   prepare phase already applied the virtual exposure / EV offset before the optical graph.
    func render(
        linearTexture: MTLTexture,
        stock: FilmStockProfile,
        params: SpectralStockParams? = nil,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        metadata: CaptureMetadata? = nil,
        pipelineTag: String = "SpectralV3",
        applyEVOverride: Bool = true,
        onPhase: (@Sendable (String) -> Void)? = nil
    ) async throws -> FilmRenderOutput {
        defer { texturePool.drain() }
        let clock = ContinuousClock()
        let start = clock.now
        let width = linearTexture.width
        let height = linearTexture.height
        guard width > 0, height > 0 else {
            throw FilmPipelineError.invalidInput("Spectral V3 input texture has zero dimensions.")
        }
        let resolved = params ?? SpectralFilmV3Stocks.params(for: stock)
        let evOffset: Float = applyEVOverride
            ? min(max(resolved.evOffset + (overrides.negativeExposureEV ?? 0), -3), 3)
            : resolved.evOffset
        let filter = Self.printerFilterOffsets(printerLightsRGB: overrides.printerLightsRGB)
        let halationStrength = resolved.halationStrength * Self.clamp(overrides.halationScale, 0, 3)
        let grainScale = resolved.grainScale * Self.clamp(overrides.grainScale, 0, 3)
        let saturation = overrides.saturation ?? resolved.saturation
        let uniforms = SpectralV3Uniforms.make(
            params: resolved,
            width: width,
            height: height,
            seed: overrides.grainSeed,
            grainEnabled: overrides.grainEnabled,
            evOffset: evOffset,
            filterWarmth: filter.warmth,
            filterTint: filter.tint,
            halationStrength: halationStrength,
            grainScale: grainScale,
            saturation: saturation
        )

        // 1. Scene-linear halation (highlights above threshold only).
        var sceneTexture = linearTexture
        var ownedScene: MTLTexture?
        if uniforms.halation.y > 1e-4 {
            let halated = try await applyHalation(
                scene: linearTexture,
                uniforms: uniforms,
                width: width,
                height: height
            )
            sceneTexture = halated
            ownedScene = halated
        }

        // 2. Point transform + 3. Dye-cloud grain / sRGB encode.
        let linearOut = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        let displayOut = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba16Float)
        let colorCommandBuffer = try makeCommandBuffer()
        try encode2D(colorCommandBuffer, kernel: SpectralV3KernelName.point, width: width, height: height) { encoder in
            encoder.setTexture(sceneTexture, index: 0)
            encoder.setTexture(linearOut, index: 1)
            bindV3Uniform(uniforms, to: encoder, index: 0)
        }
        try encode2D(colorCommandBuffer, kernel: SpectralV3KernelName.grainEncode, width: width, height: height) { encoder in
            encoder.setTexture(linearOut, index: 0)
            encoder.setTexture(displayOut, index: 1)
            bindV3Uniform(uniforms, to: encoder, index: 0)
        }
        try await commitAndWait(colorCommandBuffer)
        if let ownedScene {
            texturePool.recycle(ownedScene)
        }
        let colorMathMilliseconds = Self.milliseconds(from: start, to: clock.now)
        texturePool.drain()
        onPhase?("encode")

        // 4. Preview CGImage + encoded HEIF/JPEG with custom EXIF.
        guard let displayRGB = FilmPipeline.readDisplayRGB(from: displayOut) else {
            throw FilmPipelineError.renderFailed("Unable to read back the Spectral V3 display texture.")
        }
        let cgImage: CGImage = try autoreleasepool {
            try PhotoKitSaver.makeSRGBImage(fromRGB: displayRGB, width: width, height: height)
        }
        let encodeStart = clock.now
        let encodedData: Data? = try autoreleasepool { () -> Data? in
            guard let metadata else { return nil }
            let lights = overrides.printerLightsRGB ?? SIMD3<Float>(25, 25, 25)
            let filmTag = FilmExifTag(
                lensId: metadata.lensID,
                filmStockId: stock.id,
                printStock: resolved.printStockName,
                printerLightsRGB: [lights.x, lights.y, lights.z],
                pipeline: pipelineTag
            )
            return try PhotoKitSaver.encodeImageWithMetadata(
                displayRGB: displayRGB,
                width: width,
                height: height,
                metadata: metadata,
                filmTag: filmTag
            )
        }
        let encodeMilliseconds = metadata == nil ? 0 : Self.milliseconds(from: encodeStart, to: clock.now)
        let totalMilliseconds = Self.milliseconds(from: start, to: clock.now)

        let timing = FilmTimingTelemetry(
            autoNegativeExposureEV: 0,
            negativeExposureEV: evOffset,
            printerLightsRGB: overrides.printerLightsRGB ?? SIMD3<Float>(25, 25, 25),
            printContrast: 1,
            printSaturation: saturation,
            printStockFamily: stock.printStock.family,
            printStockName: resolved.printStockName,
            halationScale: Self.clamp(overrides.halationScale, 0, 3),
            grainScale: Self.clamp(overrides.grainScale, 0, 3),
            grainEnabled: overrides.grainEnabled,
            grainSeed: overrides.grainSeed,
            sceneIlluminantXY: SIMD2<Float>(0.3127, 0.3290),
            negativeFadeEnabled: false,
            printFadeEnabled: stock.printFade.enabled,
            analysisMilliseconds: 0,
            colorMathMilliseconds: colorMathMilliseconds,
            encodeMilliseconds: encodeMilliseconds,
            totalMilliseconds: totalMilliseconds
        )
        return FilmRenderOutput(
            stockID: stock.id,
            stockDisplayName: stock.displayName,
            printStockFamily: stock.printStock.family,
            printStockName: resolved.printStockName,
            printCurveLabel: stock.printCurveLabel,
            width: width,
            height: height,
            displayTexture: displayOut,
            linearOutTexture: linearOut,
            cgImage: cgImage,
            encodedData: encodedData,
            analysis: Self.neutralAnalysis(),
            timing: timing,
            renderMilliseconds: totalMilliseconds,
            metadata: metadata
        )
    }

    /// Enlarger R/G/B printer-light trims -> Y/M print-filter balance offsets (in log10 density).
    static func printerFilterOffsets(printerLightsRGB: SIMD3<Float>?) -> (warmth: Float, tint: Float) {
        guard let lights = printerLightsRGB else { return (0, 0) }
        let step: Float = 0.036
        let r = lights.x.isFinite ? lights.x : 25
        let g = lights.y.isFinite ? lights.y : 25
        let b = lights.z.isFinite ? lights.z : 25
        let warmth = min(max(step * (r - b), -0.5), 0.5)
        let tint = min(max(step * (g - (r + b) * 0.5), -0.5), 0.5)
        return (warmth, tint)
    }

    // MARK: - Halation passes

    private func applyHalation(
        scene: MTLTexture,
        uniforms: SpectralV3Uniforms,
        width: Int,
        height: Int
    ) async throws -> MTLTexture {
        let excess = try texturePool.acquire(width: width, height: height, pixelFormat: .r32Float)
        let temp = try texturePool.acquire(width: width, height: height, pixelFormat: .r32Float)
        let wide = try texturePool.acquire(width: width, height: height, pixelFormat: .r32Float)
        let core = try texturePool.acquire(width: width, height: height, pixelFormat: .r32Float)
        let composite = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        let wideSigma = uniforms.halation.z
        let coreSigma = uniforms.halation.w
        let wideH = SpectralV3BlurUniforms.make(width: width, height: height, axis: 0, sigma: wideSigma)
        let wideV = SpectralV3BlurUniforms.make(width: width, height: height, axis: 1, sigma: wideSigma)
        let coreH = SpectralV3BlurUniforms.make(width: width, height: height, axis: 0, sigma: coreSigma)
        let coreV = SpectralV3BlurUniforms.make(width: width, height: height, axis: 1, sigma: coreSigma)
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.halationExcess, width: width, height: height) { encoder in
            encoder.setTexture(scene, index: 0)
            encoder.setTexture(excess, index: 1)
            bindV3Uniform(uniforms, to: encoder, index: 0)
        }
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.blur, width: width, height: height) { encoder in
            encoder.setTexture(excess, index: 0)
            encoder.setTexture(temp, index: 1)
            bindV3Uniform(wideH, to: encoder, index: 0)
        }
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.blur, width: width, height: height) { encoder in
            encoder.setTexture(temp, index: 0)
            encoder.setTexture(wide, index: 1)
            bindV3Uniform(wideV, to: encoder, index: 0)
        }
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.blur, width: width, height: height) { encoder in
            encoder.setTexture(excess, index: 0)
            encoder.setTexture(temp, index: 1)
            bindV3Uniform(coreH, to: encoder, index: 0)
        }
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.blur, width: width, height: height) { encoder in
            encoder.setTexture(temp, index: 0)
            encoder.setTexture(core, index: 1)
            bindV3Uniform(coreV, to: encoder, index: 0)
        }
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.halationComposite, width: width, height: height) { encoder in
            encoder.setTexture(scene, index: 0)
            encoder.setTexture(wide, index: 1)
            encoder.setTexture(core, index: 2)
            encoder.setTexture(composite, index: 3)
            bindV3Uniform(uniforms, to: encoder, index: 0)
        }
        try await commitAndWait(commandBuffer)
        texturePool.recycle(excess)
        texturePool.recycle(temp)
        texturePool.recycle(wide)
        texturePool.recycle(core)
        return composite
    }

    // MARK: - Helpers

    private func makeCommandBuffer() throws -> MTLCommandBuffer {
        guard let buffer = commandQueue.makeCommandBuffer() else {
            throw FilmPipelineError.commandBufferFailed("Unable to allocate a Spectral V3 command buffer.")
        }
        return buffer
    }

    private func commitAndWait(_ commandBuffer: MTLCommandBuffer) async throws {
        do {
            _ = try await commitAndAwaitMetalCommandBuffer(
                commandBuffer,
                timeoutSeconds: OpticalPipeline.commandBufferTimeoutSeconds,
                label: "spectralV3"
            )
        } catch let failure as MetalCommandBufferFailure {
            throw FilmPipelineError.commandBufferFailed(failure.localizedDescription)
        }
    }

    private func encode2D(
        _ commandBuffer: MTLCommandBuffer,
        kernel: String,
        width: Int,
        height: Int,
        configure: (MTLComputeCommandEncoder) -> Void
    ) throws {
        guard let state = pipelines[kernel] else {
            throw FilmPipelineError.functionMissing(kernel)
        }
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
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: groupWidth, height: groupHeight, depth: 1))
        encoder.endEncoding()
    }

    private static func neutralAnalysis() -> LightAnalysisResult {
        LightAnalysisResult(
            ev100: 0,
            adaptingLuminance: 0,
            logAverageKey: 0,
            keyStops: 0,
            meanLuma: 0,
            medianLuma: 0,
            backlightFraction: 0,
            highKeyFraction: 0,
            specularFraction: 0,
            zoneWeights: Array(repeating: 0, count: 7),
            zoneCentersStops: LightAnalyzer.defaultZoneCenters,
            illuminantXY: SIMD2<Float>(0.3127, 0.3290),
            illuminantRGB: SIMD3<Float>(1, 1, 1),
            illuminantKelvin: 6500
        )
    }

    private static func clamp(_ value: Float, _ lower: Float, _ upper: Float) -> Float {
        guard value.isFinite else { return lower }
        return min(max(value, lower), upper)
    }

    private static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: end)
        let seconds = Double(duration.components.seconds)
        let attoseconds = Double(duration.components.attoseconds) / 1e18
        return (seconds + attoseconds) * 1000.0
    }
}

private func bindV3Uniform<T>(_ value: T, to encoder: MTLComputeCommandEncoder, index: Int) {
    var copy = value
    withUnsafePointer(to: &copy) { pointer in
        encoder.setBytes(UnsafeRawPointer(pointer), length: MemoryLayout<T>.stride, index: index)
    }
}
