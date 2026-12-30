import CoreGraphics
import Foundation
import Metal
import Testing
@testable import CineGlass

/// Stage 10A verification suite for the opt-in Spectral Film Engine V3:
/// 1. `SpectralV3Uniforms` / `SpectralV3BlurUniforms` Metal ABI byte size & alignment.
/// 2. `filmEngineVersion` persistence + `.v2` default.
/// 3. `Film == None` bypasses V3; `Film != None` + `.v3` routes the film stage to V3.
/// 4. All 23 catalog stocks resolve finite `SpectralStockParams`.
/// 5. Real-Metal kernel dispatch: finite output, neutral ramp monotonicity, halation only above 1.0.
@Suite("Stage 10A Spectral Film Engine V3")
struct Stage10SpectralV3Tests {
    // MARK: - Helpers

    private struct MetalAssets {
        let device: MTLDevice
        let queue: MTLCommandQueue
        let library: MTLLibrary
    }

    private static func loadMetal() throws -> MetalAssets {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else {
            library = try device.makeDefaultLibrary(bundle: .main)
        }
        return MetalAssets(device: device, queue: queue, library: library)
    }

    private static func makeTexture(
        _ assets: MetalAssets,
        width: Int,
        height: Int,
        format: MTLPixelFormat,
        rgb: [Float]? = nil
    ) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: format,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let texture = try #require(assets.device.makeTexture(descriptor: descriptor))
        if let rgb, format == .rgba32Float {
            var rgba = [Float](repeating: 1.0, count: width * height * 4)
            for index in 0..<(width * height) {
                rgba[index * 4] = rgb[index * 3]
                rgba[index * 4 + 1] = rgb[index * 3 + 1]
                rgba[index * 4 + 2] = rgb[index * 3 + 2]
            }
            let region = MTLRegionMake2D(0, 0, width, height)
            rgba.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return }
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

