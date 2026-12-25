import Foundation
import Testing
@testable import CineGlass

@Suite("Lens profile decoding")
struct LensProfileDecodingTests {
    private static let expectedIDs: Set<String> = [
        "leica_q_28_f17",
        "hc_50_f35",
        "leica_q3_43_f2",
        "hc_80_f28",
        "batis_85_f18",
        "hc_150_f32"
    ]

    @Test("All six calibrated profiles load from the app bundle")
    func loadsAllSixProfiles() {
        let profiles = LensProfileLoader.loadAll()

        #expect(profiles.count == 6)
        #expect(Set(profiles.map(\.id)) == Self.expectedIDs)
        #expect(profiles.map(\.equivalentFocalLength35mm) == [28, 31, 43, 51, 85, 93])
    }

    @Test("Physical and equivalent focal lengths, apertures, and PSF fields are valid")
    func focalLengthsAperturesAndPSFFields() {
        let profiles = LensProfileLoader.loadAll()
        #expect(!profiles.isEmpty)

        for profile in profiles {
            #expect(profile.physicalFocalLengthMM > 0)
            #expect(profile.equivalentFocalLength35mm >= 13)
            #expect(profile.equivalentFocalLength35mm <= 120)
            #expect(profile.physicalMinAperture > 0)
            #expect(profile.equivalentMinAperture > 0)
            #expect(profile.equivalentMinAperture <= profile.physicalMinAperture + 1e-9)
            #expect(profile.maxAperture > profile.physicalMinAperture)
            #expect(profile.defaultAperture == profile.physicalMinAperture)
            #expect(profile.bladeCount >= 5)
            #expect(["4:3", "3:2"].contains(profile.aspectRatioGuide))

            #expect(profile.opticalPSF.locaShiftDiopters >= 0)
            #expect(profile.opticalPSF.lateralCACornerPx >= 0)
            #expect((0...1).contains(profile.opticalPSF.frontBaffleClip))
            #expect((0...1).contains(profile.opticalPSF.rearBaffleClip))
            #expect(profile.opticalPSF.sphericalAberration >= 0)
            #expect((0...1).contains(profile.opticalPSF.comaStrength))
            #expect(profile.opticalPSF.astigmatismRatio >= 1.0)

            #expect(profile.finishing.glassTintRGB.count == 3)
            #expect(profile.finishing.glassTintRGB.allSatisfy { $0 > 0.8 && $0 < 1.2 })
            #expect((0...1).contains(profile.finishing.vignetteCos4Weight))
            #expect(profile.finishing.mechanicalVignetteK1 >= 0)
            #expect(profile.finishing.mechanicalVignetteK2 >= 0)
            #expect(profile.finishing.veilingGlareStrength >= 0)
            #expect(profile.finishing.veilingGlareStreak >= 0)

            // Calibrated Stage 3 dual-sign PSF shape block decodes non-nil for every lens.
            #expect(profile.psfShape != nil)
            if let psfShape = profile.psfShape {
                for sign in [psfShape.front, psfShape.rear] {
                    #expect(sign.shiftGain >= 0)
                    #expect(sign.fieldPower > 0)
                    #expect(sign.baffleScale > 0)
                    #expect(sign.baffleAspect > 0)
                    #expect(sign.baffleRoundness >= 1)
                    #expect(sign.baffleFacets >= 0)
                    #expect(sign.edgeSoftness > 0)
                    #expect(sign.locaScaleRGB.count == 3)
                    #expect(sign.chromaShiftU.count == 3)
                    #expect(sign.chromaShiftV.count == 3)
                    #expect(sign.locaScaleRGB.allSatisfy { $0.isFinite })
                    #expect(sign.chromaShiftU.allSatisfy { $0.isFinite })
                    #expect(sign.chromaShiftV.allSatisfy { $0.isFinite })
                }
            }
        }
    }

