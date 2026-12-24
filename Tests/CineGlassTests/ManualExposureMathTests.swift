import CoreGraphics
import CoreMedia
import Foundation
import Testing
@testable import CineGlass

@Suite("Manual exposure math")
struct ManualExposureMathTests {
    @Test("EV100 follows log2(N² / t) − log2(ISO / 100)")
    func ev100Formula() {
        // ISO 100, 1/125 s, f/2.8 → log2(2.8² × 125)
        let hc80Open = ManualExposureController.ev100(iso: 100, shutterSeconds: 1.0 / 125.0, aperture: 2.8)
        #expect(abs(hc80Open - log2(2.8 * 2.8 * 125.0)) < 1e-12)

        // Sunny 16: ISO 100, 1/100 s, f/16 → log2(25600)
        let sunny16 = ManualExposureController.ev100(iso: 100, shutterSeconds: 0.01, aperture: 16)
        #expect(abs(sunny16 - log2(25_600.0)) < 1e-12)

        // Reference: ISO 100, 1 s, f/1.0 → 0 EV.
        #expect(abs(ManualExposureController.ev100(iso: 100, shutterSeconds: 1.0, aperture: 1.0)) < 1e-12)

        // Quadrupling ISO subtracts exactly 2 EV at the same aperture and shutter.
        let base = ManualExposureController.ev100(iso: 100, shutterSeconds: 1.0 / 60.0, aperture: 2.0)
        let boosted = ManualExposureController.ev100(iso: 400, shutterSeconds: 1.0 / 60.0, aperture: 2.0)
        #expect(abs((base - boosted) - 2.0) < 1e-12)

        // Stopping down one full stop (f/2.0 → f/2.8) adds exactly 1 EV.
        let wideOpen = ManualExposureController.ev100(iso: 100, shutterSeconds: 1.0 / 125.0, aperture: 2.0)
        let stoppedDown = ManualExposureController.ev100(iso: 100, shutterSeconds: 1.0 / 125.0, aperture: 2.0 * 2.0.squareRoot())
        #expect(abs((stoppedDown - wideOpen) - 1.0) < 1e-12)

        // Invalid inputs degrade safely to 0.
        #expect(ManualExposureController.ev100(iso: 0, shutterSeconds: 0.01, aperture: 2.8) == 0)
        #expect(ManualExposureController.ev100(iso: 100, shutterSeconds: 0, aperture: 2.8) == 0)
        #expect(ManualExposureController.ev100(iso: 100, shutterSeconds: 0.01, aperture: 0) == 0)
        #expect(ManualExposureController.ev100(iso: -100, shutterSeconds: -1, aperture: -2) == 0)
    }

    @Test("ISO, shutter, lens position, and device point clamp safely")
    func parameterClamping() {
        #expect(ManualExposureController.clampedISO(50, minISO: 100, maxISO: 3200) == 100)
        #expect(ManualExposureController.clampedISO(6400, minISO: 100, maxISO: 3200) == 3200)
        #expect(ManualExposureController.clampedISO(800, minISO: 100, maxISO: 3200) == 800)
        // Reversed ranges still clamp inside the valid bounds.
        #expect(ManualExposureController.clampedISO(200, minISO: 3200, maxISO: 100) == 200)

        #expect(ManualExposureController.clampedExposureSeconds(0.00001, minSeconds: 0.001, maxSeconds: 0.5) == 0.001)
        #expect(ManualExposureController.clampedExposureSeconds(2.0, minSeconds: 0.001, maxSeconds: 0.5) == 0.5)
        #expect(ManualExposureController.clampedExposureSeconds(0.01, minSeconds: 0.001, maxSeconds: 0.5) == 0.01)

        #expect(ManualExposureController.clampedLensPosition(-0.5) == 0)
        #expect(ManualExposureController.clampedLensPosition(1.5) == 1)
        #expect(ManualExposureController.clampedLensPosition(0.4) == 0.4)

        let clampedPoint = ManualExposureController.clampedDevicePoint(CGPoint(x: -0.2, y: 1.4))
        #expect(clampedPoint == CGPoint(x: 0, y: 1))
    }

