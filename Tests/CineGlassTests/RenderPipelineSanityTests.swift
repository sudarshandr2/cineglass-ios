import CoreGraphics
import Foundation
import ImageIO
import Metal
import Testing
import UniformTypeIdentifiers
@testable import CineGlass

/// Stage 9A P0 forensic sanity suite: proves that a normal mid-gray + six-color-patch 8-bit sRGB
/// image round-trips through every processing mode without ever blowing out to white, producing
/// NaN/Inf, or wrapping HDR/NaN spikes into glitch stripes.
@Suite("Stage 9A linear pipeline sanity — no blown-out renders")
struct RenderPipelineSanityTests {
    // MARK: - Synthetic 8-bit sRGB chart (mean ≈ 0.45, zero clipped pixels)

    private static let chartWidth = 96
    private static let chartHeight = 64

    /// Mid-gray background `0.45` with six soft color patches; every sample stays ≤ 0.82 so the
    /// chart has zero clipped pixels and a mean sRGB value near `0.45`.
    private static func makeChartRGB(width: Int = chartWidth, height: Int = chartHeight) -> [Float] {
        var rgb = [Float](repeating: 0.45, count: width * height * 3)
        let background: Float = 0.45
        for index in 0..<(width * height) {
            rgb[index * 3] = background
            rgb[index * 3 + 1] = background
            rgb[index * 3 + 2] = background
        }
        let patches: [(SIMD3<Float>, Int, Int)] = [
            (SIMD3<Float>(0.80, 0.30, 0.25), 8, 8),   // red
            (SIMD3<Float>(0.28, 0.72, 0.32), 40, 8),  // green
            (SIMD3<Float>(0.25, 0.35, 0.78), 72, 8),  // blue
            (SIMD3<Float>(0.25, 0.70, 0.76), 8, 38),  // cyan
            (SIMD3<Float>(0.76, 0.30, 0.72), 40, 38), // magenta
            (SIMD3<Float>(0.80, 0.74, 0.28), 72, 38)  // yellow
        ]
        let patchWidth = 16
        let patchHeight = 18
        for (color, x0, y0) in patches {
            let xEnd = min(x0 + patchWidth, width)
            let yEnd = min(y0 + patchHeight, height)
            guard x0 >= 0, y0 >= 0, x0 < xEnd, y0 < yEnd else { continue }
            for y in y0..<yEnd {
                for x in x0..<xEnd {
                    let offset = (y * width + x) * 3
                    rgb[offset] = color.x
                    rgb[offset + 1] = color.y
                    rgb[offset + 2] = color.z
                }
            }
        }
        return rgb
    }

    private static func chartMetadata() -> CaptureMetadata {
        CaptureMetadata(
            lensID: "hc_80_f28",
            lensEngraving: "HC 80mm F2.8",
            exifFocalLength35mm: 51.0,
            hardwareZoomFactor: 2.125,
            aperture: 16.0,
            shutterSeconds: 1.0 / 125.0,
            iso: 100,
            ev100: 13.0,
            focusMode: .auto,
            focusDistanceMeters: 4.0,
            whiteBalanceKelvin: 5500.0,
            whiteBalanceTint: 0.0,
            timestamp: Date(timeIntervalSince1970: 1_767_000_000)
        )
    }

