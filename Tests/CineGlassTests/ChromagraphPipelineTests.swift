import CoreGraphics
import Foundation
import ImageIO
import Metal
import Testing
import UniformTypeIdentifiers
@testable import CineGlass

/// Stage 9B Workstream 1 tests — Chromagraph scene-linear film graph:
/// uniform ABI, `.cube` LUT parser, real-Metal primary grade, Dual-Kawase halation, exact
/// tetrahedral 3D LUT identity / channel-swap transform, pixel-locked organic grain across
/// proxy/full resolution, `SceneLinearDecoder` construction, and Display P3 HEIC EXIF round-trip.
@Suite("Stage 9B Chromagraph scene-linear film graph")
struct ChromagraphPipelineTests {
    // MARK: - Helpers

    private static func neutralSidecar() -> FilmEditSidecar {
        var sidecar = FilmEditSidecar()
        sidecar.exposureEV = 0
        sidecar.logContrast = 1
        sidecar.subtractiveDensity = 0
        sidecar.saturation = 1
        sidecar.halationStrength = 0
        sidecar.filmToeLift = 0
        sidecar.highlightRolloff = 0.9
        sidecar.grainAmplitude = 0
        sidecar.lutIntensity = 0
        return sidecar
    }

    private static func metadata() -> CaptureMetadata {
        CaptureMetadata(
            lensID: "leica_q_28_f17",
            lensEngraving: "Q 28mm F1.7",
            exifFocalLength35mm: 28.0,
            hardwareZoomFactor: 1.1667,
            aperture: 1.7,
            shutterSeconds: 1.0 / 125.0,
            iso: 100,
            ev100: 12.0,
            focusMode: .auto,
            focusDistanceMeters: 3.0,
            whiteBalanceKelvin: 5500.0,
            whiteBalanceTint: 0.0,
            timestamp: Date(timeIntervalSince1970: 1_767_000_000)
        )
    }

    private static func solidRGB(width: Int, height: Int, _ rgb: SIMD3<Float>) -> [Float] {
        var output = [Float](repeating: 0, count: width * height * 3)
        for index in 0..<(width * height) {
            output[index * 3] = rgb.x
            output[index * 3 + 1] = rgb.y
            output[index * 3 + 2] = rgb.z
        }
        return output
    }

