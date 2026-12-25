import Foundation
import Testing
@testable import CineGlass

/// Stage 9B Workstream 3 tests — optimal physical camera + zoom selection (`HardwareFocalMatcher`)
/// across iPhone 17 Pro Max (13/24/100), 15/16 Pro (13/24/120), 14 Pro (13/24/77) and a
/// Dual-Camera iPhone (13/24), plus the scoring formula, optical-crop sweet spot and wide-limited
/// fallback.
@Suite("Stage 9B HardwareFocalMatcher — physical camera + zoom selection")
struct HardwareFocalMatcherTests {
    // MARK: - Fixtures

    private static func descriptor(
        _ id: String,
        _ kind: PhysicalLensKind,
        focal35mm: Double,
        mp: Double
    ) -> PhysicalLensDescriptor {
        let dimensions: [PhotoDimensions]
        switch mp {
        case 48:
            dimensions = [
                PhotoDimensions(width: 8064, height: 6048),
                PhotoDimensions(width: 5712, height: 4284),
                PhotoDimensions(width: 4032, height: 3024)
            ]
        case 24:
            dimensions = [PhotoDimensions(width: 5712, height: 4284), PhotoDimensions(width: 4032, height: 3024)]
        default:
            dimensions = [PhotoDimensions(width: 4032, height: 3024)]
        }
        let caps = PhysicalLensCapabilities(supportsBayerRAW: true, supportsAppleProRAW: true, supportsDepthData: true)
        let stops: [OpticalCropStop]
        if kind == .wide, mp >= 40 {
            let z2 = 48.0 / focal35mm
            stops = [
                OpticalCropStop(focalLength35mm: focal35mm, zoomFactor: 1.0),
                OpticalCropStop(focalLength35mm: 48, zoomFactor: z2)
            ]
        } else if kind == .telephoto {
            stops = [
                OpticalCropStop(focalLength35mm: focal35mm, zoomFactor: 1.0),
                OpticalCropStop(focalLength35mm: focal35mm * 2, zoomFactor: 2.0)
            ]
        } else {
            stops = [OpticalCropStop(focalLength35mm: focal35mm, zoomFactor: 1.0)]
        }
        return PhysicalLensDescriptor(
            id: id,
            kind: kind,
            nativeFocalLength35mm: focal35mm,
            opticalCropStops: stops,
            photoResolutions: dimensions,
            capabilities: caps
        )
    }

    /// iPhone 17 Pro Max: 48MP 13mm Ultra Wide, 48MP 24mm Fusion Main, 48MP 100mm Telephoto.
    private static var iphone17ProMax: [PhysicalLensDescriptor] {
        [
            descriptor("uw-13", .ultraWide, focal35mm: 13, mp: 48),
            descriptor("wide-24", .wide, focal35mm: 24, mp: 48),
            descriptor("tele-100", .telephoto, focal35mm: 100, mp: 48)
        ]
    }

    /// iPhone 15 / 16 Pro: 48MP 13mm, 48MP 24mm, 12MP 120mm.
    private static var iphone15Pro: [PhysicalLensDescriptor] {
        [
            descriptor("uw-13", .ultraWide, focal35mm: 13, mp: 48),
            descriptor("wide-24", .wide, focal35mm: 24, mp: 48),
            descriptor("tele-120", .telephoto, focal35mm: 120, mp: 12)
        ]
    }

    /// iPhone 14 Pro: 12MP 13mm, 48MP 24mm, 12MP 77mm.
    private static var iphone14Pro: [PhysicalLensDescriptor] {
        [
            descriptor("uw-13", .ultraWide, focal35mm: 13, mp: 12),
            descriptor("wide-24", .wide, focal35mm: 24, mp: 48),
            descriptor("tele-77", .telephoto, focal35mm: 77, mp: 12)
        ]
    }

    /// Dual-Camera iPhone: 12MP 13mm + 12MP 24mm (no telephoto, no 48MP crop zone).
    private static var dualCamera: [PhysicalLensDescriptor] {
        [
            descriptor("uw-13", .ultraWide, focal35mm: 13, mp: 12),
            descriptor("wide-24", .wide, focal35mm: 24, mp: 12)
        ]
    }

    // MARK: - Target focal derivation

