import CoreGraphics
import Foundation
import ImageIO
import Metal
import Testing
import UniformTypeIdentifiers
@testable import CineGlass

/// Stage 9B-Fix-1 regression tests: exact Apple-Camera 4:3 full-sensor FOV framing (1.0× scale in
/// Portrait and Landscape), Portrait buffer orientation normalization, `< 24mm` Ultra-Wide
/// physical routing, and the export encoding + PhotoKit EXIF/request assembly path.
@Suite("Stage 9B-Fix-1 viewfinder FOV transform, lens routing & export encoding")
struct ViewfinderFOVTransformTests {
    // MARK: - 1. Full-sensor 4:3 framing has 1.0× FOV scale (no hidden crop)

    @Test("4:3 Portrait and Landscape framing uses the full sensor FOV with 1.0x scale")
    func fullSensorFourThreeFramingHasUnityFOV() throws {
        let sensorAspect = 4.0 / 3.0

        // Portrait: rotate 90°; 4:3 sensor framed at 4:3 must keep the entire sensor.
        let portraitCrop = AspectCropper.normalizedDisplayCrop(
            workingLandscapeAspectRatio: sensorAspect,
            rotationSteps: 1,
            sensorLandscapeAspectRatio: sensorAspect
        )
        #expect(portraitCrop == CGRect(x: 0, y: 0, width: 1, height: 1))
        let portraitDisplayAspect = LivePreviewUniforms.workingDisplayAspectRatio(
            rotationSteps: 1,
            sensorLandscapeAspectRatio: sensorAspect,
            crop: portraitCrop
        )
        #expect(abs(portraitDisplayAspect - 0.75) < 1e-6)
        let portraitFit = LivePreviewUniforms.aspectFitNormalizedRect(
            workingDisplayAspect: portraitDisplayAspect,
            drawableWidth: 900,
            drawableHeight: 1200
        )
        #expect(portraitFit == CGRect(x: 0, y: 0, width: 1, height: 1), "Portrait 4:3 must be 1.0x, no letterbox or crop")

        var config = LivePreviewConfiguration()
        config.processingMode = .nativeFilm
        config.rotationSteps = 1
        config.workingAspectRatio = sensorAspect
        let portraitUniforms = LivePreviewUniforms.make(
            configuration: config,
            drawableWidth: 900,
            drawableHeight: 1200,
            sourceWidth: 4032,
            sourceHeight: 3024
        )
        #expect(portraitUniforms.crop == SIMD4<Float>(0, 0, 1, 1))
        #expect(portraitUniforms.meta == SIMD4<UInt32>(4032, 3024, 1, 0))

        // Landscape: no rotation; 4:3 sensor framed at 4:3 stays full-sensor.
        let landscapeCrop = AspectCropper.normalizedDisplayCrop(
            workingLandscapeAspectRatio: sensorAspect,
            rotationSteps: 0,
            sensorLandscapeAspectRatio: sensorAspect
        )
        #expect(landscapeCrop == CGRect(x: 0, y: 0, width: 1, height: 1))
        let landscapeDisplayAspect = LivePreviewUniforms.workingDisplayAspectRatio(
            rotationSteps: 0,
            sensorLandscapeAspectRatio: sensorAspect,
            crop: landscapeCrop
        )
        #expect(abs(landscapeDisplayAspect - sensorAspect) < 1e-6)
        let landscapeFit = LivePreviewUniforms.aspectFitNormalizedRect(
            workingDisplayAspect: landscapeDisplayAspect,
            drawableWidth: 1200,
            drawableHeight: 900
        )
        #expect(landscapeFit == CGRect(x: 0, y: 0, width: 1, height: 1))

        config.rotationSteps = 0
        let landscapeUniforms = LivePreviewUniforms.make(
            configuration: config,
            drawableWidth: 1200,
            drawableHeight: 900,
            sourceWidth: 4032,
            sourceHeight: 3024
        )
        #expect(landscapeUniforms.crop == SIMD4<Float>(0, 0, 1, 1))

        // Full-bleed 932×430 landscape drawable aspect-fits the 4:3 frame with pillarbox bars
        // (width < 1, full height) instead of stretching or double-cropping the FOV.
        let fitInWideDrawable = LivePreviewUniforms.aspectFitNormalizedRect(
            workingDisplayAspect: sensorAspect,
            drawableWidth: 932,
            drawableHeight: 430
        )
        #expect(fitInWideDrawable.height == 1)
        #expect(fitInWideDrawable.width < 1)
        #expect(abs(fitInWideDrawable.width - sensorAspect / (932.0 / 430.0)) < 1e-4)
        #expect(abs(fitInWideDrawable.origin.x - (1.0 - fitInWideDrawable.width) * 0.5) < 1e-6)
        #expect(fitInWideDrawable.origin.y == 0)
    }

