import Foundation
import Testing
@testable import CineGlass

/// Stage 9A universal physical hardware discovery tests: iPhone 17 Pro Max physical lens mock
/// (13mm 48MP, 24mm 48MP + 28/35/48mm crops, 100mm 48MP + 200mm crop), dynamic resolution filtering
/// per capture mode, and best-physical-lens matching for all six Cinema Glass profiles.
@Suite("Stage 9A physical lens catalog, resolution filtering & capture modes")
struct HardwareLensCatalogTests {
    // MARK: - iPhone 17 Pro Max physical lens mock

    private static let fullResolutions = [
        PhotoDimensions(width: 4032, height: 3024), // 12MP
        PhotoDimensions(width: 8064, height: 6048), // 48MP
        PhotoDimensions(width: 5712, height: 4284)  // 24MP
    ]

    private static func capabilities(
        bayer: Bool = true,
        proRAW: Bool = true,
        depth: Bool = true
    ) -> PhysicalLensCapabilities {
        PhysicalLensCapabilities(
            minISO: 34,
            maxISO: 12800,
            minExposureSeconds: 1.0 / 8000.0,
            maxExposureSeconds: 1.0,
            supportsCustomExposure: true,
            supportsCustomWhiteBalance: true,
            supportsLockedFocus: true,
            supportsBayerRAW: bayer,
            supportsAppleProRAW: proRAW,
            supportsDepthData: depth
        )
    }

    private static func iphone17ProMaxMock() -> [PhysicalLensDescriptor] {
        [
            HardwareLensCatalog.makeDescriptor(
                id: "uw-13",
                kind: .ultraWide,
                nativeFocalLength35mm: 13,
                supportedMaxPhotoDimensions: fullResolutions,
                capabilities: capabilities()
            ),
            HardwareLensCatalog.makeDescriptor(
                id: "main-24",
                kind: .wide,
                nativeFocalLength35mm: 24,
                supportedMaxPhotoDimensions: fullResolutions,
                capabilities: capabilities()
            ),
            HardwareLensCatalog.makeDescriptor(
                id: "tele-100",
                kind: .telephoto,
                nativeFocalLength35mm: 100,
                supportedMaxPhotoDimensions: fullResolutions,
                capabilities: capabilities()
            )
        ]
    }

    // MARK: - Discovery mock

    @Test("iPhone 17 Pro Max exposes 13mm 48MP Ultra Wide, 24mm 48MP Main (+28/35/48 crops), 100mm 48MP Tele (+200 crop)")
    func iphone17ProMaxPhysicalLensMock() throws {
        let lenses = Self.iphone17ProMaxMock()
        #expect(lenses.count == 3)

        let ultraWide = lenses[0]
        #expect(ultraWide.kind == .ultraWide)
        #expect(ultraWide.nativeFocalLength35mm == 13)
        #expect(ultraWide.maxResolutionClass == .mp48)
        #expect(ultraWide.maxResolutionLabel == "48MP")
        #expect(ultraWide.photoResolutions.map(\.label) == ["48MP", "24MP", "12MP"])
        #expect(ultraWide.photoResolutions.first?.width == 8064)
        #expect(ultraWide.photoResolutions.first?.height == 6048)
        #expect(ultraWide.opticalCropStops.count == 1)
        #expect(ultraWide.opticalCropStops[0].focalLength35mm == 13)
        #expect(ultraWide.opticalCropStops[0].zoomFactor == 1.0)
        #expect(ultraWide.cleanZoomLimit == 1.0)
        #expect(ultraWide.capabilities.supportsCustomExposure)
        #expect(ultraWide.capabilities.supportsBayerRAW)
        #expect(ultraWide.capabilities.supportsAppleProRAW)
        #expect(ultraWide.capabilities.supportsDepthData)

        let main = lenses[1]
        #expect(main.kind == .wide)
        #expect(main.nativeFocalLength35mm == 24)
        #expect(main.hasHighResolutionSensor)
        #expect(main.displayName == "Main 24mm")
        #expect(main.opticalCropStops.map(\.label) == ["24mm", "28mm", "35mm", "48mm"])
        #expect(abs(main.opticalCropStops[0].zoomFactor - 1.0) < 1e-9)
        #expect(abs(main.opticalCropStops[1].zoomFactor - 28.0 / 24.0) < 1e-9)
        #expect(abs(main.opticalCropStops[2].zoomFactor - 35.0 / 24.0) < 1e-9)
        #expect(abs(main.opticalCropStops[3].zoomFactor - 2.0) < 1e-9)
        #expect(main.cleanZoomLimit == 4.0)
        #expect(main.maxEquivalentFocalLength35mm == 96.0)

        let tele = lenses[2]
        #expect(tele.kind == .telephoto)
        #expect(tele.nativeFocalLength35mm == 100)
        #expect(tele.opticalCropStops.map(\.label) == ["100mm", "200mm"])
        #expect(tele.opticalCropStops[1].zoomFactor == 2.0)
        #expect(tele.cleanZoomLimit == 2.0)
        #expect(tele.maxEquivalentFocalLength35mm == 200.0)
        #expect(tele.capabilities.supportsAppleProRAW)
    }

