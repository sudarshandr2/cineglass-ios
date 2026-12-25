import CoreGraphics
import Foundation
import ImageIO
import Testing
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
}
