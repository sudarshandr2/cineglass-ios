import CoreGraphics
import Foundation
import Metal

/// Kernel identifiers for `Sources/FilmEngine/SpectralV3/Shaders/SpectralFilmV3.metal`
/// and `SpectralFilmV4.metal` (Stage 10D).
private enum SpectralV3KernelName {
    static let halationExcess = "spectralV3HalationExcessKernel"
    static let blur = "spectralV3BlurKernel"
    static let halationComposite = "spectralV3HalationCompositeKernel"
    static let point = "spectralV3PointKernel"
    static let grainEncode = "spectralV3GrainEncodeKernel"
    static let v4HalationExcess = "spectralV4HalationExcessKernel"
    static let v4Downsample = "spectralV4DownsampleRGBKernel"
    static let v4DirFilter = "spectralV4DirFilterKernel"
    static let v4HalationComposite = "spectralV4HalationCompositeKernel"
    static let v4GrainField = "spectralV4GrainFieldKernel"
    static let v4GrainEncode = "spectralV4GrainEncodeKernel"

    static let all: [String] = [
        halationExcess, blur, halationComposite, point, grainEncode,
        v4HalationExcess, v4Downsample, v4DirFilter, v4HalationComposite, v4GrainField, v4GrainEncode
    ]
}

/// Non-`MainActor` Metal actor owning the isolated Spectral Film Engine V3 graph.
///
/// The 11-kernel V3+V4 graph is strictly separate from `FilmPipeline` (Film V2) and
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
    /// - Parameter applyEVOverride: `true` for standalone direct renders (applies the manual
    ///   `negativeExposureEV` offset here). `false` for coordinator renders, where Stage 10E's
    ///   neutral scene-linear preparation (virtual exposure only — no CAT16 stock-gel warping)
    ///   already applied the EV offset before the optical graph.
    /// - Parameter version: `.v3` runs the Stage 10A halation/grain graph on the Stage 10E
    ///   4-stage 3D color point transform; `.v4` runs the Stage 10D photochemical-physics graph
    ///   (dye-cloud grain, spatial DIR, multi-bounce halation) on the same Stage 10E point transform.
    /// - Parameter preview: interactive previews drop the 3rd halation bounce (remaining weights
    ///   renormalized) and the exponential spatial-DIR tail (mirrors `SpectralV4Uniforms.make(preview:)`).
    /// - Parameter pyramidScaleOverride: diagnostic/test override for the V4 half-resolution
    ///   pyramid scale (`1` full res, `2` half res). `nil` = automatic (> 16 MP canvases use 2).
    func render(
        linearTexture: MTLTexture,
        stock: FilmStockProfile,
        params: SpectralStockParams? = nil,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        metadata: CaptureMetadata? = nil,
        pipelineTag: String = "SpectralV3",
        applyEVOverride: Bool = true,
        version: FilmEngineVersion = .v3,
        preview: Bool = false,
        pyramidScaleOverride: Int? = nil,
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
        let bundle = Self.makePointUniforms(
            params: resolved,
            width: width,
            height: height,
            overrides: overrides,
            applyEVOverride: applyEVOverride,
            seed: overrides.grainSeed,
            grainEnabled: overrides.grainEnabled
        )
        let evOffset = bundle.evOffset
        let halationStrength = bundle.halationStrength
        let grainScale = bundle.grainScale
        let saturation = bundle.saturation
        let uniforms = bundle.uniforms

        let outputs: (linear: MTLTexture, display: MTLTexture)
        if version == .v4 {
            let v4 = SpectralV4Uniforms.make(
                params: resolved,
                v4: SpectralFilmV3Stocks.v4Params(from: resolved),
                width: width,
                height: height,
                seed: overrides.grainSeed,
                grainEnabled: overrides.grainEnabled,
                grainScale: grainScale,
                halationScale: Self.clamp(overrides.halationScale, 0, 3),
                halationStrength: halationStrength,
                preview: preview
            )
            let pyramidScale = pyramidScaleOverride.map { min(max($0, 1), 2) }
                ?? SpectralV4Math.pyramidScale(width: width, height: height)
            outputs = try await runV4Graph(
                scene: linearTexture,
                v3: uniforms,
                v4: v4,
                width: width,
                height: height,
                pyramidScale: pyramidScale
            )
        } else {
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
            let v3Linear = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
            let v3Display = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba16Float)
            let colorCommandBuffer = try makeCommandBuffer()
            try encode2D(colorCommandBuffer, kernel: SpectralV3KernelName.point, width: width, height: height) { encoder in
                encoder.setTexture(sceneTexture, index: 0)
                encoder.setTexture(v3Linear, index: 1)
                bindV3Uniform(uniforms, to: encoder, index: 0)
            }
            try encode2D(colorCommandBuffer, kernel: SpectralV3KernelName.grainEncode, width: width, height: height) { encoder in
                encoder.setTexture(v3Linear, index: 0)
                encoder.setTexture(v3Display, index: 1)
                bindV3Uniform(uniforms, to: encoder, index: 0)
            }
            try await commitAndWait(colorCommandBuffer)
            if let ownedScene {
                texturePool.recycle(ownedScene)
            }
            outputs = (v3Linear, v3Display)
        }
        let linearOut = outputs.linear
        let displayOut = outputs.display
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
            printContrast: overrides.printContrast ?? 1,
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

    /// Releases cached transient textures (idle-memory trim after the capture queue drains, at
    /// render completion or on a memory warning): full-resolution export intermediates (> 2048 px
    /// long edge) are purged first, then every remaining idle pool entry. Returns the number of
    /// textures released.
    @discardableResult
    func purgeIdleTextures() -> Int {
        texturePool.purgeLargeTextures(aboveLongEdge: 2048) + texturePool.drain()
    }

    /// Evaluates the exact Stage 10E 4-stage point kernel (`spectralV3PointKernel`) on a
    /// caller-supplied scene-linear lattice in R-fastest pixel order (`width * height` entries)
    /// and returns linear sRGB triples in the same order. Used by `CubeLUTExporter` for bit-exact
    /// 33³ `.cube` bakes; spatial-only halation/grain/DIR passes are naturally excluded.
    func evaluatePointLUT(
        linearRGB: [Float],
        width: Int,
        height: Int,
        params: SpectralStockParams,
        overrides: LabTimingOverrides = LabTimingOverrides(),
        applyEVOverride: Bool = true
    ) async throws -> [Float] {
        guard width > 0, height > 0, linearRGB.count == width * height * 3 else {
            throw FilmPipelineError.invalidInput("Point LUT lattice dimensions do not match RGB input.")
        }
        let device = commandQueue.device
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        guard let input = device.makeTexture(descriptor: descriptor),
              let output = device.makeTexture(descriptor: descriptor) else {
            throw FilmPipelineError.renderFailed("Unable to allocate Spectral V3 LUT lattice texture.")
        }
        var rgba = [Float](repeating: 1, count: width * height * 4)
        for index in 0..<(width * height) {
            rgba[index * 4] = linearRGB[index * 3]
            rgba[index * 4 + 1] = linearRGB[index * 3 + 1]
            rgba[index * 4 + 2] = linearRGB[index * 3 + 2]
        }
        let region = MTLRegionMake2D(0, 0, width, height)
        rgba.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            input.replace(
                region: region,
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: width * 4 * MemoryLayout<Float>.stride
            )
        }
        let bundle = Self.makePointUniforms(
            params: params,
            width: width,
            height: height,
            overrides: overrides,
            applyEVOverride: applyEVOverride,
            seed: 0,
            grainEnabled: false
        )
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.point, width: width, height: height) { encoder in
            encoder.setTexture(input, index: 0)
            encoder.setTexture(output, index: 1)
            bindV3Uniform(bundle.uniforms, to: encoder, index: 0)
        }
        try await commitAndWait(commandBuffer)
        var pixels = [Float](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            output.getBytes(
                base,
                bytesPerRow: width * 4 * MemoryLayout<Float>.stride,
                from: region,
                mipmapLevel: 0
            )
        }
        var rgb = [Float](repeating: 0, count: width * height * 3)
        for index in 0..<(width * height) {
            rgb[index * 3] = pixels[index * 4]
            rgb[index * 3 + 1] = pixels[index * 4 + 1]
            rgb[index * 3 + 2] = pixels[index * 4 + 2]
        }
        return rgb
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

    // MARK: - Shared point-uniform derivation

    private struct PointUniformsBundle {
        let uniforms: SpectralV3Uniforms
        let evOffset: Float
        let saturation: Float
        let halationStrength: Float
        let grainScale: Float
    }

    /// Single source of truth for the Stage 10E point-kernel uniform block shared by full
    /// renders and `.cube` LUT bakes (active exposure, printer lights, contrast and saturation).
    private static func makePointUniforms(
        params: SpectralStockParams,
        width: Int,
        height: Int,
        overrides: LabTimingOverrides,
        applyEVOverride: Bool,
        seed: UInt32,
        grainEnabled: Bool
    ) -> PointUniformsBundle {
        let evOffset: Float = applyEVOverride
            ? min(max(params.evOffset + (overrides.negativeExposureEV ?? 0), -3), 3)
            : params.evOffset
        let filter = printerFilterOffsets(printerLightsRGB: overrides.printerLightsRGB)
        let halationStrength = params.halationStrength * clamp(overrides.halationScale, 0, 3)
        let grainScale = params.grainScale * clamp(overrides.grainScale, 0, 3)
        let saturation = overrides.saturation ?? params.saturation
        let uniforms = SpectralV3Uniforms.make(
            params: params,
            width: width,
            height: height,
            seed: seed,
            grainEnabled: grainEnabled,
            evOffset: evOffset,
            filterWarmth: filter.warmth,
            filterTint: filter.tint,
            halationStrength: halationStrength,
            grainScale: grainScale,
            saturation: saturation,
            printContrast: overrides.printContrast ?? 1
        )
        return PointUniformsBundle(
            uniforms: uniforms,
            evOffset: evOffset,
            saturation: saturation,
            halationStrength: halationStrength,
            grainScale: grainScale
        )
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

    // MARK: - Spectral V4 graph (Stage 10D)

    private func runV4Graph(
        scene: MTLTexture,
        v3: SpectralV3Uniforms,
        v4: SpectralV4Uniforms,
        width: Int,
        height: Int,
        pyramidScale: Int
    ) async throws -> (linear: MTLTexture, display: MTLTexture) {
        let scale = max(pyramidScale, 1)
        var sceneTexture = scene
        var ownedScene: MTLTexture?
        if v3.halation.y > 1e-4 {
            let halated = try await applyV4Halation(
                scene: scene,
                v3: v3,
                v4: v4,
                width: width,
                height: height,
                scale: scale
            )
            sceneTexture = halated
            ownedScene = halated
        }
        let linearOut = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        let displayOut = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba16Float)
        var transient: [MTLTexture] = []
        if let ownedScene {
            transient.append(ownedScene)
        }
        func track(_ texture: MTLTexture) -> MTLTexture {
            transient.append(texture)
            return texture
        }
        let flags = v4.dimensions.w
        let grainOn = (flags & 2) != 0
        let spatialDir = (flags & 4) != 0
        let dirTail = (flags & 8) != 0
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.point, width: width, height: height) { encoder in
            encoder.setTexture(sceneTexture, index: 0)
            encoder.setTexture(linearOut, index: 1)
            bindV3Uniform(v3, to: encoder, index: 0)
        }
        // Dye-cloud grain field (full-res, rgba16Float: unit-variance noise; half precision is far
        // below the ~0.02 linear grain amplitude) + spatial-DIR inhibition maps (full-res or the
        // half-resolution pyramid for > 16 MP canvases).
        var noiseTexture: MTLTexture?
        var dirGaussTexture: MTLTexture?
        var dirTailTexture: MTLTexture?
        if grainOn {
            let noise = track(try texturePool.acquire(width: width, height: height, pixelFormat: .rgba16Float))
            noiseTexture = noise
            try encode2D(commandBuffer, kernel: SpectralV3KernelName.v4GrainField, width: width, height: height) { encoder in
                encoder.setTexture(noise, index: 0)
                bindV3Uniform(v4, to: encoder, index: 0)
            }
            if spatialDir {
                let dirSize = SpectralV4Math.downsampledSize(width: width, height: height, scale: scale)
                let dirW = dirSize.width
                let dirH = dirSize.height
                let sigma = max(v4.spatialDir.y / Float(scale), 0.25)
                let lambda = max(v4.spatialDir.w / Float(scale), 0.25)
                let gauss = track(try texturePool.acquire(width: dirW, height: dirH, pixelFormat: .rgba16Float))
                let tail = dirTail
                    ? track(try texturePool.acquire(width: dirW, height: dirH, pixelFormat: .rgba16Float))
                    : gauss
                let scratch = track(try texturePool.acquire(width: dirW, height: dirH, pixelFormat: .rgba16Float))
                dirGaussTexture = gauss
                dirTailTexture = dirTail ? tail : nil
                var dirInput = noise
                if scale > 1 {
                    let reduced = track(try texturePool.acquire(width: dirW, height: dirH, pixelFormat: .rgba16Float))
                    // Signed zero-mean noise field: never clamp negatives (would rectify K_L*delta).
                    try encodeDownsample(
                        commandBuffer,
                        input: noise,
                        output: reduced,
                        width: dirW,
                        height: dirH,
                        clampNegative: false
                    )
                    dirInput = reduced
                }
                try encodeV4Filter(
                    commandBuffer,
                    input: dirInput,
                    output: scratch,
                    uniform: .gaussian(width: dirW, height: dirH, axis: 0, sigma: sigma)
                )
                try encodeV4Filter(
                    commandBuffer,
                    input: scratch,
                    output: gauss,
                    uniform: .gaussian(width: dirW, height: dirH, axis: 1, sigma: sigma)
                )
                if dirTail {
                    try encodeV4Filter(
                        commandBuffer,
                        input: dirInput,
                        output: scratch,
                        uniform: .exponential(width: dirW, height: dirH, axis: 0, lambda: lambda)
                    )
                    try encodeV4Filter(
                        commandBuffer,
                        input: scratch,
                        output: tail,
                        uniform: .exponential(width: dirW, height: dirH, axis: 1, lambda: lambda)
                    )
                }
            }
        }
        let dummy = noiseTexture ?? linearOut
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.v4GrainEncode, width: width, height: height) { encoder in
            encoder.setTexture(linearOut, index: 0)
            encoder.setTexture(dummy, index: 1)
            encoder.setTexture(dirGaussTexture ?? dummy, index: 2)
            encoder.setTexture(dirTailTexture ?? dummy, index: 3)
            encoder.setTexture(displayOut, index: 4)
            bindV3Uniform(v4, to: encoder, index: 0)
        }
        try await commitAndWait(commandBuffer)
        for texture in transient {
            texturePool.recycle(texture)
        }
        return (linearOut, displayOut)
    }

    private func applyV4Halation(
        scene: MTLTexture,
        v3: SpectralV3Uniforms,
        v4: SpectralV4Uniforms,
        width: Int,
        height: Int,
        scale: Int
    ) async throws -> MTLTexture {
        // Smooth low-frequency halation/scatter passes run on the half-resolution pyramid for
        // > 16 MP canvases (scale 2): the excess map is box-averaged 2x2, the blur chain runs at
        // sigma/2, and the composite samples the reduced maps bilinearly.
        let reduced = SpectralV4Math.downsampledSize(width: width, height: height, scale: scale)
        let blurW = reduced.width
        let blurH = reduced.height
        let excess = try texturePool.acquire(width: blurW, height: blurH, pixelFormat: .r32Float)
        let temp = try texturePool.acquire(width: blurW, height: blurH, pixelFormat: .r32Float)
        let wide1 = try texturePool.acquire(width: blurW, height: blurH, pixelFormat: .r32Float)
        let wide2 = try texturePool.acquire(width: blurW, height: blurH, pixelFormat: .r32Float)
        let core1 = try texturePool.acquire(width: blurW, height: blurH, pixelFormat: .r32Float)
        let scatterTemp = try texturePool.acquire(width: blurW, height: blurH, pixelFormat: .rgba32Float)
        let scatterCore = try texturePool.acquire(width: blurW, height: blurH, pixelFormat: .rgba32Float)
        let scatterTail = try texturePool.acquire(width: blurW, height: blurH, pixelFormat: .rgba32Float)
        let composite = try texturePool.acquire(width: width, height: height, pixelFormat: .rgba32Float)
        let hasThirdBounce = v4.halation.w > 1e-4
        let wide3: MTLTexture?
        if hasThirdBounce {
            wide3 = try texturePool.acquire(width: blurW, height: blurH, pixelFormat: .r32Float)
        } else {
            wide3 = nil
        }
        let scatterSource: MTLTexture
        var ownedScatterSource: MTLTexture?
        if scale > 1 {
            let downsampled = try texturePool.acquire(width: blurW, height: blurH, pixelFormat: .rgba32Float)
            scatterSource = downsampled
            ownedScatterSource = downsampled
        } else {
            scatterSource = scene
        }
        let wideSigma = max(v3.halation.z / Float(scale), 0.1)
        let coreSigma = max(v3.halation.w / Float(scale), 0.1)
        let wideH = SpectralV3BlurUniforms.make(width: blurW, height: blurH, axis: 0, sigma: wideSigma)
        let wideV = SpectralV3BlurUniforms.make(width: blurW, height: blurH, axis: 1, sigma: wideSigma)
        let coreH = SpectralV3BlurUniforms.make(width: blurW, height: blurH, axis: 0, sigma: coreSigma)
        let coreV = SpectralV3BlurUniforms.make(width: blurW, height: blurH, axis: 1, sigma: coreSigma)
        let pixelUM = max(v4.grainCloudUM.w, 1e-3)
        let scatterCorePx = max(SpectralV4Math.scatterCoreUM / pixelUM / Float(scale), 0.3)
        let scatterTailPx = max(SpectralV4Math.scatterTailUM / pixelUM / Float(scale), 0.3)
        let commandBuffer = try makeCommandBuffer()
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.v4HalationExcess, width: blurW, height: blurH) { encoder in
            encoder.setTexture(scene, index: 0)
            encoder.setTexture(excess, index: 1)
            bindV3Uniform(v3, to: encoder, index: 0)
        }
        // Multi-bounce back-reflection: B_k = Gauss(sigma_1)^k * excess (sigma_k = sqrt(k)*sigma_1).
        try encodeBlur(commandBuffer, input: excess, output: temp, uniform: wideH, width: blurW, height: blurH)
        try encodeBlur(commandBuffer, input: temp, output: wide1, uniform: wideV, width: blurW, height: blurH)
        try encodeBlur(commandBuffer, input: wide1, output: temp, uniform: wideH, width: blurW, height: blurH)
        try encodeBlur(commandBuffer, input: temp, output: wide2, uniform: wideV, width: blurW, height: blurH)
        if let wide3 {
            try encodeBlur(commandBuffer, input: wide2, output: temp, uniform: wideH, width: blurW, height: blurH)
            try encodeBlur(commandBuffer, input: temp, output: wide3, uniform: wideV, width: blurW, height: blurH)
        }
        try encodeBlur(commandBuffer, input: excess, output: temp, uniform: coreH, width: blurW, height: blurH)
        try encodeBlur(commandBuffer, input: temp, output: core1, uniform: coreV, width: blurW, height: blurH)
        if let ownedScatterSource {
            // Scene-linear scatter source is non-negative: clamp like the Python mirror.
            try encodeDownsample(
                commandBuffer,
                input: scene,
                output: ownedScatterSource,
                width: blurW,
                height: blurH,
                clampNegative: true
            )
        }
        // In-emulsion scatter: 2 um core + 9 um tail PSF over the whole scene RGB.
        try encodeV4Filter(
            commandBuffer,
            input: scatterSource,
            output: scatterTemp,
            uniform: .gaussian(width: blurW, height: blurH, axis: 0, sigma: scatterCorePx)
        )
        try encodeV4Filter(
            commandBuffer,
            input: scatterTemp,
            output: scatterCore,
            uniform: .gaussian(width: blurW, height: blurH, axis: 1, sigma: scatterCorePx)
        )
        try encodeV4Filter(
            commandBuffer,
            input: scatterSource,
            output: scatterTemp,
            uniform: .gaussian(width: blurW, height: blurH, axis: 0, sigma: scatterTailPx)
        )
        try encodeV4Filter(
            commandBuffer,
            input: scatterTemp,
            output: scatterTail,
            uniform: .gaussian(width: blurW, height: blurH, axis: 1, sigma: scatterTailPx)
        )
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.v4HalationComposite, width: width, height: height) { encoder in
            encoder.setTexture(scene, index: 0)
            encoder.setTexture(scatterCore, index: 1)
            encoder.setTexture(scatterTail, index: 2)
            encoder.setTexture(wide1, index: 3)
            encoder.setTexture(wide2, index: 4)
            encoder.setTexture(wide3 ?? wide2, index: 5)
            encoder.setTexture(core1, index: 6)
            encoder.setTexture(composite, index: 7)
            bindV3Uniform(v4, to: encoder, index: 0)
        }
        try await commitAndWait(commandBuffer)
        // Release every halation intermediate immediately (and drain the pool) before the
        // full-resolution grain/DIR phase allocates, so the 48 MP peak never stacks both phases.
        texturePool.recycle(excess)
        texturePool.recycle(temp)
        texturePool.recycle(wide1)
        texturePool.recycle(wide2)
        texturePool.recycle(core1)
        texturePool.recycle(scatterCore)
        texturePool.recycle(scatterTail)
        texturePool.recycle(scatterTemp)
        if let wide3 {
            texturePool.recycle(wide3)
        }
        if let ownedScatterSource {
            texturePool.recycle(ownedScatterSource)
        }
        texturePool.drain()
        return composite
    }

    // MARK: - Helpers

    private func encodeDownsample(
        _ commandBuffer: MTLCommandBuffer,
        input: MTLTexture,
        output: MTLTexture,
        width: Int,
        height: Int,
        clampNegative: Bool
    ) throws {
        let flags: UInt32 = clampNegative ? 1 : 0
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.v4Downsample, width: width, height: height) { encoder in
            encoder.setTexture(input, index: 0)
            encoder.setTexture(output, index: 1)
            var copy = flags
            withUnsafePointer(to: &copy) { pointer in
                encoder.setBytes(UnsafeRawPointer(pointer), length: MemoryLayout<UInt32>.stride, index: 0)
            }
        }
    }

    private func encodeBlur(
        _ commandBuffer: MTLCommandBuffer,
        input: MTLTexture,
        output: MTLTexture,
        uniform: SpectralV3BlurUniforms,
        width: Int,
        height: Int
    ) throws {
        try encode2D(commandBuffer, kernel: SpectralV3KernelName.blur, width: width, height: height) { encoder in
            encoder.setTexture(input, index: 0)
            encoder.setTexture(output, index: 1)
            bindV3Uniform(uniform, to: encoder, index: 0)
        }
    }

    private func encodeV4Filter(
        _ commandBuffer: MTLCommandBuffer,
        input: MTLTexture,
        output: MTLTexture,
        uniform: SpectralV4DirFilterUniforms
    ) throws {
        try encode2D(
            commandBuffer,
            kernel: SpectralV3KernelName.v4DirFilter,
            width: Int(uniform.geometry.x),
            height: Int(uniform.geometry.y)
        ) { encoder in
            encoder.setTexture(input, index: 0)
            encoder.setTexture(output, index: 1)
            bindV3Uniform(uniform, to: encoder, index: 0)
        }
    }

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