    @Test("52mm/77mm/100mm/120mm telephoto and 24/26mm wide standard stops snap from field of view")
    func focalLengthDerivationAndStandardStops() throws {
        // 18 / tan(45°) = 18mm
        let fov90 = try #require(HardwareLensCatalog.focalLength35mm(fromFieldOfViewDegrees: 90))
        #expect(abs(fov90 - 18.0) < 1e-6)
        #expect(HardwareLensCatalog.focalLength35mm(fromFieldOfViewDegrees: 0) == nil)
        #expect(HardwareLensCatalog.focalLength35mm(fromFieldOfViewDegrees: .nan) == nil)

        // Ultra Wide 13mm (hFOV ≈ 108.4°).
        #expect(HardwareLensCatalog.resolvedNativeFocalLength(kind: .ultraWide, fieldOfViewDegrees: 108.0) == 13)
        // Wide: 24mm / 26mm / 28mm stops by FOV class.
        #expect(HardwareLensCatalog.resolvedNativeFocalLength(kind: .wide, fieldOfViewDegrees: 73.7) == 24)
        #expect(HardwareLensCatalog.resolvedNativeFocalLength(kind: .wide, fieldOfViewDegrees: 68.0) == 26)
        #expect(HardwareLensCatalog.resolvedNativeFocalLength(kind: .wide, fieldOfViewDegrees: 63.0) == 28)
        // Telephoto: 52mm (≈38.2°), 77mm (≈26.3°), 100mm (≈20.4°), 120mm (≈17.1°).
        #expect(HardwareLensCatalog.resolvedNativeFocalLength(kind: .telephoto, fieldOfViewDegrees: 38.2) == 52)
        #expect(HardwareLensCatalog.resolvedNativeFocalLength(kind: .telephoto, fieldOfViewDegrees: 26.3) == 77)
        #expect(HardwareLensCatalog.resolvedNativeFocalLength(kind: .telephoto, fieldOfViewDegrees: 20.4) == 100)
        #expect(HardwareLensCatalog.resolvedNativeFocalLength(kind: .telephoto, fieldOfViewDegrees: 17.1) == 120)
        // Defaults when FOV is missing.
        #expect(HardwareLensCatalog.resolvedNativeFocalLength(kind: .ultraWide, fieldOfViewDegrees: nil) == 13)
        #expect(HardwareLensCatalog.resolvedNativeFocalLength(kind: .wide, fieldOfViewDegrees: nil) == 24)
        #expect(HardwareLensCatalog.resolvedNativeFocalLength(kind: .telephoto, fieldOfViewDegrees: nil) == 77)

        // 26mm 48MP Main generates scaled crops 26 / 31 / 39 / 52mm.
        let crops26 = HardwareLensCatalog.opticalCropStops(kind: .wide, nativeFocalLength35mm: 26, hasHighResolutionSensor: true)
        #expect(crops26.map(\.label) == ["26mm", "31mm", "39mm", "52mm"])
        #expect(abs(crops26[3].zoomFactor - 2.0) < 1e-9)
        // A non-48MP sensor exposes only its native 1× stop.
        let crops12 = HardwareLensCatalog.opticalCropStops(kind: .wide, nativeFocalLength35mm: 26, hasHighResolutionSensor: false)
        #expect(crops12.map(\.label) == ["26mm"])
        #expect(crops12[0].zoomFactor == 1.0)
        // Resolution normalization drops tiny frames and picks 4:3 canonical frames, sorted high → low.
        let normalized = HardwareLensCatalog.normalizedResolutions([
            PhotoDimensions(width: 1024, height: 768),
            PhotoDimensions(width: 4032, height: 3024),
            PhotoDimensions(width: 4032, height: 3024),
            PhotoDimensions(width: 5712, height: 4284),
            PhotoDimensions(width: 8064, height: 6048)
        ])
        #expect(normalized.map(\.label) == ["48MP", "24MP", "12MP"])
    }

