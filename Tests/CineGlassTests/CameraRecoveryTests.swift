import Foundation
import Testing
@testable import CineGlass

/// Stage 9A.1 physical-iPhone camera startup recovery tests: exact `maxPhotoDimensions` clamping
/// against `supportedMaxPhotoDimensions`, strict zoom clamping to `1.0...min(videoMaxZoomFactor, 15.0)`,
/// and the automatic `.photo` + built-in Main Wide fallback plan when ProRAW / high-res / video-data
/// configuration fails to start.
@Suite("Stage 9A.1 camera session recovery, zoom & photo-dimension clamping")
struct CameraRecoveryTests {
    // MARK: - Zoom clamping

    @Test("videoZoomFactor is strictly clamped to 1.0 ... min(activeFormat.videoMaxZoomFactor, 15.0)")
    func zoomClamping() {
        // In-range request is preserved.
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: 2.5, activeFormatMaxZoom: 10) == 2.5)
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: 1.0, activeFormatMaxZoom: 10) == 1.0)

        // Below 1× clamps up to 1×.
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: 0.2, activeFormatMaxZoom: 10) == 1.0)
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: -4.0, activeFormatMaxZoom: 10) == 1.0)

        // Exceeding the active format's ceiling clamps down to it.
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: 100, activeFormatMaxZoom: 10) == 10)
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: 8, activeFormatMaxZoom: 4, deviceMaxZoom: 10) == 4)

        // Hard 15× ceiling even when the format advertises more.
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: 100, activeFormatMaxZoom: 30) == 15)
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: 15, activeFormatMaxZoom: 30) == 15)
        #expect(CameraSessionPolicy.maximumZoomFactor == 15.0)
        #expect(CameraSessionPolicy.minimumZoomFactor == 1.0)

        // Device-wide available ceiling also bounds the request.
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: 8, activeFormatMaxZoom: 10, deviceMaxZoom: 6) == 6)

        // Non-finite inputs never yield NaN / infinity / values outside the range.
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: .nan, activeFormatMaxZoom: 10) == 1.0)
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: 8, activeFormatMaxZoom: .nan) == 1.0)
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: .infinity, activeFormatMaxZoom: 10) == 10)
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: -.infinity, activeFormatMaxZoom: 10) == 1.0)
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: 2, activeFormatMaxZoom: 30, deviceMaxZoom: .nan) == 2)
        #expect(CameraSessionPolicy.clampedZoomFactor(requested: 2, activeFormatMaxZoom: 30, deviceMaxZoom: .infinity) == 2)
    }

    // MARK: - Exact-member maxPhotoDimensions clamping

    @Test("maxPhotoDimensions always clamps to an exact member of supportedMaxPhotoDimensions")
    func photoDimensionsClamping() throws {
        let twelve = PhotoDimensions(width: 4032, height: 3024)
        let twentyFour = PhotoDimensions(width: 5712, height: 4284)
        let fortyEight = PhotoDimensions(width: 8064, height: 6048)
        let supported = [twelve, twentyFour, fortyEight]

        // Exact request wins.
        let exact = try #require(CameraSessionPolicy.clampedPhotoDimensions(twentyFour, supported: supported))
        #expect(exact == twentyFour)

        // Request larger than every supported frame → largest exact member (never a synthesized size).
        let overMax = try #require(CameraSessionPolicy.clampedPhotoDimensions(
            PhotoDimensions(width: 12000, height: 9000),
            supported: [twelve, twentyFour]
        ))
        #expect(overMax == twentyFour)
        #expect([twelve, twentyFour].contains(overMax))

        // Request between members → largest member that does not exceed either axis.
        let between = try #require(CameraSessionPolicy.clampedPhotoDimensions(
            PhotoDimensions(width: 6000, height: 4500),
            supported: supported
        ))
        #expect(between == twentyFour)

        // Unsupported 24MP on a 12MP + 48MP format list → 12MP exact member.
        let gap = try #require(CameraSessionPolicy.clampedPhotoDimensions(
            PhotoDimensions(width: 5712, height: 4284),
            supported: [twelve, fortyEight]
        ))
        #expect(gap == twelve)

        // Request smaller than every member → smallest exact member.
        let tiny = try #require(CameraSessionPolicy.clampedPhotoDimensions(
            PhotoDimensions(width: 100, height: 100),
            supported: supported
        ))
        #expect(tiny == twelve)

        // nil request → largest supported member.
        let largest = try #require(CameraSessionPolicy.clampedPhotoDimensions(nil, supported: supported))
        #expect(largest == fortyEight)

        // Empty supported list → nil (leave AVFoundation's default untouched).
        #expect(CameraSessionPolicy.clampedPhotoDimensions(fortyEight, supported: []) == nil)
        #expect(CameraSessionPolicy.clampedPhotoDimensions(nil, supported: []) == nil)

        // Invalid / duplicate dimensions are filtered before clamping.
        let messy = [
            PhotoDimensions(width: 0, height: 0),
            PhotoDimensions(width: 4032, height: 3024),
            PhotoDimensions(width: 4032, height: 3024),
            PhotoDimensions(width: 5712, height: 4284)
        ]
        let cleaned = CameraSessionPolicy.supportedPhotoDimensions(from: messy)
        #expect(cleaned == [twelve, twentyFour])
        for requested in [twelve, twentyFour, PhotoDimensions(width: 9999, height: 9999), nil] as [PhotoDimensions?] {
            if let clamped = CameraSessionPolicy.clampedPhotoDimensions(requested, supported: messy) {
                #expect(supported.contains(where: { $0.width == clamped.width && $0.height == clamped.height }))
            } else {
                Issue.record("Expected a clamped exact member for \(String(describing: requested))")
            }
        }
    }

    // MARK: - Automatic safe fallback plan

    @Test("Aggressive ProRAW / 48MP / VideoDataOutput failure rolls back to .photo + Main Wide")
    func automaticPhotoPresetFallback() {
        // Primary path always selects .inputPriority BEFORE assigning activeFormat.
        #expect(CameraSessionPolicy.primaryPreset == .inputPriority)
        #expect(CameraSessionPolicy.primaryPreset.avPresetName == "inputPriority")

        // Safe rollback preset and lens.
        #expect(CameraSessionPolicy.fallbackPreset == .photo)
        #expect(CameraSessionPolicy.fallbackPreset.avPresetName == "photo")
        #expect(CameraSessionPolicy.fallbackLensKind == .wide)
        #expect(CameraSessionPolicy.fallbackEnablesProRAW == false)
        #expect(CameraSessionPolicy.fallbackAttachesVideoDataOutput == false)

        let plan = CameraSessionPolicy.recoveryPlan(afterStartFailure: true)
        #expect(plan.preset == .photo)
        #expect(plan.lensKind == .wide)
        #expect(plan.enablesProRAW == false)
        #expect(plan.attachesVideoDataOutput == false)
        #expect(plan.retriesStart)

        let configRejectionPlan = CameraSessionPolicy.recoveryPlan(afterStartFailure: false)
        #expect(configRejectionPlan.preset == .photo)
        #expect(configRejectionPlan.lensKind == .wide)
        #expect(configRejectionPlan.retriesStart == false)

        // Simulated aggressive failure state machine: primary(48MP + ProRAW + VideoData) →
        // safe rollback (.photo + Main Wide, no ProRAW, no video tap), then start retry succeeds.
        struct SimulatedSessionFailure: Sendable {
            var preset: CameraSessionPresetPolicy = .photo
            var lensKind: PhysicalLensKind = .telephoto
            var proRAW = true
            var videoDataOutput = true
            var requested48MP = true

            mutating func applyPrimary() {
                preset = CameraSessionPolicy.primaryPreset
                proRAW = false // deferred until after input + output + format commit
            }

            mutating func applyRecovery(_ recovery: CameraSessionPolicy.RecoveryPlan) {
                preset = recovery.preset
                lensKind = recovery.lensKind
                proRAW = recovery.enablesProRAW
                videoDataOutput = recovery.attachesVideoDataOutput
                requested48MP = false
            }

            var canStart: Bool {
                preset == .photo && lensKind == .wide && !proRAW && !videoDataOutput && !requested48MP
            }
        }
        var failureState = SimulatedSessionFailure()
        failureState.applyPrimary()
        #expect(failureState.preset == .inputPriority)
        #expect(!failureState.canStart)
        failureState.applyRecovery(CameraSessionPolicy.recoveryPlan(afterStartFailure: true))
        #expect(failureState.canStart)
    }
}