    private static func makeSource(
        device: MTLDevice,
        width: Int,
        height: Int,
        rgb: [Float],
        scaleFactor: Float = 1.0
    ) throws -> DecodedLinearNegative {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        var rgba = [Float](repeating: 1.0, count: width * height * 4)
        for index in 0..<(width * height) {
            rgba[index * 4] = rgb[index * 3]
            rgba[index * 4 + 1] = rgb[index * 3 + 1]
            rgba[index * 4 + 2] = rgb[index * 3 + 2]
        }
        let copied: Bool = rgba.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: width * 4 * MemoryLayout<Float>.stride
            )
            return true
        }
        try #require(copied)
        return DecodedLinearNegative(
            texture: texture,
            workingSpace: .acesCG,
            fullSensorSize: CGSize(width: width, height: height),
            isProxy: scaleFactor < 0.999,
            scaleFactor: scaleFactor
        )
    }

    private static func p3OETF(_ value: Float) -> Float {
        let x = min(max(value, 0), 1)
        if x <= 0.0031308 { return x * 12.92 }
        return 1.055 * powf(x, 1.0 / 2.4) - 0.055
    }

    private static func meanRGB(_ rgba: [Float]) -> SIMD3<Float> {
        let pixelCount = rgba.count / 4
        guard pixelCount > 0 else { return .zero }
        var sum = SIMD3<Float>(0, 0, 0)
        for index in 0..<pixelCount {
            sum += SIMD3<Float>(rgba[index * 4], rgba[index * 4 + 1], rgba[index * 4 + 2])
        }
        return sum / Float(pixelCount)
    }

    private static func channel(_ rgba: [Float], x: Int, y: Int, width: Int) -> SIMD3<Float> {
        let offset = (y * width + x) * 4
        return SIMD3<Float>(rgba[offset], rgba[offset + 1], rgba[offset + 2])
    }

    private static func swappedRBIdentityCube(dimension: Int) -> String {
        let size = max(dimension, 2)
        var lines = ["TITLE \"Swap R-B \(size)\"", "LUT_3D_SIZE \(size)"]
        let scale = 1.0 / Double(size - 1)
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    // Output = input with R and B exchanged.
                    lines.append(String(format: "%.6f %.6f %.6f", Double(b) * scale, Double(g) * scale, Double(r) * scale))
                }
            }
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - 1. Uniform ABI & sidecar

    @Test("ChromagraphUniforms is a 128-byte 16-byte-aligned ABI matching the Metal struct")
    func uniformsABI() {
        #expect(MemoryLayout<ChromagraphUniforms>.stride == 128)
        #expect(MemoryLayout<ChromagraphUniforms>.alignment == 16)
        #expect(MemoryLayout<ChromagraphUniforms>.offset(of: \.exposureMultiplier) == 0)
        #expect(MemoryLayout<ChromagraphUniforms>.offset(of: \.lutIntensity) == 28)
        #expect(MemoryLayout<ChromagraphUniforms>.offset(of: \.shadowTint) == 32)
        #expect(MemoryLayout<ChromagraphUniforms>.offset(of: \.highlightTint) == 48)
        #expect(MemoryLayout<ChromagraphUniforms>.offset(of: \.halationTint) == 64)
        #expect(MemoryLayout<ChromagraphUniforms>.offset(of: \.halationThreshold) == 80)
        #expect(MemoryLayout<ChromagraphUniforms>.offset(of: \.lutIntensity) != MemoryLayout<ChromagraphUniforms>.offset(of: \.halationTint))
        #expect(MemoryLayout<ChromagraphUniforms>.offset(of: \.has3DLUT) == 112)
        #expect(MemoryLayout<ChromagraphUniforms>.offset(of: \.lutDimension) == 116)
        #expect(MemoryLayout<ChromagraphUniforms>.offset(of: \.seed) == 120)
        #expect(MemoryLayout<ChromagraphUniforms>.offset(of: \.pad0) == 124)

        var sidecar = FilmEditSidecar()
        sidecar.exposureEV = 1.5
        sidecar.temperatureShift = 0.25
        sidecar.tintShift = -0.1
        sidecar.saturation = 1.15
        sidecar.halationStrength = 0.4
        sidecar.grainSizePx = 1.8
        sidecar.grainChromaMix = 0.3
        let uniforms = ChromagraphUniforms.make(sidecar: sidecar, sourceScaleFactor: 0.5, seed: 42, lutDimension: 17)
        #expect(abs(uniforms.exposureMultiplier - powf(2.0, 1.5)) < 1e-5)
        #expect(uniforms.temperatureShift == 0.25)
        #expect(uniforms.tintShift == -0.1)
        #expect(uniforms.saturation == 1.15)
        #expect(uniforms.halationTint.x == 1.0 && abs(uniforms.halationTint.y - 0.22) < 1e-6)
        #expect(uniforms.sourceScaleFactor == 0.5)
        #expect(uniforms.grainSizePx == 1.8 && uniforms.grainChromaMix == 0.3)
        #expect(uniforms.has3DLUT == 1 && uniforms.lutDimension == 17 && uniforms.seed == 42)
        let noLUT = ChromagraphUniforms.make(sidecar: sidecar, sourceScaleFactor: 2.0, lutDimension: nil)
        #expect(noLUT.has3DLUT == 0 && noLUT.lutDimension == 2)
        #expect(noLUT.sourceScaleFactor == 2.0)
    }

    @Test("FilmEditSidecar sanitizes NaN/Inf/out-of-range values and round-trips through Codable")
    func sidecarSanitizationAndCodable() throws {
        var sidecar = FilmEditSidecar()
        sidecar.exposureEV = .nan
        sidecar.temperatureShift = 9
        sidecar.tintShift = -.infinity
        sidecar.logContrast = 100
        sidecar.subtractiveDensity = -3
        sidecar.saturation = 7
        sidecar.halationStrength = 9
        sidecar.grainAmplitude = 5
        sidecar.grainSizePx = .infinity
        sidecar.highlightRolloff = 0.99
        let clean = sidecar.sanitized()
        #expect(clean.exposureEV == 0)
        #expect(clean.temperatureShift == 1)
        #expect(clean.tintShift == 0)
        #expect(clean.logContrast == 1.6)
        #expect(clean.subtractiveDensity == 0)
        #expect(clean.saturation == 2)
        #expect(clean.halationStrength == 1.5)
        #expect(clean.grainAmplitude == 0.2)
        #expect(clean.grainSizePx == 1.6, "non-finite grain size falls back to the physical default")
        #expect(clean.highlightRolloff == 0.98)
        #expect(clean.logContrast.isFinite && clean.grainSizePx.isFinite)

        var valid = FilmEditSidecar()
        valid.exposureEV = 0.75
        valid.temperatureShift = -0.3
        valid.shadowTintRGB = SIMD3(0.02, -0.01, 0.03)
        valid.lutID = "kodak_portra_print"
        valid.grainAmplitude = 0.05
        let data = try JSONEncoder().encode(valid)
        let decoded = try JSONDecoder().decode(FilmEditSidecar.self, from: data)
        #expect(decoded == valid)
        // Legacy JSON without any Stage 9B keys still decodes with defaults.
        let legacy = try JSONDecoder().decode(FilmEditSidecar.self, from: Data("{}".utf8))
        #expect(legacy.exposureEV == 0 && legacy.halationStrength == 0.35 && legacy.lutID == nil)
    }

    // MARK: - 2. Cube LUT parser

    @Test("CubeLUTParser accepts valid .cube tables and rejects invalid headers / entry counts")
    func cubeLUTParserValidInvalid() throws {
        let cube = CubeLUTParser.identityCube(dimension: 3)
        let parsed = try CubeLUTParser.parse(cube)
        #expect(parsed.dimension == 3)
        #expect(parsed.rgbaFloat16Values.count == 27 * 4)
        #expect(parsed.rgbaFloat16Values[0] == Float16(0))
        #expect(parsed.rgbaFloat16Values[3] == Float16(1))
        // Red-fastest ordering: second entry is (0.5, 0, 0).
        #expect(parsed.rgbaFloat16Values[4] == Float16(0.5))
        #expect(parsed.rgbaFloat16Values[5] == Float16(0))
        #expect(parsed.rgbaFloat16Values[6] == Float16(0))
        // Last entry is white with opaque alpha.
        let last = (27 - 1) * 4
        #expect(parsed.rgbaFloat16Values[last] == Float16(1))
        #expect(parsed.rgbaFloat16Values[last + 1] == Float16(1))
        #expect(parsed.rgbaFloat16Values[last + 2] == Float16(1))
        #expect(parsed.rgbaFloat16Values[last + 3] == Float16(1))

        // Comments, TITLE, DOMAIN_MIN/MAX and blank lines are tolerated.
        let rich = """
        TITLE "Rich LUT"
        # comment line
        DOMAIN_MIN 0 0 0
        DOMAIN_MAX 1 1 1
        LUT_3D_SIZE 2
        0 0 0
        1 0 0
        0 1 0
        1 1 0
        0 0 1
        1 0 1
        0 1 1
        1 1 1
        """
        let richParsed = try CubeLUTParser.parse(rich)
        #expect(richParsed.dimension == 2 && richParsed.title == "Rich LUT")
        #expect(richParsed.rgbaFloat16Values.count == 8 * 4)

        #expect(throws: CubeLUTError.invalidHeader) {
            _ = try CubeLUTParser.parse("TITLE \"missing size\"\n0 0 0\n")
        }
        #expect(throws: CubeLUTError.invalidHeader) {
            _ = try CubeLUTParser.parse("LUT_3D_SIZE 1\n0 0 0\n")
        }
        do {
            _ = try CubeLUTParser.parse("LUT_3D_SIZE 2\n0 0 0\n1 1 1\n")
            Issue.record("mismatched entry count should throw")
        } catch CubeLUTError.mismatchedEntryCount(let expected, let actual) {
            #expect(expected == 8 && actual == 2)
        }
        // 1D LUT header alone is not a 3D LUT.
        #expect(throws: CubeLUTError.invalidHeader) {
            _ = try CubeLUTParser.parse("LUT_1D_SIZE 4\n0 0 0\n")
        }
    }

    // MARK: - 3. Real-Metal primary grade

    @Test("Real-Metal primary grade applies EV, log contrast, crossover and subtractive density")
    func realMetalPrimaryGrade() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let engine = try #require(FilmPipelineEngine.shared)
        let width = 16
        let height = 16
        let source = try Self.makeSource(
            device: device,
            width: width,
            height: height,
            rgb: Self.solidRGB(width: width, height: height, SIMD3(0.18, 0.18, 0.18))
        )

        let base = try await engine.renderForReadback(source: source, sidecar: Self.neutralSidecar())
        let meanEV0 = Self.meanRGB(base.rgba)
        let expectedEV0 = Self.p3OETF(0.18)
        #expect(abs(meanEV0.x - expectedEV0) < 0.006, "EV0 neutral P3 grey \(meanEV0.x) vs \(expectedEV0)")
        #expect(abs(meanEV0.y - expectedEV0) < 0.006)
        #expect(abs(meanEV0.z - expectedEV0) < 0.006)

        var plusOne = Self.neutralSidecar()
        plusOne.exposureEV = 1.0
        let ev1 = try await engine.renderForReadback(source: source, sidecar: plusOne)
        let meanEV1 = Self.meanRGB(ev1.rgba)
        let expectedEV1 = Self.p3OETF(0.36)
        #expect(abs(meanEV1.x - expectedEV1) < 0.007, "EV+1 neutral \(meanEV1.x) vs \(expectedEV1)")
        #expect(meanEV1.x > meanEV0.x + 0.1)

        // Log contrast around the 18% pivot leaves the pivot value unchanged and expands highlights.
        var contrast = Self.neutralSidecar()
        contrast.logContrast = 1.4
        let contrasted = try await engine.renderForReadback(source: source, sidecar: contrast)
        let meanContrast = Self.meanRGB(contrasted.rgba)
        #expect(abs(meanContrast.x - meanEV0.x) < 0.01, "contrast pivot 18% invariant")

        // Shadow / highlight tint crossover (shadowTint red) warms a low-key neutral.
        let darkSource = try Self.makeSource(
            device: device,
            width: 8,
            height: 8,
            rgb: Self.solidRGB(width: 8, height: 8, SIMD3(0.04, 0.04, 0.04))
        )
        var crossover = Self.neutralSidecar()
        crossover.shadowTintRGB = SIMD3(0.25, 0.0, 0.0)
        let tinted = try await engine.renderForReadback(source: darkSource, sidecar: crossover)
        let plain = try await engine.renderForReadback(source: darkSource, sidecar: Self.neutralSidecar())
        let tintedMean = Self.meanRGB(tinted.rgba)
        let plainMean = Self.meanRGB(plain.rgba)
        #expect(tintedMean.x > plainMean.x + 0.02, "shadow crossover should warm shadows")
        #expect(abs(tintedMean.y - plainMean.y) < 0.01)

        // Subtractive filmic density darkens a chroma-rich patch.
        let colorful = try Self.makeSource(
            device: device,
            width: 8,
            height: 8,
            rgb: Self.solidRGB(width: 8, height: 8, SIMD3(0.5, 0.12, 0.06))
        )
        var dense = Self.neutralSidecar()
        dense.saturation = 1.0
        dense.subtractiveDensity = 0.9
        let denseRender = try await engine.renderForReadback(source: colorful, sidecar: dense)
        let cleanRender = try await engine.renderForReadback(source: colorful, sidecar: Self.neutralSidecar())
        #expect(Self.meanRGB(denseRender.rgba).y < Self.meanRGB(cleanRender.rgba).y - 0.01, "subtractive density should darken chroma")

        // Temperature shift warms neutrals (R up, B down).
        var warm = Self.neutralSidecar()
        warm.temperatureShift = 0.6
        let warmRender = try await engine.renderForReadback(source: source, sidecar: warm)
        let warmMean = Self.meanRGB(warmRender.rgba)
        #expect(warmMean.x > meanEV0.x + 0.02)
        #expect(warmMean.z < meanEV0.z - 0.02)
    }

    // MARK: - 4. Dual-Kawase halation

    @Test("Real-Metal Dual-Kawase halation blooms red-orange light beyond bright highlights")
    func realMetalHalation() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let engine = try #require(FilmPipelineEngine.shared)
        let width = 64
        let height = 64
        var rgb = [Float](repeating: 0.02, count: width * height * 3)
        // Bright 10×10 specular block in the center.
        for y in 28..<36 {
            for x in 28..<36 {
                let offset = (y * width + x) * 3
                rgb[offset] = 6.0
                rgb[offset + 1] = 6.0
                rgb[offset + 2] = 6.0
            }
        }
        let source = try Self.makeSource(device: device, width: width, height: height, rgb: rgb)

        var sidecar = Self.neutralSidecar()
        sidecar.halationThreshold = 0.8
        sidecar.halationStrength = 1.0
        sidecar.halationRadius = 2.5
        let withHalo = try await engine.renderForReadback(source: source, sidecar: sidecar)
        let withoutHalo = try await engine.renderForReadback(source: source, sidecar: Self.neutralSidecar())

        // Sample a ring outside the bright block; red channel must gain more than blue.
        let haloPixel = Self.channel(withHalo.rgba, x: 22, y: 32, width: width)
        let plainPixel = Self.channel(withoutHalo.rgba, x: 22, y: 32, width: width)
        let haloGain = haloPixel - plainPixel
        #expect(haloGain.x > 0.015, "red-orange halation gain \(haloGain.x)")
        #expect(haloGain.x > haloGain.z * 2.0, "halation tint should be red/orange (R gain \(haloGain.x), B gain \(haloGain.z))")
        #expect(haloGain.x > haloGain.y, "halation R gain should exceed G gain")

        // Energy conservation sanity: halo must not blow the image past display range.
        var allFinite = true
        var maxValue: Float = 0
        for index in 0..<(width * height) {
            for c in 0..<3 {
                let v = withHalo.rgba[index * 4 + c]
                if !v.isFinite || v < 0 || v > 1.0001 { allFinite = false }
                maxValue = max(maxValue, v)
            }
        }
        #expect(allFinite)
        #expect(maxValue <= 1.0001)
        // A far corner receives far less spill than the inner ring and stays inside display range.
        let cornerNear = Self.channel(withHalo.rgba, x: 3, y: 3, width: width)
        let cornerPlain = Self.channel(withoutHalo.rgba, x: 3, y: 3, width: width)
        let cornerGain = cornerNear.x - cornerPlain.x
        #expect(cornerGain < 0.06, "far-corner halation spill \(cornerGain)")
        #expect(cornerGain < haloGain.x * 0.6, "halo concentrated near the highlight (ring \(haloGain.x) vs corner \(cornerGain))")
    }

    // MARK: - 5. Tetrahedral 3D LUT identity & transform

    @Test("Exact tetrahedral 3D .cube LUT preserves identity and applies a channel-swap transform")
    func realMetalTetrahedralLUT() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let engine = try #require(FilmPipelineEngine.shared)
        let width = 16
        let height = 16
        let source = try Self.makeSource(
            device: device,
            width: width,
            height: height,
            rgb: Self.solidRGB(width: width, height: height, SIMD3(0.2, 0.16, 0.12))
        )
        var base = Self.neutralSidecar()
        base.lutIntensity = 1.0
        let noLUT = try await engine.renderForReadback(source: source, sidecar: base)
        let baseMean = Self.meanRGB(noLUT.rgba)

        // Identity 17^3 LUT -> output equals the non-LUT render.
        let identity = CubeLUTParser.identityCube(dimension: 17)
        let withIdentity = try await engine.renderForReadback(source: source, sidecar: base, lutCubeText: identity)
        let identityMean = Self.meanRGB(withIdentity.rgba)
        #expect(abs(identityMean.x - baseMean.x) < 0.012, "identity LUT ΔR \(abs(identityMean.x - baseMean.x))")
        #expect(abs(identityMean.y - baseMean.y) < 0.012)
        #expect(abs(identityMean.z - baseMean.z) < 0.012)

        // Channel-swapped R<->B LUT -> R_out ≈ B_base, B_out ≈ R_base, G unchanged.
        let swap = Self.swappedRBIdentityCube(dimension: 17)
        let swapped = try await engine.renderForReadback(source: source, sidecar: base, lutCubeText: swap)
        let swapMean = Self.meanRGB(swapped.rgba)
        #expect(abs(swapMean.x - baseMean.z) < 0.02, "swapped R \(swapMean.x) vs base B \(baseMean.z)")
        #expect(abs(swapMean.z - baseMean.x) < 0.02, "swapped B \(swapMean.z) vs base R \(baseMean.x)")
        #expect(abs(swapMean.y - baseMean.y) < 0.012, "green preserved through R<->B LUT")
        // Also verify LUT texture creation path with an explicit device.
        let parsed = try CubeLUTParser.parse(identity)
        let texture = try CubeLUTParser.makeTexture3D(from: parsed, device: device)
        #expect(texture.textureType == .type3D)
        #expect(texture.width == 17 && texture.height == 17 && texture.depth == 17)
        #expect(texture.pixelFormat == .rgba16Float)
    }

    // MARK: - 6. Pixel-locked organic grain

    @Test("Grain is pixel-locked: a 0.5× proxy shows the identical physical grain field")
    func pixelLockedGrain() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let engine = try #require(FilmPipelineEngine.shared)
        let fullSize = 64
        let proxySize = 32
        let fullSource = try Self.makeSource(
            device: device,
            width: fullSize,
            height: fullSize,
            rgb: Self.solidRGB(width: fullSize, height: fullSize, SIMD3(0.18, 0.18, 0.18)),
            scaleFactor: 1.0
        )
        let proxySource = try Self.makeSource(
            device: device,
            width: proxySize,
            height: proxySize,
            rgb: Self.solidRGB(width: proxySize, height: proxySize, SIMD3(0.18, 0.18, 0.18)),
            scaleFactor: 0.5
        )
        var grain = Self.neutralSidecar()
        grain.grainAmplitude = 0.07
        grain.grainSizePx = 2.0
        grain.grainChromaMix = 0.25
        let full = try await engine.renderForReadback(source: fullSource, sidecar: grain)
        let proxy = try await engine.renderForReadback(source: proxySource, sidecar: grain)
        let clean = try await engine.renderForReadback(source: fullSource, sidecar: Self.neutralSidecar())
        let cleanMean = Self.meanRGB(clean.rgba)

        var alignedDiff: Float = 0
        var misalignedDiff: Float = 0
        var grainEnergy: Double = 0
        for y in 0..<proxySize {
            for x in 0..<proxySize {
                let p = Self.channel(proxy.rgba, x: x, y: y, width: proxySize)
                let fullAligned = Self.channel(full.rgba, x: x * 2, y: y * 2, width: fullSize)
                let fullMisaligned = Self.channel(full.rgba, x: x, y: y, width: fullSize)
                alignedDiff += abs(p.x - fullAligned.x) + abs(p.y - fullAligned.y) + abs(p.z - fullAligned.z)
                misalignedDiff += abs(p.x - fullMisaligned.x) + abs(p.y - fullMisaligned.y) + abs(p.z - fullMisaligned.z)
                grainEnergy += Double(abs(p.x - cleanMean.x))
            }
        }
        alignedDiff /= Float(proxySize * proxySize * 3)
        misalignedDiff /= Float(proxySize * proxySize * 3)
        grainEnergy /= Double(proxySize * proxySize)
        #expect(grainEnergy > 0.004, "grain must be visible at amplitude 0.07 (mean |Δ| \(grainEnergy))")
        #expect(alignedDiff < 0.01, "proxy grain aligned with full-res sensor coordinates (avg Δ \(alignedDiff))")
        #expect(alignedDiff < misalignedDiff * 0.5, "aligned grain diff \(alignedDiff) << misaligned \(misalignedDiff)")

        // Midtone weighting: grain near black is weaker than at mid-gray.
        let blackFull = try Self.makeSource(
            device: device,
            width: fullSize,
            height: fullSize,
            rgb: Self.solidRGB(width: fullSize, height: fullSize, SIMD3(0.005, 0.005, 0.005))
        )
        let blackNoisy = try await engine.renderForReadback(source: blackFull, sidecar: grain)
        let blackClean = try await engine.renderForReadback(source: blackFull, sidecar: Self.neutralSidecar())
        let blackMean = Self.meanRGB(blackClean.rgba)
        var blackEnergy: Double = 0
        for index in 0..<(fullSize * fullSize) {
            blackEnergy += Double(abs(blackNoisy.rgba[index * 4] - blackMean.x))
        }
        blackEnergy /= Double(fullSize * fullSize)
        #expect(blackEnergy < grainEnergy * 0.6, "midtone-weighted grain should be weaker in deep shadows")
    }

    // MARK: - 7. Scene-linear decoder + Display P3 HEIC EXIF export

    @Test("SceneLinearDecoder working spaces and constructors are valid")
    func sceneLinearDecoderSetup() async throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let aces = WorkingColorSpace.acesCG
        let rec2020 = WorkingColorSpace.linearRec2020
        #expect(aces.cgColorSpace.name == CGColorSpace.acescgLinear)
        #expect(rec2020.cgColorSpace.name == CGColorSpace.linearITUR_2020)
        #expect(aces.rawValue == "acesCG" && WorkingColorSpace(rawValue: "linearRec2020") == .linearRec2020)
        let decoder = SceneLinearDecoder(device: device, commandQueue: queue, workingSpace: .acesCG)
        #expect(HardwareFocalMatcher.fullFrameDiagonalMM > 43.2)
        let cachedBefore = await decoder.cachedProxyCount()
        #expect(cachedBefore == 0)
        await decoder.clearProxyCache()
        let cachedAfter = await decoder.cachedProxyCount()
        #expect(cachedAfter == 0)
    }

    @Test("Display P3 10-bit HEIC export embeds CineGlass EXIF and decodes upright")
    func displayP3HEICExport() async throws {
        let width = 96
        let height = 64
        var rgb = [Float]()
        rgb.reserveCapacity(width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                rgb.append(Float(x) / Float(width - 1) * 0.8 + 0.05)
                rgb.append(Float(y) / Float(height - 1) * 0.6 + 0.1)
                rgb.append(0.35)
            }
        }
        let metadata = Self.metadata()
        let filmTag = FilmExifTag(
            lensId: metadata.lensID,
            filmStockId: "kodak_portra_400",
            printStock: "Kodak 2383",
            printerLightsRGB: [25, 25, 25],
            pipeline: "Chromagraph"
        )
        let data = try FilmPipelineEngine.encodeDisplayP3HEIC(
            displayRGB: rgb,
            width: width,
            height: height,
            metadata: metadata,
            filmTag: filmTag
        )
        #expect(data.count > 400)
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == width && image.height == height)
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        let tiff = try #require(properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        #expect((tiff[kCGImagePropertyTIFFSoftware] as? String) == "CineGlass")
        let exif = try #require(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect((exif[kCGImagePropertyExifLensModel] as? String) == "Q 28mm F1.7")
        let focal = (exif[kCGImagePropertyExifFocalLenIn35mmFilm] as? NSNumber)?.intValue ?? 0
        #expect(focal == 28)
        let commentData: Data? = {
            if let text = exif[kCGImagePropertyExifUserComment] as? String { return Data(text.utf8) }
            if let blob = exif[kCGImagePropertyExifUserComment] as? Data { return blob }
            return nil
        }()
        let comment = String(data: try #require(commentData), encoding: .utf8) ?? ""
        #expect(comment.contains("\"pipeline\":\"Chromagraph\""))
        #expect(comment.contains("kodak_portra_400"))

        // Display P3 CGImage creation helper uses the Display P3 color space.
        let cgImage = try #require(FilmPipelineEngine.makeDisplayP3CGImage(fromRGB: rgb, width: width, height: height))
        #expect(cgImage.width == width && cgImage.height == height)
        #expect(cgImage.colorSpace?.name == CGColorSpace.displayP3)

        // Round-trip Display P3 RGB floats through a real rgba16Float readback texture.
        let device = try #require(MTLCreateSystemDefaultDevice())
        let textureDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        textureDescriptor.usage = [.shaderRead, .shaderWrite]
        textureDescriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: textureDescriptor))
        var rgba = [Float](repeating: 1.0, count: width * height * 4)
        for index in 0..<(width * height) {
            rgba[index * 4] = rgb[index * 3]
            rgba[index * 4 + 1] = rgb[index * 3 + 1]
            rgba[index * 4 + 2] = rgb[index * 3 + 2]
        }
        let halfBits = rgba.map { Float16(min(max($0, 0), 1)).bitPattern }
        let copied: Bool = halfBits.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: base,
                bytesPerRow: width * 8
            )
            return true
        }
        #expect(copied)
        let readback = try #require(FilmPipelineEngine.readRGBAHalfFloat(from: texture))
        #expect(readback.count == width * height * 4)
        var maxDiff: Float = 0
        for index in 0..<(width * height) {
            for c in 0..<3 {
                maxDiff = max(maxDiff, abs(readback[index * 4 + c] - rgba[index * 4 + c]))
            }
        }
        #expect(maxDiff < 0.002)
    }
}
