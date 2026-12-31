import AVFoundation
import Testing
@testable import CineGlass

/// Hardware camera flash resolution tests (Stage 13A flash fix).
///
/// Covers the pure `CaptureFlashResolver` contract used by both `CapturePipeline.makeSettings`
/// (AVCapturePhotoSettings.flashMode) and `CameraActor.captureValidated` (torch suppression,
/// responsive-capture gating, and `[CAPTURE] capture:flash` telemetry).
@Suite("Capture flash mode resolver")
struct CaptureFlashResolverTests {
    private static let allSupported: [AVCaptureDevice.FlashMode] = [.off, .auto, .on]

    // MARK: - OFF / AUTO / ON when supported and available

    @Test("OFF / AUTO / ON resolve to themselves when flash is supported and available")
    func supportedModesResolveVerbatim() {
        #expect(CaptureFlashResolver.resolveFlashMode(
            requested: .off,
            supported: Self.allSupported,
            hasFlash: true,
            isAvailable: true,
            exposureMode: .continuousAutoExposure
        ) == .off)
        #expect(CaptureFlashResolver.resolveFlashMode(
            requested: .auto,
            supported: Self.allSupported,
            hasFlash: true,
            isAvailable: true,
            exposureMode: .continuousAutoExposure
        ) == .auto)
        #expect(CaptureFlashResolver.resolveFlashMode(
            requested: .on,
            supported: Self.allSupported,
            hasFlash: true,
            isAvailable: true,
            exposureMode: .continuousAutoExposure
        ) == .on)

        // Normal AE modes always fire the strobe when requested.
        for exposureMode in [AVCaptureDevice.ExposureMode.continuousAutoExposure, .autoExpose, .locked] {
            #expect(CaptureFlashResolver.resolveFlashMode(
                requested: .on,
                supported: Self.allSupported,
                hasFlash: true,
                isAvailable: true,
                exposureMode: exposureMode
            ) == .on, "exposureMode \(exposureMode.rawValue) must allow strobe flash")
            #expect(CaptureFlashResolver.resolveFlashMode(
                requested: .auto,
                supported: Self.allSupported,
                hasFlash: true,
                isAvailable: true,
                exposureMode: exposureMode
            ) == .auto)
        }
    }

    @Test("Supported flash mode mapping preserves off/auto/on order and AVFoundation mapping")
    func supportedModeMapping() {
        #expect(CaptureFlashResolver.avFlashMode(for: .off) == .off)
        #expect(CaptureFlashResolver.avFlashMode(for: .auto) == .auto)
        #expect(CaptureFlashResolver.avFlashMode(for: .on) == .on)
        #expect(CaptureFlashResolver.supportedCameraFlashModes([.on, .off]) == [.off, .on])
        #expect(CaptureFlashResolver.supportedCameraFlashModes(Self.allSupported) == [.off, .auto, .on])
        #expect(CaptureFlashResolver.supportedCameraFlashModes([]).isEmpty)
    }

    // MARK: - Graceful clamps to .off

    @Test("Missing hardware flash clamps every requested mode to OFF")
    func noFlashClampsToOff() {
        for requested in CameraFlashMode.allCases {
            #expect(CaptureFlashResolver.resolveFlashMode(
                requested: requested,
                supported: Self.allSupported,
                hasFlash: false,
                isAvailable: true,
                exposureMode: .continuousAutoExposure
            ) == .off)
            let decision = CaptureFlashResolver.resolve(
                requested: requested,
                supported: Self.allSupported,
                hasFlash: false,
                isAvailable: true,
                exposureMode: .continuousAutoExposure,
                torchMode: .off
            )
            #expect(decision.applied == .off)
            #expect(decision.fallbackReason == (requested == .off ? nil : "no-flash"))
        }
    }

    @Test("Unavailable flash clamps every requested mode to OFF")
    func unavailableFlashClampsToOff() {
        for requested in CameraFlashMode.allCases {
            #expect(CaptureFlashResolver.resolveFlashMode(
                requested: requested,
                supported: Self.allSupported,
                hasFlash: true,
                isAvailable: false,
                exposureMode: .continuousAutoExposure
            ) == .off)
            let decision = CaptureFlashResolver.resolve(
                requested: requested,
                supported: Self.allSupported,
                hasFlash: true,
                isAvailable: false,
                exposureMode: .continuousAutoExposure,
                torchMode: .off
            )
            #expect(decision.applied == .off)
            #expect(decision.fallbackReason == (requested == .off ? nil : "flash-unavailable"))
        }
    }

    @Test("Requested mode missing from supportedFlashModes clamps cleanly to OFF")
    func unsupportedModeClampsToOff() {
        // Device/output advertises only off + on: auto must clamp to off, on still fires.
        #expect(CaptureFlashResolver.resolveFlashMode(
            requested: .auto,
            supported: [.off, .on],
            hasFlash: true,
            isAvailable: true,
            exposureMode: .continuousAutoExposure
        ) == .off)
        #expect(CaptureFlashResolver.resolveFlashMode(
            requested: .on,
            supported: [.off, .on],
            hasFlash: true,
            isAvailable: true,
            exposureMode: .continuousAutoExposure
        ) == .on)

        // Output reports only off: both auto and on clamp to off.
        for requested in [CameraFlashMode.auto, .on] {
            let decision = CaptureFlashResolver.resolve(
                requested: requested,
                supported: [.off],
                hasFlash: true,
                isAvailable: true,
                exposureMode: .continuousAutoExposure,
                torchMode: .off
            )
            #expect(decision.applied == .off)
            #expect(decision.fallbackReason == "unsupported")
            #expect(decision.supported == [.off])
        }

        // Empty supported list clamps to off.
        #expect(CaptureFlashResolver.resolveFlashMode(
            requested: .on,
            supported: [],
            hasFlash: true,
            isAvailable: true,
            exposureMode: .continuousAutoExposure
        ) == .off)
    }

    // MARK: - Manual exposure / torch edge cases

    @Test("Manual custom exposure clamps ON/AUTO to OFF with explicit reason while OFF stays OFF")
    func manualExposureClampsToOff() {
        for requested in [CameraFlashMode.auto, .on] {
            #expect(CaptureFlashResolver.resolveFlashMode(
                requested: requested,
                supported: Self.allSupported,
                hasFlash: true,
                isAvailable: true,
                exposureMode: .custom
            ) == .off)
            let decision = CaptureFlashResolver.resolve(
                requested: requested,
                supported: Self.allSupported,
                hasFlash: true,
                isAvailable: true,
                exposureMode: .custom,
                torchMode: .off
            )
            #expect(decision.applied == .off)
            #expect(decision.fallbackReason == "manual-exposure")
            #expect(decision.didFallback)
        }
        let offDecision = CaptureFlashResolver.resolve(
            requested: .off,
            supported: Self.allSupported,
            hasFlash: true,
            isAvailable: true,
            exposureMode: .custom,
            torchMode: .off
        )
        #expect(offDecision.applied == .off)
        #expect(offDecision.fallbackReason == nil)
        #expect(!offDecision.didFallback)
    }

    @Test("Active torch is flagged for suppression before strobe capture")
    func torchEdgeCases() {
        let torchOnDecision = CaptureFlashResolver.resolve(
            requested: .on,
            supported: Self.allSupported,
            hasFlash: true,
            isAvailable: true,
            exposureMode: .continuousAutoExposure,
            torchMode: .on
        )
        #expect(torchOnDecision.applied == .on)
        #expect(torchOnDecision.fallbackReason == nil)
        #expect(torchOnDecision.requiresTorchOff)

        let torchAutoDecision = CaptureFlashResolver.resolve(
            requested: .auto,
            supported: Self.allSupported,
            hasFlash: true,
            isAvailable: true,
            exposureMode: .continuousAutoExposure,
            torchMode: .auto
        )
        #expect(torchAutoDecision.applied == .auto)
        #expect(torchAutoDecision.requiresTorchOff)

        let torchOffDecision = CaptureFlashResolver.resolve(
            requested: .on,
            supported: Self.allSupported,
            hasFlash: true,
            isAvailable: true,
            exposureMode: .continuousAutoExposure,
            torchMode: .off
        )
        #expect(torchOffDecision.applied == .on)
        #expect(!torchOffDecision.requiresTorchOff)

        // Flash OFF never requires touching an active torch.
        let offWithTorch = CaptureFlashResolver.resolve(
            requested: .off,
            supported: Self.allSupported,
            hasFlash: true,
            isAvailable: true,
            exposureMode: .continuousAutoExposure,
            torchMode: .on
        )
        #expect(offWithTorch.applied == .off)
        #expect(!offWithTorch.requiresTorchOff)

        // Manual exposure + active torch still clamps to off (manual-exposure wins).
        let manualWithTorch = CaptureFlashResolver.resolve(
            requested: .on,
            supported: Self.allSupported,
            hasFlash: true,
            isAvailable: true,
            exposureMode: .custom,
            torchMode: .on
        )
        #expect(manualWithTorch.applied == .off)
        #expect(manualWithTorch.fallbackReason == "manual-exposure")
        #expect(!manualWithTorch.requiresTorchOff)
    }
}