    /// Encodes the synthetic chart as a lossless 8-bit sRGB PNG (decoded through `CGImageSource`).
    private static func chartPNGData() throws -> Data {
        let rgb = makeChartRGB()
        let image = try PhotoKitSaver.makeSRGBImage(fromRGB: rgb, width: chartWidth, height: chartHeight)
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.png.identifier as CFString,
            1,
            nil
        ) else {
            throw CocoaError(.coderInvalidValue)
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
            throw CocoaError(.coderInvalidValue)
        }
        return output as Data
    }

    private static func chartPayload() throws -> CapturedFramePayload {
        let png = try chartPNGData()
        return CapturedFramePayload(
            rawDNGData: nil,
            heifData: png,
            depthMapData: nil,
            metadata: chartMetadata(),
            pixelWidth: chartWidth,
            pixelHeight: chartHeight
        )
    }

    private static func flatDepthMap(meters: Float = 4.0) -> MetricDepthMap {
        let width = 16
        let height = 12
        let inverse = Float(1.0 / max(meters, 0.1))
        return MetricDepthMap(
            width: width,
            height: height,
            inverseDepth: [Float](repeating: inverse, count: width * height),
            focalLengthPx: 120.0,
            source: .heuristicFallback
        )
    }

    // MARK: - Pixel readback helpers

    /// Decodes image bytes (PNG / HEIC / JPEG) into 8-bit sRGB RGBA rows using the canonical
    /// `byteOrder32Big | premultipliedLast` layout, then returns row-major RGB floats in `[0, 1]`.
    private static func decodeSRGBRGB(data: Data) throws -> (rgb: [Float], width: Int, height: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try decodeSRGBRGB(image: image)
    }

    private static func decodeSRGBRGB(image: CGImage) throws -> (rgb: [Float], width: Int, height: Int) {
        let width = image.width
        let height = image.height
        guard width > 0, height > 0, let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let bitmapInfo = CGBitmapInfo(
            rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        )
        let drawn: Bool = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: bitmapInfo.rawValue
                  ) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var rgb = [Float](repeating: 0, count: width * height * 3)
        for index in 0..<(width * height) {
            rgb[index * 3] = Float(bytes[index * 4]) / 255.0
            rgb[index * 3 + 1] = Float(bytes[index * 4 + 1]) / 255.0
            rgb[index * 3 + 2] = Float(bytes[index * 4 + 2]) / 255.0
        }
        return (rgb, width, height)
    }

    /// Rec.709 luminance over display-encoded sRGB values (the visual brightness of the JPEG/HEIC).
    private static func meanLuma(_ rgb: [Float]) -> Double {
        let pixelCount = rgb.count / 3
        guard pixelCount > 0 else { return 0 }
        var sum = 0.0
        for index in 0..<pixelCount {
            sum += 0.2126 * Double(rgb[index * 3])
                + 0.7152 * Double(rgb[index * 3 + 1])
                + 0.0722 * Double(rgb[index * 3 + 2])
        }
        return sum / Double(pixelCount)
    }

    private static func clippedWhiteFraction(_ rgb: [Float], threshold: Float = 0.98) -> Double {
        let pixelCount = rgb.count / 3
        var clipped = 0
        for index in 0..<pixelCount {
            let r = rgb[index * 3]
            let g = rgb[index * 3 + 1]
            let b = rgb[index * 3 + 2]
            if r >= threshold, g >= threshold, b >= threshold {
                clipped += 1
            }
        }
        return Double(clipped) / Double(max(pixelCount, 1))
    }

    private static func allFinite(_ values: [Float]) -> Bool {
        values.allSatisfy { $0.isFinite }
    }

    private static func psnr(reference: [Float], test: [Float]) -> Double {
        let count = min(reference.count, test.count)
        guard count > 0 else { return 0 }
        var mse = 0.0
        for index in 0..<count {
            let diff = Double(reference[index]) - Double(test[index])
            mse += diff * diff
        }
        mse /= Double(count)
        guard mse > 1e-12 else { return 99.0 }
        return 10.0 * log10(1.0 / mse)
    }

    private static func meanAbsoluteDifference(_ a: [Float], _ b: [Float]) -> Double {
        let count = min(a.count, b.count)
        guard count > 0 else { return 1 }
        var sum = 0.0
        for index in 0..<count {
            sum += abs(Double(a[index]) - Double(b[index]))
        }
        return sum / Double(count)
    }

    // MARK: - 1. RawDemosaic → OpticalPipeline → CGImage round trip (opticalOnly)

    @Test("sRGB chart decodes to linear 0.18 mid-gray, opticalOnly round-trips within ±0.08 with PSNR > 32 dB and zero clipped pixels")
    func opticalOnlyRoundTripStaysExposedAndAccurate() async throws {
        let inputChart = Self.makeChartRGB()
        let inputMean = Self.meanLuma(inputChart)
        #expect(abs(inputMean - 0.45) < 0.03, "chart mean \(inputMean)")
        #expect(Self.clippedWhiteFraction(inputChart) == 0.0)

        // RawDemosaic HEIF/JPEG-sRGB path on the lossless 8-bit chart.
        let payload = try Self.chartPayload()
        let device = try #require(MTLCreateSystemDefaultDevice())
        let linearTexture = try RawDemosaic.makeLinearTexture(from: payload, device: device)
        #expect(linearTexture.pixelFormat == .rgba32Float)
        #expect(linearTexture.width == Self.chartWidth && linearTexture.height == Self.chartHeight)
        let linearRGBA = try #require(OpticalPipeline.readSharedRGBA(linearTexture))
        let linearRGB = OpticalPipeline.rgbFromRGBA(linearRGBA)
        #expect(Self.allFinite(linearRGB))
        // Background pixel (top-left) was sRGB 0.45 → exact inverse EOTF ≈ 0.170 linear (near 0.18).
        let backgroundLinear = linearRGB[0]
        #expect(abs(Double(backgroundLinear) - Double(RawDemosaic.srgbEOTF(0.45))) < 2e-3, "background linear \(backgroundLinear)")
        print("DIAG backgroundLinear=\(backgroundLinear) srgbEOTF=\(RawDemosaic.srgbEOTF(0.45)) linearRGB[0..<6]=\(Array(linearRGB.prefix(6)))")
        #expect(backgroundLinear > 0.12 && backgroundLinear < 0.25, "mid-gray must land near 0.18 linear, got \(backgroundLinear)")

        // Optical Only (flat 4 m depth in focus at 4 m, HC 80 at f/16, no glare / distortion).
        let coordinator = try #require(MasterRenderCoordinator.shared)
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_80_f28" }))
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first)
        let request = RenderRequest(
            mode: .opticalOnly,
            stock: stock,
            lens: lens,
            aperture: 16.0,
            manualFocusDistanceMeters: 4.0,
            qualityTier: .interactivePreview,
            applyGlare: false,
            applyDistortion: false
        )
        let result = try await coordinator.render(
            payload: payload,
            request: request,
            cachedDepthMap: Self.flatDepthMap(meters: 4.0)
        )
        #expect(result.mode == .opticalOnly)
        #expect(result.width == Self.chartWidth && result.height == Self.chartHeight)

        // Texture readback (rgba16Float display) must be finite and inside [0, 1].
        let opticalPipeline = try #require(OpticalPipeline.shared)
        let opticalResult = try #require(result.optical)
        let displayRGBA = try await opticalPipeline.readResultTextureRGBA(opticalResult, display: true)
        let displayRGB = OpticalPipeline.rgbFromRGBA(displayRGBA)
        #expect(Self.allFinite(displayRGB))
        #expect(displayRGB.allSatisfy { $0 >= 0.0 && $0 <= 1.0 + 1e-4 })

        // CGImage readback (8-bit sRGB, byteOrder32Big) must stay exposed and match the input chart.
        let decoded = try Self.decodeSRGBRGB(image: result.cgImage)
        #expect(decoded.width == Self.chartWidth && decoded.height == Self.chartHeight)
        let outputMean = Self.meanLuma(decoded.rgb)
        #expect(abs(outputMean - inputMean) <= 0.08, "opticalOnly mean \(outputMean) vs input \(inputMean)")
        let psnr = Self.psnr(reference: inputChart, test: decoded.rgb)
        #expect(psnr > 32.0, "opticalOnly PSNR \(psnr) dB")
        #expect(Self.clippedWhiteFraction(decoded.rgb) < 0.02, "clipped white fraction too high")
        // The sheet itself must not be blown out to white: no pixel is near-white everywhere.
        #expect(Self.clippedWhiteFraction(inputChart) == 0.0)
        #expect(decoded.rgb.allSatisfy { $0.isFinite })

        // Encoded HEIC/JPEG pixels must decode to the same exposed image.
        if let encoded = result.encodedData {
            let decodedEncoded = try Self.decodeSRGBRGB(data: encoded)
            let encodedMean = Self.meanLuma(decodedEncoded.rgb)
            #expect(abs(encodedMean - outputMean) < 0.03, "encoded mean \(encodedMean) vs texture \(outputMean)")
            #expect(Self.clippedWhiteFraction(decodedEncoded.rgb) < 0.02)
        } else {
            Issue.record("opticalOnly produced no encoded data")
        }
    }

    // MARK: - 2. Process Zero, Film Only and Cinema Full stay inside the photographic envelope

    @Test("Process Zero, Film Only and Cinema Full never blow out to white (mean in [0.18, 0.72])")
    func allProcessingModesStayInsidePhotographicEnvelope() async throws {
        let inputChart = Self.makeChartRGB()
        let inputMean = Self.meanLuma(inputChart)
        let payload = try Self.chartPayload()
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_80_f28" }))
        let stocks = FilmStockLoader.loadAll(from: .main)
        let stock = try #require(stocks.first)

        // --- Process Zero: neutral RAW develop + HEIF encode -------------------------------
        let processZeroPipeline = try #require(ProcessZeroPipeline.shared)
        let zero = try await processZeroPipeline.render(
            payload: payload,
            grainSeed: ProcessZeroMath.defaultGrainSeed,
            grainEnabled: false
        )
        let zeroDisplay = zero.displayRGB()
        #expect(zeroDisplay.count == Self.chartWidth * Self.chartHeight * 3)
        #expect(Self.allFinite(zeroDisplay))
        #expect(zeroDisplay.allSatisfy { $0 >= 0.0 && $0 <= 1.0 })
        let zeroMean = Self.meanLuma(zeroDisplay)
        #expect(zeroMean > 0.18 && zeroMean < 0.72, "Process Zero mean \(zeroMean)")
        #expect(abs(zeroMean - inputMean) <= 0.08, "Process Zero mean \(zeroMean) vs input \(inputMean)")
        #expect(Self.clippedWhiteFraction(zeroDisplay) < 0.02)
        let zeroDecoded = try Self.decodeSRGBRGB(image: zero.cgImage)
        let zeroPSNR = Self.psnr(reference: inputChart, test: zeroDecoded.rgb)
        #expect(zeroPSNR > 32.0, "Process Zero PSNR \(zeroPSNR) dB")
        #expect(zero.encodedData != nil, "Process Zero must encode a HEIF/JPEG")
        if let encoded = zero.encodedData {
            let decoded = try Self.decodeSRGBRGB(data: encoded)
            let encodedMean = Self.meanLuma(decoded.rgb)
            #expect(encodedMean > 0.18 && encodedMean < 0.72, "Process Zero HEIF mean \(encodedMean)")
            #expect(abs(encodedMean - zeroMean) < 0.03, "Process Zero HEIF \(encodedMean) vs texture \(zeroMean)")
            #expect(Self.meanAbsoluteDifference(decoded.rgb, zeroDisplay) < 0.035)
        }

        // --- MasterRenderCoordinator: Film Only --------------------------------------------
        let coordinator = try #require(MasterRenderCoordinator.shared)
        let filmOnlyRequest = RenderRequest(
            mode: .filmOnly,
            stock: stock,
            lens: lens,
            qualityTier: .fullCinemaExport
        )
        let filmOnly = try await coordinator.render(payload: payload, request: filmOnlyRequest)
        #expect(filmOnly.mode == .filmOnly)
        let filmOnlyRGB = try #require(filmOnly.filmRender?.displayRGB())
        #expect(filmOnlyRGB.count == Self.chartWidth * Self.chartHeight * 3)
        #expect(Self.allFinite(filmOnlyRGB))
        #expect(filmOnlyRGB.allSatisfy { $0 >= 0.0 && $0 <= 1.0 })
        let filmOnlyMean = Self.meanLuma(filmOnlyRGB)
        #expect(filmOnlyMean >= 0.18 && filmOnlyMean <= 0.72, "Film Only mean \(filmOnlyMean)")
        #expect(filmOnlyMean < 0.90)
        #expect(Self.clippedWhiteFraction(filmOnlyRGB) < 0.02)
        let filmOnlyImage = try Self.decodeSRGBRGB(image: filmOnly.cgImage)
        #expect(Self.meanLuma(filmOnlyImage.rgb) >= 0.18 && Self.meanLuma(filmOnlyImage.rgb) <= 0.72)

        // --- MasterRenderCoordinator: Cinema Full (Film Steps 1-5 → Optical 23 → Film 6-15) --
        let cinemaOverrides = LabTimingOverrides(
            negativeExposureEV: 0,
            grainScale: 0,
            grainEnabled: false,
            grainSeed: 11
        )
        let cinemaRequest = RenderRequest(
            mode: .cinemaFull,
            stock: stock,
            lens: lens,
            aperture: 16.0,
            manualFocusDistanceMeters: 4.0,
            overrides: cinemaOverrides,
            qualityTier: .interactivePreview,
            applyGlare: false,
            applyDistortion: false
        )
        let cinema = try await coordinator.render(
            payload: payload,
            request: cinemaRequest,
            cachedDepthMap: Self.flatDepthMap(meters: 4.0)
        )
        #expect(cinema.mode == .cinemaFull)
        let cinemaRGB = try #require(cinema.filmRender?.displayRGB())
        #expect(cinemaRGB.count == Self.chartWidth * Self.chartHeight * 3)
        #expect(Self.allFinite(cinemaRGB))
        #expect(cinemaRGB.allSatisfy { $0 >= 0.0 && $0 <= 1.0 })
        let cinemaMean = Self.meanLuma(cinemaRGB)
        #expect(cinemaMean >= 0.18 && cinemaMean <= 0.72, "Cinema Full mean \(cinemaMean)")
        #expect(cinemaMean < 0.90)
        #expect(Self.clippedWhiteFraction(cinemaRGB) < 0.02)
        let cinemaImage = try Self.decodeSRGBRGB(image: cinema.cgImage)
        let cinemaImageMean = Self.meanLuma(cinemaImage.rgb)
        #expect(cinemaImageMean >= 0.18 && cinemaImageMean <= 0.72, "Cinema Full CGImage mean \(cinemaImageMean)")
        #expect(Self.allFinite(cinemaImage.rgb))
    }

    // MARK: - 3. HDR specular spikes > 1.0 roll off softly instead of clipping to white

    @Test("Specular spikes above 1.0 roll off through the optical sRGB shoulder without blowing out the frame")
    func opticalOnlyShoulderHandlesHDRSpeculars() async throws {
        let width = 48
        let height = 32
        // Med-gray 0.18 scene with a small 12.0-linear specular spike (HDR > 1.0).
        var rgb = [Float](repeating: 0.18, count: width * height * 3)
        for y in 12..<20 {
            for x in 18..<30 {
                let offset = (y * width + x) * 3
                rgb[offset] = 12.0
                rgb[offset + 1] = 12.0
                rgb[offset + 2] = 12.0
            }
        }
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_80_f28" }))
        let stock = try #require(FilmStockLoader.loadAll(from: .main).first)
        let coordinator = try #require(MasterRenderCoordinator.shared)
        let request = RenderRequest(
            mode: .opticalOnly,
            stock: stock,
            lens: lens,
            aperture: 16.0,
            manualFocusDistanceMeters: 4.0,
            qualityTier: .interactivePreview,
            applyGlare: false,
            applyDistortion: false
        )
        let result = try await coordinator.renderLinear(
            linearRGB: rgb,
            width: width,
            height: height,
            depthMap: Self.flatDepthMap(meters: 4.0),
            metadata: Self.chartMetadata(),
            request: request
        )
        let decoded = try Self.decodeSRGBRGB(image: result.cgImage)
        let centerOffset = ((16 * width) + 24) * 3
        let spike = decoded.rgb[centerOffset]
        #expect(spike.isFinite)
        #expect(spike > 0.90 && spike <= 1.0, "specular peak should sit near display white, got \(spike)")
        let backgroundOffset = (2 * width + 2) * 3
        let background = decoded.rgb[backgroundOffset]
        // Linear 0.18 → exact sRGB OETF 0.461, softened only by the mild f/16 vignette.
        #expect(abs(Double(background) - 0.461) < 0.06, "mid-gray background \(background)")
        #expect(Self.allFinite(decoded.rgb))
        // Most of the frame stays exposed: never a blown-out white sheet.
        let frameMean = Self.meanLuma(decoded.rgb)
        #expect(frameMean > 0.20 && frameMean < 0.70, "HDR frame mean \(frameMean)")
        #expect(Self.clippedWhiteFraction(decoded.rgb) < 0.15)
    }

    // MARK: - 4. Pure sanitizer / half-float / clamp unit checks (no Metal required)

    @Test("Half-float conversion is true IEEE-754 binary16, sanitizes non-finite spikes and detects pathological RAW decodes")
    func halfFloatSanitizerAndHealthDetection() {
        // IEEE-754 binary16 reference values.
        #expect(Float16(0.18).bitPattern == RawDemosaic.halfBits(0.18))
        #expect(RawDemosaic.halfBits(1.0) == 0x3C00)
        #expect(RawDemosaic.halfBits(0.0) == 0x0000)
        #expect(RawDemosaic.halfBits(-3.0) == 0x0000)
        #expect(RawDemosaic.halfBits(Float.nan) == 0x0000)
        #expect(RawDemosaic.halfBits(Float.infinity) == Float16(RawDemosaic.maximumLinearRadiance).bitPattern)
        #expect(RawDemosaic.halfBits(1000.0) == Float16(RawDemosaic.maximumLinearRadiance).bitPattern)
        // Never a raw Float32 or UInt16 copy: 1.0 float32 bits (0x3F800000) are NOT half 1.0 (0x3C00).
        #expect(RawDemosaic.halfBits(1.0) != UInt16(1.0.bitPattern & 0xFFFF))
        #expect(Float(Float16(bitPattern: RawDemosaic.halfBits(0.18))).isFinite)
        #expect(abs(Float(Float16(bitPattern: RawDemosaic.halfBits(0.18))) - 0.18) < 0.001)

        // Aligned row strides.
        #expect(RawDemosaic.alignedRowBytes(width: 16, bytesPerPixel: 8) == 128)
        #expect(RawDemosaic.alignedRowBytes(width: 15, bytesPerPixel: 8) == 128)
        #expect(RawDemosaic.alignedRowBytes(width: 33, bytesPerPixel: 8) % 64 == 0)
        #expect(RawDemosaic.alignedRowBytes(width: 5, bytesPerPixel: 4) == 64)

        // Sanitizer: negative, NaN, +Inf, and huge half floats all become finite [0, 64] values.
        let pixels = 6
        let one = Float16(1.0).bitPattern
        let halfNaN = Float16.nan.bitPattern
        let posInf = Float16.infinity.bitPattern
        let negInf = Float16(-Float.infinity).bitPattern
        var bits: [UInt16] = [
            Float16(0.18).bitPattern, Float16(-2.0).bitPattern, halfNaN, 0x0000,
            Float16(1000.0).bitPattern, halfNaN, posInf, one,
            negInf, Float16(0.5).bitPattern, Float16(0.25).bitPattern, one,
            0, 0, 0, 0,
            Float16(0.18).bitPattern, Float16(0.18).bitPattern, Float16(0.18).bitPattern, 0,
            0, 0, 0, 0
        ]
        let health = RawDemosaic.sanitizeHalfFloatRGBAInPlace(&bits, pixelCount: pixels)
        #expect(health.nonFiniteCount >= 3)
        for index in 0..<(pixels * 4) {
            let value = Float(Float16(bitPattern: bits[index]))
            #expect(value.isFinite)
        }
        #expect(Float(Float16(bitPattern: bits[0])) == Float(Float16(0.18)))
        #expect(bits[1] == 0 && bits[2] == 0 && bits[4] == Float16(RawDemosaic.maximumLinearRadiance).bitPattern)
        #expect(bits[3] == one && bits[7] == one && bits[11] == one)
        #expect(health.isPathological == false, "a mostly 0.18 frame is healthy")

        // All-white HDR frame → pathological → RawDemosaic falls back to the companion image.
        var white = [UInt16](repeating: Float16(50.0).bitPattern, count: 16 * 4)
        let whiteHealth = RawDemosaic.sanitizeHalfFloatRGBAInPlace(&white, pixelCount: 16)
        #expect(whiteHealth.meanLuma > 2.0)
        #expect(whiteHealth.clippedFraction > 0.9)
        #expect(whiteHealth.isPathological)
        // Raw decode of an all-white frame must be rejected in favour of the companion HEIF.
        #expect(RawDemosaic.LinearExposureHealth(pixelCount: 0, meanLuma: 0, clippedFraction: 0, nonFiniteCount: 0).isPathological == false)
        #expect(RawDemosaic.LinearExposureHealth(pixelCount: 100, meanLuma: 0.18, clippedFraction: 0.0, nonFiniteCount: 0).isPathological == false)

        // Exact inverse sRGB EOTF (mirrors ref_film_v2.srgb_eotf).
        #expect(abs(RawDemosaic.srgbEOTF(0.45) - 0.170645) < 1e-4)
        #expect(RawDemosaic.srgbEOTF(0.0) == 0.0)
        #expect(abs(RawDemosaic.srgbEOTF(1.0) - 1.0) < 1e-6)
        #expect(RawDemosaic.srgbEOTF(Float.nan).isFinite)
    }

    @Test("Display encoding clamps finite [0, 1]: NaN to 0, +Inf to 1, negatives to 0, and byteOrder32Big RGBA round-trips")
    func displaySanitizerAndEightBitBitmapLayout() throws {
        #expect(PhotoKitSaver.sanitizedDisplayValue(Float.nan) == 0)
        #expect(PhotoKitSaver.sanitizedDisplayValue(Float.infinity) == 1)
        #expect(PhotoKitSaver.sanitizedDisplayValue(-Float.infinity) == 0)
        #expect(PhotoKitSaver.sanitizedDisplayValue(-4.0) == 0)
        #expect(PhotoKitSaver.sanitizedDisplayValue(8.0) == 1)
        #expect(PhotoKitSaver.sanitizedDisplayValue(0.42) == 0.42)
        #expect(PhotoKitSaver.quantize8(Float.nan) == 0)
        #expect(PhotoKitSaver.quantize8(Float.infinity) == 255)
        #expect(PhotoKitSaver.quantize8(-1.0) == 0)
        #expect(PhotoKitSaver.quantize16(Float.nan) == 0)
        #expect(PhotoKitSaver.quantize16(Float.infinity) == 65535)
        #expect(FilmPipeline.sanitizedDisplayValue(Float.nan) == 0)
        #expect(FilmPipeline.sanitizedDisplayValue(2.0) == 1.0)

        // 3×2 image: pure red, pure blue, gray, yellow, magenta and cyan pixels — a wrong byte
        // order swaps R and B, and wrong stride / format corrupts rows.
        let rgb: [Float] = [1.0, 0.0, 0.0, 0.0, 0.0, 1.0, 0.25, 0.5, 0.75, 1.0, 1.0, 0.0, 1.0, 0.0, 1.0, 0.0, 1.0, 1.0]
        let width = 3
        let height = 2
        let image = try PhotoKitSaver.makeSRGBImage(fromRGB: rgb, width: width, height: height)
        #expect(image.bitmapInfo.contains(.byteOrder32Big))
        #expect(image.alphaInfo == .noneSkipLast)
        let decoded = try Self.decodeSRGBRGB(image: image)
        #expect(decoded.rgb.count == rgb.count)
        for index in rgb.indices {
            #expect(abs(decoded.rgb[index] - rgb[index]) <= 1.0 / 255.0 + 1e-5, "pixel sample \(index)")
        }

        // Deep 16-bit RGBA image (IEEE half float, byteOrder16Little, opaque alpha) must decode
        // back to the same display values when drawn directly.
        let sRGBSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let deep = try #require(PhotoKitSaver.makeHalfFloatSRGBImage(
            fromRGB: rgb,
            width: width,
            height: height,
            colorSpace: sRGBSpace
        ))
        #expect(deep.bitsPerComponent == 16 && deep.bitsPerPixel == 64 && deep.bytesPerRow == width * 8)
        let deepDecoded = try Self.decodeSRGBRGB(image: deep)
        for index in rgb.indices {
            #expect(abs(deepDecoded.rgb[index] - rgb[index]) <= 1.0 / 255.0 + 1e-5, "deep pixel \(index)")
        }
        #expect(PhotoKitSaver.makeDeepSRGBImage(fromRGB: rgb, width: width, height: height) != nil)

        // Realistic 96×64 sRGB chart → HEIC/JPEG encode with custom EXIF → decode. The decoded
        // pixels must match the input chart (a mis-encoded deep bitmap or byte-order mismatch
        // would show up as large color errors / blown-out patches).
        let chartW = Self.chartWidth
        let chartH = Self.chartHeight
        let chart = Self.makeChartRGB()
        let metadata = Self.chartMetadata()
        let tag = FilmExifTag(
            lensId: metadata.lensID,
            filmStockId: "vision3_500t_2383",
            printStock: "Kodak 2383",
            printerLightsRGB: [25, 25, 25],
            pipeline: "FilmV2"
        )
        let encoded = try PhotoKitSaver.encodeImageWithMetadata(
            displayRGB: chart,
            width: chartW,
            height: chartH,
            metadata: metadata,
            filmTag: tag
        )
        #expect(!encoded.isEmpty)
        let roundTrip = try Self.decodeSRGBRGB(data: encoded)
        #expect(roundTrip.width == chartW && roundTrip.height == chartH)
        let meanError = Self.meanAbsoluteDifference(roundTrip.rgb, chart)
        #expect(meanError < 0.04, "encoded mean |Δ| \(meanError)")
        // Background (top-left) and the red patch center must keep their colors.
        #expect(abs(roundTrip.rgb[0] - 0.45) < 0.06, "background round-trip \(roundTrip.rgb[0])")
        let redOffset = ((8 + 4) * chartW + (8 + 4)) * 3
        #expect(abs(roundTrip.rgb[redOffset] - 0.80) < 0.09, "red R \(roundTrip.rgb[redOffset])")
        #expect(abs(roundTrip.rgb[redOffset + 1] - 0.30) < 0.09, "red G \(roundTrip.rgb[redOffset + 1])")
        #expect(abs(roundTrip.rgb[redOffset + 2] - 0.25) < 0.09, "red B \(roundTrip.rgb[redOffset + 2])")
        let blueOffset = ((8 + 4) * chartW + (72 + 4)) * 3
        #expect(roundTrip.rgb[blueOffset + 2] > roundTrip.rgb[blueOffset], "blue patch B must dominate R")
        #expect(Self.allFinite(roundTrip.rgb))
    }

    @Test("LabTiming auto and manual negative exposure are clamped to physical ±2.5 EV")
    func negativeExposureClampBounds() {
        #expect(LabTimingEngine.negativeExposureEVRange == (-2.5...2.5))
        #expect(LabTimingEngine.clampNegativeExposureEV(6.0) == 2.5)
        #expect(LabTimingEngine.clampNegativeExposureEV(-6.0) == -2.5)
        #expect(LabTimingEngine.clampNegativeExposureEV(1.2) == 1.2)
        #expect(LabTimingEngine.clampNegativeExposureEV(Float.nan) == 0)
        #expect(LabTimingEngine.clampNegativeExposureEV(Float.infinity) == 0)

        let stock = FilmStockLoader.loadAll(from: .main).first
        if let stock {
            let analysis = LightAnalysisResult(
                ev100: 12,
                adaptingLuminance: 100,
                logAverageKey: 0.00001, // extremely dark scene → huge positive auto offset
                keyStops: -3.5,
                meanLuma: 0.00001,
                medianLuma: 0.00001,
                backlightFraction: 0,
                highKeyFraction: 0,
                specularFraction: 0,
                zoneWeights: [1, 0, 0, 0, 0, 0, 0],
                zoneCentersStops: [-5, -3, -1.35, 0, 1.45, 3.1, 5],
                illuminantXY: SIMD2<Float>(0.3127, 0.3290),
                illuminantRGB: SIMD3<Float>(1, 1, 1),
                illuminantKelvin: 6500
            )
            let auto = LabTimingEngine.computeAutoExposureOffset(analysis: analysis, timing: stock.timing)
            #expect(auto >= -2.5 && auto <= 2.5, "auto EV \(auto)")
            var extremeOverrides = LabTimingOverrides()
            extremeOverrides.negativeExposureEV = 12.0
            let resolvedHigh = LabTimingEngine.resolveTiming(stock: stock, analysis: analysis, overrides: extremeOverrides)
            #expect(resolvedHigh.negativeExposureEV == 2.5)
            extremeOverrides.negativeExposureEV = -12.0
            let resolvedLow = LabTimingEngine.resolveTiming(stock: stock, analysis: analysis, overrides: extremeOverrides)
            #expect(resolvedLow.negativeExposureEV == -2.5)
        }
    }

    @Test("Process Zero math preserves mid-gray, rolls off highlights softly and has a 64-byte Metal uniform block")
    func processZeroMathInvariants() {
        // Swift mirror must match the MSL struct: 4 × float4 = 64 bytes, 16-byte stride.
        #expect(MemoryLayout<ProcessZeroParams>.size == 64)
        #expect(MemoryLayout<ProcessZeroParams>.stride == 64)

        let unity = SIMD3<Float>(1, 1, 1)
        // Mid-gray 0.18 with unity gains/exposure is untouched by toe (above knee) and shoulder.
        let mid = ProcessZeroMath.develop(SIMD3<Float>(repeating: 0.18), whiteBalanceGains: unity, exposureGain: 1.0)
        for channel in [mid.x, mid.y, mid.z] {
            #expect(abs(channel - 0.18) < 1e-5, "mid-gray drifted to \(channel)")
        }
        #expect(abs(ProcessZeroMath.srgbOETF(0.18) - 0.4613) < 1e-3)
        // Scene-key normalization: linear 0.170 (sRGB 0.45) with gain 0.18/0.170 lands exactly on
        // linear 0.18 → display sRGB(0.18) ≈ 0.461 (a +0.06 EV lift, never a blow-out).
        let linear045 = RawDemosaic.srgbEOTF(0.45)
        let midDisplay = ProcessZeroMath.srgbOETF(ProcessZeroMath.develop(
            SIMD3<Float>(repeating: linear045),
            whiteBalanceGains: unity,
            exposureGain: 0.18 / linear045
        ).x)
        #expect(abs(midDisplay - ProcessZeroMath.srgbOETF(0.18)) < 0.004, "mid-gray anchor \(midDisplay)")
        #expect(abs(midDisplay - 0.45) < 0.02, "display round trip \(midDisplay)")

        // Shoulder is monotonic, continuous, and asymptotically bounded by 1.0 — never blows out.
        var previous: Float = 0
        for step in 0...40 {
            let value = Float(step) * 2.0
            let developed = ProcessZeroMath.develop(SIMD3<Float>(repeating: value), whiteBalanceGains: unity, exposureGain: 1.0)
            #expect(developed.x.isFinite)
            #expect(developed.x >= previous - 1e-5, "monotonic at \(value)")
            #expect(developed.x <= 1.0 + 1e-4, "ceiling exceeded at \(value): \(developed.x)")
            previous = developed.x
        }
        let huge = ProcessZeroMath.develop(SIMD3<Float>(repeating: 1_000_000), whiteBalanceGains: unity, exposureGain: 1.0)
        #expect(huge.x <= 1.0 && huge.x > 0.99)
        // Toe deepens deep shadows but leaves mid-gray exact.
        let deepShadow = ProcessZeroMath.develop(SIMD3<Float>(repeating: 0.004), whiteBalanceGains: unity, exposureGain: 1.0)
        #expect(deepShadow.x < 0.004 && deepShadow.x > 0.0)
        // White-balance / exposure bounds never explode.
        let analysis = LightAnalysisResult(
            ev100: 0,
            adaptingLuminance: 100,
            logAverageKey: 1e-9,
            keyStops: 0,
            meanLuma: 0,
            medianLuma: 0,
            backlightFraction: 0,
            highKeyFraction: 0,
            specularFraction: 0,
            zoneWeights: [1, 0, 0, 0, 0, 0, 0],
            zoneCentersStops: [0, 0, 0, 0, 0, 0, 0],
            illuminantXY: SIMD2<Float>(0.3127, 0.3290),
            illuminantRGB: SIMD3<Float>(50, 1, 0.001),
            illuminantKelvin: 6500
        )
        let gains = ProcessZeroMath.whiteBalanceGains(for: analysis)
        #expect(gains.x >= 0.75 && gains.x <= 1.35)
        #expect(gains.y == 1.0)
        #expect(gains.z >= 0.75 && gains.z <= 1.35)
        let gain = ProcessZeroMath.exposureGain(for: analysis)
        #expect(gain == ProcessZeroMath.maximumExposureGain)
        let params = ProcessZeroMath.makeParams(analysis: analysis, width: 96, height: 64)
        #expect(params.geometry.x == 96 && params.geometry.y == 64)
        #expect(params.grain.w == 1)
        #expect(abs(params.curve.z - ProcessZeroMath.shoulderStart) < 1e-6)
    }
}
