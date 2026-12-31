import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import Metal
import Testing
import UniformTypeIdentifiers
@testable import CineGlass

/// Stage 13A Native Pro Optics verification suite:
/// 1. `ProOpticsSettings` defaults / headroom sanitization / persistence + `RenderRequest` neutral
///    defaults, clamping and full-export-only HDR gating.
/// 2. Backward-compatible neutral decoding of legacy `CineGlassAdjustmentPayload` and
///    `DarkroomSessionRecord` JSON, plus selective `CopiedLook` category semantics (Lens copies
///    Tilt-Shift; Tone copies Mist + Hair Matte).
/// 3. Real-Metal ISO 21496-1 HDR gain map: quarter-res gain math, CPU parity, SDR base exactness,
///    HDR-marked HEIF/JPEG auxiliary data and edit transcode preservation.
/// 4. Real-Metal Vision hair matte depth fusion (foreground cleaned, background untouched, invalid
///    empty/full/NaN masks bypass).
/// 5. Real-Metal volumetric mist physics (Beer-Lambert parity, bypass, warmth, transmittance floor).
/// 6. Real-Metal Scheimpflug tilt-shift CoC (`tiltStrength == 0` bit-identical baseline; 0° vs 90°
///    rotates the sharp plane).
@Suite("Stage 13A Native Pro Optics")
struct Stage13ANativeProOpticsTests {
    // MARK: - Fixtures

    private static func firstLens() throws -> LensProfile {
        guard let lens = LensProfileLoader.loadAll(from: .main).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        return lens
    }

    private static func firstStock() throws -> FilmStockProfile {
        guard let stock = FilmStockLoader.loadAll(from: .main).first else {
            throw CocoaError(.fileNoSuchFile)
        }
        return stock
    }

    private static func framing() -> FramingGeometry {
        FramingGeometry(
            sensorSize: .init(width: 4032, height: 3024),
            deviceOrientation: .portrait,
            lensCropZoom: 51.0 / 24.0,
            aspectRatio: 3.0 / 2.0
        )
    }