    @Test("CMTime exposure duration clamps to the active format range")
    func durationClamping() {
        let minDuration = CMTime(seconds: 1.0 / 8000.0, preferredTimescale: 1_000_000_000)
        let maxDuration = CMTime(seconds: 1.0, preferredTimescale: 1_000_000_000)
        let tooShort = CMTime(seconds: 1.0 / 20000.0, preferredTimescale: 1_000_000_000)
        let tooLong = CMTime(seconds: 5.0, preferredTimescale: 1_000_000_000)
        let inside = CMTime(seconds: 1.0 / 125.0, preferredTimescale: 1_000_000_000)

        let clampedShort = ManualExposureController.clampExposureDuration(tooShort, min: minDuration, max: maxDuration)
        let clampedLong = ManualExposureController.clampExposureDuration(tooLong, min: minDuration, max: maxDuration)
        let clampedInside = ManualExposureController.clampExposureDuration(inside, min: minDuration, max: maxDuration)

        #expect(CMTimeCompare(clampedShort, minDuration) == 0)
        #expect(CMTimeCompare(clampedLong, maxDuration) == 0)
        #expect(CMTimeCompare(clampedInside, inside) == 0)
    }

    @Test("Aperture clamps to the bound lens range or PLAN fallback range")
    func apertureClamping() throws {
        let byID = Dictionary(uniqueKeysWithValues: LensProfileLoader.loadAll().map { ($0.id, $0) })
        let hc80 = try #require(byID["hc_80_f28"])

        #expect(ManualExposureController.clampedAperture(1.0, for: hc80) == hc80.physicalMinAperture)
        #expect(ManualExposureController.clampedAperture(64, for: hc80) == hc80.maxAperture)
        #expect(ManualExposureController.clampedAperture(8, for: hc80) == 8)

        #expect(ManualExposureController.clampedAperture(0.5, for: nil) == 0.95)
        #expect(ManualExposureController.clampedAperture(64, for: nil) == 16)
        #expect(ManualExposureController.clampedAperture(4, for: nil) == 4)
    }

    @Test("White balance gains clamp to [1, maxGain]")
    func whiteBalanceGainClamping() {
        let clamped = ManualExposureController.clampedWhiteBalanceGains(red: 4.0, green: 0.5, blue: 1.2, maxGain: 2.0)
        #expect(clamped.red == 2.0)
        #expect(clamped.green == 1.0)
        #expect(clamped.blue == 1.2)

        let inside = ManualExposureController.clampedWhiteBalanceGains(red: 1.5, green: 1.2, blue: 1.0, maxGain: 3.0)
        #expect(inside.red == 1.5)
        #expect(inside.green == 1.2)
        #expect(inside.blue == 1.0)

        // A degenerate maxGain below 1.0 still produces the neutral gain of 1.0.
        let degenerate = ManualExposureController.clampedWhiteBalanceGains(red: 0.2, green: 0.5, blue: 0.9, maxGain: 0.5)
        #expect(degenerate.red == 1.0)
        #expect(degenerate.green == 1.0)
        #expect(degenerate.blue == 1.0)
    }

    @Test("Approximate focus distance maps lens position to meters")
    func focusDistanceMapping() {
        #expect(ManualExposureController.approximateFocusDistanceMeters(lensPosition: 0) == nil)
        #expect(ManualExposureController.approximateFocusDistanceMeters(lensPosition: 0.5) == 2.0)
        #expect(ManualExposureController.approximateFocusDistanceMeters(lensPosition: 1.0) == 1.0)
        #expect(ManualExposureController.approximateFocusDistanceMeters(lensPosition: 2.0) == 1.0)
    }
}