    @Test("All six calibrated psfShape blocks decode with exact Stage 3 values")
    func psfShapeDecodeCalibratedValues() throws {
        let byID = Dictionary(uniqueKeysWithValues: LensProfileLoader.loadAll().map { ($0.id, $0) })
        #expect(byID.count == 6)
        for profile in byID.values {
            let shape = try #require(profile.psfShape, "Missing psfShape on \(profile.id)")
            #expect(shape.front.locaScaleRGB.count == 3)
            #expect(shape.rear.locaScaleRGB.count == 3)
        }

        let hc50 = try #require(byID["hc_50_f35"]?.psfShape)
        #expect(hc50.front.clipAngleDeg == 0.0)
        #expect(hc50.rear.clipAngleDeg == 78.0)
        #expect(hc50.rear.crescentCarve == 1.0)
        #expect(hc50.rear.baffleRoundness == 2.4)
        #expect(hc50.front.locaScaleRGB == [0.55, 0.0, 1.0])
        #expect(hc50.front.chromaShiftU == [0.35, 0.0, -0.30])
        #expect(hc50.rear.locaScaleRGB == [-0.05, 0.5, -0.4])
        #expect(hc50.front.comaStartField == 0.4)
        #expect(hc50.front.comaEndField == 1.0)

        let q28 = try #require(byID["leica_q_28_f17"]?.psfShape)
        #expect(q28.front.crescentCarve == 1.0)
        #expect(q28.front.crescentStartField == 0.42)
        #expect(q28.front.crescentEndField == 0.7)
        #expect(q28.front.chromaShiftU == [0.62, 0.18, -0.22])
        #expect(q28.front.gradV == 0.26)
        #expect(q28.rear.gradU == 0.14)
        #expect(q28.rear.locaScaleRGB == [-0.28, 0.5, 0.38])

        let q3 = try #require(byID["leica_q3_43_f2"]?.psfShape)
        #expect(q3.front.locaGain == 0.55)
        #expect(q3.rear.locaGain == 0.5)
        #expect(q3.rear.comaGain == 0.16)
        #expect(q3.rear.glowStrength == 0.28)
        #expect(q3.front.edgeSoftness == 0.018)

        let hc80 = try #require(byID["hc_80_f28"]?.psfShape)
        #expect(hc80.rear.glowStrength == 0.06)
        #expect(hc80.rear.glowStartField == 0.5)
        #expect(hc80.rear.glowPeakField == 0.95)
        #expect(hc80.rear.glowEndField == 1.08)
        #expect(hc80.front.sphericalGain == 1.0)
        #expect(hc80.rear.sphericalGain == 0.8)

        let hc150 = try #require(byID["hc_150_f32"]?.psfShape)
        #expect(hc150.front.baffleFacets == 9)
        #expect(hc150.front.shiftGain == 0.66)
        #expect(hc150.rear.sphericalGain == 0.28)

        let batis = try #require(byID["batis_85_f18"]?.psfShape)
        #expect(batis.rear.baffleAspect == 1.18)
        #expect(batis.rear.baffleRoundness == 6.0)
        #expect(batis.front.sphericalGain == 0.85)
        #expect(batis.rear.sphericalGain == 0.55)
        #expect(batis.front.clipAngleDeg == 0.0)
        #expect(batis.rear.clipAngleDeg == 180.0)
    }