    @Test("Target focal length derives from patent design EFL × (43.2666 / format diagonal)")
    func targetFocalDerivation() throws {
        #expect(abs(HardwareFocalMatcher.fullFrameDiagonalMM - 43.2666) < 1e-9)
        // Full-frame 50mm prescription keeps ~50mm.
        let planar = try #require(LensProfileLoader.loadPatentProfiles(from: .main).first(where: { $0.id == "zeiss_planar_50_f14" }))
        let rx = try #require(planar.prescription)
        #expect(abs(HardwareFocalMatcher.targetFocalLength35mm(for: rx) - 50.0) < 0.05)
        #expect(abs(HardwareFocalMatcher.targetFocalLength35mm(for: planar) - rx.equivalentFocalLength35mm) < 1e-6)
        // Fujinon GW690 90mm on 6x9 (84×56) -> ~38.6mm equivalent.
        let fujinon = try #require(LensProfileLoader.loadPatentProfiles(from: .main).first(where: { $0.id == "fujinon_gw690_90_f35" }))
        let fujiTarget = HardwareFocalMatcher.targetFocalLength35mm(for: fujinon)
        #expect(abs(fujiTarget - 89.99 * 43.2666 / (84.0 * 84.0 + 56.0 * 56.0).squareRoot()) < 0.01)
        #expect(abs(fujiTarget - 38.55) < 0.2)
        // Super Symmar XL 110mm on 4x5 (127×101.6) -> ~29.4mm equivalent.
        let schneider = try #require(LensProfileLoader.loadPatentProfiles(from: .main).first(where: { $0.id == "schneider_supersymmar_110_f56" }))
        let schneiderTarget = HardwareFocalMatcher.targetFocalLength35mm(for: schneider)
        #expect(abs(schneiderTarget - 110.64 * 43.2666 / (127.0 * 127.0 + 101.6 * 101.6).squareRoot()) < 0.02)
        // Legacy lens without a prescription uses its stored 35mm-equivalent focal length.
        let legacy = try #require(LensProfileLoader.loadAll(from: .main).first(where: { $0.id == "batis_85_f18" }))
        #expect(legacy.prescription == nil)
        #expect(HardwareFocalMatcher.targetFocalLength35mm(for: legacy) == 85.0)
    }

    // MARK: - iPhone 17 Pro Max