    @Test("Portrait-oriented buffer dimensions are swapped to landscape sensor aspect (no 90° stretch)")
    func portraitBufferDimensionsNormalized() {
        let swapped = LivePreviewUniforms.normalizedSensorSize(sourceWidth: 3024, sourceHeight: 4032)
        #expect(swapped.width == 4032 && swapped.height == 3024)
        let landscape = LivePreviewUniforms.normalizedSensorSize(sourceWidth: 4032, sourceHeight: 3024)
        #expect(landscape.width == 4032 && landscape.height == 3024)

        var config = LivePreviewConfiguration()
        config.rotationSteps = 1
        config.workingAspectRatio = 4.0 / 3.0
        let uniforms = LivePreviewUniforms.make(
            configuration: config,
            drawableWidth: 900,
            drawableHeight: 1200,
            sourceWidth: 3024,
            sourceHeight: 4032
        )
        #expect(uniforms.meta.x == 4032 && uniforms.meta.y == 3024)
        #expect(uniforms.meta.z == 1)
        #expect(uniforms.crop == SIMD4<Float>(0, 0, 1, 1))
    }

    // MARK: - 2. Physical camera routing (< 24mm Ultra Wide, 24–99 Main, 100mm+ Telephoto)

    private static func descriptor(
        _ id: String,
        _ kind: PhysicalLensKind,
        _ focal: Double
    ) -> PhysicalLensDescriptor {
        let resolutions = [
            PhotoDimensions(width: 8064, height: 6048),
            PhotoDimensions(width: 5712, height: 4284),
            PhotoDimensions(width: 4032, height: 3024)
        ]
        let capabilities = PhysicalLensCapabilities(
            supportsCustomExposure: true,
            supportsCustomWhiteBalance: true,
            supportsLockedFocus: true,
            supportsBayerRAW: true,
            supportsAppleProRAW: true,
            supportsDepthData: true
        )
        return HardwareLensCatalog.makeDescriptor(
            id: id,
            kind: kind,
            nativeFocalLength35mm: focal,
            supportedMaxPhotoDimensions: resolutions,
            capabilities: capabilities
        )
    }

