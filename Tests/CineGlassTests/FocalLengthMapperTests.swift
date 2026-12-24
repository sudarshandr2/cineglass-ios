import Foundation
import Testing
@testable import CineGlass

@Suite("Focal length mapper")
struct FocalLengthMapperTests {
    private static let proTriple = HardwareCameraGeometry.iphoneProTriple
    private static let dualWide = HardwareCameraGeometry.iphoneDualWide
    private static let singleWide = HardwareCameraGeometry.iphoneSingleWide

    @Test("iPhone Pro triple camera maps all six launch lenses exactly")
    func proTripleMapsSixLenses() {
        let mapper = FocalLengthMapper(geometry: Self.proTriple)
        let expected: [(target: Double, zoom: Double)] = [
            (28, 28.0 / 24.0 * 2.0),
            (31, 31.0 / 24.0 * 2.0),
            (43, 43.0 / 24.0 * 2.0),
            (51, 51.0 / 24.0 * 2.0),
            (85, 85.0 / 24.0 * 2.0),
            (93, 93.0 / 24.0 * 2.0)
        ]

        for item in expected {
            let result = mapper.map(targetFocalLength35mm: item.target)
            #expect(abs(result.hardwareZoomFactor - item.zoom) < 1e-9)
            #expect(abs(result.achievedHardwareFocalMM - item.target) < 1e-9)
            #expect(result.digitalCropFactor == 1.0)
            #expect(!result.requiresRangefinderCrop)
            #expect(!result.isClamped)
        }

        // Explicit PLAN.md §3.2 reference numbers (wide = 24 mm, switch-over = 2.0).
        #expect(abs(mapper.map(targetFocalLength35mm: 28).hardwareZoomFactor - 2.3333333333) < 1e-9)
        #expect(abs(mapper.map(targetFocalLength35mm: 31).hardwareZoomFactor - 2.5833333333) < 1e-9)
        #expect(abs(mapper.map(targetFocalLength35mm: 43).hardwareZoomFactor - 3.5833333333) < 1e-9)
        #expect(abs(mapper.map(targetFocalLength35mm: 51).hardwareZoomFactor - 4.25) < 1e-9)
        #expect(abs(mapper.map(targetFocalLength35mm: 85).hardwareZoomFactor - 7.0833333333) < 1e-9)
        #expect(abs(mapper.map(targetFocalLength35mm: 93).hardwareZoomFactor - 7.75) < 1e-9)

        // Sweep edges: 13 mm (ultra-wide end) and 120 mm (5× telephoto end).
        #expect(abs(mapper.map(targetFocalLength35mm: 13).hardwareZoomFactor - 13.0 / 12.0) < 1e-9)
        #expect(abs(mapper.map(targetFocalLength35mm: 120).hardwareZoomFactor - 10.0) < 1e-9)
    }

    @Test("Dual-wide non-Pro clamps optical zoom and reports rangefinder crop for 85mm and 93mm")
    func dualWideClampsAndCrops() {
        let mapper = FocalLengthMapper(geometry: Self.dualWide)

        for target in [28.0, 31.0, 43.0, 51.0] {
            let result = mapper.map(targetFocalLength35mm: target)
            #expect(abs(result.hardwareZoomFactor - target / 26.0 * 2.0) < 1e-9)
            #expect(abs(result.achievedHardwareFocalMM - target) < 1e-9)
            #expect(result.digitalCropFactor == 1.0)
            #expect(!result.requiresRangefinderCrop)
            #expect(!result.isClamped)
        }

        let batis = mapper.map(targetFocalLength35mm: 85)
        #expect(batis.hardwareZoomFactor == 4.0)
        #expect(abs(batis.achievedHardwareFocalMM - 52.0) < 1e-9)
        #expect(abs(batis.digitalCropFactor - 85.0 / 52.0) < 1e-9)
        #expect(batis.digitalCropFactor > 1.0)
        #expect(batis.requiresRangefinderCrop)
        #expect(batis.isClamped)

        let hc150 = mapper.map(targetFocalLength35mm: 93)
        #expect(hc150.hardwareZoomFactor == 4.0)
        #expect(abs(hc150.achievedHardwareFocalMM - 52.0) < 1e-9)
        #expect(abs(hc150.digitalCropFactor - 93.0 / 52.0) < 1e-9)
        #expect(hc150.requiresRangefinderCrop)
        #expect(hc150.isClamped)

        // Configurable optical ceiling: allowing hardware zoom beyond 4.0 removes the crop.
        let extended = mapper.map(targetFocalLength35mm: 85, allowBeyondOpticalCeiling: true)
        #expect(abs(extended.hardwareZoomFactor - 85.0 / 26.0 * 2.0) < 1e-9)
        #expect(abs(extended.achievedHardwareFocalMM - 85.0) < 1e-9)
        #expect(extended.digitalCropFactor == 1.0)
        #expect(!extended.requiresRangefinderCrop)
    }