    private static func readRGBA32(_ texture: MTLTexture) -> [Float] {
        let width = texture.width
        let height = texture.height
        var pixels = [Float](repeating: 0, count: width * height * 4)
        let region = MTLRegionMake2D(0, 0, width, height)
        pixels.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.getBytes(base, bytesPerRow: width * 4 * MemoryLayout<Float>.stride, from: region, mipmapLevel: 0)
        }
        return pixels
    }

    private static func readRGBA16(_ texture: MTLTexture) -> [Float] {
        let width = texture.width
        let height = texture.height
        var bits = [UInt16](repeating: 0, count: width * height * 4)
        let region = MTLRegionMake2D(0, 0, width, height)
        bits.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return }
            texture.getBytes(base, bytesPerRow: width * 4 * MemoryLayout<UInt16>.stride, from: region, mipmapLevel: 0)
        }
        return bits.map { Float(Float16(bitPattern: $0)) }
    }

    private static func setUniform<T>(_ value: T, on encoder: MTLComputeCommandEncoder, index: Int) {
        var copy = value
        withUnsafePointer(to: &copy) { pointer in
            encoder.setBytes(UnsafeRawPointer(pointer), length: MemoryLayout<T>.stride, index: index)
        }
    }

    private static func dispatch(
        _ assets: MetalAssets,
        kernel: String,
        width: Int,
        height: Int,
        configure: (MTLComputeCommandEncoder) -> Void
    ) throws {
        let function = try #require(assets.library.makeFunction(name: kernel), "missing Metal function \(kernel)")
        let pipeline = try assets.device.makeComputePipelineState(function: function)
        let commandBuffer = try #require(assets.queue.makeCommandBuffer())
        let encoder = try #require(commandBuffer.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        configure(encoder)
        let groups = MTLSize(width: (width + 15) / 16, height: (height + 15) / 16, depth: 1)
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        #expect(commandBuffer.status == .completed)
    }

    private static func luma(_ r: Float, _ g: Float, _ b: Float) -> Float {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    // MARK: - 1. ABI

    @Test("SpectralV3Uniforms matches the documented 224-byte / 16-byte-aligned Metal ABI")
    func spectralV3UniformsABI() {
        #expect(MemoryLayout<SpectralV3Uniforms>.size == SpectralV3Uniforms.byteSize)
        #expect(MemoryLayout<SpectralV3Uniforms>.size == 224)
        #expect(MemoryLayout<SpectralV3Uniforms>.stride == 224)
        #expect(MemoryLayout<SpectralV3Uniforms>.alignment == 16)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.dimensions) ?? -1) == 0)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.exposure) ?? -1) == 16)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.negCurve) ?? -1) == 32)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.negRange) ?? -1) == 48)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.couplerRow0) ?? -1) == 64)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.couplerRow1) ?? -1) == 80)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.couplerRow2) ?? -1) == 96)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.printTone) ?? -1) == 112)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.printRange) ?? -1) == 128)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.printLook) ?? -1) == 144)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.halation) ?? -1) == 160)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.halationTint) ?? -1) == 176)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.grain) ?? -1) == 192)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.display) ?? -1) == 208)

        #expect(MemoryLayout<SpectralV3BlurUniforms>.size == SpectralV3BlurUniforms.byteSize)
        #expect(MemoryLayout<SpectralV3BlurUniforms>.size == 32)
        #expect(MemoryLayout<SpectralV3BlurUniforms>.stride == 32)
        #expect(MemoryLayout<SpectralV3BlurUniforms>.alignment == 16)
    }

    // MARK: - 2. Setting persistence & default

    @Test("filmEngineVersion defaults to Standard V2 and persists opt-in Spectral V3")
    func filmEngineVersionPersistenceAndDefault() throws {
        let suiteName = "Stage10SpectralV3Tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        #expect(FilmEngineVersion.defaultVersion == .v2)
        #expect(FilmEngineVersion.load(from: defaults) == .v2)
        #expect(FilmEngineVersion.v2.rawValue == "v2")
        #expect(FilmEngineVersion.v3.rawValue == "v3")
        #expect(FilmEngineVersion.v2.displayName == "Standard V2")
        #expect(FilmEngineVersion.v3.displayName == "Spectral V3 (Beta)")

        FilmEngineVersion.save(.v3, to: defaults)
        #expect(FilmEngineVersion.load(from: defaults) == .v3)
        #expect(defaults.string(forKey: FilmEngineVersion.storageKey) == "v3")

        // Unknown / legacy strings fall back to the default V2 engine.
        defaults.set("future-version", forKey: FilmEngineVersion.storageKey)
        #expect(FilmEngineVersion.load(from: defaults) == .v2)

        FilmEngineVersion.setCurrent(.v2, defaults: defaults)
        #expect(FilmEngineVersion.load(from: defaults) == .v2)
    }

    // MARK: - 3. Routing

    @Test("Film: None bypasses V3 completely; Film != None + .v3 routes to V3")
    func filmNoneBypassesV3AndRoutesToV3() {
        #expect(MasterRenderCoordinator.resolvedFilmEngine(applyFilm: false, version: .v3) == nil)
        #expect(MasterRenderCoordinator.resolvedFilmEngine(applyFilm: false, version: .v2) == nil)
        #expect(MasterRenderCoordinator.resolvedFilmEngine(applyFilm: true, version: .v3) == .v3)
        #expect(MasterRenderCoordinator.resolvedFilmEngine(applyFilm: true, version: .v2) == .v2)
        #expect(MasterRenderCoordinator.filmPipelineTag(for: .filmOnly, version: .v3) == "SpectralV3")
        #expect(MasterRenderCoordinator.filmPipelineTag(for: .cinemaFull, version: .v3) == "Optical23+SpectralV3")
        #expect(MasterRenderCoordinator.filmPipelineTag(for: .cinemaFull, version: .v2) == "Optical23+FilmV2")
        #expect(MasterRenderCoordinator.filmPipelineTag(for: .filmOnly, version: .v2) == "FilmV2")

        // Log/export pipeline label reflects the actual active engine (never hardcoded V2).
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .cinemaFull, applyOptical: false, applyFilm: false, filmEngineVersion: .v3) == "Neutral")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .cinemaFull, applyOptical: true, applyFilm: false, filmEngineVersion: .v3) == "Optical23")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .cinemaFull, applyOptical: false, applyFilm: true, filmEngineVersion: .v3) == "SpectralV3")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .cinemaFull, applyOptical: true, applyFilm: true, filmEngineVersion: .v3) == "Optical23+SpectralV3")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .cinemaFull, applyOptical: true, applyFilm: true, filmEngineVersion: .v2) == "Optical23+FilmV2")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .filmOnly, applyOptical: false, applyFilm: true, filmEngineVersion: .v2) == "FilmV2")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .filmOnly, applyOptical: false, applyFilm: true, filmEngineVersion: .v3) == "SpectralV3")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .filmOnly, applyOptical: false, applyFilm: false, filmEngineVersion: .v3) == "Neutral")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .opticalOnly, applyOptical: true, applyFilm: true, filmEngineVersion: .v3) == "Optical23")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .opticalOnly, applyOptical: false, applyFilm: false, filmEngineVersion: .v3) == "Neutral")
    }

    // MARK: - 4. Stock coverage

    @Test("Spectral V3 stock params cover the primary roster and every catalog stock resolves")
    func stockCoverageResolvesAllCatalogStocks() throws {
        #expect(SpectralFilmV3Stocks.primaryIDs == [
            "vision3_500t_2383",
            "vision3_250d_2383",
            "vision3_500t_3513",
            "archival_faded_print",
            "kodak_portra_400",
            "cinestill_800t",
            "kodak_trix_400"
        ])
        #expect(SpectralFilmV3Stocks.explicitStocks.count == SpectralFilmV3Stocks.primaryIDs.count)
        #expect(Set(SpectralFilmV3Stocks.explicitStocks.map(\.id)) == Set(SpectralFilmV3Stocks.primaryIDs))

        let catalog = FilmStockLoader.loadCatalog(from: .main)
        #expect(catalog.count == 23)
        for stock in catalog {
            let params = SpectralFilmV3Stocks.params(for: stock)
            #expect(params.id == stock.id)
            #expect(params.negativeGamma > 0.3 && params.negativeGamma < 1.0)
            #expect(params.negDMax > params.negDMin)
            #expect(params.printGamma > 1.0 && params.printGamma < 3.0)
            #expect(params.printDMax > params.printDMin)
            #expect(params.whitePoint > 0.5 && params.whitePoint <= 1.0)
            #expect(params.couplerRow0.count == 3 && params.couplerRow1.count == 3 && params.couplerRow2.count == 3)
            #expect(params.halationTint.count == 3)
            #expect(params.inputBalanceRGB.count == 3)
            #expect(params.inputBalanceRGB.allSatisfy { $0.isFinite && $0 >= 0.05 && $0 <= 8.0 })
            if stock.isMonochrome {
                #expect(params.monochrome)
                #expect(params.couplerStrength == 0)
            } else {
                #expect(!params.monochrome)
                #expect(params.couplerStrength >= 0.5 && params.couplerStrength <= 1.0)
            }
            let uniforms = SpectralV3Uniforms.make(params: params, width: 64, height: 64)
            #expect(uniforms.negCurve.x.isFinite && uniforms.printTone.z.isFinite)
            #expect(uniforms.halation.z.isFinite && uniforms.halation.w.isFinite)
            #expect(uniforms.printLook.y.isFinite && uniforms.printLook.z.isFinite && uniforms.printLook.w.isFinite)
        }

        // Vision3 500T is tungsten-balanced: its cool `inputBalanceRGB` gain cancels the shared
        // CAT16 warm bias (D65 → 3200K) so 500T prints balanced vs daylight 250D; all other
        // explicit stocks stay unit gain. The gain packs into `printLook.yzw`.
        let tungsten = try #require(SpectralFilmV3Stocks.explicitByID["vision3_500t_2383"])
        #expect(tungsten.inputBalanceRGB == [0.742, 1.073, 1.529])
        let daylight = try #require(SpectralFilmV3Stocks.explicitByID["vision3_250d_2383"])
        #expect(daylight.inputBalanceRGB == [1.0, 1.0, 1.0])
        for stock in catalog where stock.id != "vision3_500t_2383" {
            #expect(SpectralFilmV3Stocks.params(for: stock).inputBalanceRGB == [1.0, 1.0, 1.0])
        }
        let tungstenUniforms = SpectralV3Uniforms.make(params: tungsten, width: 64, height: 64)
        #expect(abs(tungstenUniforms.printLook.y - 0.742) < 1e-5)
        #expect(abs(tungstenUniforms.printLook.z - 1.073) < 1e-5)
        #expect(abs(tungstenUniforms.printLook.w - 1.529) < 1e-5)
        #expect(tungstenUniforms.printLook.y < 1.0 && tungstenUniforms.printLook.w > 1.3)
    }

    // MARK: - 5. Real-Metal kernels

    @Test("Real-Metal Spectral V3 kernels: finite output, neutral ramp monotonic, halation only above 1.0")
    func spectralV3KernelsExecuteCleanly() throws {
        let assets = try Self.loadMetal()
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first(where: { $0.id == "vision3_500t_2383" }))
        let params = SpectralFilmV3Stocks.params(for: stock)
        // The neutral ramp uses the unit-gain daylight 250D stock; 500T's intentional cool
        // tungsten-balance gain is verified through the uniform packing above.
        let neutralStock = try #require(FilmStockLoader.loadAll(from: .main).first(where: { $0.id == "vision3_250d_2383" }))
        let neutralParams = SpectralFilmV3Stocks.params(for: neutralStock)
        let seed: UInt32 = 7

        // --- Neutral ramp 0.001 -> 16.0 through the point kernel ---
        let rampCount = 48
        var ramp = [Float](repeating: 0, count: rampCount * 3)
        for index in 0..<rampCount {
            let t = Float(index) / Float(rampCount - 1)
            let value = 0.001 * Float(pow(16000.0, Double(t)))
            ramp[index * 3] = value
            ramp[index * 3 + 1] = value
            ramp[index * 3 + 2] = value
        }
        let rampInput = try Self.makeTexture(assets, width: rampCount, height: 1, format: .rgba32Float, rgb: ramp)
        let rampOutput = try Self.makeTexture(assets, width: rampCount, height: 1, format: .rgba32Float)
        let pointUniforms = SpectralV3Uniforms.make(
            params: params,
            width: rampCount,
            height: 1,
            seed: seed,
            grainEnabled: true
        )
        let rampUniforms = SpectralV3Uniforms.make(
            params: neutralParams,
            width: rampCount,
            height: 1,
            seed: seed,
            grainEnabled: true
        )
        try Self.dispatch(assets, kernel: "spectralV3PointKernel", width: rampCount, height: 1) { encoder in
            encoder.setTexture(rampInput, index: 0)
            encoder.setTexture(rampOutput, index: 1)
            Self.setUniform(rampUniforms, on: encoder, index: 0)
        }
        let rampPixels = Self.readRGBA32(rampOutput)
        var previousLuma: Float = -1
        var firstLuma: Float = 0
        var lastLuma: Float = 0
        for index in 0..<rampCount {
            let r = rampPixels[index * 4]
            let g = rampPixels[index * 4 + 1]
            let b = rampPixels[index * 4 + 2]
            #expect(r.isFinite && g.isFinite && b.isFinite)
            #expect(r >= 0 && r <= 1 && g >= 0 && g <= 1 && b >= 0 && b <= 1)
            // Tiny intentional warm-neutral enlarger trim: bounded spread, blue never
            // lifted above red/green (no cool-magenta cast, no heavy yellow-olive cast).
            let spread = max(r, max(g, b)) - min(r, min(g, b))
            #expect(spread < 0.015, "neutral ramp trim too large at \(index): \(r), \(g), \(b)")
            #expect(b <= min(r, g) + 2e-4, "cool/blue lift on neutral ramp at \(index): \(r), \(g), \(b)")
            let luma = Self.luma(r, g, b)
            #expect(luma >= previousLuma - 1e-5, "ramp non-monotonic at \(index): \(luma) < \(previousLuma)")
            previousLuma = luma
            if index == 0 { firstLuma = luma }
            if index == rampCount - 1 { lastLuma = luma }
        }
        #expect(lastLuma > firstLuma + 0.9)
        #expect(firstLuma < 0.004)
        #expect(lastLuma > 0.8)

        // --- Halation: below-threshold scene adds nothing; bright scene adds warm R > G > B ---
        let dim = try Self.runHalationChain(assets: assets, uniforms: pointUniforms, width: 16, height: 4, fill: 0.8)
        let dimPixels = Self.readRGBA32(dim)
        for index in 0..<(16 * 4) {
            #expect(abs(dimPixels[index * 4] - 0.8) < 1e-4)
            #expect(abs(dimPixels[index * 4 + 1] - 0.8) < 1e-4)
            #expect(abs(dimPixels[index * 4 + 2] - 0.8) < 1e-4)
        }
        let bright = try Self.runHalationChain(assets: assets, uniforms: pointUniforms, width: 16, height: 4, fill: 4.0)
        let brightPixels = Self.readRGBA32(bright)
        for index in 0..<(16 * 4) {
            let r = brightPixels[index * 4]
            let g = brightPixels[index * 4 + 1]
            let b = brightPixels[index * 4 + 2]
            #expect(r.isFinite && g.isFinite && b.isFinite)
            let addedR = r - 4.0
            let addedG = g - 4.0
            let addedB = b - 4.0
            #expect(addedR > addedG && addedG > addedB && addedB > 0)
        }

        // --- Grain + display encode kernel on the bright composite ---
        let brightLinear = try Self.makeTexture(assets, width: 16, height: 4, format: .rgba32Float)
        let display = try Self.makeTexture(assets, width: 16, height: 4, format: .rgba16Float)
        try Self.dispatch(assets, kernel: "spectralV3PointKernel", width: 16, height: 4) { encoder in
            encoder.setTexture(bright, index: 0)
            encoder.setTexture(brightLinear, index: 1)
            Self.setUniform(pointUniforms, on: encoder, index: 0)
        }
        try Self.dispatch(assets, kernel: "spectralV3GrainEncodeKernel", width: 16, height: 4) { encoder in
            encoder.setTexture(brightLinear, index: 0)
            encoder.setTexture(display, index: 1)
            Self.setUniform(pointUniforms, on: encoder, index: 0)
        }
        let displayPixels = Self.readRGBA16(display)
        for value in displayPixels {
            #expect(value.isFinite)
            #expect(value >= 0 && value <= 1)
        }
    }

    /// Runs the real-Metal halation chain (excess â†’ wide/core H+V blur â†’ composite).
    @Test("Real-Metal Spectral V3 dye-cloud grain is visible at midtone and tapered in shadows and speculars")
    func spectralV3GrainVisibilityAndGating() throws {
        let assets = try Self.loadMetal()
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first(where: { $0.id == "vision3_500t_2383" }))
        let params = SpectralFilmV3Stocks.params(for: stock)
        let width = 64
        let height = 64
        let uniforms = SpectralV3Uniforms.make(
            params: params,
            width: width,
            height: height,
            seed: 7,
            grainEnabled: true
        )

        func displayStd(linearFill: Float) throws -> Float {
            let inputRGB = [Float](repeating: linearFill, count: width * height * 3)
            let linear = try Self.makeTexture(
                assets,
                width: width,
                height: height,
                format: .rgba32Float,
                rgb: inputRGB
            )
            let display = try Self.makeTexture(assets, width: width, height: height, format: .rgba16Float)
            try Self.dispatch(assets, kernel: "spectralV3GrainEncodeKernel", width: width, height: height) { encoder in
                encoder.setTexture(linear, index: 0)
                encoder.setTexture(display, index: 1)
                Self.setUniform(uniforms, on: encoder, index: 0)
            }
            let pixels = Self.readRGBA16(display)
            var lumas = [Float]()
            lumas.reserveCapacity(width * height)
            for index in 0..<(width * height) {
                lumas.append(Self.luma(pixels[index * 4], pixels[index * 4 + 1], pixels[index * 4 + 2]))
            }
            let mean = lumas.reduce(0, +) / Float(lumas.count)
            let variance = lumas.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(lumas.count)
            return sqrt(max(variance, 0))
        }

        let midStd = try displayStd(linearFill: 0.15)
        let shadowStd = try displayStd(linearFill: 0.003)
        let specStd = try displayStd(linearFill: 1.0)
        #expect(midStd > 0.008 && midStd < 0.06, "unexpected midtone grain std: \(midStd)")
        #expect(shadowStd < midStd * 0.5, "shadow grain not tapered: \(shadowStd) vs \(midStd)")
        #expect(specStd < midStd * 0.25, "specular grain not tapered: \(specStd) vs \(midStd)")
    }

    private static func runHalationChain(
        assets: MetalAssets,
        uniforms: SpectralV3Uniforms,
        width: Int,
        height: Int,
        fill: Float
    ) throws -> MTLTexture {
        let sceneRGB = [Float](repeating: fill, count: width * height * 3)
        let scene = try makeTexture(assets, width: width, height: height, format: .rgba32Float, rgb: sceneRGB)
        let excess = try makeTexture(assets, width: width, height: height, format: .r32Float)
        let temp = try makeTexture(assets, width: width, height: height, format: .r32Float)
        let wide = try makeTexture(assets, width: width, height: height, format: .r32Float)
        let core = try makeTexture(assets, width: width, height: height, format: .r32Float)
        let composite = try makeTexture(assets, width: width, height: height, format: .rgba32Float)
        let wideSigma = uniforms.halation.z
        let coreSigma = uniforms.halation.w
        let wideH = SpectralV3BlurUniforms.make(width: width, height: height, axis: 0, sigma: wideSigma)
        let wideV = SpectralV3BlurUniforms.make(width: width, height: height, axis: 1, sigma: wideSigma)
        let coreH = SpectralV3BlurUniforms.make(width: width, height: height, axis: 0, sigma: coreSigma)
        let coreV = SpectralV3BlurUniforms.make(width: width, height: height, axis: 1, sigma: coreSigma)

        try dispatch(assets, kernel: "spectralV3HalationExcessKernel", width: width, height: height) { encoder in
            encoder.setTexture(scene, index: 0)
            encoder.setTexture(excess, index: 1)
            setUniform(uniforms, on: encoder, index: 0)
        }
        try dispatch(assets, kernel: "spectralV3BlurKernel", width: width, height: height) { encoder in
            encoder.setTexture(excess, index: 0)
            encoder.setTexture(temp, index: 1)
            setUniform(wideH, on: encoder, index: 0)
        }
        try dispatch(assets, kernel: "spectralV3BlurKernel", width: width, height: height) { encoder in
            encoder.setTexture(temp, index: 0)
            encoder.setTexture(wide, index: 1)
            setUniform(wideV, on: encoder, index: 0)
        }
        try dispatch(assets, kernel: "spectralV3BlurKernel", width: width, height: height) { encoder in
            encoder.setTexture(excess, index: 0)
            encoder.setTexture(temp, index: 1)
            setUniform(coreH, on: encoder, index: 0)
        }
        try dispatch(assets, kernel: "spectralV3BlurKernel", width: width, height: height) { encoder in
            encoder.setTexture(temp, index: 0)
            encoder.setTexture(core, index: 1)
            setUniform(coreV, on: encoder, index: 0)
        }
        try dispatch(assets, kernel: "spectralV3HalationCompositeKernel", width: width, height: height) { encoder in
            encoder.setTexture(scene, index: 0)
            encoder.setTexture(wide, index: 1)
            encoder.setTexture(core, index: 2)
            encoder.setTexture(composite, index: 3)
            setUniform(uniforms, on: encoder, index: 0)
        }
        return composite
    }

    // MARK: - 6. End-to-end coordinator routing

    @Test("MasterRenderCoordinator routes Film: None to neutral and Film + .v3 to Spectral V3 (real Metal)")
    func masterCoordinatorRoutesFilmNoneAndV3() async throws {
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first)
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first(where: { $0.id == "vision3_500t_2383" }))
        let coordinator = try MasterRenderCoordinator()
        let width = 8
        let height = 8
        let linearRGB = [Float](repeating: 0.18, count: width * height * 3)

        // Film: None + .v3 selected -> neutral bypass, never touches V3.
        let noneRequest = RenderRequest(
            mode: .filmOnly,
            stock: stock,
            lens: lens,
            qualityTier: .interactivePreview,
            applyOptical: false,
            applyFilm: false,
            filmEngineVersion: .v3
        )
        let noneResult = try await coordinator.renderLinear(
            linearRGB: linearRGB,
            width: width,
            height: height,
            request: noneRequest
        )
        #expect(noneResult.pipelineTag == "Neutral")
        #expect(noneResult.filmRender == nil)

        // Film active + .v3 -> Spectral V3 render path.
        let v3Request = RenderRequest(
            mode: .filmOnly,
            stock: stock,
            lens: lens,
            qualityTier: .interactivePreview,
            applyOptical: false,
            applyFilm: true,
            filmEngineVersion: .v3
        )
        let v3Result = try await coordinator.renderLinear(
            linearRGB: linearRGB,
            width: width,
            height: height,
            request: v3Request
        )
        #expect(v3Result.pipelineTag == "SpectralV3")
        let film = try #require(v3Result.filmRender)
        #expect(film.stockID == stock.id)
        #expect(v3Result.width == width && v3Result.height == height)
        let display = film.displayRGB()
        #expect(display.count == width * height * 3)
        #expect(display.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        #expect(v3Result.cgImage.width == width && v3Result.cgImage.height == height)
    }
}