    @Test("Legacy profiles without psfShape still decode with nil shape")
    func psfShapeBackwardCompatible() throws {
        let bundle = Bundle.main
        let url = try #require(
            bundle.url(forResource: "hc_50_f35", withExtension: "json", subdirectory: "LensProfiles")
                ?? bundle.url(forResource: "hc_50_f35", withExtension: "json")
        )
        let data = try Data(contentsOf: url)
        var object = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        object.removeValue(forKey: "psfShape")
        let legacyData = try JSONSerialization.data(withJSONObject: object)
        let legacy = try JSONDecoder().decode(LensProfile.self, from: legacyData)
        #expect(legacy.psfShape == nil)
        #expect(legacy.id == "hc_50_f35")
        #expect(legacy.equivalentFocalLength35mm == 31)
    }

    @Test("Launch roster matches the calibrated PLAN.md §6.1 glass")
    func calibratedRoster() throws {
        let byID = Dictionary(uniqueKeysWithValues: LensProfileLoader.loadAll().map { ($0.id, $0) })

        let q28 = try #require(byID["leica_q_28_f17"])
        #expect(q28.format == .fullFrame)
        #expect(q28.engravingLabel == "Q 28mm F1.7")
        #expect(q28.physicalFocalLengthMM == 28)
        #expect(q28.equivalentFocalLength35mm == 28)
        #expect(q28.physicalMinAperture == 1.7)
        #expect(q28.equivalentMinAperture == 1.7)
        #expect(q28.aspectRatioGuide == "3:2")
        #expect(q28.opticalPSF.comaStrength > 0.8)

        let hc50 = try #require(byID["hc_50_f35"])
        #expect(hc50.format == .mediumFormat)
        #expect(hc50.engravingLabel == "HC 50mm F3.5 II")
        #expect(hc50.equivalentFocalLength35mm == 31)
        #expect(hc50.equivalentMinAperture == 2.2)
        #expect(hc50.aspectRatioGuide == "4:3")
        #expect(hc50.opticalPSF.frontBaffleClip > 0.8)
        #expect(hc50.opticalPSF.rearBaffleClip > 0.7)

        let q3 = try #require(byID["leica_q3_43_f2"])
        #expect(q3.format == .fullFrame)
        #expect(q3.engravingLabel == "Q3 43 43mm F2")
        #expect(q3.equivalentFocalLength35mm == 43)
        #expect(q3.physicalMinAperture == 2.0)
        #expect(q3.opticalPSF.locaShiftDiopters < 0.25)
        #expect(q3.opticalPSF.locaShiftDiopters < hc50.opticalPSF.locaShiftDiopters)

        let hc80 = try #require(byID["hc_80_f28"])
        #expect(hc80.format == .mediumFormat)
        #expect(hc80.engravingLabel == "HC 80mm F2.8")
        #expect(hc80.physicalFocalLengthMM == 80)
        #expect(hc80.equivalentFocalLength35mm == 51)
        #expect(hc80.physicalMinAperture == 2.8)
        #expect(hc80.equivalentMinAperture == 1.7)
        #expect(hc80.aspectRatioGuide == "4:3")
        #expect(hc80.opticalPSF.rearBaffleClip < 0.2)

        let batis = try #require(byID["batis_85_f18"])
        #expect(batis.format == .fullFrame)
        #expect(batis.engravingLabel == "Batis 85mm F1.8")
        #expect(batis.equivalentFocalLength35mm == 85)
        #expect(batis.physicalMinAperture == 1.8)
        #expect(batis.opticalPSF.rearBaffleClip > hc80.opticalPSF.rearBaffleClip)

        let hc150 = try #require(byID["hc_150_f32"])
        #expect(hc150.format == .mediumFormat)
        #expect(hc150.engravingLabel == "HC 150mm F3.2")
        #expect(hc150.physicalFocalLengthMM == 150)
        #expect(hc150.equivalentFocalLength35mm == 93)
        #expect(hc150.equivalentMinAperture == 2.0)
        #expect(hc150.aspectRatioGuide == "4:3")
        #expect(hc150.opticalPSF.frontBaffleClip > hc150.opticalPSF.rearBaffleClip)
    }

    @Test("Loader sorts deterministically and profiles round-trip through Codable")
    func sortingAndCodableRoundTrip() throws {
        let profiles = LensProfileLoader.loadAll()
        #expect(!profiles.isEmpty)

        let resorted = LensProfileLoader.sorted(Array(profiles.reversed()))
        #expect(resorted.map(\.id) == profiles.map(\.id))
        #expect(profiles.map(\.equivalentFocalLength35mm) == profiles.map(\.equivalentFocalLength35mm).sorted())

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for profile in profiles {
            let data = try encoder.encode(profile)
            let decoded = try decoder.decode(LensProfile.self, from: data)
            #expect(decoded == profile)
        }
    }

    @Test("Raw JSON files decode directly with JSONDecoder")
    func rawJSONDecoding() throws {
        let bundle = Bundle.main
        for fileName in LensProfileLoader.profileFileNames {
            let url = try #require(
                bundle.url(forResource: fileName, withExtension: "json", subdirectory: "LensProfiles")
                    ?? bundle.url(forResource: fileName, withExtension: "json")
            )
            let data = try Data(contentsOf: url)
            let profile = try JSONDecoder().decode(LensProfile.self, from: data)
            #expect(profile.id == fileName)
        }
    }
}