    @Test("Single wide camera stays at zoom 1.0 and reports crop beyond 26mm")
    func singleWideClamps() {
        let mapper = FocalLengthMapper(geometry: Self.singleWide)

        let native = mapper.map(targetFocalLength35mm: 26)
        #expect(native.hardwareZoomFactor == 1.0)
        #expect(abs(native.achievedHardwareFocalMM - 26.0) < 1e-9)
        #expect(native.digitalCropFactor == 1.0)
        #expect(!native.requiresRangefinderCrop)
        #expect(!native.isClamped)

        let batis = mapper.map(targetFocalLength35mm: 85)
        #expect(batis.hardwareZoomFactor == 1.0)
        #expect(abs(batis.achievedHardwareFocalMM - 26.0) < 1e-9)
        #expect(abs(batis.digitalCropFactor - 85.0 / 26.0) < 1e-9)
        #expect(batis.requiresRangefinderCrop)

        let hc150 = mapper.map(targetFocalLength35mm: 93)
        #expect(hc150.hardwareZoomFactor == 1.0)
        #expect(abs(hc150.digitalCropFactor - 93.0 / 26.0) < 1e-9)
        #expect(hc150.requiresRangefinderCrop)

        // Targets wider than the hardware minimum clamp to zoom 1.0 without a rangefinder crop.
        let ultraWide = mapper.map(targetFocalLength35mm: 13)
        #expect(ultraWide.hardwareZoomFactor == 1.0)
        #expect(abs(ultraWide.achievedHardwareFocalMM - 26.0) < 1e-9)
        #expect(ultraWide.digitalCropFactor == 1.0)
        #expect(!ultraWide.requiresRangefinderCrop)
        #expect(ultraWide.isClamped)
    }

    @Test("Reverse mapping round-trips with forward mapping")
    func roundTripAccuracy() {
        let geometries = [Self.proTriple, Self.dualWide, Self.singleWide]
        let zoomSamples = [1.0, 1.5, 2.0, 2.3333333333, 3.0, 4.0, 7.0833333333, 10.0]

        for geometry in geometries {
            let mapper = FocalLengthMapper(geometry: geometry)
            for zoom in zoomSamples where zoom >= geometry.minZoomFactor && zoom <= geometry.maxOpticalZoomFactor {
                let focal = FocalLengthMapper.focalLength35mm(forZoomFactor: zoom, geometry: geometry)
                #expect(abs(mapper.focalLength35mm(forZoomFactor: zoom) - focal) < 1e-12)

                let mapped = FocalLengthMapper.map(targetFocalLength35mm: focal, geometry: geometry)
                #expect(abs(mapped.hardwareZoomFactor - zoom) < 1e-9)
                #expect(abs(mapped.achievedHardwareFocalMM - focal) < 1e-9)
                #expect(mapped.digitalCropFactor == 1.0)
                #expect(!mapped.requiresRangefinderCrop)
            }
        }

        // Pro triple readouts: zoom 1 = 12mm, zoom 2 = 24mm (wide), zoom 4 = 48mm (2× crop), zoom 10 = 120mm (5× tele).
        #expect(abs(FocalLengthMapper.focalLength35mm(forZoomFactor: 1, geometry: Self.proTriple) - 12) < 1e-12)
        #expect(abs(FocalLengthMapper.focalLength35mm(forZoomFactor: 2, geometry: Self.proTriple) - 24) < 1e-12)
        #expect(abs(FocalLengthMapper.focalLength35mm(forZoomFactor: 4, geometry: Self.proTriple) - 48) < 1e-12)
        #expect(abs(FocalLengthMapper.focalLength35mm(forZoomFactor: 10, geometry: Self.proTriple) - 120) < 1e-12)
        // Dual-wide: zoom 4 = 52mm optical crop. Single wide: zoom 1 = 26mm.
        #expect(abs(FocalLengthMapper.focalLength35mm(forZoomFactor: 4, geometry: Self.dualWide) - 52) < 1e-12)
        #expect(abs(FocalLengthMapper.focalLength35mm(forZoomFactor: 1, geometry: Self.singleWide) - 26) < 1e-12)
    }

    @Test("Full 13–120 mm sweep stays inside hardware limits")
    func fullSweep() {
        let mapper = FocalLengthMapper(geometry: Self.proTriple)
        for focal in stride(from: 13.0, through: 120.0, by: 1.0) {
            let result = mapper.map(targetFocalLength35mm: focal)
            #expect(result.hardwareZoomFactor >= Self.proTriple.minZoomFactor)
            #expect(result.hardwareZoomFactor <= Self.proTriple.maxOpticalZoomFactor)
            #expect(result.digitalCropFactor >= 1.0)
            #expect(abs(result.achievedHardwareFocalMM - focal) < 1e-9)
            #expect(!result.requiresRangefinderCrop)
        }

        let dualMapper = FocalLengthMapper(geometry: Self.dualWide)
        for focal in stride(from: 13.0, through: 120.0, by: 1.0) {
            let result = dualMapper.map(targetFocalLength35mm: focal)
            #expect(result.hardwareZoomFactor >= Self.dualWide.minZoomFactor)
            #expect(result.hardwareZoomFactor <= Self.dualWide.maxOpticalZoomFactor)
            #expect(result.digitalCropFactor >= 1.0)
            if focal > 52.0 {
                #expect(result.requiresRangefinderCrop)
            }
        }
    }

    @Test("Geometry sanitizes invalid inputs and derives optical focal reach")
    func geometrySanitization() {
        let sanitized = HardwareCameraGeometry(
            wideFocalLength35mm: 0,
            wideSwitchOverZoomFactor: 0,
            minZoomFactor: 0.25,
            maxOpticalZoomFactor: 0.5,
            maxZoomFactor: 0.1
        )
        #expect(sanitized.wideFocalLength35mm == 24)
        #expect(sanitized.wideSwitchOverZoomFactor == 1)
        #expect(sanitized.minZoomFactor == 1)
        #expect(sanitized.maxOpticalZoomFactor == 1)
        #expect(sanitized.maxZoomFactor == 1)

        #expect(Self.proTriple.maxOpticalFocalLength35mm == 120)
        #expect(Self.dualWide.maxOpticalFocalLength35mm == 52)
        #expect(Self.singleWide.maxOpticalFocalLength35mm == 26)

        #expect(FocalLengthMapper.clampFocalLength35mm(5) == 13)
        #expect(FocalLengthMapper.clampFocalLength35mm(500) == 120)
        #expect(FocalLengthMapper.clampFocalLength35mm(51) == 51)
    }
}