    // MARK: - Dynamic resolution filtering per capture mode

    @Test("CaptureProcessingMode filters 12MP Bayer cap vs 48MP ProRAW / HEIF dynamically per lens")
    func resolutionFilteringPerCaptureMode() throws {
        let supported = Self.fullResolutions
        let lenses = Self.iphone17ProMaxMock()
        let main = lenses[1]
        #expect(main.photoResolutions == HardwareLensCatalog.normalizedResolutions(supported))

        // --- Process Zero: single-frame 12-bit Bayer RAW, always capped at 12MP ------------------
        let processZeroAll = CaptureProcessingMode.processZero.availableResolutions(
            supported: supported, supportsBayerRAW: true, supportsAppleProRAW: true
        )
        #expect(processZeroAll == [.mp12])
        #expect(CaptureProcessingMode.processZero.targetDimensions(for: .mp12, supported: supported)?.width == 4032)
        #expect(CaptureProcessingMode.processZero.targetDimensions(for: .mp48, supported: supported) == nil)
        #expect(CaptureProcessingMode.processZero.rawKind(for: .mp12, supportsBayerRAW: true, supportsAppleProRAW: true) == .bayerRAW)
        #expect(CaptureProcessingMode.processZero.qualityPriority == .speed)
        // Without Bayer support Process Zero still prefers Bayer, else falls back to ProRAW.
        #expect(CaptureProcessingMode.processZero.rawKind(for: .mp12, supportsBayerRAW: false, supportsAppleProRAW: true) == .appleProRAW)
        #expect(CaptureProcessingMode.processZero.rawKind(for: .mp12, supportsBayerRAW: false, supportsAppleProRAW: false) == .none)
        #expect(
            CaptureProcessingMode.processZero.availableResolutions(
                supported: supported, supportsBayerRAW: false, supportsAppleProRAW: false
            ).isEmpty
        )

        // --- Native Film: 12MP Bayer RAW; 24MP / 48MP only when Apple ProRAW is available -------
        let nativeAll = CaptureProcessingMode.nativeFilm.availableResolutions(
            supported: supported, supportsBayerRAW: true, supportsAppleProRAW: true
        )
        #expect(nativeAll == [.mp12, .mp24, .mp48])
        let nativeBayerOnly = CaptureProcessingMode.nativeFilm.availableResolutions(
            supported: supported, supportsBayerRAW: true, supportsAppleProRAW: false
        )
        #expect(nativeBayerOnly == [.mp12])
        #expect(CaptureProcessingMode.nativeFilm.rawKind(for: .mp12, supportsBayerRAW: true, supportsAppleProRAW: true) == .bayerRAW)
        #expect(CaptureProcessingMode.nativeFilm.rawKind(for: .mp24, supportsBayerRAW: true, supportsAppleProRAW: true) == .appleProRAW)
        #expect(CaptureProcessingMode.nativeFilm.rawKind(for: .mp48, supportsBayerRAW: true, supportsAppleProRAW: true) == .appleProRAW)
        #expect(CaptureProcessingMode.nativeFilm.rawKind(for: .mp48, supportsBayerRAW: true, supportsAppleProRAW: false) == .bayerRAW)
        #expect(CaptureProcessingMode.nativeFilm.targetDimensions(for: .mp24, supported: supported)?.width == 5712)
        #expect(CaptureProcessingMode.nativeFilm.targetDimensions(for: .mp48, supported: supported)?.height == 6048)
        #expect(CaptureProcessingMode.nativeFilm.defaultResolution(supported: supported, supportsBayerRAW: true, supportsAppleProRAW: true) == .mp12)
        #expect(CaptureProcessingMode.nativeFilm.qualityPriority == .balanced)

