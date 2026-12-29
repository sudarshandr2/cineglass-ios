import CoreGraphics
import Foundation
import Photos
import Testing
import AVFoundation
@testable import CineGlass

/// Stage 9C verification suite:
/// 1. Unified `FramingGeometry` parity across Portrait + Landscape, cropped focal lengths
///    (28mm @ 1.17×, 35mm @ 1.46×, 50mm) and aspect ratios (`native`, `16:9`, `1:1`) for the live
///    viewfinder, capture/export crop and the upright Darkroom opening preview.
/// 2. Strict 12MP default across every mode/lens until the user explicitly selects 24MP / 48MP.
/// 3. `CaptureJobQueue` serial FIFO execution, instant enqueue/unlock, progress publication and
///    temp-file cleanup on completion and error.
/// 4. Upfront permission gate pure resolvers.
@Suite("Stage 9C framing parity, strict 12MP default, capture job queue and permission gate")
struct Stage9CTests {
    // MARK: - 1. FramingGeometry parity

    @Test("FramingGeometry produces identical normalized FOV rects for viewfinder, capture crop and upright Darkroom preview")
    func framingGeometryParityAcrossOrientationsZoomsAndAspects() throws {
        let sensorWidth = 4032
        let sensorHeight = 3024
        let baseFocal = 24.0
        let orientations: [CameraInterfaceOrientation] = [.portrait, .landscapeRight, .landscapeLeft]
        let focals: [Double] = [28, 35, 50]
        let aspects: [AspectRatioOption] = [.native, .ratio16x9, .square]

        for orientation in orientations {
            for focal in focals {
                let zoom = AspectCropper.cropZoomFactor(targetFocalLengthMm: focal, physicalBaseFocalMm: baseFocal)
                for aspect in aspects {
                    let nativeGuide = "3:2"
                    let resolvedAspect = AspectCropper.resolvedLandscapeAspectRatio(option: aspect, lensNativeGuide: nativeGuide)

                    // Canonical value type.
                    let framing = FramingGeometry(
                        sensorSize: .init(width: sensorWidth, height: sensorHeight),
                        deviceOrientation: orientation,
                        lensCropZoom: zoom,
                        aspectRatio: aspect,
                        lensNativeGuide: nativeGuide
                    )

                    // Capture / optical pipeline crop.
                    let capture = AspectCropper.captureCropGeometry(
                        sourceWidth: sensorWidth,
                        sourceHeight: sensorHeight,
                        orientation: orientation,
                        option: aspect,
                        lensNativeGuide: nativeGuide,
                        cropZoomFactor: zoom
                    )
                    #expect(capture.normalizedRect == framing.normalizedCropRect, "capture rect drifted from FramingGeometry")
                    #expect(capture.outputWidth == framing.outputWidth)
                    #expect(capture.outputHeight == framing.outputHeight)
                    #expect(capture.rotationSteps == framing.rotationSteps)
                    #expect(capture.orientedWidth == framing.uprightWidth)
                    #expect(capture.orientedHeight == framing.uprightHeight)

                    // Live Metal viewfinder uniforms (same configuration the shader receives).
                    var config = LivePreviewConfiguration()
                    config.workingAspectRatio = resolvedAspect
                    config.rotationSteps = AspectCropper.orientationRotationSteps(orientation)
                    config.targetFocalLengthMm = focal
                    config.physicalCameraBaseFocalMm = baseFocal
                    let uniforms = LivePreviewUniforms.make(
                        configuration: config,
                        drawableWidth: 900,
                        drawableHeight: 1200,
                        sourceWidth: sensorWidth,
                        sourceHeight: sensorHeight
                    )
                    let viewfinderRect = CGRect(
                        x: CGFloat(uniforms.crop.x),
                        y: CGFloat(uniforms.crop.y),
                        width: CGFloat(uniforms.crop.z),
                        height: CGFloat(uniforms.crop.w)
                    )
                    #expect(abs(viewfinderRect.origin.x - framing.normalizedCropRect.origin.x) < 1e-5)
                    #expect(abs(viewfinderRect.origin.y - framing.normalizedCropRect.origin.y) < 1e-5)
                    #expect(abs(viewfinderRect.width - framing.normalizedCropRect.width) < 1e-5)
                    #expect(abs(viewfinderRect.height - framing.normalizedCropRect.height) < 1e-5)
                    let liveGeometry = LivePreviewUniforms.framingGeometry(
                        configuration: config,
                        sourceWidth: sensorWidth,
                        sourceHeight: sensorHeight
                    )
                    #expect(liveGeometry.normalizedCropRect == framing.normalizedCropRect)

                    // Upright Darkroom opening preview crop (already-upright image pipeline).
                    let uprightWidth = framing.uprightWidth
                    let uprightHeight = framing.uprightHeight
                    let pixelCrop = framing.pixelCropRect(inWidth: uprightWidth, height: uprightHeight)
                    let normX = Double(pixelCrop.origin.x) / Double(uprightWidth)
                    let normY = Double(pixelCrop.origin.y) / Double(uprightHeight)
                    let normW = Double(pixelCrop.width) / Double(uprightWidth)
                    let normH = Double(pixelCrop.height) / Double(uprightHeight)
                    let tolerance = 1.5 / Double(min(uprightWidth, uprightHeight))
                    #expect(abs(normX - framing.normalizedCropRect.origin.x) <= tolerance)
                    #expect(abs(normY - framing.normalizedCropRect.origin.y) <= tolerance)
                    #expect(abs(normW - framing.normalizedCropRect.width) <= tolerance)
                    #expect(abs(normH - framing.normalizedCropRect.height) <= tolerance)

                    // Zero aspect distortion: the cropped pixel rect matches the expected display
                    // aspect in the capture orientation.
                    let expectedLandscapeAspect = resolvedAspect
                    let expectedDisplayAspect = orientation == .portrait || orientation == .portraitUpsideDown
                        ? 1.0 / expectedLandscapeAspect
                        : expectedLandscapeAspect
                    let outputAspect = Double(framing.outputWidth) / Double(max(framing.outputHeight, 1))
                    let pixelAspect = Double(pixelCrop.width) / Double(max(pixelCrop.height, 1))
                    #expect(abs(outputAspect - expectedDisplayAspect) < 0.02, "output aspect distortion \(orientation) \(focal)mm \(aspect)")
                    #expect(abs(pixelAspect - expectedDisplayAspect) < 0.02, "preview crop aspect distortion \(orientation) \(focal)mm \(aspect)")
                    #expect(framing.outputWidth > 0 && framing.outputHeight > 0)
                }
            }
        }
    }