    private func makeMetadata() -> CaptureMetadata {
        CaptureMetadata(
            lensID: "hc_80_f28",
            lensEngraving: "Hasselblad HC 80mm F2.8",
            exifFocalLength35mm: 51,
            hardwareZoomFactor: 1.0,
            aperture: 2.8,
            shutterSeconds: 1.0 / 125.0,
            iso: 100,
            ev100: 9.2,
            focusMode: .auto,
            focusDistanceMeters: nil,
            whiteBalanceKelvin: nil,
            whiteBalanceTint: nil,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000)
        )
    }

    private static func decodedRGBA(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return nil
        }
        let width = image.width
        let height = image.height
        guard width > 0, height > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: width * height * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ok: Bool = buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: colorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? Data(buffer) : nil
    }

    // MARK: - 1. Settings + RenderRequest

    @Test("ProOpticsSettings defaults, headroom sanitization and persistence round-trip")
    func proOpticsSettingsDefaultsAndPersistence() throws {
        let suiteName = "cineglass.stage13a.prooptics.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let loaded = ProOpticsSettings.load(from: defaults)
        #expect(loaded == ProOpticsSettings())
        #expect(loaded.hdrGainMapEnabled == false)
        #expect(loaded.hdrHeadroomStops == 2.5)
        #expect(loaded.hairMatteDefaultEnabled == true)
        #expect(ProOpticsSettings.headroomChoices == [2.0, 2.5, 3.0])
        #expect(ProOpticsSettings.sanitizedHeadroom(1.9) == 2.0)
        #expect(ProOpticsSettings.sanitizedHeadroom(2.7) == 2.5)
        #expect(ProOpticsSettings.sanitizedHeadroom(2.8) == 3.0)
        #expect(ProOpticsSettings.sanitizedHeadroom(.nan) == 2.5)
        #expect(ProOpticsSettings.sanitizedHeadroom(.infinity) == 2.5)

        let custom = ProOpticsSettings(
            hdrGainMapEnabled: true,
            hdrHeadroomStops: 3.0,
            hairMatteDefaultEnabled: false
        )
        ProOpticsSettings.save(custom, to: defaults)
        let roundTrip = ProOpticsSettings.load(from: defaults)
        #expect(roundTrip == custom)
        #expect(abs(roundTrip.maxLinearGain - 8.0) < 1e-5)
    }

    @Test("RenderRequest Stage 13A fields default neutral, clamp and gate HDR to full exports")
    func renderRequestStage13ADefaults() throws {
        let lens = try Self.firstLens()
        let stock = try Self.firstStock()
        let base = RenderRequest(
            mode: .cinemaFull,
            stock: stock,
            lens: lens,
            aperture: 2.8,
            overrides: LabTimingOverrides()
        )
        #expect(base.hairMatteEnabled == false)
        #expect(base.mistDensity == 0.0)
        #expect(base.mistStartMeters == 2.0)
        #expect(base.mistWarmth == 0.0)
        #expect(base.tiltStrength == 0.0)
        #expect(base.tiltAxisDegrees == 0.0)
        #expect(base.hdrGainMapEnabled == false)
        #expect(base.hdrHeadroomStops == 2.5)
        #expect(!base.hasMist && !base.hasTiltShift && !base.wantsHDRGainMap)

        let clamped = RenderRequest(
            mode: .cinemaFull,
            stock: stock,
            lens: lens,
            aperture: 2.8,
            overrides: LabTimingOverrides(),
            qualityTier: .fullCinemaExport,
            hairMatteEnabled: true,
            mistDensity: 4.0,
            mistStartMeters: -3.0,
            mistWarmth: 9.0,
            tiltStrength: 5.0,
            tiltAxisDegrees: 400.0,
            hdrGainMapEnabled: true,
            hdrHeadroomStops: 2.8
        )
        #expect(clamped.hairMatteEnabled)
        #expect(clamped.mistDensity == 1.0)
        #expect(clamped.mistStartMeters == 0.5)
        #expect(clamped.mistWarmth == 1.0)
        #expect(clamped.tiltStrength == 1.0)
        #expect(clamped.tiltAxisDegrees == 90.0)
        #expect(clamped.hdrHeadroomStops == 3.0)
        #expect(clamped.hasMist && clamped.hasTiltShift && clamped.wantsHDRGainMap)

        let nonFinite = RenderRequest(
            mode: .cinemaFull,
            stock: stock,
            lens: lens,
            aperture: 2.8,
            overrides: LabTimingOverrides(),
            mistDensity: .nan,
            mistStartMeters: .infinity,
            mistWarmth: -Float.infinity,
            tiltStrength: .nan,
            tiltAxisDegrees: .nan,
            hdrHeadroomStops: .nan
        )
        #expect(nonFinite.mistDensity == 0.0)
        #expect(nonFinite.mistStartMeters == 2.0)
        #expect(nonFinite.mistWarmth == 0.0)
        #expect(nonFinite.tiltStrength == 0.0)
        #expect(nonFinite.tiltAxisDegrees == 0.0)
        #expect(nonFinite.hdrHeadroomStops == 2.5)
        #expect(!nonFinite.hasMist && !nonFinite.hasTiltShift)

        let preview = RenderRequest(
            mode: .cinemaFull,
            stock: stock,
            lens: lens,
            aperture: 2.8,
            overrides: LabTimingOverrides(),
            qualityTier: .interactivePreview,
            hdrGainMapEnabled: true
        )
        #expect(!preview.wantsHDRGainMap, "previews must never pay the HDR gain map cost")
    }

    // MARK: - 2. Backward compatibility + clipboard categories

    @Test("Legacy adjustment payload and session record decode to neutral Stage 13A defaults")
    func legacyPlumbingDecodesNeutral() throws {
        let stage13AKeys = [
            "hairMatteEnabled", "mistDensity", "mistStartMeters", "mistWarmth",
            "tiltStrength", "tiltAxisDegrees", "hdrGainMapEnabled"
        ]
        let framing = Self.framing()
        let payload = CineGlassAdjustmentPayload(
            sessionID: "legacy-session",
            captureMode: .nativeFilm,
            lensID: "hc_80_f28",
            aperture: 2.8,
            filmStockID: "vision3_500t_2383",
            framing: framing
        )
        let payloadData = try CineGlassAdjustmentCodec.encode(payload)
        var payloadJSON = try #require(JSONSerialization.jsonObject(with: payloadData) as? [String: Any])
        for key in stage13AKeys {
            payloadJSON.removeValue(forKey: key)
        }
        let legacyPayloadData = try JSONSerialization.data(withJSONObject: payloadJSON)
        let legacyDecoded = try JSONDecoder().decode(CineGlassAdjustmentPayload.self, from: legacyPayloadData)
        #expect(legacyDecoded.hairMatteEnabled == false)
        #expect(legacyDecoded.mistDensity == 0.0)
        #expect(legacyDecoded.mistStartMeters == 2.0)
        #expect(legacyDecoded.mistWarmth == 0.0)
        #expect(legacyDecoded.tiltStrength == 0.0)
        #expect(legacyDecoded.tiltAxisDegrees == 0.0)
        #expect(legacyDecoded.hdrGainMapEnabled == false)

        let fullPayload = CineGlassAdjustmentPayload(
            sessionID: "stage13a-session",
            captureMode: .nativeFilm,
            lensID: "hc_80_f28",
            aperture: 2.8,
            filmStockID: "vision3_500t_2383",
            framing: framing,
            hairMatteEnabled: true,
            mistDensity: 0.4,
            mistStartMeters: 4.5,
            mistWarmth: -0.5,
            tiltStrength: 0.3,
            tiltAxisDegrees: 45,
            hdrGainMapEnabled: true
        )
        let fullDecoded = try JSONDecoder().decode(
            CineGlassAdjustmentPayload.self,
            from: CineGlassAdjustmentCodec.encode(fullPayload)
        )
        #expect(fullDecoded == fullPayload)

        let record = DarkroomSessionRecord(
            lensId: "hc_80_f28",
            aperture: 2.8,
            filmStockId: "vision3_500t_2383",
            captureMode: .appleProRAW,
            captureMetadata: makeMetadata(),
            sourceFormat: .dng,
            pixelWidth: 4032,
            pixelHeight: 3024
        )
        let recordData = try JSONEncoder().encode(record)
        var recordJSON = try #require(JSONSerialization.jsonObject(with: recordData) as? [String: Any])
        for key in stage13AKeys {
            recordJSON.removeValue(forKey: key)
        }
        let legacyRecordData = try JSONSerialization.data(withJSONObject: recordJSON)
        let legacyRecord = try JSONDecoder().decode(DarkroomSessionRecord.self, from: legacyRecordData)
        #expect(legacyRecord.hairMatteEnabled == false)
        #expect(legacyRecord.mistDensity == 0.0)
        #expect(legacyRecord.mistStartMeters == 2.0)
        #expect(legacyRecord.mistWarmth == 0.0)
        #expect(legacyRecord.tiltStrength == 0.0)
        #expect(legacyRecord.tiltAxisDegrees == 0.0)
        #expect(legacyRecord.hdrGainMapEnabled == false)
    }

    @Test("Copied look applies Tilt-Shift with Lens category and Mist + Hair Matte with Tone")
    func copiedLookCategorySemantics() throws {
        let lens = try Self.firstLens()
        let stock = try Self.firstStock()
        let look = CopiedLook(
            filmStockId: stock.id,
            filmSettings: CopiedLookFilmSettings(FilmLabSettings()),
            lensProfileId: lens.id,
            aperture: 4.0,
            aspect: .ratio3x2,
            toneSettings: CopiedLookToneSettings(FilmLabSettings()),
            tiltStrength: 0.6,
            tiltAxisDegrees: 30,
            mistDensity: 0.4,
            mistStartMeters: 5.0,
            mistWarmth: 0.25,
            hairMatteEnabled: true
        )
        let initial = CopiedLookState(
            filmStockId: CameraNoneSelection.id,
            lensProfileId: CameraNoneSelection.id,
            aperture: 2.8,
            aspect: .native,
            lab: FilmLabSettings()
        )

        let lensOnly = look.applying(
            to: initial,
            categories: [.lens],
            lensCatalog: [lens],
            filmCatalog: [stock]
        )
        #expect(abs(lensOnly.tiltStrength - 0.6) < 1e-6)
        #expect(abs(lensOnly.tiltAxisDegrees - 30) < 1e-6)
        #expect(lensOnly.mistDensity == 0.0, "Lens category must not copy mist")
        #expect(!lensOnly.hairMatteEnabled, "Lens category must not copy hair matte")

        let toneOnly = look.applying(
            to: initial,
            categories: [.tone],
            lensCatalog: [lens],
            filmCatalog: [stock]
        )
        #expect(abs(toneOnly.mistDensity - 0.4) < 1e-6)
        #expect(abs(toneOnly.mistStartMeters - 5.0) < 1e-6)
        #expect(abs(toneOnly.mistWarmth - 0.25) < 1e-6)
        #expect(toneOnly.hairMatteEnabled)
        #expect(toneOnly.tiltStrength == 0.0, "Tone category must not copy tilt")

        let filmOnly = look.applying(
            to: initial,
            categories: [.film],
            lensCatalog: [lens],
            filmCatalog: [stock]
        )
        #expect(filmOnly.tiltStrength == 0.0)
        #expect(filmOnly.mistDensity == 0.0)
        #expect(!filmOnly.hairMatteEnabled)
    }

    @Test("Stage 13A Metal uniform structs keep 16-byte-aligned ABI strides")
    func stage13AUniformABI() {
        #expect(MemoryLayout<VolumetricMistUniforms>.stride == 48)
        #expect(MemoryLayout<HairMatteFusionUniforms>.stride == 32)
        #expect(MemoryLayout<HDRGainMapUniforms>.stride == 32)
        let mist = VolumetricMistUniforms.make(
            workingWidth: 1920,
            workingHeight: 1080,
            depthWidth: 768,
            depthHeight: 512,
            density: 0.5,
            startMeters: 2.0,
            warmth: 0.25
        )
        #expect(mist.image == SIMD4<UInt32>(1920, 1080, 768, 512))
        #expect(mist.params == SIMD4<Float>(0.5, 2.0, 0.25, 0))
    }

    // MARK: - 3. Real-Metal HDR gain map + HDR-marked encode

    @Test("Real-Metal HDR gain map boosts only speculars, matches CPU mirror and encodes HDR-marked HEIF/JPEG with identical SDR base")
    func hdrGainMapMetalAndEncoding() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw CocoaError(.featureUnsupported)
        }
        let width = 64
        let height = 64
        var hdr = [Float](repeating: 0, count: width * height * 3)
        var sdr = [Float](repeating: 0, count: width * height * 3)
        for y in 0..<height {
            for x in 0..<width {
                let index = (y * width + x) * 3
                if x < width / 2 {
                    // Specular highlight: pre-display scene-linear luma 4.0 vs SDR white 1.0.
                    hdr[index] = 4.0
                    hdr[index + 1] = 4.0
                    hdr[index + 2] = 4.0
                    sdr[index] = 1.0
                    sdr[index + 1] = 1.0
                    sdr[index + 2] = 1.0
                } else {
                    // Diffuse midtone: below SDR white, must encode exact 0 gain.
                    hdr[index] = 0.18
                    hdr[index + 1] = 0.18
                    hdr[index + 2] = 0.18
                    sdr[index] = 0.18
                    sdr[index + 1] = 0.18
                    sdr[index + 2] = 0.18
                }
            }
        }
        let exporter = try HDRGainMapExporter()
        let bitmap = try #require(
            try await exporter.makeGainMap(
                hdrLinearRGB: hdr,
                sdrDisplayRGB: sdr,
                width: width,
                height: height,
                headroomStops: 2.5
            )
        )
        #expect(bitmap.width == 16 && bitmap.height == 16)
        #expect(bitmap.bytesPerRow % 4 == 0)
        #expect(bitmap.pixels.count == bitmap.bytesPerRow * bitmap.height)
        #expect(bitmap.headroomStops == 2.5)
        #expect(abs(bitmap.maxLinearGain - Float(pow(2.0, 2.5))) < 1e-4)
        // log2(4) / 2.5 = 0.8 -> 204/255; diffuse region is exact 0.
        let specularByte = Int(bitmap.byte(x: 4, y: 8))
        let diffuseByte = Int(bitmap.byte(x: 12, y: 8))
        #expect(diffuseByte == 0, "diffuse/shadows must encode exact 0 gain")
        #expect(abs(specularByte - 204) <= 2, "specular encoded byte \(specularByte)")
        #expect(bitmap.hasSpecularGain)

        // CPU mirror parity within 1 LSB across the whole map.
        let cpu = try #require(
            HDRGainMapExporter.makeGainMapCPU(
                hdrLinearRGB: hdr,
                sdrDisplayRGB: sdr,
                width: width,
                height: height,
                headroomStops: 2.5
            )
        )
        #expect(cpu.width == bitmap.width && cpu.height == bitmap.height)
        for y in 0..<bitmap.height {
            for x in 0..<bitmap.width {
                let delta = abs(Int(bitmap.byte(x: x, y: y)) - Int(cpu.byte(x: x, y: y)))
                #expect(delta <= 1, "Metal/CPU gain mismatch at (\(x),\(y)): \(delta)")
            }
        }

        // More headroom stops -> lower normalized encoding for the same physical gain.
        let bitmap3 = try #require(
            try await exporter.makeGainMap(
                hdrLinearRGB: hdr,
                sdrDisplayRGB: sdr,
                width: width,
                height: height,
                headroomStops: 3.0
            )
        )
        let specular3 = Int(bitmap3.byte(x: 4, y: 8))
        #expect(abs(specular3 - 170) <= 2, "log2(4)/3.0 -> 170, got \(specular3)")
        #expect(specular3 < specularByte)

        // Scene with no specular content above SDR white produces no gain map at all.
        let diffuseHDR = [Float](repeating: 0.2, count: width * height * 3)
        let noSpecular = try await exporter.makeGainMap(
            hdrLinearRGB: diffuseHDR,
            sdrDisplayRGB: diffuseHDR,
            width: width,
            height: height,
            headroomStops: 2.5
        )
        #expect(noSpecular == nil)

        // Encoding: HDR-marked HEIF/JPEG; SDR base decoded pixels stay bit-identical.
        let displayRGB = [Float](repeating: 0.5, count: width * height * 3)
        let image = try PhotoKitSaver.makeSRGBImage(fromRGB: displayRGB, width: width, height: height)
        let metadata = makeMetadata()
        let tag = FilmExifTag(
            lensId: "hc_80_f28",
            filmStockId: "vision3_500t_2383",
            printStock: "2383",
            printerLightsRGB: [25, 25, 25],
            pipeline: "Optical23+FilmV2"
        )
        let jpegWith = try PhotoKitSaver.encodeJPEGWithMetadata(
            image,
            metadata: metadata,
            filmTag: tag,
            quality: 0.95,
            gainMap: bitmap
        )
        let jpegBase = try PhotoKitSaver.encodeJPEGWithMetadata(
            image,
            metadata: metadata,
            filmTag: tag,
            quality: 0.95
        )
        #expect(HDRGainMapExporter.containsGainMapAuxiliaryData(jpegWith))
        #expect(!HDRGainMapExporter.containsGainMapAuxiliaryData(jpegBase))
        let decodedWith = try #require(Self.decodedRGBA(jpegWith))
        let decodedBase = try #require(Self.decodedRGBA(jpegBase))
        #expect(decodedWith == decodedBase, "HDR gain map must leave SDR base pixels exact")

        let edited = try PhotoKitSaver.makeEditJPEGData(from: jpegWith)
        #expect(HDRGainMapExporter.containsGainMapAuxiliaryData(edited), "edit transcode must preserve the gain map")

        let heifWith = try PhotoKitSaver.encodeImageWithMetadata(
            image,
            metadata: metadata,
            filmTag: tag,
            gainMap: bitmap
        )
        #expect(HDRGainMapExporter.containsGainMapAuxiliaryData(heifWith), "HEIF encode must carry ISO gain map")
        // HEIC → JPEG edit transcode exercises the non-verbatim re-encode branch + aux re-attach.
        let heicEdited = try PhotoKitSaver.makeEditJPEGData(from: heifWith)
        #expect(HDRGainMapExporter.containsGainMapAuxiliaryData(heicEdited), "HEIC→JPEG edit transcode must preserve the gain map")

        guard let source = CGImageSourceCreateWithData(jpegWith as CFData, nil),
              let aux = CGImageSourceCopyAuxiliaryDataInfoAtIndex(
                  source,
                  0,
                  kCGImageAuxiliaryDataTypeISOGainMap
              ) as? [CFString: Any] else {
            Issue.record("missing ISO gain map auxiliary data info on encoded JPEG")
            return
        }
        #expect(HDRGainMapExporter.encodedDataContainsGainMapMetadata(jpegWith), "encoded JPEG must carry ISO 21496-1 hdrgm XMP")
        #expect(HDRGainMapExporter.encodedDataContainsGainMapMetadata(heifWith), "encoded HEIF must carry ISO 21496-1 hdrgm XMP")
        if let description = aux[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any] {
            #expect((description[kCGImagePropertyWidth] as? NSNumber)?.intValue == 16)
            #expect((description[kCGImagePropertyHeight] as? NSNumber)?.intValue == 16)
            #expect((description[kCGImagePropertyPixelFormat] as? NSNumber)?.uint32Value == kCVPixelFormatType_OneComponent8)
        } else {
            Issue.record("missing gain map data description")
        }
    }

    @Test("DIAG2 HDR gain map aux encode variants")
    func hdrGainMapAuxDiagnostics2() throws {
        func log(_ line: String) {
            print("DIAG2 \(line)")
            try? FileHandle.standardError.write(contentsOf: Data(("DIAG2 \(line)\n").utf8))
        }
        let width = 64
        let height = 64
        let displayRGB = [Float](repeating: 0.5, count: width * height * 3)
        let image = try PhotoKitSaver.makeSRGBImage(fromRGB: displayRGB, width: width, height: height)
        let rgb24Bytes = [UInt8](repeating: 128, count: width * height * 3)
        let rgb24Data = Data(rgb24Bytes)
        let rgb24Image: CGImage? = {
            guard let provider = CGDataProvider(data: rgb24Data as CFData) else { return nil }
            return CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 24,
                bytesPerRow: width * 3,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        }()
        log("rgb24ImageNil=\(rgb24Image == nil)")

        func makeBitmap(_ size: Int) -> HDRGainMapBitmap {
            var pixels = Data(count: size * size)
            for i in 0..<pixels.count { pixels[i] = UInt8((i * 7) % 256) }
            return HDRGainMapBitmap(
                width: size,
                height: size,
                bytesPerRow: size,
                pixels: pixels,
                headroomStops: 2.5,
                maxLinearGain: Float(pow(2.0, 2.5))
            )
        }
        let b16 = makeBitmap(16)
        let b32 = makeBitmap(32)
        let b64 = makeBitmap(64)
        let currentMeta = HDRGainMapExporter.makeGainMapMetadata(headroomStops: 2.5, maxLinearGain: Float(pow(2.0, 2.5)))
        let hdrgmXML = """
        <x:xmpmeta xmlns:x="adobe:ns:meta/">
         <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
          <rdf:Description rdf:about=""
           xmlns:hdrgm="http://ns.adobe.com/hdr-gain-map/1.0/"
           hdrgm:Version="1.0"
           hdrgm:GainMapMin="0"
           hdrgm:GainMapMax="2.5"
           hdrgm:Gamma="1"
           hdrgm:OffsetSDR="0"
           hdrgm:OffsetHDR="0"
           hdrgm:HDRCapacityMin="0"
           hdrgm:HDRCapacityMax="2.5"
           hdrgm:BaseRenditionIsHDR="False"/>
         </rdf:RDF>
        </x:xmpmeta>
        """
        let metaHDRGMOnly = CGImageMetadataCreateFromXMPData(Data(hdrgmXML.utf8) as CFData)
        let progHDRGM = CGImageMetadataCreateMutable()
        _ = CGImageMetadataRegisterNamespaceForPrefix(progHDRGM, "http://ns.adobe.com/hdr-gain-map/1.0/" as CFString, "hdrgm" as CFString, nil)
        _ = CGImageMetadataSetValueWithPath(progHDRGM, nil, "hdrgm:Version" as CFString, "1.0" as CFString as CFTypeRef)
        _ = CGImageMetadataSetValueWithPath(progHDRGM, nil, "hdrgm:GainMapMin" as CFString, NSNumber(value: 0.0) as CFTypeRef)
        _ = CGImageMetadataSetValueWithPath(progHDRGM, nil, "hdrgm:GainMapMax" as CFString, NSNumber(value: 2.5) as CFTypeRef)
        _ = CGImageMetadataSetValueWithPath(progHDRGM, nil, "hdrgm:Gamma" as CFString, NSNumber(value: 1.0) as CFTypeRef)
        _ = CGImageMetadataSetValueWithPath(progHDRGM, nil, "hdrgm:OffsetSDR" as CFString, NSNumber(value: 0.0) as CFTypeRef)
        _ = CGImageMetadataSetValueWithPath(progHDRGM, nil, "hdrgm:OffsetHDR" as CFString, NSNumber(value: 0.0) as CFTypeRef)
        _ = CGImageMetadataSetValueWithPath(progHDRGM, nil, "hdrgm:HDRCapacityMin" as CFString, NSNumber(value: 0.0) as CFTypeRef)
        _ = CGImageMetadataSetValueWithPath(progHDRGM, nil, "hdrgm:HDRCapacityMax" as CFString, NSNumber(value: 2.5) as CFTypeRef)
        _ = CGImageMetadataSetValueWithPath(progHDRGM, nil, "hdrgm:BaseRenditionIsHDR" as CFString, kCFBooleanFalse as CFTypeRef)

        func aux(_ bitmap: HDRGainMapBitmap, _ meta: CGImageMetadata?, colorSpace: CGColorSpace? = nil) -> CFDictionary {
            var info: [CFString: Any] = [
                kCGImageAuxiliaryDataInfoData: bitmap.pixels as CFData,
                kCGImageAuxiliaryDataInfoDataDescription: [
                    kCGImagePropertyWidth: bitmap.width,
                    kCGImagePropertyHeight: bitmap.height,
                    kCGImagePropertyBytesPerRow: bitmap.bytesPerRow,
                    kCGImagePropertyPixelFormat: kCVPixelFormatType_OneComponent8
                ] as CFDictionary
            ]
            if let meta { info[kCGImageAuxiliaryDataInfoMetadata] = meta }
            if let colorSpace { info[kCGImageAuxiliaryDataInfoColorSpace] = colorSpace }
            return info as CFDictionary
        }
        func probe(_ label: String, base: CGImage, type: CFString, options: [CFString: Any], auxInfo: CFDictionary?) {
            let output = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(output, type, 1, nil) else {
                log("\(label) dest=nil")
                return
            }
            CGImageDestinationAddImage(dest, base, options as CFDictionary)
            if let auxInfo {
                CGImageDestinationAddAuxiliaryDataInfo(dest, kCGImageAuxiliaryDataTypeISOGainMap, auxInfo)
            }
            let ok = CGImageDestinationFinalize(dest)
            let data = output as Data
            let src = CGImageSourceCreateWithData(data as CFData, nil)
            let isoInfo = src.flatMap { CGImageSourceCopyAuxiliaryDataInfoAtIndex($0, 0, kCGImageAuxiliaryDataTypeISOGainMap) } as? [CFString: Any]
            let hdrInfo = src.flatMap { CGImageSourceCopyAuxiliaryDataInfoAtIndex($0, 0, kCGImageAuxiliaryDataTypeHDRGainMap) } as? [CFString: Any]
            let desc = isoInfo?[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any]
            let dw = (desc?[kCGImagePropertyWidth] as? NSNumber)?.intValue ?? -1
            let dh = (desc?[kCGImagePropertyHeight] as? NSNumber)?.intValue ?? -1
            let dpf = (desc?[kCGImagePropertyPixelFormat] as? NSNumber)?.uint32Value ?? 0
            let text = String(data: data, encoding: .isoLatin1) ?? ""
            let hasHdrgm = text.contains("hdrgm:Version") || text.contains("hdr-gain-map")
            let hasApple = text.contains("HDRGainMapVersion")
            log("\(label) ok=\(ok) bytes=\(data.count) iso=\(isoInfo != nil) hdr=\(hdrInfo != nil) isoDims=\(dw)x\(dh) isoPF=\(dpf) hasHdrgm=\(hasHdrgm) hasApple=\(hasApple)")
        }
        let jpeg = UTType.jpeg.identifier as CFString
        let heic = UTType.heic.identifier as CFString
        let baseProps = try PhotoKitSaver.metadataProperties(metadata: makeMetadata(), filmTag: FilmExifTag(lensId: "hc_80_f28", filmStockId: "vision3_500t_2383", printStock: "2383", printerLightsRGB: [25, 25, 25], pipeline: "Optical23+FilmV2"))
        let emptyOpts: [CFString: Any] = [:]
        let encodeReqOpts: [CFString: Any] = [kCGImageDestinationEncodeRequest: kCGImageDestinationEncodeToISOGainmap]
        let encodeSdrOpts: [CFString: Any] = [kCGImageDestinationEncodeRequest: kCGImageDestinationEncodeToSDR]
        probe("jpg_b64_g16", base: image, type: jpeg, options: baseProps, auxInfo: aux(b16, currentMeta))
        probe("jpg_b64_g32", base: image, type: jpeg, options: baseProps, auxInfo: aux(b32, currentMeta))
        probe("jpg_b64_g64", base: image, type: jpeg, options: baseProps, auxInfo: aux(b64, currentMeta))
        probe("heic_b64_g32", base: image, type: heic, options: baseProps, auxInfo: aux(b32, currentMeta))
        probe("heic_b64_g64", base: image, type: heic, options: baseProps, auxInfo: aux(b64, currentMeta))
        if let rgb24Image {
            probe("jpg_rgb24_g32", base: rgb24Image, type: jpeg, options: baseProps, auxInfo: aux(b32, currentMeta))
            probe("jpg_rgb24_g64", base: rgb24Image, type: jpeg, options: baseProps, auxInfo: aux(b64, currentMeta))
            probe("heic_rgb24_g32", base: rgb24Image, type: heic, options: baseProps, auxInfo: aux(b32, currentMeta))
        }
        probe("jpg_b64_g32_hdrgmOnly", base: image, type: jpeg, options: baseProps, auxInfo: aux(b32, metaHDRGMOnly))
        probe("jpg_b64_g32_prog", base: image, type: jpeg, options: baseProps, auxInfo: aux(b32, progHDRGM))
        probe("jpg_b64_g32_grayCS", base: image, type: jpeg, options: baseProps, auxInfo: aux(b32, currentMeta, colorSpace: CGColorSpaceCreateDeviceGray()))
        probe("jpg_b64_g32_encodeReqISO", base: image, type: jpeg, options: encodeReqOpts, auxInfo: aux(b32, currentMeta))
        probe("jpg_b64_g32_encodeReqSDR", base: image, type: jpeg, options: encodeSdrOpts, auxInfo: aux(b32, currentMeta))
        probe("heic_b64_g32_encodeReqISO", base: image, type: heic, options: encodeReqOpts, auxInfo: aux(b32, currentMeta))
        probe("jpg_b64_g32_emptyOpts", base: image, type: jpeg, options: emptyOpts, auxInfo: aux(b32, currentMeta))
        // Base 128x128 with quarter/half gain maps.
        let bigRGB = [Float](repeating: 0.5, count: 128 * 128 * 3)
        let bigImage = try PhotoKitSaver.makeSRGBImage(fromRGB: bigRGB, width: 128, height: 128)
        probe("jpg_b128_g32", base: bigImage, type: jpeg, options: baseProps, auxInfo: aux(b32, currentMeta))
        probe("jpg_b128_g64", base: bigImage, type: jpeg, options: baseProps, auxInfo: aux(b64, currentMeta))
        probe("heic_b128_g64", base: bigImage, type: heic, options: baseProps, auxInfo: aux(b64, currentMeta))

        // Core Image SDR+Gain strategy fallback probe.
        func grayCGImage(_ bitmap: HDRGainMapBitmap) -> CGImage? {
            guard let provider = CGDataProvider(data: bitmap.pixels as CFData) else { return nil }
            return CGImage(
                width: bitmap.width,
                height: bitmap.height,
                bitsPerComponent: 8,
                bitsPerPixel: 8,
                bytesPerRow: bitmap.bytesPerRow,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        }
        var ciProps: [String: Any] = [:]
        for (k, v) in baseProps { ciProps[k as String] = v }
        let ciContext = CIContext()
        let sdrCI = CIImage(cgImage: image).settingProperties(ciProps)
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else {
            log("sRGB=nil")
            return
        }
        for (label, size, heif) in [("ci_heic_g16", 16, true), ("ci_heic_g32", 32, true), ("ci_jpg_g16", 16, false), ("ci_jpg_g32", 32, false)] {
            guard let gm = grayCGImage(size == 16 ? b16 : b32) else { continue }
            let gmCI = CIImage(cgImage: gm)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + (heif ? ".heic" : ".jpg"))
            do {
                if heif {
                    try ciContext.writeHEIFRepresentation(of: sdrCI, to: url, format: .RGBA8, colorSpace: sRGB, options: [.hdrGainMapImage: gmCI])
                } else {
                    try ciContext.writeJPEGRepresentation(of: sdrCI, to: url, colorSpace: sRGB, options: [.hdrGainMapImage: gmCI])
                }
                let data = try Data(contentsOf: url)
                let src = CGImageSourceCreateWithData(data as CFData, nil)
                let isoInfo = src.flatMap { CGImageSourceCopyAuxiliaryDataInfoAtIndex($0, 0, kCGImageAuxiliaryDataTypeISOGainMap) } as? [CFString: Any]
                let hdrInfo = src.flatMap { CGImageSourceCopyAuxiliaryDataInfoAtIndex($0, 0, kCGImageAuxiliaryDataTypeHDRGainMap) } as? [CFString: Any]
                let desc = isoInfo?[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any]
                let dw = (desc?[kCGImagePropertyWidth] as? NSNumber)?.intValue ?? -1
                let dh = (desc?[kCGImagePropertyHeight] as? NSNumber)?.intValue ?? -1
                let dpf = (desc?[kCGImagePropertyPixelFormat] as? NSNumber)?.uint32Value ?? 0
                let text = String(data: data, encoding: .isoLatin1) ?? ""
                let hasHdrgm = text.contains("hdrgm:Version") || text.contains("hdr-gain-map")
                let hasApple = text.contains("HDRGainMapVersion")
                log("\(label) bytes=\(data.count) iso=\(isoInfo != nil) hdr=\(hdrInfo != nil) isoDims=\(dw)x\(dh) isoPF=\(dpf) hasHdrgm=\(hasHdrgm) hasApple=\(hasApple)")
                try? FileManager.default.removeItem(at: url)
            } catch {
                log("\(label) error=\(error.localizedDescription)")
            }
        }
    }

    // MARK: - 4. Real-Metal Vision hair matte fusion

    @Test("Vision hair matte depth fusion pulls leaked foreground depth, leaves background untouched and bypasses invalid masks")
    func hairMatteFusionMetal() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw CocoaError(.featureUnsupported)
        }
        let width = 32
        let height = 32
        var depth = [Float](repeating: 12.0, count: width * height)
        var alpha = [Float](repeating: 0.0, count: width * height)
        for y in 8..<24 {
            for x in 8..<24 {
                depth[y * width + x] = 2.0
                alpha[y * width + x] = 1.0
            }
        }
        // Leaked far-background depth inside the foreground hair region.
        let leaked = 16 * width + 20
        depth[leaked] = 12.0
        // Soft hair-edge pixel (alpha 0.72) that also leaked background depth.
        let soft = 16 * width + 8
        depth[soft] = 12.0
        alpha[soft] = 0.72

        let mask = HairMatteMask(width: width, height: height, alpha: alpha)
        #expect(VisionHairMatteRefiner.isMaskValid(mask))
        let fused = try await VisionHairMatteRefiner.fuseDepthMetal(
            depthMeters: depth,
            width: width,
            height: height,
            matte: mask
        )
        #expect(fused.count == width * height)
        #expect(abs(fused[leaked] - 2.0) < 1e-3, "leaked foreground pixel should pull to local foreground plane: \(fused[leaked])")
        #expect(fused[soft] < 12.0 && fused[soft] > 2.0, "soft edge pixel should blend toward foreground: \(fused[soft])")
        #expect(abs(fused[12 * width + 12] - 2.0) < 1e-4)
        // Background pixels (alpha < 0.1) stay bit-identical.
        for y in 0..<height {
            for x in 0..<width where alpha[y * width + x] < 0.1 {
                #expect(fused[y * width + x] == depth[y * width + x], "background depth changed at (\(x),\(y))")
            }
        }

        // Empty / full-frame / NaN masks bypass cleanly with the input returned untouched.
        let empty = HairMatteMask(width: width, height: height, alpha: [Float](repeating: 0, count: width * height))
        let full = HairMatteMask(width: width, height: height, alpha: [Float](repeating: 1, count: width * height))
        var nanAlpha = alpha
        nanAlpha[0] = .nan
        let nanMask = HairMatteMask(width: width, height: height, alpha: nanAlpha)
        #expect(!VisionHairMatteRefiner.isMaskValid(empty))
        #expect(!VisionHairMatteRefiner.isMaskValid(full))
        #expect(!VisionHairMatteRefiner.isMaskValid(nanMask))
        #expect(!VisionHairMatteRefiner.isMaskValid(HairMatteMask(width: 0, height: 0, alpha: [])))
        #expect(VisionHairMatteRefiner.maximumProxyLongEdge == 1024)

        let emptyOut = try await VisionHairMatteRefiner.fuseDepthMetal(
            depthMeters: depth,
            width: width,
            height: height,
            matte: empty
        )
        let fullOut = try await VisionHairMatteRefiner.fuseDepthMetal(
            depthMeters: depth,
            width: width,
            height: height,
            matte: full
        )
        #expect(emptyOut == depth)
        #expect(fullOut == depth)
    }

    // MARK: - 5. Real-Metal volumetric mist

    @Test("Real-Metal volumetric mist matches Beer-Lambert physics, honors bypass and warmth")
    func volumetricMistMetal() async throws {
        guard MTLCreateSystemDefaultDevice() != nil else {
            throw CocoaError(.featureUnsupported)
        }
        let pass = try VolumetricMistPass()
        let width = 16
        let height = 16
        let rgb = [Float](repeating: 0.18, count: width * height * 3)
        let depthMeters = [Float](repeating: 10.0, count: 4) // 2x2 coarse depth grid (meters)

        // density <= 0.001 is a bit-identical identity bypass.
        let bypassed = try await pass.applyForTesting(
            rgb: rgb,
            width: width,
            height: height,
            depthMeters: depthMeters,
            depthWidth: 2,
            depthHeight: 2,
            density: 0.001,
            startMeters: 2.0,
            warmth: 0.0
        )
        #expect(bypassed == rgb)

        // Beer-Lambert attenuation matches the pure CPU mirror.
        let metal = try await pass.applyForTesting(
            rgb: rgb,
            width: width,
            height: height,
            depthMeters: depthMeters,
            depthWidth: 2,
            depthHeight: 2,
            density: 0.5,
            startMeters: 2.0,
            warmth: 0.0
        )
        let expected = VolumetricMistMath.composite(
            inRGB: SIMD3<Float>(0.18, 0.18, 0.18),
            depthMeters: 10.0,
            density: 0.5,
            startMeters: 2.0,
            warmth: 0.0
        )
        for index in stride(from: 0, to: metal.count, by: 3) {
            #expect(abs(metal[index] - expected.x) < 2e-4)
            #expect(abs(metal[index + 1] - expected.y) < 2e-4)
            #expect(abs(metal[index + 2] - expected.z) < 2e-4)
        }
        // Exact physics: beta = 0.5^2 * 0.32 = 0.08, dist = 8.0 m, T = exp(-0.64) = 0.5273.
        let transmittance = VolumetricMistMath.transmittance(depthMeters: 10.0, density: 0.5, startMeters: 2.0)
        #expect(abs(Double(transmittance) - exp(-0.08 * 8.0)) < 1e-5)
        #expect(abs(Double(transmittance) - 0.5273) < 1e-3)
        #expect(metal[0] != rgb[0], "mist must visibly composite airlight into the scene")

        // Depth in front of the mist start plane is untouched (T = 1).
        let near = try await pass.applyForTesting(
            rgb: rgb,
            width: width,
            height: height,
            depthMeters: [Float](repeating: 1.0, count: 4),
            depthWidth: 2,
            depthHeight: 2,
            density: 0.5,
            startMeters: 2.0,
            warmth: 0.0
        )
        for index in 0..<near.count {
            #expect(abs(near[index] - rgb[index]) < 1e-5)
        }

        // Warmth shifts the scatter tint from cool blue to warm gold.
        let warm = try await pass.applyForTesting(
            rgb: rgb,
            width: width,
            height: height,
            depthMeters: depthMeters,
            depthWidth: 2,
            depthHeight: 2,
            density: 0.5,
            startMeters: 2.0,
            warmth: 1.0
        )
        let cool = try await pass.applyForTesting(
            rgb: rgb,
            width: width,
            height: height,
            depthMeters: depthMeters,
            depthWidth: 2,
            depthHeight: 2,
            density: 0.5,
            startMeters: 2.0,
            warmth: -1.0
        )
        #expect(warm[0] > cool[0], "warm airlight must be redder")
        #expect(warm[2] < cool[2], "cool airlight must be bluer")

        // Transmittance floor clamps at 0.08 for dense far haze.
        #expect(abs(VolumetricMistMath.transmittance(depthMeters: 25.0, density: 1.0, startMeters: 0.5) - 0.08) < 1e-6)
        #expect(VolumetricMistMath.transmittance(depthMeters: 2.0, density: 0.0, startMeters: 2.0) == 1.0)

        // Night-scene atmospheric scatter floor: near-black scene with d > START at density 1.0
        // must still receive a measurable airlight lift instead of collapsing to black.
        let nightRGB = [Float](repeating: 0.01, count: width * height * 3)
        let nightMetal = try await pass.applyForTesting(
            rgb: nightRGB,
            width: width,
            height: height,
            depthMeters: depthMeters,
            depthWidth: 2,
            depthHeight: 2,
            density: 1.0,
            startMeters: 2.0,
            warmth: 0.0
        )
        let nightExpected = VolumetricMistMath.composite(
            inRGB: SIMD3<Float>(0.01, 0.01, 0.01),
            depthMeters: 10.0,
            density: 1.0,
            startMeters: 2.0,
            warmth: 0.0
        )
        #expect(nightMetal[0] > nightRGB[0] + 0.02, "night mist must visibly lift near-black pixels: \(nightMetal[0])")
        #expect(nightMetal[1] > nightRGB[1] + 0.02)
        #expect(nightMetal[2] > nightRGB[2] + 0.02)
        #expect(nightMetal.allSatisfy { $0.isFinite && $0 >= 0 })
        for index in stride(from: 0, to: nightMetal.count, by: 3) {
            #expect(abs(nightMetal[index] - nightExpected.x) < 2e-4)
            #expect(abs(nightMetal[index + 1] - nightExpected.y) < 2e-4)
            #expect(abs(nightMetal[index + 2] - nightExpected.z) < 2e-4)
        }
    }

    // MARK: - 6. Real-Metal tilt-shift CoC

    @Test("Real-Metal tilt-shift CoC is bit-identical at zero tilt and rotates the sharp plane 0° vs 90°")
    func tiltShiftCoCMetal() async throws {
        guard let engine = CoCAndTileEngine.shared else {
            throw CocoaError(.featureUnsupported)
        }
        guard let lens = LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_80_f28" }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let width = 64
        let height = 64
        let depth = [Float](repeating: 4.0, count: width * height)
        let rgb = [Float](repeating: 0.5, count: width * height * 3)

        let base = try await engine.process(
            rgbLinear: rgb,
            depthMeters: depth,
            width: width,
            height: height,
            request: CoCRequest(lens: lens, focusTapX: 32, focusTapY: 32)
        )
        let zero = try await engine.process(
            rgbLinear: rgb,
            depthMeters: depth,
            width: width,
            height: height,
            request: CoCRequest(lens: lens, focusTapX: 32, focusTapY: 32, tiltStrength: 0.0, tiltAxisDegrees: 45.0)
        )
        let baseCoC = try #require(CoCAndTileEngine.readR32Float(from: base.cocPxTexture))
        let zeroCoC = try #require(CoCAndTileEngine.readR32Float(from: zero.cocPxTexture))
        #expect(zeroCoC == baseCoC, "tiltStrength == 0 must be bit-identical to the flat-plane baseline")

        let axis0 = try await engine.process(
            rgbLinear: rgb,
            depthMeters: depth,
            width: width,
            height: height,
            request: CoCRequest(lens: lens, focusTapX: 32, focusTapY: 32, tiltStrength: 0.5, tiltAxisDegrees: 0.0)
        )
        let axis90 = try await engine.process(
            rgbLinear: rgb,
            depthMeters: depth,
            width: width,
            height: height,
            request: CoCRequest(lens: lens, focusTapX: 32, focusTapY: 32, tiltStrength: 0.5, tiltAxisDegrees: 90.0)
        )
        let coc0 = try #require(CoCAndTileEngine.readR32Float(from: axis0.cocPxTexture))
        let coc90 = try #require(CoCAndTileEngine.readR32Float(from: axis90.cocPxTexture))

        let left = 32 * width + 8
        let right = 32 * width + 56
        let top = 8 * width + 32
        let bottom = 56 * width + 32
        let center = 32 * width + 32

        // 0° axis: left side tilts far (foreground blur, negative CoC), right tilts near (positive).
        // 64×64 / 51 mm eq. / open aperture / 4 m / strength 0.5 yields ≈ ±1.9 px (strong wedge).
        #expect(coc0[left] < -0.4, "0° left edge must blur: \(coc0[left])")
        #expect(coc0[right] > 0.5, "0° right edge must blur: \(coc0[right])")
        // 90° axis rotates the sharp plane: top blurs far, bottom blurs near.
        #expect(coc90[top] < -0.4, "90° top edge must blur: \(coc90[top])")
        #expect(coc90[bottom] > 0.5, "90° bottom edge must blur: \(coc90[bottom])")
        // Rotating 90° maps the 0° left/right blur onto top/bottom.
        #expect(abs(coc0[left] - coc90[top]) < 1e-2, "90° rotation must map left blur to top blur")
        #expect(abs(coc0[right] - coc90[bottom]) < 1e-2, "90° rotation must map right blur to bottom blur")
        // Pivot rows/columns stay near the in-focus plane.
        #expect(abs(coc0[top]) < 1.0, "0° top-center stays near the pivot plane: \(coc0[top])")
        #expect(abs(coc90[left]) < 1.0, "90° left-center stays near the pivot plane: \(coc90[left])")
        #expect(abs(coc0[center]) < 1e-2, "pivot center stays sharp")
        #expect(abs(coc90[center]) < 1e-2, "pivot center stays sharp")
        // Tilted plane differs physically from the flat baseline.
        #expect(abs(coc0[left] - baseCoC[left]) > 0.4)
    }

    @Test("Real-Metal landscape distant-focus Scheimpflug (8.4 m, f/5.6) defocuses both sides symmetrically with negative-diopter past-infinity plane")
    func tiltShiftLandscapeDistantFocus() async throws {
        guard let engine = CoCAndTileEngine.shared else {
            throw CocoaError(.featureUnsupported)
        }
        guard let lens = LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "hc_80_f28" }) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let width = 64
        let height = 48
        let depth = [Float](repeating: 8.4, count: width * height)
        let rgb = [Float](repeating: 0.5, count: width * height * 3)

        let base = try await engine.process(
            rgbLinear: rgb,
            depthMeters: depth,
            width: width,
            height: height,
            request: CoCRequest(lens: lens, aperture: 5.6, focusTapX: 32, focusTapY: 24)
        )
        let zero = try await engine.process(
            rgbLinear: rgb,
            depthMeters: depth,
            width: width,
            height: height,
            request: CoCRequest(lens: lens, aperture: 5.6, focusTapX: 32, focusTapY: 24, tiltStrength: 0.0, tiltAxisDegrees: 0.0)
        )
        let baseCoC = try #require(CoCAndTileEngine.readR32Float(from: base.cocPxTexture))
        let zeroCoC = try #require(CoCAndTileEngine.readR32Float(from: zero.cocPxTexture))
        #expect(zeroCoC == baseCoC, "tiltStrength == 0 must stay bit-identical at f/5.6")
        #expect(abs(base.focusDistanceMeters - 8.4) < 1e-2)

        let tilted = try await engine.process(
            rgbLinear: rgb,
            depthMeters: depth,
            width: width,
            height: height,
            request: CoCRequest(lens: lens, aperture: 5.6, focusTapX: 32, focusTapY: 24, tiltStrength: 1.0, tiltAxisDegrees: 0.0)
        )
        let coc = try #require(CoCAndTileEngine.readR32Float(from: tilted.cocPxTexture))
        let left = 24 * width + 4
        let right = 24 * width + 60
        let center = 24 * width + 32

        #expect(coc.allSatisfy { $0.isFinite }, "negative-diopter past-infinity plane must never emit NaN/Inf")
        // Left side is focused past infinity (invZ_plane < 0) -> strong foreground (negative) CoC;
        // right side tilts near -> symmetric strong positive CoC (and exceeds Stage 14's 0.5 px
        // foreground layer threshold, so bokeh layers are not skipped at f/5.6).
        #expect(coc[left] < -0.5, "past-infinity far side must strongly defocus: \(coc[left])")
        #expect(coc[right] > 0.5, "near side must strongly defocus: \(coc[right])")
        #expect(abs(coc[left] + coc[right]) < 0.05, "both sides must defocus symmetrically")
        #expect(abs(coc[center]) < 0.05, "pivot center stays razor-sharp")
        #expect(abs(coc[left]) > 1.0 && abs(coc[right]) > 1.0, "cinema wedge must be unmistakable at TILT 100%")
    }
}