    @Test("Wide first lens routes <24mm to Ultra Wide, 24-99mm to Main Wide and 100mm+ to Telephoto")
    func wideFirstPhysicalRouting() throws {
        let lenses = [
            Self.descriptor("uw-13", .ultraWide, 13),
            Self.descriptor("wide-24", .wide, 24),
            Self.descriptor("tele-100", .telephoto, 100)
        ]

        for focal in [12.0, 13.0, 21.0] {
            let match = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: focal, in: lenses))
            #expect(match.descriptorID == "uw-13")
            #expect(match.lensKind == .ultraWide)
            #expect(abs(match.zoomFactor - max(1.0, focal / 13.0)) < 1e-9)
            #expect(match.isHardwareWideLimited == (focal < 13.0 - 1e-9))
        }

        for focal in [24.0, 28.0, 31.0, 43.0, 51.0, 77.0, 85.0, 93.0, 99.0] {
            let match = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: focal, in: lenses))
            #expect(match.descriptorID == "wide-24", "\(focal)mm must route to Main Wide")
            #expect(match.lensKind == .wide)
            #expect(abs(match.zoomFactor - focal / 24.0) < 1e-9)
            #expect(!match.isHardwareWideLimited)
        }

        for focal in [100.0, 104.3, 124.0, 202.0] {
            let match = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: focal, in: lenses))
            #expect(match.descriptorID == "tele-100", "\(focal)mm must route to Telephoto")
            #expect(match.lensKind == .telephoto)
            #expect(abs(match.zoomFactor - focal / 100.0) < 1e-9)
            #expect(abs(match.effectiveFocalLength35mm - focal) < 1e-6)
        }
    }

    // MARK: - 3. Export encoding + PhotoKit EXIF / request assembly

    @Test("Full export encoding + PhotoKit EXIF metadata assembly completes without crashing")
    func exportEncodingAndPhotoKitAssembly() throws {
        let width = 96
        let height = 64
        var displayRGB = [Float]()
        displayRGB.reserveCapacity(width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let u = (Float(x) + 0.5) / Float(width)
                let v = (Float(y) + 0.5) / Float(height)
                displayRGB.append(min(max(0.08 + 0.82 * u, 0), 1))
                displayRGB.append(min(max(0.10 + 0.68 * v, 0), 1))
                displayRGB.append(min(max(0.16 + 0.45 * (1 - u), 0), 1))
            }
        }
        let metadata = CaptureMetadata(
            lensID: "hc_80_f28",
            lensEngraving: "HC 80mm F2.8",
            exifFocalLength35mm: 51,
            hardwareZoomFactor: 2.125,
            aperture: 2.8,
            shutterSeconds: 1.0 / 125.0,
            iso: 400,
            ev100: 11.64,
            focusMode: .auto,
            focusDistanceMeters: 3.0,
            whiteBalanceKelvin: 5500,
            whiteBalanceTint: 0,
            timestamp: Date()
        )
        let filmTag = FilmExifTag(
            lensId: "hc_80_f28",
            filmStockId: "cinestill_800t",
            printStock: "Kodak 2383",
            printerLightsRGB: [25, 25, 25],
            pipeline: "Optical23+FilmV2"
        )

        // Metadata dictionary + JSON UserComment must assemble for any catalog stock id.
        let comment = try filmTag.jsonString()
        #expect(comment.contains("cinestill_800t"))
        let properties = try PhotoKitSaver.metadataProperties(metadata: metadata, filmTag: filmTag)
        let exif = try #require(properties[kCGImagePropertyExifDictionary] as? [CFString: Any])
        #expect(exif[kCGImagePropertyExifUserComment] as? String == comment)
        #expect(exif[kCGImagePropertyExifLensModel] as? String == "HC 80mm F2.8")
        let tiff = try #require(properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any])
        #expect(tiff[kCGImagePropertyTIFFSoftware] as? String == "CineGlass")

        // Metadata assembly for all five representative catalog stocks (Profile JSON-backed).
        let catalog = FilmStockLoader.loadCatalog(from: .main)
        let stocksByID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        let stockIDs = [
            "vision3_500t_2383", "kodak_portra_400", "cinestill_800t", "fuji_velvia_50", "kodak_trix_400"
        ]
        for stockID in stockIDs {
            let stock = try #require(stocksByID[stockID])
            let tag = FilmExifTag(
                lensId: "hc_80_f28",
                filmStockId: stock.id,
                printStock: stock.printStock.name,
                printerLightsRGB: [25, 25, 25],
                pipeline: "Optical23+FilmV2"
            )
            let json = try tag.jsonString()
            #expect(json.contains(stock.id))
            #expect(json.contains(stock.printStock.name))
            let stockProperties = try PhotoKitSaver.metadataProperties(metadata: metadata, filmTag: tag)
            let stockExif = try #require(stockProperties[kCGImagePropertyExifDictionary] as? [CFString: Any])
            #expect(stockExif[kCGImagePropertyExifUserComment] as? String == json)
        }

        // Full HEIC/JPEG encode path (display-encoded sRGB floats -> 16-bit source -> ImageIO).
        let encoded = try PhotoKitSaver.encodeImageWithMetadata(
            displayRGB: displayRGB,
            width: width,
            height: height,
            metadata: metadata,
            filmTag: filmTag
        )
        #expect(!encoded.isEmpty)
        let source = try #require(CGImageSourceCreateWithData(encoded as CFData, nil))
        let decodedProperties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let decodedExif = decodedProperties?[kCGImagePropertyExifDictionary] as? [CFString: Any]
        #expect(decodedExif?[kCGImagePropertyExifUserComment] as? String == comment)
        let decodedTIFF = decodedProperties?[kCGImagePropertyTIFFDictionary] as? [CFString: Any]
        #expect(decodedTIFF?[kCGImagePropertyTIFFSoftware] as? String == "CineGlass")
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.width == width && image.height == height)
    }

    // MARK: - 4. Stage 9B-Fix-1B2 centered-pivot live UV pipeline & 1:1 framing parity

    private static func centeredLiveConfig(
        rotationSteps: Int,
        workingAspectRatio: Double,
        targetFocalLengthMm: Double = 24,
        physicalBaseFocalMm: Double = 24
    ) -> LivePreviewConfiguration {
        var config = LivePreviewConfiguration()
        config.processingMode = .appleMaxProcessed // legacy look path (no film LUT)
        config.rotationSteps = rotationSteps
        config.focusPeaking = false
        config.vignette = 0
        config.tintRGB = SIMD3(1, 1, 1)
        config.tintStrength = 0
        config.glareStrength = 0
        config.distortionK1 = 0
        config.halationStrength = 0
        config.contrast = 1.0
        config.workingAspectRatio = workingAspectRatio
        config.targetFocalLengthMm = targetFocalLengthMm
        config.physicalCameraBaseFocalMm = physicalBaseFocalMm
        config.grainStrength = 0
        config.filmStock = nil
        return config
    }

    @Test("Sensor center (0.5, 0.5) maps strictly to viewport center across orientations, aspects and zoom factors")
    func sensorCenterMapsToViewportCenter() throws {
        // LandscapeRight (0), LandscapeLeft (2), Portrait (1); 3:2 and 4:3 working frames; crop
        // zoom factors 1.0, 35/24 ≈ 1.458 and 51/24 = 2.125 on a 24mm base.
        let drawables: [(width: Int, height: Int)] = [
            (1200, 900), (900, 1200), (1950, 900), (900, 1950), (1170, 540), (430, 932), (932, 430)
        ]
        for steps in [0, 2, 1] {
            for aspect in [1.5, 4.0 / 3.0] {
                for target in [24.0, 35.0, 51.0] {
                    let config = Self.centeredLiveConfig(
                        rotationSteps: steps,
                        workingAspectRatio: aspect,
                        targetFocalLengthMm: target,
                        physicalBaseFocalMm: 24
                    )
                    let expectedZoom = max(1.0, target / 24.0)
                    #expect(abs(config.cropZoomFactor - expectedZoom) < 1e-12)
                    for drawable in drawables {
                        let center = try #require(LivePreviewUniforms.sensorNormalizedPoint(
                            forViewNormalized: CGPoint(x: 0.5, y: 0.5),
                            configuration: config,
                            drawableWidth: drawable.width,
                            drawableHeight: drawable.height,
                            sensorWidth: 4032,
                            sensorHeight: 3024
                        ), "center tap must stay inside the frame (steps \(steps), aspect \(aspect), zoom \(expectedZoom))")
                        #expect(
                            abs(center.x - 0.5) < 1e-6 && abs(center.y - 0.5) < 1e-6,
                            "steps \(steps) aspect \(aspect) zoom \(expectedZoom): center maps to \(center)"
                        )
                    }
                }
            }
        }
        // HC 80 (51mm) on the 24mm Main is 2.125×, Q 28 (28mm) is 1.167×, 35mm is 1.458×.
        #expect(abs(AspectCropper.cropZoomFactor(targetFocalLengthMm: 51, physicalBaseFocalMm: 24) - 2.125) < 1e-12)
        #expect(abs(AspectCropper.cropZoomFactor(targetFocalLengthMm: 28, physicalBaseFocalMm: 24) - 28.0 / 24.0) < 1e-12)
        #expect(abs(AspectCropper.cropZoomFactor(targetFocalLengthMm: 35, physicalBaseFocalMm: 24) - 35.0 / 24.0) < 1e-12)
        #expect(abs(AspectCropper.cropZoomFactor(targetFocalLengthMm: 12, physicalBaseFocalMm: 13) - 1.0) < 1e-12)
    }

    @Test("Real-Metal fragment pipeline centers a 3:2 Landscape frame in a 19.5:9 viewport with equal pillarbox bars")
    func fragmentPipelineLandscapePillarboxCentered() async throws {
        try await Self.probe_fragmentPipelineLandscapePillarboxCentered()
    }

    @Test("Live View and MasterRenderCoordinator crop the HC 80 (51mm / 2.125x) frame identically around a center marker")
    func liveViewAndDarkroomCropParityAtHC80() async throws {
        try await Self.probe_liveViewAndDarkroomCropParityAtHC80()
    }

    @Test("Photos save plan always has a primary .photo resource and detects HEIC/JPEG/PNG content types")
    func photoKitSavePlanRawOnlyAndContentTypes() throws {
        let raw = Data([0x49, 0x49, 0x2A, 0x00, 0x01, 0x02, 0x03])
        // RAW-only payload (no encoded companion) is promoted to the primary `.photo` resource.
        let rawOnly = try #require(PhotoKitSaver.savePlan(encodedData: nil, rawDNGData: raw, rawIsPrimary: false))
        #expect(rawOnly.primaryPhotoData == raw)
        #expect(rawOnly.resources.first?.kind == .photo)
        #expect(rawOnly.resources.first?.uniformTypeIdentifier == UTType.dng.identifier)
        #expect(rawOnly.alternateResources.isEmpty)

        // Encoded primary resource carries a valid UTI detected from the encoded magic bytes.
        let jpegMagic = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46, 0x00, 0x01])
        var heicMagic = Data([0x00, 0x00, 0x00, 0x18])
        heicMagic.append(Data("ftypheic".utf8))
        heicMagic.append(Data(repeating: 0, count: 8))
        let pngMagic = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D])
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: jpegMagic) == UTType.jpeg.identifier)
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: heicMagic) == UTType.heic.identifier)
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: pngMagic) == UTType.png.identifier)
        #expect(PhotoKitSaver.encodedUniformTypeIdentifier(for: Data([0x01, 0x02])) == nil)
        let jpegPlan = try #require(PhotoKitSaver.savePlan(encodedData: jpegMagic, rawDNGData: raw, rawIsPrimary: false))
        #expect(jpegPlan.resources.first?.kind == .photo)
        #expect(jpegPlan.resources.first?.data == jpegMagic)
        #expect(jpegPlan.resources.first?.uniformTypeIdentifier == UTType.jpeg.identifier)
        // An empty encoded payload falls back to the RAW primary instead of failing.
        let emptyEncodedPlan = try #require(PhotoKitSaver.savePlan(encodedData: Data(), rawDNGData: raw, rawIsPrimary: false))
        #expect(emptyEncodedPlan.primaryPhotoData == raw)
    }

    // MARK: - Metal helpers (real fragment pipeline)

    @MainActor
    private static func metalAssets() throws -> (device: MTLDevice, queue: MTLCommandQueue, library: MTLLibrary) {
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
    private static func makeLumaTexture(device: MTLDevice, width: Int, height: Int, y: [UInt8]) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        try #require(y.count == width * height)
        y.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: width)
            }
        }
        return texture
    }

    @MainActor
    private static func makeNeutralChromaTexture(device: MTLDevice, lumaWidth: Int, lumaHeight: Int) throws -> MTLTexture {
        let width = max(lumaWidth / 2, 1)
        let height = max(lumaHeight / 2, 1)
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rg8Unorm, width: width, height: height, mipmapped: false)
        descriptor.usage = [.shaderRead]
        descriptor.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: descriptor))
        let bytes = [UInt8](repeating: 128, count: width * height * 2)
        bytes.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                texture.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base, bytesPerRow: width * 2)
            }
        }
        return texture
    }

    @MainActor
    private static func makeFloatTexture(
        device: MTLDevice,
        width: Int,
        height: Int,
        format: MTLPixelFormat,
        usage: MTLTextureUsage
    ) throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
        descriptor.usage = usage
        descriptor.storageMode = .shared
        return try #require(device.makeTexture(descriptor: descriptor))
    }

    /// Renders through the REAL fragment pipeline (`liveViewfinderVertex` + `liveViewfinderFragment`)
    /// into an offscreen `rgba16Float` texture. Unlike the compute test kernel (which supplies its
    /// own full-viewport UV), this exercises the fullscreen-triangle vertex UV mapping — the path
    /// that was off-centre on device.
    @MainActor
    private static func runFragmentPipeline(
        device: MTLDevice,
        queue: MTLCommandQueue,
        library: MTLLibrary,
        yTexture: MTLTexture,
        cbcrTexture: MTLTexture,
        outputWidth: Int,
        outputHeight: Int,
        configuration: LivePreviewConfiguration
    ) throws -> [Float] {
        let vertex = try #require(library.makeFunction(name: "liveViewfinderVertex"))
        let fragment = try #require(library.makeFunction(name: "liveViewfinderFragment"))
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = .rgba16Float
        let pso = try device.makeRenderPipelineState(descriptor: descriptor)
        let output = try makeFloatTexture(
            device: device,
            width: outputWidth,
            height: outputHeight,
            format: .rgba16Float,
            usage: [.shaderRead, .renderTarget]
        )
        let glow = try makeFloatTexture(
            device: device,
            width: 4,
            height: 4,
            format: .rgba16Float,
            usage: [.shaderRead, .shaderWrite]
        )
        let zeroGlow = [UInt16](repeating: 0, count: 4 * 4 * 4)
        zeroGlow.withUnsafeBytes { raw in
            if let base = raw.baseAddress {
                glow.replace(region: MTLRegionMake2D(0, 0, 4, 4), mipmapLevel: 0, withBytes: base, bytesPerRow: 4 * 8)
            }
        }
        let lut = try #require(LiveFilmLUTTextureFactory.makeTexture(device: device, data: LiveFilmLUTBaker.identityData()))
        let depthFallback = try makeFloatTexture(
            device: device,
            width: 1,
            height: 1,
            format: .rgba16Float,
            usage: [.shaderRead]
        )
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = output
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        var uniforms = LivePreviewUniforms.make(
            configuration: configuration,
            drawableWidth: outputWidth,
            drawableHeight: outputHeight,
            sourceWidth: yTexture.width,
            sourceHeight: yTexture.height,
            fullRange: true
        )
        let commandBuffer = try #require(queue.makeCommandBuffer())
        let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
        encoder.setRenderPipelineState(pso)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<LivePreviewUniforms>.stride, index: 0)
        encoder.setFragmentTexture(yTexture, index: 0)
        encoder.setFragmentTexture(cbcrTexture, index: 1)
        encoder.setFragmentTexture(glow, index: 2)
        encoder.setFragmentTexture(lut, index: 3)
        encoder.setFragmentTexture(depthFallback, index: 4)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return try #require(FilmPipelineEngine.readRGBAHalfFloat(from: output))
    }

    private static func isMatteBar(_ rgba: [Float], x: Int, y: Int, width: Int) -> Bool {
        let index = (y * width + x) * 4
        return abs(rgba[index] - 0.035) < 0.004
            && abs(rgba[index + 1] - 0.035) < 0.004
            && abs(rgba[index + 2] - 0.043) < 0.004
    }

    private static func luma(_ rgba: [Float], x: Int, y: Int, width: Int) -> Float {
        let index = (y * width + x) * 4
        return 0.2126 * rgba[index] + 0.7152 * rgba[index + 1] + 0.0722 * rgba[index + 2]
    }

    @MainActor
    private static func probe_fragmentPipelineLandscapePillarboxCentered() async throws {
        let (device, queue, library) = try Self.metalAssets()
        let sensorWidth = 96
        let sensorHeight = 72
        let yTexture = try makeLumaTexture(
            device: device,
            width: sensorWidth,
            height: sensorHeight,
            y: [UInt8](repeating: 128, count: sensorWidth * sensorHeight)
        )
        let chroma = try makeNeutralChromaTexture(device: device, lumaWidth: sensorWidth, lumaHeight: sensorHeight)

        // Landscape 3:2 working frame in a 19.5:9 viewport (195×90 → 2.1667): the frame occupies
        // 1.5 / (19.5/9) = 0.6923 of the width with 15.38% bars on EACH side.
        let viewportWidth = 195
        let viewportHeight = 90
        let config = Self.centeredLiveConfig(rotationSteps: 0, workingAspectRatio: 1.5)
        let rgba = try Self.runFragmentPipeline(
            device: device,
            queue: queue,
            library: library,
            yTexture: yTexture,
            cbcrTexture: chroma,
            outputWidth: viewportWidth,
            outputHeight: viewportHeight,
            configuration: config
        )

        let row = viewportHeight / 2
        var leftBarPx = 0
        var rightBarPx = 0
        var firstFrameX = -1
        var lastFrameX = -1
        for x in 0..<viewportWidth {
            let matte = Self.isMatteBar(rgba, x: x, y: row, width: viewportWidth)
            if !matte {
                if firstFrameX < 0 { firstFrameX = x }
                lastFrameX = x
            }
        }
        for x in 0..<viewportWidth where Self.isMatteBar(rgba, x: x, y: row, width: viewportWidth) {
            if x < firstFrameX { leftBarPx += 1 }
            if x > lastFrameX { rightBarPx += 1 }
        }
        #expect(firstFrameX >= 0 && lastFrameX > firstFrameX, "the working frame must render inside the viewport")
        let expectedBarPx = Double(viewportWidth) * (1.0 - 1.5 / (19.5 / 9.0)) / 2.0 // 30.0 px
        // Zero right-shift: left and right pillarbox widths match to sub-pixel precision, and the
        // frame stays dead-center in the viewport (never pushed flush to the right).
        #expect(abs(Double(leftBarPx) - Double(rightBarPx)) <= 1.0, "left bar \(leftBarPx)px vs right bar \(rightBarPx)px")
        #expect(abs(Double(leftBarPx) - expectedBarPx) <= 1.0, "left bar \(leftBarPx)px vs expected \(expectedBarPx)px")
        #expect(abs(Double(rightBarPx) - expectedBarPx) <= 1.0, "right bar \(rightBarPx)px vs expected \(expectedBarPx)px")
        let frameWidthFraction = Double(lastFrameX - firstFrameX + 1) / Double(viewportWidth)
        #expect(abs(frameWidthFraction - 1.5 / (19.5 / 9.0)) < 0.02, "frame width fraction \(frameWidthFraction)")
        // The frame content is uniform mid-gray, never Matte Obsidian.
        let centerX = viewportWidth / 2
        #expect(!Self.isMatteBar(rgba, x: centerX, y: row, width: viewportWidth))
        #expect(Self.luma(rgba, x: centerX, y: row, width: viewportWidth) > 0.2)
    }

    @MainActor
    private static func probe_liveViewAndDarkroomCropParityAtHC80() async throws {
        // Synthetic quadrant sensor (landscape 128×96, 4:3) with 4 distinct luminance quadrants
        // (TL < TR < BL < BR) and a bright center marker. Values are monotonic so both the legacy
        // live look and the Film V2 render preserve the rank ordering.
        let sensorWidth = 128
        let sensorHeight = 96
        var y = [UInt8](repeating: 0, count: sensorWidth * sensorHeight)
        for row in 0..<sensorHeight {
            for col in 0..<sensorWidth {
                let top = row < sensorHeight / 2
                let left = col < sensorWidth / 2
                let value: UInt8
                if top && left { value = 40 }           // sensor TL
                else if top && !left { value = 90 }     // sensor TR
                else if !top && left { value = 150 }    // sensor BL
                else { value = 215 }                    // sensor BR
                y[row * sensorWidth + col] = value
            }
        }
        // Bright center marker: 12×12 block around the exact sensor center (x 58..<70, y 42..<54).
        for row in 42..<54 {
            for col in 58..<70 {
                y[row * sensorWidth + col] = 250
            }
        }
        let (device, queue, library) = try Self.metalAssets()
        let yTexture = try makeLumaTexture(device: device, width: sensorWidth, height: sensorHeight, y: y)
        let chroma = try makeNeutralChromaTexture(device: device, lumaWidth: sensorWidth, lumaHeight: sensorHeight)

        // Live View: HC 80 (51mm target on the 24mm Main → cropZoomFactor 2.125), Portrait, 4:3.
        let liveWidth = 90
        let liveHeight = 120
        let liveConfig = Self.centeredLiveConfig(
            rotationSteps: 1,
            workingAspectRatio: 4.0 / 3.0,
            targetFocalLengthMm: 51,
            physicalBaseFocalMm: 24
        )
        #expect(abs(liveConfig.cropZoomFactor - 2.125) < 1e-12)
        let liveRGBA = try Self.runFragmentPipeline(
            device: device,
            queue: queue,
            library: library,
            yTexture: yTexture,
            cbcrTexture: chroma,
            outputWidth: liveWidth,
            outputHeight: liveHeight,
            configuration: liveConfig
        )
        // Sample points in display-normalized coordinates well inside each quadrant and the marker.
        let samplePositions: [(name: String, u: Double, v: Double)] = [
            ("center", 0.5, 0.5),
            ("TL", 0.22, 0.22),
            ("TR", 0.78, 0.22),
            ("BL", 0.22, 0.78),
            ("BR", 0.78, 0.78)
        ]
        var liveLuma: [String: Float] = [:]
        for sample in samplePositions {
            let px = min(max(Int(sample.u * Double(liveWidth)), 0), liveWidth - 1)
            let py = min(max(Int(sample.v * Double(liveHeight)), 0), liveHeight - 1)
            liveLuma[sample.name] = Self.luma(liveRGBA, x: px, y: py, width: liveWidth)
        }
        let liveCenter = try #require(liveLuma["center"])
        for name in ["TL", "TR", "BL", "BR"] {
            let value = try #require(liveLuma[name])
            #expect(liveCenter > value + 0.03, "Live View center must be the bright sensor-center marker (\(name)=\(value), center=\(liveCenter))")
        }

        // Darkroom / export: identical synthetic frame through MasterRenderCoordinator with the
        // exact HC 80 capture framing (zoom 2.125, 4:3, Portrait).
        let coordinator = try #require(MasterRenderCoordinator.shared)
        let lens = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_80_f28" }))
        let stock = try #require(FilmStockLoader.loadCatalog(from: .main).first(where: { $0.id == "kodak_portra_400" }))
        var rgb = [Float](repeating: 0, count: sensorWidth * sensorHeight * 3)
        for row in 0..<sensorHeight {
            for col in 0..<sensorWidth {
                let top = row < sensorHeight / 2
                let left = col < sensorWidth / 2
                let linear: Float
                if top && left { linear = 0.05 }
                else if top && !left { linear = 0.18 }
                else if !top && left { linear = 0.36 }
                else { linear = 0.62 }
                let inMarker = col >= 58 && col < 70 && row >= 42 && row < 54
                let value: Float = inMarker ? 10.0 : linear
                let offset = (row * sensorWidth + col) * 3
                rgb[offset] = value
                rgb[offset + 1] = value
                rgb[offset + 2] = value
            }
        }
        let zoom = AspectCropper.cropZoomFactor(targetFocalLengthMm: 51, physicalBaseFocalMm: 24)
        let request = RenderRequest(
            mode: .filmOnly,
            stock: stock,
            lens: lens,
            overrides: LabTimingOverrides(negativeExposureEV: 0, grainScale: 0, grainEnabled: false, grainSeed: 7),
            qualityTier: .fullCinemaExport,
            applyGlare: false,
            applyDistortion: false,
            cropZoomFactor: zoom,
            aspectRatioOption: .ratio4x3,
            lensNativeGuide: lens.aspectRatioGuide,
            captureOrientation: .portrait,
            focusPointNormalized: nil,
            fullFrameFocalLength35mm: 24
        )
        let result = try await coordinator.renderLinear(
            linearRGB: rgb,
            width: sensorWidth,
            height: sensorHeight,
            depthMap: nil,
            metadata: nil,
            request: request
        )
        let rendered = try Self.decodeSRGBRGB(image: result.cgImage)
        #expect(abs(Double(rendered.width) / Double(rendered.height) - 0.75) < 0.05, "portrait 4:3 output \(rendered.width)×\(rendered.height)")
        var darkroomLuma: [String: Float] = [:]
        for sample in samplePositions {
            let px = min(max(Int(sample.u * Double(rendered.width)), 0), rendered.width - 1)
            let py = min(max(Int(sample.v * Double(rendered.height)), 0), rendered.height - 1)
            let index = (py * rendered.width + px) * 3
            darkroomLuma[sample.name] = 0.2126 * rendered.rgb[index] + 0.7152 * rendered.rgb[index + 1] + 0.0722 * rendered.rgb[index + 2]
        }
        let darkroomCenter = try #require(darkroomLuma["center"])
        let corners = ["TL", "TR", "BL", "BR"]
        for name in corners {
            let value = try #require(darkroomLuma[name])
            #expect(darkroomCenter > value + 0.03, "Darkroom center must be the bright center marker (\(name)=\(value), center=\(darkroomCenter))")
        }
        // 1:1 framing parity: the 2.125× centered crop shows the same sensor quadrants at the same
        // display positions in Live View and in Darkroom/Export — identical rank ordering around
        // the center marker (Portrait 90°: TL←sensor BL, TR←TL, BL←BR, BR←TR).
        let liveRank = corners.sorted { (liveLuma[$0] ?? 0) < (liveLuma[$1] ?? 0) }
        let darkroomRank = corners.sorted { (darkroomLuma[$0] ?? 0) < (darkroomLuma[$1] ?? 0) }
        #expect(liveRank == darkroomRank, "Live View quadrant order \(liveRank) vs Darkroom \(darkroomRank)")
        #expect(liveRank == ["TR", "BR", "TL", "BL"], "expected TR < BR < TL < BL, got \(liveRank)")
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
}
