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

    @Test("SpectralV3Uniforms matches the documented 416-byte / 16-byte-aligned Metal ABI")
    func spectralV3UniformsABI() {
        #expect(MemoryLayout<SpectralV3Uniforms>.size == SpectralV3Uniforms.byteSize)
        #expect(MemoryLayout<SpectralV3Uniforms>.size == 416)
        #expect(MemoryLayout<SpectralV3Uniforms>.stride == 416)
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
        // Stage 10E 3D color science fields.
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.specMatrixRow0) ?? -1) == 224)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.specMatrixRow1) ?? -1) == 240)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.specMatrixRow2) ?? -1) == 256)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.process) ?? -1) == 272)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.hueShiftA) ?? -1) == 288)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.hueShiftB) ?? -1) == 304)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.hueSatA) ?? -1) == 320)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.hueSatB) ?? -1) == 336)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.satTone) ?? -1) == 352)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.shadowTintAB) ?? -1) == 368)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.midTintAB) ?? -1) == 384)
        #expect((MemoryLayout<SpectralV3Uniforms>.offset(of: \.highTintAB) ?? -1) == 400)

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

    @Test("Spectral V3 stock params explicitly cover all 23 catalog stocks with normalized matrices")
    func stockCoverageResolvesAllCatalogStocks() throws {
        let catalog = FilmStockLoader.loadCatalog(from: .main)
        #expect(catalog.count == 23)
        let catalogIDs = Set(catalog.map(\.id))
        #expect(SpectralFilmV3Stocks.primaryIDs.count == 23)
        #expect(Set(SpectralFilmV3Stocks.primaryIDs) == catalogIDs)
        #expect(SpectralFilmV3Stocks.explicitStocks.count == 23)
        #expect(Set(SpectralFilmV3Stocks.explicitStocks.map(\.id)) == catalogIDs)
        #expect(SpectralFilmV3Stocks.explicitByID.count == 23)
        // Zero generic fallback: every catalog stock resolves to its explicit profile.
        let fingerprints = Set(SpectralFilmV3Stocks.explicitStocks.map { "\($0)" })
        #expect(fingerprints.count == 23, "distinct explicit profiles collapsed together")

        for stock in catalog {
            let params = SpectralFilmV3Stocks.params(for: stock)
            let explicit = try #require(SpectralFilmV3Stocks.explicitByID[stock.id])
            #expect(params == explicit)
            #expect(params.id == stock.id)
            #expect(params.processType <= 3)
            #expect(params.inputBalanceRGB == [1.0, 1.0, 1.0], "neutral prepare: no CAT16 gel gain")
            #expect(params.negativeGamma > 0.3 && params.negativeGamma < 1.0)
            #expect(params.negDMax > params.negDMin)
            #expect(params.printGamma > 1.0 && params.printGamma < 3.2)
            #expect(params.printDMax > params.printDMin)
            #expect(params.whitePoint > 0.5 && params.whitePoint <= 1.0)
            #expect(params.couplerRow0.count == 3 && params.couplerRow1.count == 3 && params.couplerRow2.count == 3)
            #expect(params.halationTint.count == 3)
            #expect(params.hueShift.count == 6 && params.hueSat.count == 6)
            #expect(params.shadowTintAB.count == 2 && params.midTintAB.count == 2 && params.highTintAB.count == 2)
            if stock.isMonochrome {
                #expect(params.monochrome)
                #expect(params.processType == 3)
                #expect(params.couplerStrength == 0)
                #expect(params.saturation == 0)
                #expect(params.specMatrixRow0.count == 3)
                let weightSum = params.specMatrixRow0.reduce(0, +)
                #expect(abs(weightSum - 1.0) < 1e-4, "\(stock.id) mono weights sum \(weightSum)")
                #expect(params.specMatrixRow1 == [0, 0, 0] && params.specMatrixRow2 == [0, 0, 0])
            } else {
                #expect(!params.monochrome)
                #expect(params.processType != 3)
                #expect(params.couplerStrength >= 0.3 && params.couplerStrength <= 1.0)
                for (name, row) in [
                    ("row0", params.specMatrixRow0),
                    ("row1", params.specMatrixRow1),
                    ("row2", params.specMatrixRow2)
                ] {
                    let rowSum = row.reduce(0, +)
                    #expect(abs(rowSum - 1.0) < 1e-4, "\(stock.id) \(name) sum \(rowSum)")
                }
            }
            let uniforms = SpectralV3Uniforms.make(params: params, width: 64, height: 64)
            #expect(uniforms.negCurve.x.isFinite && uniforms.printTone.z.isFinite)
            #expect(uniforms.halation.z.isFinite && uniforms.halation.w.isFinite)
            #expect(uniforms.printLook.y.isFinite && uniforms.printLook.z.isFinite && uniforms.printLook.w.isFinite)
            #expect(uniforms.process.x == params.processType)
            #expect(uniforms.specMatrixRow0.w == 0 && uniforms.specMatrixRow1.w == 0 && uniforms.specMatrixRow2.w == 0)
        }

        // Process type matches the catalog JSON taxonomy (legacy ECN-2 cinema/archival = 0).
        let expectedProcess: [String: UInt32] = [
            "archival_faded_print": 0,
            "vision3_500t_2383": 0,
            "vision3_250d_2383": 0,
            "vision3_500t_3513": 0,
            "kodak_vision3_50d_2383": 0,
            "fuji_provia_100f": 2,
            "fuji_velvia_50": 2,
            "fuji_astia_soft": 2,
            "kodak_trix_400": 3,
            "fuji_acros_100": 3,
            "ilford_hp5_400": 3
        ]
        for stock in catalog {
            let params = SpectralFilmV3Stocks.params(for: stock)
            let expected = expectedProcess[stock.id] ?? (stock.isMonochrome ? 3 : 1)
            #expect(params.processType == expected, "\(stock.id) processType \(params.processType) != \(expected)")
        }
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
            // Warm-neutral stock character: bounded spread (no heavy green/pink gel wash) and
            // green stays close to the R/B midpoint.
            let spread = max(r, max(g, b)) - min(r, min(g, b))
            #expect(spread < 0.04, "neutral ramp trim too large at \(index): \(r), \(g), \(b)")
            let greenOffset = abs(g - 0.5 * (r + b))
            #expect(greenOffset < 0.02, "green/magenta gel wash at \(index): \(r), \(g), \(b)")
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

    // MARK: - 7. Spectral V4 (Stage 10D)

    @Test("SpectralV4Uniforms matches the documented 128-byte Metal ABI and the filter ABI is 32 bytes")
    func spectralV4UniformsABI() {
        #expect(MemoryLayout<SpectralV4Uniforms>.size == SpectralV4Uniforms.byteSize)
        #expect(MemoryLayout<SpectralV4Uniforms>.size == 128)
        #expect(MemoryLayout<SpectralV4Uniforms>.stride == 128)
        #expect(MemoryLayout<SpectralV4Uniforms>.alignment == 16)
        #expect((MemoryLayout<SpectralV4Uniforms>.offset(of: \.dimensions) ?? -1) == 0)
        #expect((MemoryLayout<SpectralV4Uniforms>.offset(of: \.grain) ?? -1) == 16)
        #expect((MemoryLayout<SpectralV4Uniforms>.offset(of: \.grainCloudUM) ?? -1) == 32)
        #expect((MemoryLayout<SpectralV4Uniforms>.offset(of: \.grainStdScale) ?? -1) == 48)
        #expect((MemoryLayout<SpectralV4Uniforms>.offset(of: \.spatialDir) ?? -1) == 64)
        #expect((MemoryLayout<SpectralV4Uniforms>.offset(of: \.dirMoments) ?? -1) == 80)
        #expect((MemoryLayout<SpectralV4Uniforms>.offset(of: \.halation) ?? -1) == 96)
        #expect((MemoryLayout<SpectralV4Uniforms>.offset(of: \.halationLook) ?? -1) == 112)

        #expect(MemoryLayout<SpectralV4DirFilterUniforms>.size == SpectralV4DirFilterUniforms.byteSize)
        #expect(MemoryLayout<SpectralV4DirFilterUniforms>.size == 32)
        #expect(MemoryLayout<SpectralV4DirFilterUniforms>.stride == 32)
        #expect(MemoryLayout<SpectralV4DirFilterUniforms>.alignment == 16)
    }

    // MARK: - 7b. Stage 10E 3D color science (real-Metal point kernel)

    private static func runPointKernel(
        assets: MetalAssets,
        stock: FilmStockProfile,
        rgb: [Float],
        width: Int,
        height: Int
    ) throws -> [Float] {
        let params = SpectralFilmV3Stocks.params(for: stock)
        let uniforms = SpectralV3Uniforms.make(
            params: params,
            width: width,
            height: height,
            seed: 7,
            grainEnabled: false
        )
        let input = try makeTexture(assets, width: width, height: height, format: .rgba32Float, rgb: rgb)
        let output = try makeTexture(assets, width: width, height: height, format: .rgba32Float)
        try dispatch(assets, kernel: "spectralV3PointKernel", width: width, height: height) { encoder in
            encoder.setTexture(input, index: 0)
            encoder.setTexture(output, index: 1)
            setUniform(uniforms, on: encoder, index: 0)
        }
        return readRGBA32(output)
    }

    private static func pointRGB(
        _ assets: MetalAssets,
        stock: FilmStockProfile,
        patches: [[Float]]
    ) throws -> [[Float]] {
        let flat = patches.flatMap { $0 }
        let raw = try runPointKernel(assets: assets, stock: stock, rgb: flat, width: patches.count, height: 1)
        return (0..<patches.count).map { index in
            [raw[index * 4], raw[index * 4 + 1], raw[index * 4 + 2]]
        }
    }

    @Test("Stage 10E real-Metal 3D color science: neutral sanity, stock separation, fade floor and shadow safety")
    func spectralV3StockSeparationNeutralAndShadowSafety() throws {
        let assets = try Self.loadMetal()
        let catalog = FilmStockLoader.loadCatalog(from: .main)
        let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        func stock(_ id: String) throws -> FilmStockProfile { try #require(byID[id]) }

        // 1. Neutral grey 0.18 stays clean across all 23 stocks (no green/pink gel wash).
        let grey: [Float] = [0.18, 0.18, 0.18]
        var midLuma: [String: Float] = [:]
        for item in catalog {
            let rgb = try Self.pointRGB(assets, stock: item, patches: [grey])[0]
            #expect(rgb.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
            let spread = (rgb.max() ?? 0) - (rgb.min() ?? 0)
            if item.isMonochrome {
                #expect(spread < 1e-4, "\(item.id) mono neutral spread \(spread)")
            } else {
                #expect(spread < 0.03, "\(item.id) neutral spread \(spread): \(rgb)")
                let greenOffset = abs(rgb[1] - 0.5 * (rgb[0] + rgb[2]))
                #expect(greenOffset < 0.02, "\(item.id) green/pink wash \(rgb)")
            }
            midLuma[item.id] = Self.luma(rgb[0], rgb[1], rgb[2])
        }
        // 2. Pro 400H mid-grey brighter/more open than Provia 100F and Classic Neg.
        let pro400hMid = try #require(midLuma["fuji_pro_400h"])
        let proviaMid = try #require(midLuma["fuji_provia_100f"])
        let classicNegMid = try #require(midLuma["fuji_classic_neg"])
        let portra800Mid = try #require(midLuma["kodak_portra_800"])
        #expect(pro400hMid > proviaMid + 0.01)
        #expect(pro400hMid > classicNegMid + 0.015)
        #expect(portra800Mid >= 0.18 && portra800Mid <= 0.215)

        // 3. Classic Neg cyan-teal cooler shadows vs amber-copper warmer highlights, steeper than Pro 400H.
        let classicNeg = try stock("fuji_classic_neg")
        let cnTones = try Self.pointRGB(assets, stock: classicNeg, patches: [[0.04, 0.04, 0.04], [0.8, 0.8, 0.8]])
        #expect(cnTones[0][2] > cnTones[0][0] + 0.002, "Classic Neg shadow not cyan-teal: \(cnTones[0])")
        #expect(cnTones[1][0] > cnTones[1][2] + 0.02, "Classic Neg highlight not amber-copper: \(cnTones[1])")
        #expect((cnTones[1][0] - cnTones[1][2]) - (cnTones[0][0] - cnTones[0][2]) > 0.03)
        func contrastRatio(_ item: FilmStockProfile) throws -> Float {
            let out = try Self.pointRGB(assets, stock: item, patches: [[0.05, 0.05, 0.05], [0.18, 0.18, 0.18]])
            let low = Self.luma(out[0][0], out[0][1], out[0][2])
            let high = Self.luma(out[1][0], out[1][1], out[1][2])
            return high / max(low, 1e-9)
        }
        let classicNegContrast = try contrastRatio(classicNeg)
        let pro400hContrast = try contrastRatio(try stock("fuji_pro_400h"))
        #expect(classicNegContrast > pro400hContrast * 1.4)

        // 4. Portra 800 warmer on skin/yellows than Pro 400H.
        let portra800 = try stock("kodak_portra_800")
        let pro400h = try stock("fuji_pro_400h")
        let skin: [Float] = [0.55, 0.38, 0.28]
        let yellow: [Float] = [0.60, 0.50, 0.15]
        let p800Tones = try Self.pointRGB(assets, stock: portra800, patches: [skin, yellow])
        let p400hTones = try Self.pointRGB(assets, stock: pro400h, patches: [skin, yellow])
        #expect((p800Tones[0][0] - p800Tones[0][2]) > (p400hTones[0][0] - p400hTones[0][2]) + 0.01)
        #expect((p800Tones[1][0] - p800Tones[1][2]) > (p400hTones[1][0] - p400hTones[1][2]) + 0.02)

        // 5. Velvia 50 > Provia 100F > Classic Chrome primary saturation.
        let primaries: [[Float]] = [[0.60, 0.10, 0.08], [0.08, 0.50, 0.10], [0.08, 0.12, 0.60]]
        func primarySaturation(_ item: FilmStockProfile) throws -> Float {
            let out = try Self.pointRGB(assets, stock: item, patches: primaries)
            let chroma = out.map { ($0.max() ?? 0) - ($0.min() ?? 0) }
            return chroma.reduce(0, +) / Float(chroma.count)
        }
        let velviaSat = try primarySaturation(try stock("fuji_velvia_50"))
        let proviaSat = try primarySaturation(try stock("fuji_provia_100f"))
        let chromeSat = try primarySaturation(try stock("fuji_classic_chrome"))
        #expect(velviaSat > proviaSat + 0.03, "Velvia \(velviaSat) vs Provia \(proviaSat)")
        #expect(proviaSat > chromeSat + 0.2, "Provia \(proviaSat) vs Classic Chrome \(chromeSat)")

        // 6. Archival Faded Print subtle lift (~0.04-0.07 sRGB-ish), not milky pink.
        let archival = try stock("archival_faded_print")
        let archBlack = try Self.pointRGB(assets, stock: archival, patches: [[0.002, 0.002, 0.002]])[0]
        let archLuma = Self.luma(archBlack[0], archBlack[1], archBlack[2])
        let archSRGB = MasterRenderCoordinator.linearToSRGB(archLuma)
        #expect(archSRGB >= 0.04 && archSRGB <= 0.075, "archival fade floor sRGB \(archSRGB)")
        #expect((archBlack.max() ?? 0) - (archBlack.min() ?? 0) < 0.01, "archival fade pink/milky: \(archBlack)")

        // 7. Zero blue-shadow explosion on noisy dark pixels across all 23 stocks.
        let noisy: [[Float]] = [
            [0.0005, 0.001, 0.004],
            [0.001, 0.0005, 0.004],
            [0.004, 0.001, 0.0005],
            [0.0005, 0.004, 0.001],
            [0.004, 0.0005, 0.001]
        ]
        for item in catalog {
            let out = try Self.pointRGB(assets, stock: item, patches: noisy)
            let maxSpread = out.map { ($0.max() ?? 0) - ($0.min() ?? 0) }.max() ?? 0
            let maxValue = out.flatMap { $0 }.max() ?? 0
            #expect(out.flatMap { $0 }.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
            #expect(maxSpread < 0.005, "\(item.id) noisy dark shadow chroma exploded: \(maxSpread)")
            #expect(maxValue < 0.02, "\(item.id) noisy dark shadow lifted: \(maxValue)")
        }
    }

    @Test("Stage 10E monochrome purity: every B&W stock is strictly achromatic in V2, V3 and V4")
    func monochromePurityAcrossV2V3V4() async throws {
        let catalog = FilmStockLoader.loadCatalog(from: .main)
        let monochromeStocks = catalog.filter(\.isMonochrome)
        #expect(monochromeStocks.count == 3)
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first)
        let coordinator = try MasterRenderCoordinator()
        let width = 8
        let height = 8
        // Saturated RGB input pixels (R, G, B primaries + skin/blue mixes).
        let saturatedPixels: [[Float]] = [
            [0.80, 0.05, 0.05], [0.05, 0.80, 0.05], [0.05, 0.05, 0.80], [0.90, 0.50, 0.10],
            [0.02, 0.20, 0.70], [0.60, 0.10, 0.50], [0.20, 0.70, 0.10], [0.35, 0.35, 0.05]
        ]
        var linearRGB = [Float]()
        linearRGB.reserveCapacity(width * height * 3)
        for index in 0..<(width * height) {
            let pixel = saturatedPixels[index % saturatedPixels.count]
            linearRGB.append(contentsOf: pixel)
        }
        for stock in monochromeStocks {
            for engine in [FilmEngineVersion.v2, .v3, .v4] {
                let request = RenderRequest(
                    mode: .filmOnly,
                    stock: stock,
                    lens: lens,
                    qualityTier: .interactivePreview,
                    applyOptical: false,
                    applyFilm: true,
                    filmEngineVersion: engine
                )
                let result = try await coordinator.renderLinear(
                    linearRGB: linearRGB,
                    width: width,
                    height: height,
                    request: request
                )
                let film = try #require(result.filmRender)
                let display = film.displayRGB()
                #expect(display.count == width * height * 3)
                var maxSpread: Float = 0
                for index in 0..<(width * height) {
                    let r = display[index * 3]
                    let g = display[index * 3 + 1]
                    let b = display[index * 3 + 2]
                    #expect(r.isFinite && g.isFinite && b.isFinite)
                    maxSpread = max(maxSpread, max(abs(r - g), max(abs(g - b), abs(r - b))))
                }
                #expect(maxSpread < 1e-4, "\(stock.id) \(engine.rawValue) not monochrome: spread \(maxSpread)")
            }
        }
    }

    @Test("Stage 10E neutral Spectral V3/V4 prepare skips CAT16 stock-gel warping (500T/250D clean)")
    func spectralNeutralPrepareKeepsWhitesClean() async throws {
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first)
        let catalog = FilmStockLoader.loadCatalog(from: .main)
        let tungsten = try #require(catalog.first { $0.id == "vision3_500t_2383" })
        let daylight = try #require(catalog.first { $0.id == "vision3_250d_2383" })
        let coordinator = try MasterRenderCoordinator()
        let width = 8
        let height = 8
        let neutral = [Float](repeating: 0.18, count: width * height * 3)
        for stock in [tungsten, daylight] {
            for engine in [FilmEngineVersion.v3, .v4] {
                let request = RenderRequest(
                    mode: .filmOnly,
                    stock: stock,
                    lens: lens,
                    qualityTier: .interactivePreview,
                    applyOptical: false,
                    applyFilm: true,
                    filmEngineVersion: engine
                )
                let result = try await coordinator.renderLinear(
                    linearRGB: neutral,
                    width: width,
                    height: height,
                    request: request
                )
                let display = try #require(result.filmRender).displayRGB()
                let r = display[0]
                let g = display[1]
                let b = display[2]
                let spread = max(r, max(g, b)) - min(r, min(g, b))
                #expect(spread < 0.05, "\(stock.id) \(engine.rawValue) neutral grey gel cast: \(r), \(g), \(b)")
                let luma = Self.luma(r, g, b)
                #expect(luma > 0.35 && luma < 0.62)
            }
        }
        // Distinct stock character on a colour patch (no collapsed generic profile).
        let patches = [Float](repeating: 0.55, count: width * height * 3)
        func colorRender(_ stock: FilmStockProfile) async throws -> [Float] {
            let request = RenderRequest(
                mode: .filmOnly,
                stock: stock,
                lens: lens,
                qualityTier: .interactivePreview,
                applyOptical: false,
                applyFilm: true,
                filmEngineVersion: .v3
            )
            let result = try await coordinator.renderLinear(
                linearRGB: patches,
                width: width,
                height: height,
                request: request
            )
            return try #require(result.filmRender).displayRGB()
        }
        let tOut = try await colorRender(tungsten)
        let dOut = try await colorRender(daylight)
        let maxDiff = zip(tOut, dOut).map { pair in abs(pair.0 - pair.1) }.max() ?? 0
        #expect(maxDiff > 0.002, "500T and 250D collapsed to identical output: \(maxDiff)")
    }

    @Test("Spectral V4 persists, derives params for all 23 stocks and packs the V4 uniform contract")
    func spectralV4VersionParamsAndUniforms() throws {
        #expect(FilmEngineVersion.v4.rawValue == "v4")
        #expect(FilmEngineVersion.v4.displayName == "Spectral V4 (Beta)")
        let suiteName = "Stage10SpectralV3Tests.V4.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        FilmEngineVersion.save(.v4, to: defaults)
        #expect(FilmEngineVersion.load(from: defaults) == .v4)
        #expect(defaults.string(forKey: FilmEngineVersion.storageKey) == "v4")

        let catalog = FilmStockLoader.loadCatalog(from: .main)
        #expect(catalog.count == 23)
        for stock in catalog {
            let params = SpectralFilmV3Stocks.params(for: stock)
            let v4 = SpectralFilmV3Stocks.v4Params(for: stock)
            #expect(v4.monochrome == stock.isMonochrome)
            #expect(v4.cloudSigmaUM.count == 3)
            #expect(v4.cloudSigmaUM.allSatisfy { $0.isFinite && $0 > 0.3 && $0 < 5.0 })
            #expect(v4.grainSigma >= 0 && v4.grainSigma <= 0.08)
            #expect(v4.clumpRatio > 1 && v4.binomialResidual > 0 && v4.binomialResidual < 1)
            #expect(v4.scatterAmount >= 0 && v4.scatterAmount <= SpectralV4Math.scatterMax + 1e-6)
            if stock.isMonochrome {
                #expect(v4.spatialDirGamma == 0)
            } else {
                #expect(v4.spatialDirGamma > 0 && v4.spatialDirGamma <= 4)
            }
            let u12 = SpectralV4Uniforms.make(params: params, v4: v4, width: 4032, height: 16, seed: 7)
            #expect(abs(u12.grain.x - params.grainSigma) < 1e-6)
            #expect(abs(u12.grainCloudUM.w - SpectralV4Math.pixelUM12MP) < 1e-3)
            #expect(abs(u12.grainStdScale.x - 1) < 1e-3)
            #expect(abs(u12.grainStdScale.y - 1) < 1e-3)
            #expect(abs(u12.grainStdScale.z - 1) < 1e-3)
            #expect(u12.dimensions.x == 4032 && u12.dimensions.y == 16 && u12.dimensions.z == 7)
            #expect(abs(u12.halation.y + u12.halation.z + u12.halation.w - 1) < 1e-5)
            #expect(abs(u12.halationLook.x - params.halationStrength) < 1e-6)
            #expect((u12.dimensions.w & 2) != 0)
            if v4.monochrome {
                #expect((u12.dimensions.w & 4) == 0)
            }
            let u48 = SpectralV4Uniforms.make(params: params, v4: v4, width: 8064, height: 16, seed: 7)
            #expect(abs(u48.grainCloudUM.w - SpectralV4Math.pixelUM12MP * 0.5) < 1e-3)
            #expect(u48.grainStdScale.x > 1.3)
            #expect(u48.grainStdScale.z > u48.grainStdScale.x)
        }

        let stock = try #require(catalog.first(where: { $0.id == "vision3_500t_2383" }))
        let params = SpectralFilmV3Stocks.params(for: stock)
        let v4 = SpectralFilmV3Stocks.v4Params(for: stock)
        #expect(abs(v4.spatialDirGamma - 2.11) < 1e-5)
        let preview = SpectralV4Uniforms.make(params: params, v4: v4, width: 1024, height: 16, seed: 7, preview: true)
        #expect(preview.halation.w == 0)
        #expect((preview.dimensions.w & 8) == 0)
        #expect(preview.spatialDir.z == 0)
        let full = SpectralV4Uniforms.make(params: params, v4: v4, width: 1024, height: 16, seed: 7, preview: false)
        #expect(full.halation.w > 0)
        #expect((full.dimensions.w & 8) != 0)
        #expect(full.dirMoments.x > 0 && full.dirMoments.y > 0)
    }

    @Test("Spectral V4 routing tags, Film: None bypass and real-Metal coordinator render")
    func spectralV4RoutingAndCoordinatorRender() async throws {
        #expect(MasterRenderCoordinator.resolvedFilmEngine(applyFilm: false, version: .v4) == nil)
        #expect(MasterRenderCoordinator.resolvedFilmEngine(applyFilm: true, version: .v4) == .v4)
        #expect(MasterRenderCoordinator.filmPipelineTag(for: .filmOnly, version: .v4) == "SpectralV4")
        #expect(MasterRenderCoordinator.filmPipelineTag(for: .cinemaFull, version: .v4) == "Optical23+SpectralV4")
        #expect(MasterRenderCoordinator.filmPipelineTag(for: .opticalOnly, version: .v4) == "Optical23")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .cinemaFull, applyOptical: true, applyFilm: true, filmEngineVersion: .v4) == "Optical23+SpectralV4")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .filmOnly, applyOptical: false, applyFilm: true, filmEngineVersion: .v4) == "SpectralV4")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .cinemaFull, applyOptical: false, applyFilm: true, filmEngineVersion: .v4) == "SpectralV4")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .filmOnly, applyOptical: false, applyFilm: false, filmEngineVersion: .v4) == "Neutral")
        #expect(MasterRenderCoordinator.resolvedPipelineTag(mode: .opticalOnly, applyOptical: true, applyFilm: true, filmEngineVersion: .v4) == "Optical23")

        let lens = try #require(LensProfileLoader.loadAll(from: .main).first)
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first(where: { $0.id == "vision3_250d_2383" }))
        let coordinator = try MasterRenderCoordinator()
        let width = 32
        let height = 32
        let linearRGB = [Float](repeating: 0.18, count: width * height * 3)

        let request = RenderRequest(
            mode: .filmOnly,
            stock: stock,
            lens: lens,
            qualityTier: .interactivePreview,
            applyOptical: false,
            applyFilm: true,
            filmEngineVersion: .v4
        )
        let result = try await coordinator.renderLinear(
            linearRGB: linearRGB,
            width: width,
            height: height,
            request: request
        )
        #expect(result.pipelineTag == "SpectralV4")
        let film = try #require(result.filmRender)
        #expect(film.stockID == stock.id)
        #expect(film.width == width && film.height == height)
        let display = film.displayRGB()
        #expect(display.count == width * height * 3)
        #expect(display.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1 })
        let mean = display.reduce(0, +) / Float(display.count)
        let variance = display.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Float(display.count)
        #expect(sqrt(variance) > 0.004, "V4 midtone grain not visible: std \(sqrt(variance))")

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
        let v3Display = try #require(v3Result.filmRender).displayRGB()
        let maxDifference = zip(display, v3Display).map { pair in abs(pair.0 - pair.1) }.max() ?? 0
        #expect(maxDifference > 0.002, "V4 output is identical to V3")
    }
}

