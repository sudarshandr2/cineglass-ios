import CoreGraphics
import Foundation
import ImageIO
import Metal
import Testing
@testable import CineGlass

/// Stage 9B-Fix-1B regression suite:
/// 1. 33³ Film V2 live LUT visually differentiates all representative color/B&W stocks on real Metal.
/// 2. 35mm on a 24mm physical sensor computes `cropZoomFactor == 35/24` and applies the exact
///    centered crop in Live View UV math + Darkroom/export render output across orientations.
/// 3. Export encodes the graded rendered frame (not ungraded input) as the primary `.photo`.
@Suite("Stage 9B-Fix-1B live LUT, 1:1 focal crop parity & graded export")
struct Stage9BFix1BTests {
    // MARK: - Helpers

    @MainActor
    private static func makeDeviceAssets() throws -> (device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary) {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let queue = try #require(device.makeCommandQueue())
        let library: MTLLibrary
        if let defaultLibrary = device.makeDefaultLibrary() {
            library = defaultLibrary
        } else {
            library = try device.makeDefaultLibrary(bundle: .main)
        }
        return (device, queue, library)
    }

    @MainActor
    private static func makeYTexture(device: MTLDevice, width: Int, height: Int, y: [UInt8]) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let ok: Bool = y.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: width)
            return true
        }
        try #require(ok)
        return texture
    }

    @MainActor
    private static func makeCbCrTexture(
        device: MTLDevice,
        lumaWidth: Int,
        lumaHeight: Int,
        bytes: [UInt8]
    ) throws -> MTLTexture {
        let width = max(lumaWidth / 2, 1)
        let height = max(lumaHeight / 2, 1)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        try #require(bytes.count == width * height * 2)
        let ok: Bool = bytes.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return false }
            texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: width * 2)
            return true
        }
        try #require(ok)
        return texture
    }

    @MainActor
    private static func makeGlowTexture(device: MTLDevice, width: Int = 4, height: Int = 4) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let pattern = [Float16(0), Float16(0), Float16(0), Float16(1)]
        var halfBits = [UInt16]()
        for _ in 0..<(width * height) {
            for value in pattern { halfBits.append(value.bitPattern) }
        }
        _ = halfBits.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: width * 8)
            }
        }
        return texture
    }

    @MainActor
    private static func makeOutputTexture(device: MTLDevice, width: Int, height: Int) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead, .shaderWrite]
        descriptor.storageMode = .shared
        return try #require(device.makeTexture(descriptor: descriptor))
    }

    @MainActor
    private static func commitAndWait(_ commandBuffer: MTLCommandBuffer) {
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
    }

    @MainActor
    private static func runLiveKernel(
        device: MTLDevice,
        queue: MTLCommandQueue,
        library: MTLLibrary,
        yTexture: MTLTexture,
        cbcrTexture: MTLTexture,
        glowTexture: MTLTexture,
        lutTexture: MTLTexture,
        outputWidth: Int,
        outputHeight: Int,
        configuration: LivePreviewConfiguration
    ) throws -> [Float] {
        let function = try #require(library.makeFunction(name: "liveViewfinderTestKernel"))
        let pso = try device.makeComputePipelineState(function: function)
        let output = try makeOutputTexture(device: device, width: outputWidth, height: outputHeight)
        var uniforms = LivePreviewUniforms.make(
            configuration: configuration,
            drawableWidth: outputWidth,
            drawableHeight: outputHeight,
            sourceWidth: yTexture.width,
            sourceHeight: yTexture.height,
            fullRange: true
        )
        let commandBuffer = try #require(queue.makeCommandBuffer())
        let encoder = try #require(commandBuffer.makeComputeCommandEncoder())
        let depthDummy = try makeGlowTexture(device: device, width: 1, height: 1)
        encoder.setComputePipelineState(pso)
        encoder.setTexture(yTexture, index: 0)
        encoder.setTexture(cbcrTexture, index: 1)
        encoder.setTexture(glowTexture, index: 2)
        encoder.setTexture(output, index: 3)
        encoder.setTexture(lutTexture, index: 4)
        encoder.setTexture(depthDummy, index: 5)
        encoder.setBytes(&uniforms, length: MemoryLayout<LivePreviewUniforms>.stride, index: 0)
        let tgWidth = 8
        let tgHeight = 8
        encoder.dispatchThreadgroups(
            MTLSize(width: (outputWidth + tgWidth - 1) / tgWidth, height: (outputHeight + tgHeight - 1) / tgHeight, depth: 1),
            threadsPerThreadgroup: MTLSize(width: tgWidth, height: tgHeight, depth: 1)
        )
        encoder.endEncoding()
        commitAndWait(commandBuffer)
        return try #require(FilmPipelineEngine.readRGBAHalfFloat(from: output))
    }

    private static func rgb(_ rgba: [Float]) -> [Float] {
        var out = [Float]()
        out.reserveCapacity(rgba.count / 4 * 3)
        for index in stride(from: 0, to: rgba.count, by: 4) {
            out.append(rgba[index])
            out.append(rgba[index + 1])
            out.append(rgba[index + 2])
        }
        return out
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

    private static func srgbOETF(_ linear: Float) -> Float {
        let c = min(max(linear, 0), 1)
        return c <= 0.0031308 ? 12.92 * c : Float(1.055 * pow(Double(c), 1.0 / 2.4) - 0.055)
    }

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
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
        let drawn: Bool = bytes.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: space,
                      bitmapInfo: bitmapInfo.rawValue
                  ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw CocoaError(.fileReadCorruptFile) }
        var rgb = [Float](repeating: 0, count: width * height * 3)
        for index in 0..<(width * height) {
            rgb[index * 3] = Float(bytes[index * 4]) / 255.0
            rgb[index * 3 + 1] = Float(bytes[index * 4 + 1]) / 255.0
            rgb[index * 3 + 2] = Float(bytes[index * 4 + 2]) / 255.0
        }
        return (rgb, width, height)
    }

    // MARK: - 1. Live film LUT differentiation

    @Test("Real-Metal live 33³ film LUT differentiates all representative stocks (MAD > 0.03)")
    func liveFilmLUTDistinctAcrossStocks() async throws {
        try await Self.probe_liveFilmLUTDistinctAcrossStocks()
    }

    @MainActor
    private static func probe_liveFilmLUTDistinctAcrossStocks() async throws {
        let (device, queue, library) = try Self.makeDeviceAssets()
        let catalog = FilmStockLoader.loadCatalog(from: .main)
        let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        let stockIDs = [
            "vision3_500t_2383", "kodak_portra_400", "cinestill_800t", "fuji_velvia_50", "fuji_acros_100"
        ]

        // 4-quadrant warm / blue / green / neutral color scene (Y luma + CbCr chroma quadrants).
        let width = 64
        let height = 48
        var luma = [UInt8](repeating: 140, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let top = y < height / 2
                let left = x < width / 2
                if top && left { luma[y * width + x] = 178 }
                else if top && !left { luma[y * width + x] = 132 }
                else if !top && left { luma[y * width + x] = 122 }
                else { luma[y * width + x] = 150 }
            }
        }
        let chromaW = width / 2
        let chromaH = height / 2
        var chroma = [UInt8](repeating: 128, count: chromaW * chromaH * 2)
        for y in 0..<chromaH {
            for x in 0..<chromaW {
                let top = y < chromaH / 2
                let left = x < chromaW / 2
                let cb: UInt8
                let cr: UInt8
                if top && left { cb = 112; cr = 162 } // warm red/orange
                else if top && !left { cb = 168; cr = 108 } // blue
                else if !top && left { cb = 92; cr = 112 } // green
                else { cb = 128; cr = 128 } // neutral
                let index = (y * chromaW + x) * 2
                chroma[index] = cb
                chroma[index + 1] = cr
            }
        }
        let yTex = try Self.makeYTexture(device: device, width: width, height: height, y: luma)
        let cbcrTex = try Self.makeCbCrTexture(device: device, lumaWidth: width, lumaHeight: height, bytes: chroma)
        let glow = try Self.makeGlowTexture(device: device)
        let identity = try #require(
            LiveFilmLUTTextureFactory.makeTexture(device: device, data: LiveFilmLUTBaker.identityData())
        )
        #expect(identity.textureType == .type3D)
        #expect(identity.pixelFormat == .rgba16Float)
        #expect(identity.width == 33 && identity.height == 33 && identity.depth == 33)

        var configurations: [String: LivePreviewConfiguration] = [:]
        var bakedTextures: [String: MTLTexture] = [:]
        for id in stockIDs {
            let stock = try #require(byID[id])
            var config = LivePreviewConfiguration.make(
                processingMode: .nativeFilm,
                rotationSteps: 0,
                focusPeaking: false,
                lens: nil,
                aspectOption: .ratio4x3,
                orientation: .landscapeRight,
                stock: stock,
                targetFocalLength35mm: 35,
                physicalCameraBaseFocalMm: 24,
                filmLab: FilmLabSettings()
            )
            config.vignette = 0
            config.tintRGB = SIMD3<Float>(1, 1, 1)
            config.tintStrength = 0
            config.glareStrength = 0
            config.distortionK1 = 0
            config.halationStrength = 0
            config.grainStrength = 0
            config.filmOverrides = LabTimingOverrides(grainEnabled: false)
            #expect(config.usesFilmLUT)
            #expect(abs(config.cropZoomFactor - 35.0 / 24.0) < 1e-9)
            let data = LiveFilmLUTBaker.bakeSync(stock: stock, overrides: config.filmOverrides)
            let expectedHalfCount = 33 * 33 * 33 * 4
            #expect(data.dimension == 33)
            #expect(data.halfBits.count == expectedHalfCount)
            let texture = try #require(LiveFilmLUTTextureFactory.makeTexture(device: device, data: data))
            configurations[id] = config
            bakedTextures[id] = texture
        }

        // Ungraded baseline: same live pipeline with an identity 3D LUT.
        let baselineConfig = try #require(configurations["vision3_500t_2383"])
        let baselineRGBA = try Self.runLiveKernel(
            device: device, queue: queue, library: library,
            yTexture: yTex, cbcrTexture: cbcrTex, glowTexture: glow, lutTexture: identity,
            outputWidth: width, outputHeight: height, configuration: baselineConfig
        )
        let baseline = Self.rgb(baselineRGBA)

        var outputs: [String: [Float]] = [:]
        for id in stockIDs {
            let config = try #require(configurations[id])
            let texture = try #require(bakedTextures[id])
            let rgba = try Self.runLiveKernel(
                device: device, queue: queue, library: library,
                yTexture: yTex, cbcrTexture: cbcrTex, glowTexture: glow, lutTexture: texture,
                outputWidth: width, outputHeight: height, configuration: config
            )
            #expect(rgba.allSatisfy { $0.isFinite && $0 >= -1e-5 && $0 <= 1.0001 }, "stock \(id) bounds")
            let rendered = Self.rgb(rgba)
            let mad = Self.meanAbsoluteDifference(rendered, baseline)
            #expect(mad > 0.03, "\(id) live LUT must substantially change the image (MAD \(mad))")
            outputs[id] = rendered
        }
        // B&W Acros renders monochrome in live view.
        if let acros = outputs["fuji_acros_100"] {
            var maxChannelSpread: Float = 0
            for index in stride(from: 0, to: acros.count, by: 3) {
                let r = acros[index]
                let g = acros[index + 1]
                let b = acros[index + 2]
                maxChannelSpread = max(maxChannelSpread, abs(r - g), abs(g - b), abs(r - b))
            }
            #expect(maxChannelSpread < 0.02, "Acros live LUT must be monochrome (spread \(maxChannelSpread))")
        }
        // Every stock is distinct from the others (Vision3 500T and CineStill 800T are deliberately
        // near-identical Film V2 profiles apart from balance/degree/halation, so their pairwise MAD
        // is small while both remain strongly differentiated from the ungraded baseline above).
        for i in 0..<stockIDs.count {
            for j in (i + 1)..<stockIDs.count {
                let a = try #require(outputs[stockIDs[i]])
                let b = try #require(outputs[stockIDs[j]])
                let mad = Self.meanAbsoluteDifference(a, b)
                #expect(mad > 0.002, "\(stockIDs[i]) vs \(stockIDs[j]) live LUT MAD \(mad)")
            }
        }
    }

    // MARK: - 2. 1:1 focal-length crop parity

    @Test("35mm on a 24mm sensor computes cropZoomFactor 35/24 and exact centered crops across orientations")
    func focalCropParityAcrossOrientations() throws {
        let zoom = AspectCropper.cropZoomFactor(targetFocalLengthMm: 35, physicalBaseFocalMm: 24)
        #expect(abs(zoom - 35.0 / 24.0) < 1e-12)
        #expect(AspectCropper.cropZoomFactor(targetFocalLengthMm: 12, physicalBaseFocalMm: 24) == 1.0)
        #expect(AspectCropper.cropZoomFactor(targetFocalLengthMm: .nan, physicalBaseFocalMm: 24) == 1.0)

        // Live View UV math: 4:3 sensor, 3:2 working ratio, 35/24 focal crop. Expected rects are
        // independently derived by hand (not via AspectCropper) from 35/24 × 3:2-on-4:3.
        let sensorAspect = 4.0 / 3.0
        let workingAspect = 1.5
        let expectedLandscape = CGRect(
            x: 11.0 / 70.0,
            y: 41.0 / 210.0,
            width: 24.0 / 35.0,
            height: 64.0 / 105.0
        )
        let expectedPortrait = CGRect(
            x: 41.0 / 210.0,
            y: 11.0 / 70.0,
            width: 64.0 / 105.0,
            height: 24.0 / 35.0
        )
        // Centered strictly around (0.5, 0.5).
        #expect(abs(expectedLandscape.midX - 0.5) < 1e-12 && abs(expectedLandscape.midY - 0.5) < 1e-12)
        #expect(abs(expectedPortrait.midX - 0.5) < 1e-12 && abs(expectedPortrait.midY - 0.5) < 1e-12)
        // Sanity: aspect math still describes a 3:2 working frame on a 4:3 sensor.
        let landscapeResolved = AspectCropper.normalizedDisplayCrop(
            workingLandscapeAspectRatio: workingAspect,
            rotationSteps: 0,
            sensorLandscapeAspectRatio: sensorAspect,
            cropZoomFactor: zoom
        )
        #expect(abs(landscapeResolved.origin.x - expectedLandscape.origin.x) < 1e-12)

        var config = LivePreviewConfiguration()
        config.processingMode = .nativeFilm
        config.workingAspectRatio = workingAspect
        config.targetFocalLengthMm = 35
        config.physicalCameraBaseFocalMm = 24
        #expect(abs(config.cropZoomFactor - 35.0 / 24.0) < 1e-12)
        #expect(abs(config.zoomRatio - 35.0 / 24.0) < 1e-12)
        config.rotationSteps = 0
        let landscapeUniforms = LivePreviewUniforms.make(
            configuration: config,
            drawableWidth: 1200,
            drawableHeight: 800,
            sourceWidth: 4032,
            sourceHeight: 3024
        )
        #expect(abs(CGFloat(landscapeUniforms.crop.x) - expectedLandscape.origin.x) < 1e-5)
        #expect(abs(CGFloat(landscapeUniforms.crop.y) - expectedLandscape.origin.y) < 1e-5)
        #expect(abs(CGFloat(landscapeUniforms.crop.z) - expectedLandscape.width) < 1e-5)
        #expect(abs(CGFloat(landscapeUniforms.crop.w) - expectedLandscape.height) < 1e-5)
        config.rotationSteps = 1
        let portraitUniforms = LivePreviewUniforms.make(
            configuration: config,
            drawableWidth: 900,
            drawableHeight: 1350,
            sourceWidth: 4032,
            sourceHeight: 3024
        )
        #expect(abs(CGFloat(portraitUniforms.crop.x) - expectedPortrait.origin.x) < 1e-5)
        #expect(abs(CGFloat(portraitUniforms.crop.y) - expectedPortrait.origin.y) < 1e-5)
        #expect(abs(CGFloat(portraitUniforms.crop.z) - expectedPortrait.width) < 1e-5)
        #expect(abs(CGFloat(portraitUniforms.crop.w) - expectedPortrait.height) < 1e-5)

        // Capture/export crop geometry (raw landscape sensor buffer 4032×3024).
        let landscapeGeometry = AspectCropper.captureCropGeometry(
            sourceWidth: 4032,
            sourceHeight: 3024,
            orientation: .landscapeRight,
            aspectLandscapeRatio: workingAspect,
            lensNativeGuide: "4:3",
            cropZoomFactor: zoom
        )
        #expect(landscapeGeometry.rotationSteps == 0)
        #expect(abs(landscapeGeometry.normalizedRect.origin.x - expectedLandscape.origin.x) < 1e-12)
        #expect(abs(landscapeGeometry.normalizedRect.origin.y - expectedLandscape.origin.y) < 1e-12)
        #expect(abs(landscapeGeometry.normalizedRect.width - expectedLandscape.width) < 1e-12)
        #expect(abs(landscapeGeometry.normalizedRect.height - expectedLandscape.height) < 1e-12)
        #expect(landscapeGeometry.outputWidth == 2765 && landscapeGeometry.outputHeight == 1843)

        let portraitGeometry = AspectCropper.captureCropGeometry(
            sourceWidth: 4032,
            sourceHeight: 3024,
            orientation: .portrait,
            aspectLandscapeRatio: workingAspect,
            lensNativeGuide: "4:3",
            cropZoomFactor: zoom
        )
        #expect(portraitGeometry.rotationSteps == 1)
        #expect(portraitGeometry.orientedWidth == 3024 && portraitGeometry.orientedHeight == 4032)
        #expect(abs(portraitGeometry.normalizedRect.origin.x - expectedPortrait.origin.x) < 1e-12)
        #expect(abs(portraitGeometry.normalizedRect.origin.y - expectedPortrait.origin.y) < 1e-12)
        #expect(abs(portraitGeometry.normalizedRect.width - expectedPortrait.width) < 1e-12)
        #expect(abs(portraitGeometry.normalizedRect.height - expectedPortrait.height) < 1e-12)
        #expect(portraitGeometry.outputWidth == 1843 && portraitGeometry.outputHeight == 2765)
        // Center maps to center; corners outside the cropped center are rejected.
        let center = try #require(AspectCropper.sourcePointInCroppedFrame(CGPoint(x: 0.5, y: 0.5), geometry: portraitGeometry))
        #expect(abs(center.x - 0.5) < 1e-6 && abs(center.y - 0.5) < 1e-6)
        #expect(AspectCropper.sourcePointInCroppedFrame(CGPoint(x: 0.01, y: 0.01), geometry: portraitGeometry) == nil)
        #expect(AspectCropper.sourcePointInCroppedFrame(CGPoint(x: 0.99, y: 0.99), geometry: landscapeGeometry) == nil)

        // Depth crop matches output dims and bilinearly rotates/crops a non-uniform map.
        let smallPortrait = AspectCropper.captureCropGeometry(
            sourceWidth: 96,
            sourceHeight: 72,
            orientation: .portrait,
            aspectLandscapeRatio: workingAspect,
            lensNativeGuide: "4:3",
            cropZoomFactor: zoom
        )
        var gradient = [Float](repeating: 0, count: 96 * 72)
        for y in 0..<72 {
            for x in 0..<96 {
                gradient[y * 96 + x] = 0.1 + Float(x) * 0.002 + Float(y) * 0.004
            }
        }
        let depth = MetricDepthMap(width: 96, height: 72, inverseDepth: gradient, focalLengthPx: 1000, source: .depthPro2Tiled)
        let croppedDepth = AspectCropper.cropDepthMap(depth, geometry: smallPortrait)
        #expect(croppedDepth.width == smallPortrait.outputWidth)
        #expect(croppedDepth.height == smallPortrait.outputHeight)
        let centerIndex = (croppedDepth.height / 2) * croppedDepth.width + croppedDepth.width / 2
        #expect(abs(croppedDepth.inverseDepth[centerIndex] - 0.337) < 0.01, "rotated center sample \(croppedDepth.inverseDepth[centerIndex])")
        // Capped full-cinema target dimensions can override the uncropped depth output size.
        let cappedDepth = AspectCropper.cropDepthMap(depth, geometry: smallPortrait, outputWidth: 22, outputHeight: 33)
        #expect(cappedDepth.width == 22 && cappedDepth.height == 33)
    }

    @Test("Legacy session JSON without focal/orientation fields decodes safely")
    func legacySessionRecordDecodeDefaults() throws {
        let metadata = CaptureMetadata(
            lensID: "hc_80_f28",
            lensEngraving: "HC 80mm F2.8",
            exifFocalLength35mm: 35,
            hardwareZoomFactor: 1.0,
            aperture: 2.8,
            shutterSeconds: 1.0 / 125.0,
            iso: 100,
            ev100: 12.0,
            focusMode: .auto,
            focusDistanceMeters: nil,
            whiteBalanceKelvin: 5500,
            whiteBalanceTint: 0,
            timestamp: Date(timeIntervalSince1970: 1_780_000_000)
        )
        let record = DarkroomSessionRecord(
            lensId: "hc_80_f28",
            aperture: 2.8,
            filmStockId: "kodak_portra_400",
            captureMetadata: metadata,
            sourceFormat: .jpeg,
            pixelWidth: 4032,
            pixelHeight: 3024
        )
        let encoded = try JSONEncoder().encode(record)
        var object = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for key in ["targetFocalLengthMm", "physicalCameraBaseFocalMm", "cropZoomFactor", "aspectRatio", "captureOrientation"] {
            object.removeValue(forKey: key)
        }
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let decoded = try JSONDecoder().decode(DarkroomSessionRecord.self, from: legacyData)
        #expect(decoded.targetFocalLengthMm == 35)
        #expect(decoded.physicalCameraBaseFocalMm == 35)
        #expect(decoded.cropZoomFactor == 1.0)
        #expect(decoded.aspectRatio == .native)
        #expect(decoded.captureOrientation == .landscapeRight, "legacy landscape buffer must not open rotated 90°")
    }

    @Test("Darkroom/export render applies the exact centered 35mm crop in Landscape and Portrait")
    func renderAppliesFocalCropGeometry() async throws {
        let coordinator = try #require(MasterRenderCoordinator.shared)
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_80_f28" }))
        let stock = try #require(FilmStockLoader.loadCatalog(from: .main).first(where: { $0.id == "kodak_portra_400" }))
        let zoom = AspectCropper.cropZoomFactor(targetFocalLengthMm: 35, physicalBaseFocalMm: 24)
        let width = 96
        let height = 72
        var rgb = [Float](repeating: 0.04, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 3
                let border = x < 6 || x >= width - 6 || y < 6 || y >= height - 6
                let centerPatch = x >= width / 3 && x < width * 2 / 3 && y >= height / 3 && y < height * 2 / 3
                if border {
                    // Bright outer border must be excluded by the centered 35mm/3:2 crop.
                    rgb[offset] = 2.0
                    rgb[offset + 1] = 1.8
                    rgb[offset + 2] = 1.5
                } else if centerPatch {
                    rgb[offset] = 0.40
                    rgb[offset + 1] = 0.36
                    rgb[offset + 2] = 0.30
                } else {
                    rgb[offset] = 0.05
                    rgb[offset + 1] = 0.05
                    rgb[offset + 2] = 0.06
                }
            }
        }
        let overrides = LabTimingOverrides(negativeExposureEV: 0, grainScale: 0, grainEnabled: false, grainSeed: 7)

        let landscapeGeometry = AspectCropper.captureCropGeometry(
            sourceWidth: width,
            sourceHeight: height,
            orientation: .landscapeRight,
            aspectLandscapeRatio: 1.5,
            lensNativeGuide: "4:3",
            cropZoomFactor: zoom
        )
        let landscapeRequest = RenderRequest(
            mode: .filmOnly,
            stock: stock,
            lens: lens,
            overrides: overrides,
            qualityTier: .fullCinemaExport,
            cropZoomFactor: zoom,
            aspectRatioOption: .ratio3x2,
            lensNativeGuide: "4:3",
            captureOrientation: .landscapeRight,
            focusPointNormalized: SIMD2<Float>(0.5, 0.5)
        )
        let landscape = try await coordinator.renderLinear(
            linearRGB: rgb,
            width: width,
            height: height,
            depthMap: nil,
            metadata: nil,
            request: landscapeRequest
        )
        #expect(landscape.width == landscapeGeometry.outputWidth)
        #expect(landscape.height == landscapeGeometry.outputHeight)
        #expect(landscape.cgImage.width == landscapeGeometry.outputWidth)
        #expect(landscape.cgImage.height == landscapeGeometry.outputHeight)
        let landscapeAspect = Double(landscape.width) / Double(landscape.height)
        #expect(abs(landscapeAspect - 1.5) < 0.03, "landscape output aspect \(landscapeAspect)")
        let landscapePixels = try Self.decodeSRGBRGB(image: landscape.cgImage)
        let landCenter = ((landscapePixels.height / 2) * landscapePixels.width + landscapePixels.width / 2) * 3
        let landCorner = ((landscapePixels.height - 2) * landscapePixels.width + (landscapePixels.width - 2)) * 3
        #expect(
            landscapePixels.rgb[landCenter] > landscapePixels.rgb[landCorner] + 0.08,
            "centered crop excludes bright outer border (center \(landscapePixels.rgb[landCenter]) corner \(landscapePixels.rgb[landCorner]))"
        )

        // Portrait: raw landscape sensor texture is rotated upright then center-cropped to 3:2.
        let portraitGeometry = AspectCropper.captureCropGeometry(
            sourceWidth: width,
            sourceHeight: height,
            orientation: .portrait,
            aspectLandscapeRatio: 1.5,
            lensNativeGuide: "4:3",
            cropZoomFactor: zoom
        )
        let portraitRequest = RenderRequest(
            mode: .filmOnly,
            stock: stock,
            lens: lens,
            overrides: overrides,
            qualityTier: .fullCinemaExport,
            cropZoomFactor: zoom,
            aspectRatioOption: .ratio3x2,
            lensNativeGuide: "4:3",
            captureOrientation: .portrait,
            focusPointNormalized: SIMD2<Float>(0.5, 0.5)
        )
        let portrait = try await coordinator.renderLinear(
            linearRGB: rgb,
            width: width,
            height: height,
            depthMap: nil,
            metadata: nil,
            request: portraitRequest
        )
        #expect(portrait.width == portraitGeometry.outputWidth)
        #expect(portrait.height == portraitGeometry.outputHeight)
        #expect(portrait.cgImage.width == portraitGeometry.outputWidth)
        #expect(portrait.cgImage.height == portraitGeometry.outputHeight)
        let portraitAspect = Double(portrait.width) / Double(portrait.height)
        #expect(abs(portraitAspect - 2.0 / 3.0) < 0.03, "portrait output aspect \(portraitAspect)")
        let portraitPixels = try Self.decodeSRGBRGB(image: portrait.cgImage)
        let portCenter = ((portraitPixels.height / 2) * portraitPixels.width + portraitPixels.width / 2) * 3
        let portCorner = ((portraitPixels.height - 2) * portraitPixels.width + (portraitPixels.width - 2)) * 3
        #expect(
            portraitPixels.rgb[portCenter] > portraitPixels.rgb[portCorner] + 0.08,
            "rotated portrait crop excludes bright outer border (center \(portraitPixels.rgb[portCenter]) corner \(portraitPixels.rgb[portCorner]))"
        )
        // Center focus tap was transformed into the cropped working texture without crashing.
        #expect(portrait.filmRender?.displayRGB().allSatisfy { $0.isFinite } == true)
    }

    // MARK: - 3. Graded export primary `.photo`

    @Test("Export encodes the graded rendered frame (MAD vs ungraded > 0.05) as the primary .photo")
    func gradedExportUsesRenderedImageAsPrimaryPhoto() async throws {
        let coordinator = try #require(MasterRenderCoordinator.shared)
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_80_f28" }))
        let stock = try #require(FilmStockLoader.loadCatalog(from: .main).first(where: { $0.id == "fuji_velvia_50" }))
        let width = 64
        let height = 48
        var linearRGB = [Float]()
        linearRGB.reserveCapacity(width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Float(x) + 0.5) / Float(width)
                let v = (Float(y) + 0.5) / Float(height)
                if x < width / 2, y < height / 2 {
                    linearRGB += [Float(0.42), 0.12, 0.05] // warm red patch
                } else if x >= width / 2, y < height / 2 {
                    linearRGB += [Float(0.06), 0.16, 0.55] // blue patch
                } else if x < width / 2 {
                    linearRGB += [Float(0.08), 0.34, 0.10] // green patch
                } else {
                    let g: Float = 0.10 + 0.45 * u * (1 - v)
                    linearRGB += [g, g * 0.92, g * 0.78]
                }
            }
        }
        let depth = MetricDepthMap(
            width: 16,
            height: 12,
            inverseDepth: [Float](repeating: 0.25, count: 16 * 12),
            focalLengthPx: 600,
            source: .heuristicFallback
        )
        let metadata = CaptureMetadata(
            lensID: lens.id,
            lensEngraving: lens.engravingLabel,
            exifFocalLength35mm: 35,
            hardwareZoomFactor: 1.0,
            aperture: 8.0,
            shutterSeconds: 1.0 / 125.0,
            iso: 100,
            ev100: 12.0,
            focusMode: .auto,
            focusDistanceMeters: 4.0,
            whiteBalanceKelvin: 5500,
            whiteBalanceTint: 0,
            timestamp: Date(timeIntervalSince1970: 1_780_000_000)
        )
        let request = RenderRequest(
            mode: .cinemaFull,
            stock: stock,
            lens: lens,
            aperture: 8.0,
            manualFocusDistanceMeters: 4.0,
            overrides: LabTimingOverrides(negativeExposureEV: 0, grainScale: 0, grainEnabled: false, grainSeed: 5),
            qualityTier: .fullCinemaExport,
            applyGlare: false,
            applyDistortion: false,
            cropZoomFactor: 1.0,
            aspectRatioOption: .ratio3x2,
            lensNativeGuide: "4:3",
            captureOrientation: .landscapeRight,
            focusPointNormalized: nil
        )
        let result = try await coordinator.renderLinear(
            linearRGB: linearRGB,
            width: width,
            height: height,
            depthMap: depth,
            metadata: metadata,
            request: request
        )
        let renderedRGB = try #require(result.filmRender?.displayRGB())
        #expect(result.mode == .cinemaFull)
        #expect(result.width == 64 && result.height == 43)

        let encoded = try DarkroomState.encodeExportData(
            from: result,
            metadata: metadata,
            lens: lens,
            stock: stock,
            printerLights: result.filmRender?.timing.printerLightsRGB ?? SIMD3<Float>(25, 25, 25)
        )
        #expect(!encoded.isEmpty)
        let decoded = try Self.decodeSRGBRGB(data: encoded)
        #expect(decoded.width == result.width && decoded.height == result.height)
        #expect(decoded.rgb.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= 1.0001 })

        // Ungraded reference: same centered 3:2 aspect crop of the raw sRGB-encoded input.
        let cropRect = AspectCropper.centeredCropRect(width: width, height: height, aspectWidthOverHeight: 1.5)
        let inputSRGB = linearRGB.map(Self.srgbOETF)
        let ungraded = try #require(AspectCropper.cropRGB(inputSRGB, width: width, height: height, to: cropRect))
        #expect(ungraded.width == result.width && ungraded.height == result.height)
        let madVsUngraded = Self.meanAbsoluteDifference(decoded.rgb, ungraded.rgb)
        #expect(madVsUngraded > 0.05, "graded export must differ from ungraded input (MAD \(madVsUngraded))")

        // The encoded primary image matches the rendered MasterRenderCoordinator output.
        let madVsRendered = Self.meanAbsoluteDifference(decoded.rgb, renderedRGB)
        #expect(madVsRendered < 0.08, "exported image must match rendered master output (MAD \(madVsRendered))")

        // PhotoKit plan: rendered bytes are the primary `.photo`; DNG is never primary for export.
        let rawArchive = Data([0x49, 0x49, 0x2A, 0x00, 0x01, 0x02, 0x03])
        let planWithArchive = try #require(PhotoKitSaver.savePlan(
            encodedData: encoded,
            rawDNGData: rawArchive,
            rawIsPrimary: false
        ))
        #expect(planWithArchive.primaryPhotoData == encoded)
        #expect(planWithArchive.resources.first?.kind == .photo)
        // Stage 9B-Fix-2E / 9D-Fix-1: a cropped rendered HEIC plus full-sensor DNG is NOT paired as
        // `.alternatePhoto` (mismatched dimensions cause PHPhotosError 3300) and is never saved as
        // a second standalone Photos tile; the RAW bytes remain in the CineGlass vault.
        #expect(planWithArchive.alternateResources.isEmpty)
        #expect(planWithArchive.standaloneSecondary?.data == rawArchive)
        #expect(planWithArchive.standaloneSecondary?.kind == .photo)
        let planNoArchive = try #require(PhotoKitSaver.savePlan(
            encodedData: encoded,
            rawDNGData: nil,
            rawIsPrimary: false
        ))
        #expect(planNoArchive.primaryPhotoData == encoded)
        #expect(planNoArchive.alternateResources.isEmpty)
        #expect(planNoArchive.standaloneSecondary == nil)
        // Darkroom export never promotes RAW over the rendered image (rawIsPrimary: false).
        let rawPrimaryPlan = try #require(PhotoKitSaver.savePlan(
            encodedData: encoded,
            rawDNGData: rawArchive,
            rawIsPrimary: false
        ))
        #expect(rawPrimaryPlan.primaryPhotoData == encoded)
        #expect(rawPrimaryPlan.resources.first?.kind == .photo)
        #expect(rawPrimaryPlan.alternateResources.isEmpty)
        #expect(rawPrimaryPlan.standaloneSecondary?.data == rawArchive)
        // Canonical PhotoKit order: the processed HEIC is always the `.photo` primary, even for
        // ProRAW Max (`rawIsPrimary` never promotes the DNG over HEIC); the unreadable RAW header
        // cannot prove pair parity so the DNG is not attached as `.alternatePhoto`.
        let proRAWPlan = try #require(PhotoKitSaver.savePlan(
            encodedData: encoded,
            rawDNGData: rawArchive,
            rawIsPrimary: true
        ))
        #expect(proRAWPlan.primaryPhotoData == encoded)
        #expect(proRAWPlan.resources.first?.kind == .photo)
        #expect(proRAWPlan.resources.first?.uniformTypeIdentifier != nil)
        #expect(proRAWPlan.alternateResources.isEmpty)
        #expect(proRAWPlan.standaloneSecondary?.data == rawArchive)
        #expect(proRAWPlan.standaloneSecondary?.kind == .photo)

        // Display P3 conversion preserves dimensions and tags Display P3.
        let p3 = try #require(PhotoKitSaver.makeDisplayP3Image(from: result.cgImage))
        #expect(p3.width == result.width && p3.height == result.height)
        #expect((p3.colorSpace?.name as String?) == (CGColorSpace.displayP3 as String))
    }
}