    // MARK: - 2. Strict 12MP default

    @Test("Strict 12MP default holds across modes, lenses and resume; explicit 24/48MP selection is the only upgrade path")
    @MainActor
    func strict12MPDefaultAcrossModesLensesAndResume() async throws {
        let state = AppState()
        #expect(state.captureMode == .nativeFilm)
        #expect(state.selectedResolution == .mp12)
        #expect(state.effectiveCaptureResolution == .mp12)
        #expect(state.effectiveCaptureResolutionLabel == "12MP")

        // Cropped Main-sensor focal lengths never auto-upgrade.
        for focal in [28.0, 35.0, 50.0] {
            state.controlState.targetFocalLength35mm = focal
            await state.reapplyCaptureModeResolution()
            #expect(state.effectiveCaptureResolution == .mp12, "cropped \(focal)mm must stay 12MP")
            #expect(state.selectedResolution == .mp12)
        }

        // Ultra Wide and Telephoto reference lenses also stay strictly 12MP.
        for (lensID, focal) in [("reference-17pro-ultrawide", 13.0), ("reference-17pro-telephoto", 100.0)] {
            state.activePhysicalLensID = lensID
            state.controlState.targetFocalLength35mm = focal
            await state.reapplyCaptureModeResolution()
            #expect(state.effectiveCaptureResolution == .mp12, "\(lensID) must default to 12MP")
        }
        state.activePhysicalLensID = "reference-17pro-main"
        state.controlState.targetFocalLength35mm = 28

        // A 24/48-only lens (no 12MP class) falls back to the LOWEST available class, never the
        // highest, so the strict default can never silently become 48MP.
        let highOnly = [
            PhotoDimensions(width: 8064, height: 6048),
            PhotoDimensions(width: 5712, height: 4284)
        ]
        #expect(CaptureProcessingMode.nativeFilm.defaultResolution(
            supported: highOnly,
            supportsBayerRAW: true,
            supportsAppleProRAW: true
        ) == .mp24)
        #expect(CaptureProcessingMode.nativeFilm.fallbackResolution(
            for: .mp12,
            supported: highOnly,
            supportsBayerRAW: true,
            supportsAppleProRAW: true
        ) == .mp24)

        // Every capture mode defaults to 12MP on the reference 48MP-capable Main lens.
        for mode in [CaptureProcessingMode.appleProRAW, .appleMaxProcessed, .processZero, .nativeFilm] {
            state.setCaptureMode(mode)
            #expect(state.captureMode == mode)
            #expect(state.effectiveCaptureResolution == .mp12, "\(mode.rawValue) must default to 12MP")
            await state.reapplyCaptureModeResolution()
            #expect(state.effectiveCaptureResolution == .mp12)
        }

        // 24MP / 48MP activate only through explicit selection (and survive resume).
        let proRAWAvailable = state.availableResolutionsForCaptureMode
        #expect(proRAWAvailable.contains(.mp48))
        state.setCaptureMode(.appleProRAW)
        state.setCaptureResolution(.mp48)
        #expect(state.selectedResolution == .mp48)
        #expect(state.effectiveCaptureResolution == .mp48)
        await state.reapplyCaptureModeResolution()
        #expect(state.selectedResolution == .mp48)
        #expect(state.effectiveCaptureResolution == .mp48)

        state.setCaptureResolution(.mp24)
        #expect(state.selectedResolution == .mp24)
        #expect(state.effectiveCaptureResolution == .mp24)
        await state.reapplyCaptureModeResolution()
        #expect(state.selectedResolution == .mp24)
        #expect(state.effectiveCaptureResolution == .mp24)

        state.setCaptureResolution(.mp12)
        #expect(state.selectedResolution == .mp12)
        #expect(state.effectiveCaptureResolution == .mp12)
    }

    // MARK: - 3. CaptureJobQueue FIFO, serial execution & cleanup

    private actor QueueRecorder {
        private(set) var order: [UUID] = []
        private(set) var directories: [URL] = []
        private(set) var maxActive = 0
        private(set) var active = 0
        private(set) var finished = 0
        private(set) var payloadMismatch = false
        private(set) var snapshots: [CaptureJobQueue.Snapshot] = []

        func begin(id: UUID, directory: URL) {
            active += 1
            maxActive = max(maxActive, active)
            order.append(id)
            directories.append(directory)
        }

        func end() {
            active -= 1
            finished += 1
        }

        func markMismatch() {
            payloadMismatch = true
        }

        func record(_ snapshot: CaptureJobQueue.Snapshot) {
            snapshots.append(snapshot)
        }
    }

    private func makeMockPayload(index: Int, lensID: String) -> CapturedFramePayload {
        let metadata = CaptureMetadata(
            lensID: lensID,
            lensEngraving: "Test \(index)",
            exifFocalLength35mm: 28,
            hardwareZoomFactor: 1.0,
            aperture: 2.8,
            shutterSeconds: 1.0 / 60.0,
            iso: 100,
            ev100: 10,
            focusMode: .auto,
            focusDistanceMeters: nil,
            whiteBalanceKelvin: nil,
            whiteBalanceTint: nil,
            timestamp: Date(timeIntervalSince1970: 1_700_000_000 + Double(index))
        )
        return CapturedFramePayload(
            rawDNGData: Data([0x49, 0x49, 0x2A, 0x00, UInt8(index)]),
            heifData: Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, UInt8(index)]),
            depthMapData: nil,
            metadata: metadata,
            pixelWidth: 4032,
            pixelHeight: 3024
        )
    }

    @Test("CaptureJobQueue enqueues without blocking, runs strictly FIFO/serial, publishes progress and cleans temp files on success and error")
    func captureJobQueueFIFOAndCleanup() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CineGlassStage9CQueue-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let queue = CaptureJobQueue(rootDirectory: root)
        let recorder = QueueRecorder()
        await queue.setSnapshotHandler { snapshot in
            Task { await recorder.record(snapshot) }
        }
        let framing = FramingGeometry(
            sensorSize: .init(width: 4032, height: 3024),
            deviceOrientation: .portrait,
            lensCropZoom: 28.0 / 24.0,
            aspectRatio: .native,
            lensNativeGuide: "3:2"
        )

        let payloads = [
            makeMockPayload(index: 0, lensID: "job-0"),
            makeMockPayload(index: 1, lensID: "job-1-fail"),
            makeMockPayload(index: 2, lensID: "job-2")
        ]

        // Enqueue 3 rapid jobs; enqueue must return immediately (spill only, no render wait).
        let enqueueStart = ContinuousClock.now
        var expectedIDs: [UUID] = []
        for (index, payload) in payloads.enumerated() {
            let result = try await queue.enqueue(
                payload: payload,
                mode: .nativeFilm,
                framing: framing,
                unlockMs: 42
            ) { handle, progress in
                await recorder.begin(id: handle.id, directory: handle.directory)
                do {
                    // The spilled payload must round-trip and the temp dir must exist while active.
                    guard FileManager.default.fileExists(atPath: handle.directory.path) else {
                        await recorder.markMismatch()
                        await recorder.end()
                        return
                    }
                    let loaded = try handle.loadPayload()
                    if loaded.rawDNGData != payload.rawDNGData
                        || loaded.heifData != payload.heifData
                        || loaded.metadata != payload.metadata
                        || handle.manifest.framing != framing {
                        await recorder.markMismatch()
                    }
                    if index == 1 {
                        try await Task.sleep(for: .milliseconds(25))
                        await progress(0.4)
                        throw CaptureJobQueueError.payloadUnavailable
                    }
                    try await Task.sleep(for: .milliseconds(70))
                    await progress(0.5)
                    try await Task.sleep(for: .milliseconds(10))
                    await progress(1.0)
                    await recorder.end()
                } catch {
                    await recorder.end()
                    throw error
                }
            }
            expectedIDs.append(result.id)
        }
        let enqueueElapsedMs = Stage9CTests.milliseconds(from: enqueueStart, to: ContinuousClock.now)
        #expect(enqueueElapsedMs < 500, "enqueueing 3 mock jobs blocked for \(enqueueElapsedMs) ms")
        let immediateSnapshot = await queue.snapshot()
        #expect(immediateSnapshot.pendingCount >= 1)
        // The pump task may begin on the next scheduler turn: poll briefly for activeJobCount == 1.
        var sawActiveJob = false
        let activeDeadline = ContinuousClock.now + .milliseconds(400)
        while ContinuousClock.now < activeDeadline {
            if await queue.snapshot().activeJobCount == 1 {
                sawActiveJob = true
                break
            }
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(sawActiveJob, "queue never reported an active job while processing")

        // Wait until the queue drains (all 3 jobs done, including the failing middle job).
        let deadline = ContinuousClock.now + .seconds(8)
        while await queue.snapshot().pendingCount > 0 {
            if ContinuousClock.now > deadline {
                Issue.record("CaptureJobQueue did not drain in time")
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        let order = await recorder.order
        #expect(order == expectedIDs, "jobs did not execute in FIFO order")
        let maxActive = await recorder.maxActive
        #expect(maxActive == 1, "more than one heavy render overlapped")
        let finished = await recorder.finished
        #expect(finished == 3)
        let payloadMismatch = await recorder.payloadMismatch
        #expect(payloadMismatch == false)

        // Every spilled temp directory (completed and failed) is removed.
        let directories = await recorder.directories
        #expect(directories.count == 3)
        for directory in directories {
            #expect(!FileManager.default.fileExists(atPath: directory.path), "temp payload leaked at \(directory.path)")
        }

        let finalSnapshot = await queue.snapshot()
        #expect(finalSnapshot.pendingCount == 0)
        #expect(finalSnapshot.activeJobCount == 0)
        #expect(finalSnapshot.currentProgress == 0)

        // Let any queued snapshot-recorder tasks drain before checking published progress.
        try await Task.sleep(for: .milliseconds(50))
        // Progress snapshots were published while the queue ran.
        let snapshots = await recorder.snapshots
        var sawActiveProgress = false
        var sawDrained = false
        for snapshot in snapshots {
            if snapshot.activeJobCount == 1,
               snapshot.currentProgress > 0.3,
               snapshot.currentProgress <= 0.6 {
                sawActiveProgress = true
            }
            if snapshot.pendingCount == 0, snapshot.activeJobCount == 0 {
                sawDrained = true
            }
        }
        #expect(sawActiveProgress, "no mid-render progress snapshot was published")
        #expect(sawDrained, "no drained queue snapshot was published")
    }

    // MARK: - 4. Permission gate pure resolvers

    @Test("Permission gate requires upfront resolution for notDetermined Camera/Photos and denied or restricted Camera")
    func permissionGatePureResolvers() {
        #expect(CameraPermissionGate.requiresUpfrontGate(camera: .notDetermined, photos: .authorized))
        #expect(CameraPermissionGate.requiresUpfrontGate(camera: .authorized, photos: .notDetermined))
        #expect(CameraPermissionGate.requiresUpfrontGate(camera: .denied, photos: .authorized))
        #expect(CameraPermissionGate.requiresUpfrontGate(camera: .restricted, photos: .authorized))
        #expect(!CameraPermissionGate.requiresUpfrontGate(camera: .authorized, photos: .authorized))
        #expect(!CameraPermissionGate.requiresUpfrontGate(camera: .authorized, photos: .denied))
        #expect(CameraPermissionGate.requiresUpfrontGate(
            camera: .authorized,
            photos: .authorized,
            addOnly: .notDetermined
        ))

        #expect(CameraPermissionGate.resolvedStage(camera: .authorized, photos: .authorized) == .ready)
        #expect(CameraPermissionGate.resolvedStage(camera: .authorized, photos: .limited) == .ready)
        #expect(CameraPermissionGate.resolvedStage(
            camera: .authorized,
            photos: .authorized,
            addOnly: .notDetermined
        ) == .requesting)
        #expect(CameraPermissionGate.resolvedStage(camera: .notDetermined, photos: .authorized) == .requesting)
        #expect(CameraPermissionGate.resolvedStage(camera: .authorized, photos: .notDetermined) == .requesting)
        #expect(CameraPermissionGate.resolvedStage(camera: .denied, photos: .authorized) == .cameraDenied)
        #expect(CameraPermissionGate.resolvedStage(camera: .restricted, photos: .authorized) == .cameraRestricted)

        #expect(CameraPermissionGate.cameraLabel(.authorized) == "authorized")
        #expect(CameraPermissionGate.cameraLabel(.notDetermined) == "notDetermined")
        #expect(CameraPermissionGate.cameraLabel(.denied) == "denied")
        #expect(CameraPermissionGate.photosLabel(.limited) == "limited")
        #expect(CameraPermissionGate.photosLabel(.authorized) == "authorized")
    }

    // MARK: - 5. RAW decode transfer / black-level parity

    @Test("RAW decode resolves scene-linear vs display-referred fallback and linearizes exactly once (no double gamma)")
    func rawDecodeTransferAndBlackLevelParity() {
        #expect(RawDemosaic.resolveDecodeTransfer(boostAmount: 0, boostShadowAmount: 0, localToneMapAmount: 0, localToneMapSupported: true) == .sceneLinear)
        // Strict confirmation: an unreadable local tone-map value or a nonzero amount is
        // display-referred (never assumed zero from an absent property).
        #expect(RawDemosaic.resolveDecodeTransfer(boostAmount: 0, boostShadowAmount: 0, localToneMapAmount: 0, localToneMapSupported: false) == .displayReferredInverseSRGB)
        #expect(RawDemosaic.resolveDecodeTransfer(boostAmount: 0, boostShadowAmount: 0, localToneMapAmount: 0.02, localToneMapSupported: false) == .displayReferredInverseSRGB)
        #expect(RawDemosaic.resolveDecodeTransfer(boostAmount: 0, boostShadowAmount: 0.02, localToneMapAmount: 0, localToneMapSupported: true) == .displayReferredInverseSRGB)
        #expect(RawDemosaic.resolveDecodeTransfer(boostAmount: 1, boostShadowAmount: 0, localToneMapAmount: 0, localToneMapSupported: true) == .displayReferredInverseSRGB)
        #expect(RawDemosaic.resolveDecodeTransfer(boostAmount: 0, boostShadowAmount: 0, localToneMapAmount: 0.5, localToneMapSupported: true) == .displayReferredInverseSRGB)

        // Headroom decode scale: -3 EV decode restored with an exact x8 linear gain.
        #expect(abs(RawDemosaic.linearScale(forAppliedExposureStops: -3) - 8.0) < 1e-6)
        #expect(RawDemosaic.linearScale(forAppliedExposureStops: 0) == 1.0)

        // Scene-linear branch: 0.0225 (mid-gray decoded 3 stops dark) -> 0.18 after restore.
        var linearBits = [RawDemosaic.halfBits(0.0225), RawDemosaic.halfBits(0.0225), RawDemosaic.halfBits(0.0225), 0]
        let linearHealth = RawDemosaic.convertDecodedHalfFloatRGBAInPlace(
            &linearBits,
            pixelCount: 1,
            transfer: .sceneLinear,
            linearScale: 8.0
        )
        let restoredR = Float(Float16(bitPattern: linearBits[0]))
        #expect(abs(restoredR - 0.18) < 1e-3, "restored mid-gray \(restoredR)")
        #expect(linearHealth.nonFiniteCount == 0)

        // Display-referred branch: sRGB 0.45 -> 0.170645 linear (exact inverse EOTF once).
        var displayBits = [RawDemosaic.halfBits(0.45), RawDemosaic.halfBits(0.45), RawDemosaic.halfBits(0.45), 0]
        RawDemosaic.convertDecodedHalfFloatRGBAInPlace(&displayBits, pixelCount: 1, transfer: .displayReferredInverseSRGB)
        let linearized = Float(Float16(bitPattern: displayBits[0]))
        #expect(abs(linearized - RawDemosaic.srgbEOTF(0.45)) < 2e-3, "linearized \(linearized)")
        #expect(abs(linearized - 0.170645) < 2e-3)
        // Display black (0.0) stays true zero: no lifted display-black pedestal.
        var blackBits = [RawDemosaic.halfBits(0.0), RawDemosaic.halfBits(0.0), RawDemosaic.halfBits(0.0), 0]
        RawDemosaic.convertDecodedHalfFloatRGBAInPlace(&blackBits, pixelCount: 1, transfer: .displayReferredInverseSRGB)
        #expect(blackBits[0] == 0 && blackBits[1] == 0 && blackBits[2] == 0)
        // White anchors to 1.0 linear.
        var whiteBits = [RawDemosaic.halfBits(1.0), RawDemosaic.halfBits(1.0), RawDemosaic.halfBits(1.0), 0]
        RawDemosaic.convertDecodedHalfFloatRGBAInPlace(&whiteBits, pixelCount: 1, transfer: .displayReferredInverseSRGB)
        #expect(abs(Float(Float16(bitPattern: whiteBits[0])) - 1.0) < 1e-3)
    }

    // MARK: - 6. Darkroom launch snapshot preserves the captured look

    @Test("Darkroom launch snapshot preserves captured lens, 500T stock, 3:2 aspect and Film Lab without preset override")
    @MainActor
    func darkroomLaunchSnapshotPreservesCaptureLook() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("CineGlassStage9CLaunch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = DarkroomSessionStore(rootDirectory: root.appendingPathComponent("sessions"), maxSessions: 4)
        let presets = PresetStore(rootDirectory: root.appendingPathComponent("presets"))
        let state = DarkroomState(sessionStore: store, presetStore: presets, coordinator: nil)

        let snapshot = DarkroomLaunchSnapshot(
            lensId: "leica_q_28_f17",
            aperture: 1.7,
            filmStockId: "vision3_500t_2383",
            pipelineMode: .cinemaFull,
            aspectRatio: .ratio3x2,
            filmLab: FilmLabSettings(),
            exportOrientation: .portrait,
            targetFocalLengthMm: 28,
            physicalCameraBaseFocalMm: 28,
            cropZoomFactor: 1.0,
            lensNativeGuide: "3:2"
        )
        state.applyLaunchSnapshot(snapshot)

        #expect(state.selectedLensId == "leica_q_28_f17")
        #expect(abs(state.aperture - 1.7) < 1e-6)
        #expect(state.selectedFilmStockId == "vision3_500t_2383")
        #expect(state.selectedFilmStockId != "cinestill_800t", "must not open on Tungsten Noir 800T")
        #expect(state.selectedFilmStock?.printCurveLabel == "2383")
        #expect(state.pipelineMode == .cinemaFull)
        #expect(state.selectedAspectRatio == .ratio3x2)
        #expect(state.exportOrientation == .portrait)
        #expect(state.activeTab == .film)
        #expect(state.renderSignature.filmStockId == "vision3_500t_2383")
        #expect(state.renderSignature.aspectRatio == .ratio3x2)
        #expect(state.renderSignature.lensId == "leica_q_28_f17")
    }

    private static func milliseconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let components = start.duration(to: end).components
        return Double(components.seconds) * 1_000.0 + Double(components.attoseconds) / 1_000_000_000_000_000.0
    }
}