        // --- Apple ProRAW Max: 12/24/48MP ProRAW; nothing without ProRAW ---------------------------
        let proRAWAll = CaptureProcessingMode.appleProRAW.availableResolutions(
            supported: supported, supportsBayerRAW: true, supportsAppleProRAW: true
        )
        #expect(proRAWAll == [.mp12, .mp24, .mp48])
        #expect(CaptureProcessingMode.appleProRAW.availableResolutions(
            supported: supported, supportsBayerRAW: true, supportsAppleProRAW: false
        ).isEmpty)
        #expect(CaptureProcessingMode.appleProRAW.rawKind(for: .mp48, supportsBayerRAW: false, supportsAppleProRAW: true) == .appleProRAW)
        #expect(CaptureProcessingMode.appleProRAW.rawKind(for: .mp48, supportsBayerRAW: true, supportsAppleProRAW: false) == .none)
        #expect(CaptureProcessingMode.appleProRAW.targetDimensions(for: .mp48, supported: supported) == PhotoDimensions(width: 8064, height: 6048))
        // Stage 9C strict 12MP default across every mode (24/48MP only on explicit selection).
        #expect(CaptureProcessingMode.appleProRAW.defaultResolution(supported: supported, supportsBayerRAW: true, supportsAppleProRAW: true) == .mp12)
        #expect(CaptureProcessingMode.appleProRAW.qualityPriority == .quality)
        #expect(CaptureProcessingMode.appleProRAW.savesUntouchedRAWToPhotos)
        #expect(!CaptureProcessingMode.appleProRAW.rendersThroughCineGlass)

        // --- Apple Max Processed: 12/24/48MP HEIF/JPEG, no RAW ------------------------------------
        let appleAll = CaptureProcessingMode.appleMaxProcessed.availableResolutions(
            supported: supported, supportsBayerRAW: false, supportsAppleProRAW: false
        )
        #expect(appleAll == [.mp12, .mp24, .mp48])
        #expect(CaptureProcessingMode.appleMaxProcessed.rawKind(for: .mp48, supportsBayerRAW: true, supportsAppleProRAW: true) == .none)
        #expect(CaptureProcessingMode.appleMaxProcessed.targetDimensions(for: .mp24, supported: supported)?.width == 5712)
        #expect(CaptureProcessingMode.appleMaxProcessed.defaultResolution(supported: supported, supportsBayerRAW: false, supportsAppleProRAW: false) == .mp12)
        #expect(!CaptureProcessingMode.appleMaxProcessed.savesUntouchedRAWToPhotos)
        #expect(CaptureProcessingMode.appleMaxProcessed.qualityPriority == .quality)

        // --- 12MP-only physical lens (e.g. older non-Pro / Tele) clamps 48MP requests to 12MP ------
        let twelveOnly = [PhotoDimensions(width: 4032, height: 3024)]
        #expect(CaptureProcessingMode.appleProRAW.availableResolutions(
            supported: twelveOnly, supportsBayerRAW: false, supportsAppleProRAW: true
        ) == [.mp12])
        #expect(CaptureProcessingMode.appleMaxProcessed.availableResolutions(
            supported: twelveOnly, supportsBayerRAW: false, supportsAppleProRAW: false
        ) == [.mp12])
        #expect(CaptureProcessingMode.appleProRAW.fallbackResolution(
            for: .mp48, supported: twelveOnly, supportsBayerRAW: false, supportsAppleProRAW: true
        ) == .mp12)
        #expect(CaptureProcessingMode.appleProRAW.targetDimensions(for: .mp48, supported: twelveOnly) == nil)

        // --- Mode metadata -------------------------------------------------------------------------
        #expect(CaptureProcessingMode.allCases.map(\.displayName) == ["Process Zero", "Native Film", "ProRAW Max", "Apple Max"])
        #expect(CaptureProcessingMode.nativeFilm.usesRAW)
        #expect(!CaptureProcessingMode.appleMaxProcessed.usesRAW)
        #expect(CaptureProcessingMode.appleProRAW.pipelineTag == "AppleProRAW")
        #expect(CaptureProcessingMode.processZero.pipelineTag == "ProcessZero")
        #expect(CaptureProcessingMode.appleProRAW.avoidsRawDepthConflict)
        #expect(!CaptureProcessingMode.appleMaxProcessed.avoidsRawDepthConflict)
        // 12MP class matching tolerates real sensor frame sizes (12.19 / 24.47 / 48.77 MP).
        #expect(PhotoDimensions(width: 4032, height: 3024).resolutionClass == .mp12)
        #expect(PhotoDimensions(width: 5712, height: 4284).resolutionClass == .mp24)
        #expect(PhotoDimensions(width: 8064, height: 6048).resolutionClass == .mp48)
    }

    // MARK: - Best physical lens matching for all six Cinema Glass profiles

    @Test("All six Cinema Glass profiles auto-select the best physical lens + clean zoom on iPhone 17 Pro Max")
    func bestPhysicalLensMatchForSixCinemaGlassProfiles() throws {
        let lenses = Self.iphone17ProMaxMock()
        let profiles = LensProfileLoader.loadAll(from: .main)
        #expect(profiles.count == 6)

        struct Expectation {
            let lensID: String
            let nativeFocal: Double
            let zoom: Double
            let cropLabel: String
        }
        // Q 28 → Main 24mm @ 1.17×; HC 50 (31mm) → 1.29×; Q3 43 → 43mm / 24mm; HC 80 (51mm) → 2.125×;
        // Batis 85 → 85mm / 24mm; HC 150 (93mm) → 93mm / 24mm (3.875×) OR Telephoto 100mm.
        let expectations: [String: Expectation] = [
            "leica_q_28_f17": Expectation(lensID: "main-24", nativeFocal: 24, zoom: 28.0 / 24.0, cropLabel: "28mm"),
            "hc_50_f35": Expectation(lensID: "main-24", nativeFocal: 24, zoom: 31.0 / 24.0, cropLabel: "28mm"),
            "leica_q3_43_f2": Expectation(lensID: "main-24", nativeFocal: 24, zoom: 43.0 / 24.0, cropLabel: "48mm"),
            "hc_80_f28": Expectation(lensID: "main-24", nativeFocal: 24, zoom: 51.0 / 24.0, cropLabel: "48mm"),
            "batis_85_f18": Expectation(lensID: "main-24", nativeFocal: 24, zoom: 85.0 / 24.0, cropLabel: "48mm"),
            "hc_150_f32": Expectation(lensID: "main-24", nativeFocal: 24, zoom: 93.0 / 24.0, cropLabel: "48mm")
        ]

        for profile in profiles {
            let match = try #require(HardwareLensCatalog.bestMatch(targetFocalLength35mm: profile.equivalentFocalLength35mm, in: lenses))
            let expected = try #require(expectations[profile.id], "missing expectation for \(profile.id)")
            #expect(match.lensID == expected.lensID, "\(profile.id) lens \(match.lensID)")
            #expect(match.lensKind == .wide)
            #expect(abs(match.nativeFocalLength35mm - expected.nativeFocal) < 1e-9)
            #expect(abs(match.zoomFactor - expected.zoom) < 1e-6, "\(profile.id) zoom \(match.zoomFactor) vs \(expected.zoom)")
            #expect(abs(match.achievedFocalLength35mm - profile.equivalentFocalLength35mm) < 1e-6)
            #expect(match.crop.label == expected.cropLabel, "\(profile.id) crop \(match.crop.label)")
            #expect(abs(match.digitalCropFactor - 1.0) < 1e-6, "\(profile.id) should not need a digital crop")
            #expect(!match.requiresRangefinderCrop)
        }

        // Spec examples: Q 28 @ ~1.17×, HC 80 @ ~2.12×, HC 150 @ ~3.88×.
        let q28 = try #require(HardwareLensCatalog.bestMatch(targetFocalLength35mm: 28, in: lenses))
        #expect(abs(q28.zoomFactor - 1.17) < 0.01)
        let hc80 = try #require(HardwareLensCatalog.bestMatch(targetFocalLength35mm: 51, in: lenses))
        #expect(abs(hc80.zoomFactor - 2.12) < 0.01)
        let hc150 = try #require(HardwareLensCatalog.bestMatch(targetFocalLength35mm: 93, in: lenses))
        #expect(abs(hc150.zoomFactor - 3.88) < 0.01)
    }

    @Test("Physical lens matching routes long telephoto targets to Telephoto and clamps on 12MP single-wide iPhones")
    func physicalLensMatchingTelephotoAndClamping() throws {
        let lenses = Self.iphone17ProMaxMock()
        // 200mm → Telephoto 100mm @ 2.0× exact (8× equivalent optical crop).
        let tele200 = try #require(HardwareLensCatalog.bestMatch(targetFocalLength35mm: 200, in: lenses))
        #expect(tele200.lensKind == .telephoto)
        #expect(tele200.lensID == "tele-100")
        #expect(abs(tele200.zoomFactor - 2.0) < 1e-9)
        #expect(abs(tele200.achievedFocalLength35mm - 200) < 1e-6)
        #expect(tele200.crop.label == "200mm")
        // 110mm: Main 24mm cannot reach cleanly (4.58× > 4× → 96mm, 12.7% short); Tele 100 @ 1.1× wins.
        let tele110 = try #require(HardwareLensCatalog.bestMatch(targetFocalLength35mm: 110, in: lenses))
        #expect(tele110.lensKind == .telephoto)
        #expect(abs(tele110.zoomFactor - 1.1) < 1e-9)
        // 13mm → Ultra Wide native 1.0×.
        let uw13 = try #require(HardwareLensCatalog.bestMatch(targetFocalLength35mm: 13, in: lenses))
        #expect(uw13.lensKind == .ultraWide)
        #expect(uw13.zoomFactor == 1.0)
        // 250mm → Telephoto 100 @ 2.0× with a 1.25× digital rangefinder crop.
        let tele250 = try #require(HardwareLensCatalog.bestMatch(targetFocalLength35mm: 250, in: lenses))
        #expect(tele250.lensKind == .telephoto)
        #expect(abs(tele250.zoomFactor - 2.0) < 1e-9)
        #expect(abs(tele250.digitalCropFactor - 1.25) < 1e-6)
        #expect(tele250.requiresRangefinderCrop)

        // Older / SE-class iPhone: one 26mm 12MP wide lens (Bayer RAW only, no ProRAW).
        let seWide = HardwareLensCatalog.makeDescriptor(
            id: "se-wide-26",
            kind: .wide,
            nativeFocalLength35mm: 26,
            supportedMaxPhotoDimensions: [PhotoDimensions(width: 4032, height: 3024)],
            capabilities: Self.capabilities(bayer: true, proRAW: false, depth: false)
        )
        #expect(seWide.cleanZoomLimit == 2.0)
        #expect(seWide.opticalCropStops.map(\.label) == ["26mm"])
        #expect(seWide.maxResolutionClass == .mp12)
        let seMatch = try #require(HardwareLensCatalog.bestMatch(targetFocalLength35mm: 93, in: [seWide]))
        #expect(seMatch.lensID == "se-wide-26")
        #expect(seMatch.zoomFactor == 2.0)
        #expect(abs(seMatch.achievedFocalLength35mm - 52.0) < 1e-6)
        #expect(abs(seMatch.digitalCropFactor - 93.0 / 52.0) < 1e-6)
        #expect(seMatch.requiresRangefinderCrop)
        // 12MP single lens: Process Zero offers 12MP Bayer; ProRAW Max offers nothing.
        #expect(CaptureProcessingMode.processZero.availableResolutions(
            supported: seWide.photoResolutions,
            supportsBayerRAW: seWide.capabilities.supportsBayerRAW,
            supportsAppleProRAW: seWide.capabilities.supportsAppleProRAW
        ) == [.mp12])
        #expect(CaptureProcessingMode.appleProRAW.availableResolutions(
            supported: seWide.photoResolutions,
            supportsBayerRAW: seWide.capabilities.supportsBayerRAW,
            supportsAppleProRAW: seWide.capabilities.supportsAppleProRAW
        ).isEmpty)

        // Best match with no lenses is nil; default lens prefers Main 24mm.
        #expect(HardwareLensCatalog.bestMatch(targetFocalLength35mm: 51, in: []) == nil)
        #expect(HardwareLensCatalog.preferredDefaultLens(in: lenses)?.id == "main-24")
        let withCapabilities = seWide.withPhotoOutputSupport(bayerRAW: true, appleProRAW: true, depthData: true)
        #expect(withCapabilities.capabilities.supportsAppleProRAW)
        #expect(withCapabilities.capabilities.supportsDepthData)
        #expect(withCapabilities.id == seWide.id && withCapabilities.opticalCropStops == seWide.opticalCropStops)
    }
}