    @Test("iPhone 17 Pro Max (13/24/100): exact camera + zoom for every cinema focal range")
    func iphone17ProMaxSelection() throws {
        let lenses = Self.iphone17ProMax
        // 28mm (Leica Q 28): Main 24mm at 1.1667×.
        let m28 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 28, in: lenses))
        #expect(m28.descriptorID == "wide-24")
        #expect(abs(m28.zoomFactor - 28.0 / 24.0) < 1e-6)
        #expect(abs(m28.effectiveFocalLength35mm - 28.0) < 1e-6)
        #expect(!m28.isHardwareWideLimited && !m28.isOpticalCropZone)
        #expect(m28.lensKind == .wide && abs(m28.nativeApertureN - 1.6) < 1e-9)

        // 31mm (HC 50): Main 24mm at 1.2917×.
        let m31 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 31, in: lenses))
        #expect(m31.descriptorID == "wide-24" && abs(m31.zoomFactor - 31.0 / 24.0) < 1e-6)

        // 39mm (Fujinon GW690 90mm ≈ 38.6): Main 24mm.
        let m39 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 38.55, in: lenses))
        #expect(m39.descriptorID == "wide-24" && abs(m39.zoomFactor - 38.55 / 24.0) < 1e-6)

        // 51mm (HC 80): Main 24mm at 2.125× inside the 48MP optical-crop sweet spot (1.95...2.50).
        let m51 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 51, in: lenses))
        #expect(m51.descriptorID == "wide-24")
        #expect(abs(m51.zoomFactor - 2.125) < 1e-6)
        #expect(m51.isOpticalCropZone)
        #expect(m51.effectiveMegapixels > 10.5)

        // 43mm (Leica Q3 43): Main 24mm at 1.792× — below the crop-zone bonus.
        let m43 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 43, in: lenses))
        #expect(m43.descriptorID == "wide-24" && !m43.isOpticalCropZone)

        // 85mm (Batis 85): Tele 100 exceeds 85 × 1.04 = 88.4 → Main 24mm at 3.542×.
        let m85 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 85, in: lenses))
        #expect(m85.descriptorID == "wide-24")
        #expect(abs(m85.zoomFactor - 85.0 / 24.0) < 1e-6)
        #expect(!m85.isHardwareWideLimited)

        // 93mm (HC 150): Tele 100 still exceeds 93 × 1.04 = 96.72 → Main 24mm at 3.875×.
        let m93 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 93, in: lenses))
        #expect(m93.descriptorID == "wide-24")
        #expect(abs(m93.zoomFactor - 93.0 / 24.0) < 1e-6)

        // 104.3mm (Cooke fallback 75mm cinema ≈ 104mm): Tele 100 now feasible at 1.043× and wins.
        let m104 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 104.3, in: lenses))
        #expect(m104.descriptorID == "tele-100")
        #expect(abs(m104.zoomFactor - 1.043) < 1e-3)

        // 124mm: Tele 100 at 1.24× (outside crop zone).
        let m124 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 124, in: lenses))
        #expect(m124.descriptorID == "tele-100")
        #expect(abs(m124.zoomFactor - 1.24) < 1e-6)
        #expect(!m124.isOpticalCropZone)

        // 202mm (Vivitar 200mm): Tele 100 at 2.02× inside the 48MP crop zone.
        let m202 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 202, in: lenses))
        #expect(m202.descriptorID == "tele-100")
        #expect(abs(m202.zoomFactor - 2.02) < 1e-6)
        #expect(m202.isOpticalCropZone)

        // 12mm wider than every camera: widest (Ultra Wide 13mm) at 1.0×, flagged wide-limited.
        let m12 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 12, in: lenses))
        #expect(m12.descriptorID == "uw-13")
        #expect(m12.zoomFactor == 1.0)
        #expect(m12.effectiveFocalLength35mm == 13.0)
        #expect(m12.isHardwareWideLimited)
        #expect(!m12.isOpticalCropZone)

        // Every one of the 20 patent lenses resolves to a feasible physical camera on 17 Pro Max.
        for lens in LensProfileLoader.loadPatentProfiles(from: .main) {
            let match = try #require(HardwareFocalMatcher.match(lens: lens, in: lenses), "no match for \(lens.id)")
            #expect(lens.prescription != nil)
            #expect(match.zoomFactor >= 1.0 && match.zoomFactor <= 4.0 + 1e-9)
            #expect(match.effectiveFocalLength35mm > 0)
            #expect(lenses.contains(where: { $0.id == match.descriptorID }))
            #expect(match.targetFocalLength35mm > 0)
        }
    }

    // MARK: - Other devices

    @Test("iPhone 15/16 Pro (13/24/120), 14 Pro (13/24/77) and Dual-Camera (13/24) selection")
    func otherDeviceSelection() throws {
        // iPhone 15/16 Pro (13/24/120).
        let pro15 = Self.iphone15Pro
        let m51 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 51, in: pro15))
        #expect(m51.descriptorID == "wide-24" && abs(m51.zoomFactor - 2.125) < 1e-6)
        let m93 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 93, in: pro15))
        #expect(m93.descriptorID == "wide-24", "120mm tele excluded for 93mm target on 15 Pro")
        let m104 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 104.3, in: pro15))
        #expect(m104.descriptorID == "wide-24", "120mm tele exceeds 104.3 × 1.04 on 15 Pro")
        let m130 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 130, in: pro15))
        #expect(m130.descriptorID == "tele-120")
        #expect(abs(m130.zoomFactor - 130.0 / 120.0) < 1e-6)
        #expect(m130.lensKind == .telephoto)
        let m250 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 250, in: pro15))
        #expect(m250.descriptorID == "tele-120" && abs(m250.zoomFactor - 250.0 / 120.0) < 1e-6)
        #expect(!m250.isOpticalCropZone, "12MP tele never earns the 48MP optical-crop bonus")
        let wide120 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 120.0, in: pro15))
        #expect(wide120.descriptorID == "tele-120" && wide120.zoomFactor == 1.0)
        #expect(!wide120.isOpticalCropZone)

        // iPhone 14 Pro (13/24/77).
        let pro14 = Self.iphone14Pro
        let m77 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 77, in: pro14))
        #expect(m77.descriptorID == "tele-77")
        #expect(m77.zoomFactor == 1.0)
        #expect(abs(m77.effectiveFocalLength35mm - 77.0) < 1e-9)
        #expect(!m77.isHardwareWideLimited)
        let m85 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 85, in: pro14))
        #expect(m85.descriptorID == "tele-77", "77mm tele within 1.04 × 85 = 88.4")
        #expect(abs(m85.zoomFactor - 85.0 / 77.0) < 1e-6)
        let m28 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 28, in: pro14))
        #expect(m28.descriptorID == "wide-24")
        let m160 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 160, in: pro14))
        #expect(m160.descriptorID == "tele-77")

        // Dual-Camera iPhone (13/24, 12MP).
        let dual = Self.dualCamera
        let d51 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 51, in: dual))
        #expect(d51.descriptorID == "wide-24" && abs(d51.zoomFactor - 2.125) < 1e-6)
        #expect(!d51.isOpticalCropZone, "12MP main has no 48MP optical-crop boost")
        let d28 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 28, in: dual))
        #expect(d28.descriptorID == "wide-24")
        let d85 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 85, in: dual))
        #expect(d85.descriptorID == "wide-24" && abs(d85.zoomFactor - 85.0 / 24.0) < 1e-6)
        let d200 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 200, in: dual))
        #expect(d200.descriptorID == "wide-24" && abs(d200.zoomFactor - 200.0 / 24.0) < 1e-6)
        let d10 = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: 10, in: dual))
        #expect(d10.isHardwareWideLimited && d10.descriptorID == "uw-13" && d10.zoomFactor == 1.0)

        // Empty catalog yields nil; non-finite targets sanitize to 24mm.
        #expect(HardwareFocalMatcher.match(targetFocalLength35mm: 50, in: []) == nil)
        let nan = try #require(HardwareFocalMatcher.match(targetFocalLength35mm: .nan, in: dual))
        #expect(nan.descriptorID == "wide-24" && abs(nan.zoomFactor - 1.0) < 1e-9)
    }

    // MARK: - Formula & scoring weights

    @Test("Score matches the published S(c) formula and optical-crop / MP / zoom terms behave")
    func scoreFormula() throws {
        let lenses = Self.iphone17ProMax
        let wide = try #require(lenses.first(where: { $0.id == "wide-24" }))
        let tele = try #require(lenses.first(where: { $0.id == "tele-100" }))
        let evaluated = HardwareFocalMatcher.score(descriptor: wide, targetFocalLength35mm: 51)
        let z = 51.0 / 24.0
        let megapixels = HardwareFocalMatcher.maximumMegapixels(of: wide)
        #expect(abs(megapixels - 8064.0 * 6048.0 / 1_000_000.0) < 1e-9)
        let expected = 3.0 * log2(min(megapixels / (z * z), 12.0))
            + 1.5
            + 1.2 * log2(HardwareFocalMatcher.relativeApertureArea(for: .wide) / (1.6 * 1.6))
            - 0.35 * (z - 1.0) * (z - 1.0)
        #expect(abs(evaluated.score - expected) < 1e-9)
        #expect(abs(evaluated.zoomFactor - z) < 1e-9)
        #expect(evaluated.isOpticalCropZone)

        // Optical-crop band boundaries: 1.95 and 2.50 inclusive, just outside excluded.
        #expect(HardwareFocalMatcher.opticalCropZone.contains(1.95))
        #expect(HardwareFocalMatcher.opticalCropZone.contains(2.50))
        #expect(!HardwareFocalMatcher.opticalCropZone.contains(1.949))
        #expect(!HardwareFocalMatcher.opticalCropZone.contains(2.501))
        #expect(HardwareFocalMatcher.score(descriptor: wide, targetFocalLength35mm: 24 * 1.95).isOpticalCropZone)
        #expect(HardwareFocalMatcher.score(descriptor: wide, targetFocalLength35mm: 24 * 2.50).isOpticalCropZone)
        #expect(!HardwareFocalMatcher.score(descriptor: wide, targetFocalLength35mm: 24 * 1.90).isOpticalCropZone)
        #expect(!HardwareFocalMatcher.score(descriptor: wide, targetFocalLength35mm: 24 * 2.65).isOpticalCropZone)
        // A 12MP sensor never gets the optical-crop bonus even inside the zoom band.
        let lowRes = Self.descriptor("wide-12", .wide, focal35mm: 24, mp: 12)
        #expect(!HardwareFocalMatcher.score(descriptor: lowRes, targetFocalLength35mm: 51).isOpticalCropZone)
        // Resolution term caps at 12MP-equivalent: 48MP vs 96MP sensor score identically at 1×.
        let superHigh = Self.descriptor("wide-96", .wide, focal35mm: 24, mp: 96)
        let s48 = HardwareFocalMatcher.score(descriptor: wide, targetFocalLength35mm: 24).score
        let s96 = HardwareFocalMatcher.score(descriptor: superHigh, targetFocalLength35mm: 24).score
        #expect(abs(s48 - s96) < 1e-9)
        // Faster native apertures carry a higher aperture term.
        #expect(HardwareFocalMatcher.relativeApertureArea(for: .wide) > HardwareFocalMatcher.relativeApertureArea(for: .ultraWide))
        #expect(HardwareFocalMatcher.relativeApertureArea(for: .ultraWide) > HardwareFocalMatcher.relativeApertureArea(for: .telephoto))
        #expect(HardwareFocalMatcher.nativeApertureEstimate(for: .wide) == 1.6)
        // Same zoom on tele vs wide: wide's faster aperture + lighter zoom penalty wins at z=1.
        let teleAt1 = HardwareFocalMatcher.score(descriptor: tele, targetFocalLength35mm: 100).score
        let wideAt1 = HardwareFocalMatcher.score(descriptor: wide, targetFocalLength35mm: 24).score
        #expect(wideAt1 > teleAt1)
        // 48MP Main at 2× beats a 12MP Main at 2× (crop bonus + more effective pixels).
        let wide12 = Self.descriptor("wide-12", .wide, focal35mm: 24, mp: 12)
        let high = HardwareFocalMatcher.score(descriptor: wide, targetFocalLength35mm: 51).score
        let low = HardwareFocalMatcher.score(descriptor: wide12, targetFocalLength35mm: 51).score
        #expect(high > low + 1.5)
    }

    @Test("Physical matches feed feasible zoom; real-lens targets resolve on the 17 Pro Max fixture")
    func realLensTargetsOnFixture() throws {
        let lenses = Self.iphone17ProMax
        let catalog = LensProfileLoader.loadAllCatalog(from: .main)
        #expect(catalog.count == 26)
        let byID = Dictionary(uniqueKeysWithValues: catalog.map { ($0.id, $0) })
        // Legacy lenses.
        let q28 = try #require(byID["leica_q_28_f17"])
        let batis = try #require(byID["batis_85_f18"])
        let hc80 = try #require(byID["hc_80_f28"])
        let hc150 = try #require(byID["hc_150_f32"])
        let q28Match = try #require(HardwareFocalMatcher.match(lens: q28, in: lenses))
        #expect(q28Match.descriptorID == "wide-24" && abs(q28Match.zoomFactor - 28.0 / 24.0) < 1e-6)
        let batisMatch = try #require(HardwareFocalMatcher.match(lens: batis, in: lenses))
        #expect(batisMatch.descriptorID == "wide-24" && abs(batisMatch.zoomFactor - 85.0 / 24.0) < 1e-6)
        let hc80Match = try #require(HardwareFocalMatcher.match(lens: hc80, in: lenses))
        #expect(hc80Match.descriptorID == "wide-24" && hc80Match.isOpticalCropZone && abs(hc80Match.zoomFactor - 51.0 / 24.0) < 1e-6)
        let hc150Match = try #require(HardwareFocalMatcher.match(lens: hc150, in: lenses))
        #expect(hc150Match.descriptorID == "wide-24" && abs(hc150Match.effectiveFocalLength35mm - 93.0) < 1e-6)
        // Patent lenses: Fujinon 6x9 90mm → 38.6mm target on Main 24mm; Vivitar 200mm → Tele 100mm at 2.02×.
        let fujinon = try #require(byID["fujinon_gw690_90_f35"])
        let fujinonMatch = try #require(HardwareFocalMatcher.match(lens: fujinon, in: lenses))
        #expect(fujinonMatch.descriptorID == "wide-24")
        #expect(abs(fujinonMatch.zoomFactor - 38.55 / 24.0) < 0.01)
        let vivitar = try #require(byID["vivitar_s1_200_f3"])
        let vivitarMatch = try #require(HardwareFocalMatcher.match(lens: vivitar, in: lenses))
        #expect(vivitarMatch.descriptorID == "tele-100")
        #expect(abs(vivitarMatch.zoomFactor - 2.02) < 0.01)
        #expect(vivitarMatch.isOpticalCropZone)
        // Noctilux-class 58mm f/0.95 → Main 24mm at 2.484× inside the 48MP crop zone.
        let noct = try #require(byID["nikon_z_58_f095_noct"])
        let noctMatch = try #require(HardwareFocalMatcher.match(lens: noct, in: lenses))
        #expect(noctMatch.descriptorID == "wide-24")
        #expect(noctMatch.isOpticalCropZone)
        #expect(abs(noctMatch.zoomFactor - 59.62 / 24.0) < 1e-3)
    }
}
